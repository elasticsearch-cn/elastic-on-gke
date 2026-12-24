#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>
# Provision a production 3-zone regional GKE cluster hardened and optimized for Elasticsearch:
# - Private Nodes + Cloud NAT + Master Authorized Networks (defaults on; set ENABLE_PRIVATE_NODES=false for dev)
# - Shielded Nodes (Secure Boot + Integrity Monitoring), Workload Identity Federation, Dataplane V2, Gateway API
# - C3/C3D dedicated tainted pools with native linuxConfig/kubeletConfig (cpuManagerPolicy: static)
# - Blue-Green upgrades on Hot/Warm Data pools + Local NVMe Hot (ephemeral or raw block) + Hyperdisk Balanced Warm
# - HA ECK 3.6.0 (2 replicas + PDB + GMP metrics + Fail-closed validating webhook) + NetworkPolicies + GMP Alerts

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cluster_name="${CLUSTER_NAME:-elk}"
region="${REGION:-us-central1}"
project_id="${PROJECT_ID:-$(gcloud config get-value project)}"
release_channel="${RELEASE_CHANNEL:-stable}"
gke_version="${GKE_VERSION:-1.36}"
eck_version="${ECK_VERSION:-3.6.0}"

# Networking & Security controls
network="${NETWORK:-default}"
subnetwork="${SUBNETWORK:-default}"
enable_private_nodes="${ENABLE_PRIVATE_NODES:-true}"
master_ipv4_cidr="${MASTER_IPV4_CIDR:-172.16.0.0/28}"
master_authorized_cidrs="${MASTER_AUTHORIZED_CIDRS:-}"
node_service_account="${NODE_SERVICE_ACCOUNT:-}"

# Node pool sizing (counts are per zone across 3 zones: -a, -b, -c)
default_pool="default-pool"
system_machine_type="${SYSTEM_MACHINE_TYPE:-c3-standard-4}"
system_nodes_per_zone="${SYSTEM_NODES_PER_ZONE:-1}"

master_machine_type="${MASTER_MACHINE_TYPE:-c3-standard-4}"
master_nodes_per_zone="${MASTER_NODES_PER_ZONE:-1}"

# Hot Data pool: c3d-highmem-8-lssd (8 vCPU, 64 GiB DDR5, 1x375 GiB Local NVMe SSD)
# HOT_STORAGE_MODE: "ephemeral" (--ephemeral-storage-local-ssd) or "block" (--local-nvme-ssd-block)
hot_machine_type="${HOT_MACHINE_TYPE:-c3d-highmem-8-lssd}"
hot_local_ssd_count="${HOT_LOCAL_SSD_COUNT:-1}"
hot_storage_mode="${HOT_STORAGE_MODE:-ephemeral}"
hot_nodes_per_zone="${HOT_NODES_PER_ZONE:-1}"

# Warm Data pool: c3-highmem-8 (8 vCPU, 64 GiB DDR5) + Hyperdisk Balanced High
warm_machine_type="${WARM_MACHINE_TYPE:-c3-highmem-8}"
warm_nodes_per_zone="${WARM_NODES_PER_ZONE:-1}"

# Client pool (Ingest + Coordinating): c3-standard-8 (8 vCPU, 32 GiB DDR5)
client_machine_type="${CLIENT_MACHINE_TYPE:-c3-standard-8}"
client_nodes_per_zone="${CLIENT_NODES_PER_ZONE:-1}"

# ML pool (autoscaled 0..N): c3-highmem-4 (4 vCPU, 32 GiB DDR5)
ml_machine_type="${ML_MACHINE_TYPE:-c3-highmem-4}"
ml_max_nodes_per_zone="${ML_MAX_NODES_PER_ZONE:-1}"

node_scopes="https://www.googleapis.com/auth/devstorage.read_only,https://www.googleapis.com/auth/logging.write,https://www.googleapis.com/auth/monitoring,https://www.googleapis.com/auth/servicecontrol,https://www.googleapis.com/auth/service.management.readonly,https://www.googleapis.com/auth/trace.append"

__usage() {
    cat <<EOF
Usage: ./bin/gke.sh <command> [args]

Commands:
  create                 Create hardened 3-zone GKE cluster + dedicated ES pools + init ECK/policies/GMP
  create-minimal         Create hardened 3-zone GKE cluster with default-pool only (for single/all-role)
  create-pools           Create dedicated ES role node pools on an existing cluster
  create-node-sa [name]  Create a least-privilege GKE node Service Account (default: gke-es-node-sa)
  init                   Configure kubectl, install ECK ${eck_version} (HA + Fail webhook), policies, StorageClasses & GMP
  scale [pool] <count>   Resize a node pool (<count> nodes per zone; defaults to ${default_pool})
  delete [--yes]         Delete the GKE cluster (prompts unless --yes is passed)

Key environment overrides:
  ENABLE_PRIVATE_NODES=true|false   MASTER_AUTHORIZED_CIDRS=x.x.x.x/32   NETWORK / SUBNETWORK
  NODE_SERVICE_ACCOUNT=sa@proj...   HOT_STORAGE_MODE=ephemeral|block     REGION=us-central1
EOF
}

__create_node_sa() {
    local sa_name="${1:-gke-es-node-sa}"
    local sa_email="${sa_name}@${project_id}.iam.gserviceaccount.com"

    if ! gcloud iam service-accounts describe "${sa_email}" --project "${project_id}" >/dev/null 2>&1; then
        gcloud iam service-accounts create "${sa_name}" \
            --project "${project_id}" \
            --display-name "Least-privilege GKE Node SA for Elastic on GKE"
    fi

    for role in roles/container.defaultNodeServiceAccount roles/artifactregistry.reader; do
        gcloud projects add-iam-policy-binding "${project_id}" \
            --member "serviceAccount:${sa_email}" \
            --role "${role}" \
            --quiet >/dev/null
    done

    echo "Node Service Account ready: ${sa_email}"
    echo "Export NODE_SERVICE_ACCOUNT=${sa_email} before running ./bin/gke.sh create"
}

__ensure_cloud_nat() {
    local router_name="${cluster_name}-nat-router"
    local nat_name="${cluster_name}-nat-gw"

    if ! gcloud compute routers describe "${router_name}" \
        --project "${project_id}" --region "${region}" >/dev/null 2>&1; then
        echo "Creating Cloud Router '${router_name}' for private GKE node egress..."
        gcloud compute routers create "${router_name}" \
            --project "${project_id}" \
            --region "${region}" \
            --network "${network}"
    fi

    if ! gcloud compute routers nats describe "${nat_name}" \
        --project "${project_id}" --router "${router_name}" --region "${region}" >/dev/null 2>&1; then
        echo "Creating Cloud NAT '${nat_name}' for private GKE node egress..."
        gcloud compute routers nats create "${nat_name}" \
            --project "${project_id}" \
            --router "${router_name}" \
            --region "${region}" \
            --auto-allocate-nat-external-ips \
            --nat-all-subnet-ip-ranges
    fi
}

__build_common_node_flags() {
    common_node_flags=(
        --image-type "COS_CONTAINERD"
        --enable-gvnic
        --enable-image-streaming
        --shielded-secure-boot
        --shielded-integrity-monitoring
        --disk-type "hyperdisk-balanced"
        --disk-size "100"
        --system-config-from-file "${SCRIPT_DIR}/conf/node-system-config.yaml"
        --workload-metadata "GKE_METADATA"
        --metadata disable-legacy-endpoints=true
        --enable-autoupgrade
        --enable-autorepair
    )

    if [ -n "${node_service_account}" ]; then
        common_node_flags+=(--service-account "${node_service_account}")
    else
        common_node_flags+=(--scopes "${node_scopes}")
    fi
}

__create_cluster_base() {
    local initial_nodes="$1"
    local extra_flags=()

    __build_common_node_flags

    if [ "${enable_private_nodes}" = "true" ]; then
        __ensure_cloud_nat
        extra_flags+=(
            --enable-private-nodes
            --master-ipv4-cidr "${master_ipv4_cidr}"
        )

        if [ -z "${master_authorized_cidrs}" ]; then
            local my_ip
            my_ip="$(curl -fsS --max-time 5 https://ifconfig.me/ip 2>/dev/null || true)"
            if [ -n "${my_ip}" ]; then
                master_authorized_cidrs="${my_ip}/32"
                echo "Auto-detected Master Authorized Network CIDR: ${master_authorized_cidrs}"
            else
                echo "Error: ENABLE_PRIVATE_NODES=true requires MASTER_AUTHORIZED_CIDRS (e.g. x.x.x.x/32) when auto-detection fails." >&2
                exit 1
            fi
        fi

        extra_flags+=(
            --enable-master-authorized-networks
            --master-authorized-networks "${master_authorized_cidrs}"
        )
    else
        extra_flags+=(--no-enable-master-authorized-networks)
    fi

    gcloud container \
        --project "${project_id}" clusters create "${cluster_name}" \
        --region "${region}" \
        --node-locations "${region}-a,${region}-b,${region}-c" \
        --enable-dataplane-v2 \
        --gateway-api "standard" \
        --enable-shielded-nodes \
        --workload-pool "${project_id}.svc.id.goog" \
        --release-channel "${release_channel}" \
        --cluster-version "${gke_version}" \
        --machine-type "${system_machine_type}" \
        --num-nodes "${initial_nodes}" \
        --logging=SYSTEM,WORKLOAD \
        --monitoring=SYSTEM,CADVISOR \
        --enable-managed-prometheus \
        --enable-ip-alias \
        --network "projects/${project_id}/global/networks/${network}" \
        --subnetwork "projects/${project_id}/regions/${region}/subnetworks/${subnetwork}" \
        --default-max-pods-per-node "110" \
        --addons HorizontalPodAutoscaling,HttpLoadBalancing,GcePersistentDiskCsiDriver \
        --maintenance-window-start "2026-01-01T02:00:00Z" \
        --maintenance-window-end "2026-01-01T06:00:00Z" \
        --maintenance-window-recurrence "FREQ=WEEKLY;BYDAY=SA,SU" \
        --max-surge-upgrade 1 \
        --max-unavailable-upgrade 0 \
        "${common_node_flags[@]}" \
        "${extra_flags[@]}"
}

__create_node_pool() {
    local pool_name="$1"
    local mtype="$2"
    local num_nodes="$3"
    local taint="$4"
    local upgrade_mode="$5"
    shift 5

    __build_common_node_flags

    local upgrade_flags=()
    if [ "${upgrade_mode}" = "blue-green" ]; then
        # Blue-Green upgrades drain 1 Data node at a time with soak intervals for ES shard reallocation
        upgrade_flags=(
            --enable-blue-green-upgrade
            --standard-rollout-policy="batch-node-count=1,batch-soak-duration=300s"
            --node-pool-soak-duration="600s"
        )
    else
        upgrade_flags=(
            --max-surge-upgrade 1
            --max-unavailable-upgrade 0
        )
    fi

    echo "Creating node pool: ${pool_name} (${mtype}, ${num_nodes}/zone, upgrade=${upgrade_mode})..."
    gcloud container \
        --project "${project_id}" node-pools create "${pool_name}" \
        --cluster "${cluster_name}" \
        --region "${region}" \
        --node-locations "${region}-a,${region}-b,${region}-c" \
        --machine-type "${mtype}" \
        --num-nodes "${num_nodes}" \
        --node-taints "${taint}" \
        "${common_node_flags[@]}" \
        "${upgrade_flags[@]}" \
        "$@"
}

__create_pools() {
    # 1. Dedicated Master pool (3 zones x 1 = 3 quorum-safe masters)
    __create_node_pool \
        "es-master-pool" \
        "${master_machine_type}" \
        "${master_nodes_per_zone}" \
        "es-role=master:NoSchedule" \
        "surge"

    # 2. Hot Data pool (Local NVMe SSD, Blue-Green upgrades for safe replica recovery)
    local hot_ssd_flag
    if [ "${hot_storage_mode}" = "block" ]; then
        hot_ssd_flag="--local-nvme-ssd-block=count=${hot_local_ssd_count}"
    else
        hot_ssd_flag="--ephemeral-storage-local-ssd=count=${hot_local_ssd_count}"
    fi
    __create_node_pool \
        "es-data-hot-pool" \
        "${hot_machine_type}" \
        "${hot_nodes_per_zone}" \
        "es-role=data-hot:NoSchedule" \
        "blue-green" \
        "${hot_ssd_flag}"

    # 3. Warm Data pool (Hyperdisk Balanced High, Blue-Green upgrades)
    __create_node_pool \
        "es-data-warm-pool" \
        "${warm_machine_type}" \
        "${warm_nodes_per_zone}" \
        "es-role=data-warm:NoSchedule" \
        "blue-green"

    # 4. Client pool (Ingest + Coordinating)
    __create_node_pool \
        "es-client-pool" \
        "${client_machine_type}" \
        "${client_nodes_per_zone}" \
        "es-role=client:NoSchedule" \
        "surge"

    # 5. ML pool (autoscaled 0..N so it costs $0 when unused)
    __create_node_pool \
        "es-ml-pool" \
        "${ml_machine_type}" \
        "0" \
        "es-role=ml:NoSchedule" \
        "surge" \
        --enable-autoscaling \
        --min-nodes "0" \
        --max-nodes "${ml_max_nodes_per_zone}"
}

__create() {
    __create_cluster_base "${system_nodes_per_zone}"
    __create_pools
    __init
}

__create_minimal() {
    __create_cluster_base "2"
    __init
}

__harden_eck_operator() {
    # Enable ECK operator Prometheus metrics on port 8080 for GMP scraping
    local cm_patch
    cm_patch="$(kubectl -n elastic-system get configmap elastic-operator -o json \
        | python3 -c '
import json, sys
doc = json.load(sys.stdin)
cfg = doc.get("data", {}).get("eck.yaml", "").replace("metrics-port: 0", "metrics-port: 8080")
print(json.dumps({"data": {"eck.yaml": cfg}}))
')"
    kubectl -n elastic-system patch configmap elastic-operator --type=merge -p "${cm_patch}"

    # Configure ECK Operator HA (2 replicas + anti-affinity + metrics port + PDB)
    kubectl -n elastic-system patch statefulset elastic-operator --type=strategic -p '{
      "spec": {
        "replicas": 2,
        "template": {
          "spec": {
            "affinity": {
              "podAntiAffinity": {
                "preferredDuringSchedulingIgnoredDuringExecution": [{
                  "weight": 100,
                  "podAffinityTerm": {
                    "labelSelector": {
                      "matchLabels": {"control-plane": "elastic-operator"}
                    },
                    "topologyKey": "kubernetes.io/hostname"
                  }
                }]
              }
            },
            "containers": [{
              "name": "manager",
              "ports": [{"containerPort": 8080, "name": "metrics", "protocol": "TCP"}]
            }]
          }
        }
      }
    }'
    kubectl apply -f "${SCRIPT_DIR}/conf/operator-ha.yml"
    kubectl apply -f "${SCRIPT_DIR}/conf/pod-monitoring.yml"

    echo "Waiting for HA ECK operator rollout before hardening validating webhooks..."
    kubectl -n elastic-system rollout status statefulset/elastic-operator --timeout=180s

    # S12: Switch validating webhooks to fail-closed via RFC 6902 JSON Patch (preserves caBundle)
    local wh_patch
    wh_patch="$(kubectl get validatingwebhookconfiguration elastic-webhook.k8s.elastic.co -o json \
        | python3 -c '
import json, sys
doc = json.load(sys.stdin)
ns_sel = {
    "matchExpressions": [{
        "key": "kubernetes.io/metadata.name",
        "operator": "NotIn",
        "values": ["kube-system", "elastic-system"]
    }]
}
ops = []
for i, _ in enumerate(doc.get("webhooks", [])):
    ops.append({"op": "replace", "path": f"/webhooks/{i}/failurePolicy", "value": "Fail"})
    ops.append({"op": "add", "path": f"/webhooks/{i}/namespaceSelector", "value": ns_sel})
print(json.dumps(ops))
')"
    kubectl patch validatingwebhookconfiguration elastic-webhook.k8s.elastic.co \
        --type=json -p "${wh_patch}"
}

# Setup the deployment environment for Elastic Stack
__init() {
    gcloud container clusters get-credentials "${cluster_name}" \
        --region "${region}" \
        --project "${project_id}"

    # Install ECK CRDs & Operator (server-side apply avoids 256KB annotation limit on large CRDs)
    if [ "${eck_version}" = "3.6.0" ] && [ -f "${SCRIPT_DIR}/conf/crds.yaml" ]; then
        kubectl apply --server-side -f "${SCRIPT_DIR}/conf/crds.yaml"
    else
        kubectl apply --server-side -f "https://download.elastic.co/downloads/eck/${eck_version}/crds.yaml"
    fi

    if [ "${eck_version}" = "3.6.0" ] && [ -f "${SCRIPT_DIR}/conf/operator.yaml" ]; then
        kubectl apply -f "${SCRIPT_DIR}/conf/operator.yaml"
    else
        kubectl apply -f "https://download.elastic.co/downloads/eck/${eck_version}/operator.yaml"
    fi

    __harden_eck_operator

    # Apply ServiceAccounts (Workload Identity), PriorityClasses, StorageClasses, NetworkPolicies & GMP Alerts
    kubectl apply -f "${SCRIPT_DIR}/conf/service-accounts.yml"
    kubectl apply -f "${SCRIPT_DIR}/conf/priority-classes.yml"
    kubectl apply -f "${SCRIPT_DIR}/conf/storage.yml"
    kubectl apply -f "${SCRIPT_DIR}/conf/network-policies.yml"
    kubectl apply -f "${SCRIPT_DIR}/conf/gmp-alert-rules.yml"
}

__delete() {
    local auto_confirm="${1:-}"
    if [ "${auto_confirm}" != "--yes" ] && [ "${auto_confirm}" != "-y" ]; then
        read -r -p "Delete GKE cluster '${cluster_name}' in '${region}' (project '${project_id}')? [y/N] " confirm
        if [[ ! "${confirm}" =~ ^[Yy]$ ]]; then
            echo "Aborted."
            exit 0
        fi
    fi

    gcloud container clusters delete "${cluster_name}" \
        --project "${project_id}" \
        --region "${region}" \
        --quiet
}

__scale() {
    local pool="${default_pool}"
    local count=""

    if [ $# -eq 1 ]; then
        count="$1"
    elif [ $# -eq 2 ]; then
        pool="$1"
        count="$2"
    else
        echo "Error: scale expects [pool-name] <nodes-per-zone>" >&2
        __usage
        exit 1
    fi

    if ! [[ "${count}" =~ ^[0-9]+$ ]]; then
        echo "Error: node count must be a non-negative integer, got '${count}'" >&2
        exit 1
    fi

    # For a regional cluster, --num-nodes is the number of nodes in each zone
    gcloud container clusters resize "${cluster_name}" \
        --project "${project_id}" \
        --region "${region}" \
        --node-pool "${pool}" \
        --num-nodes "${count}" \
        --quiet
}

__main() {
    if [ $# -eq 0 ]; then
        __usage
        exit 1
    fi

    case "$1" in
        create|c)
            __create
            ;;
        create-minimal)
            __create_minimal
            ;;
        create-pools)
            __create_pools
            ;;
        create-node-sa)
            shift
            __create_node_sa "$@"
            ;;
        init|i)
            __init
            ;;
        delete|del|d)
            shift
            __delete "$@"
            ;;
        scale|s)
            shift
            __scale "$@"
            ;;
        *)
            __usage
            exit 1
            ;;
    esac
}

__main "$@"
