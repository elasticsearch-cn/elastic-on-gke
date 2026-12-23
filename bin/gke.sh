#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>
# Provision a production 3-zone regional GKE cluster optimized for Elasticsearch
# extreme performance and stability (C3/C3D dedicated tainted pools, Local NVMe Hot tier,
# Hyperdisk Balanced Warm tier, native GKE linuxConfig/kubeletConfig, ECK 3.6.0 HA).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cluster_name="${CLUSTER_NAME:-elk}"
region="${REGION:-us-central1}"
project_id="${PROJECT_ID:-$(gcloud config get-value project)}"
release_channel="${RELEASE_CHANNEL:-stable}"
gke_version="${GKE_VERSION:-1.36}"
eck_version="${ECK_VERSION:-3.6.0}"

# Node pool sizing (counts are per zone across 3 zones: -a, -b, -c)
default_pool="default-pool"
system_machine_type="${SYSTEM_MACHINE_TYPE:-c3-standard-4}"
system_nodes_per_zone="${SYSTEM_NODES_PER_ZONE:-1}"

master_machine_type="${MASTER_MACHINE_TYPE:-c3-standard-4}"
master_nodes_per_zone="${MASTER_NODES_PER_ZONE:-1}"

# Hot Data pool: c3d-highmem-8-lssd (8 vCPU, 64 GiB DDR5, 1x375 GiB Local NVMe SSD)
# For 2x375 GiB (750 GiB RAID-0), set HOT_MACHINE_TYPE=c3d-highmem-16-lssd HOT_LOCAL_SSD_COUNT=2
hot_machine_type="${HOT_MACHINE_TYPE:-c3d-highmem-8-lssd}"
hot_local_ssd_count="${HOT_LOCAL_SSD_COUNT:-1}"
hot_nodes_per_zone="${HOT_NODES_PER_ZONE:-1}"

# Warm Data pool: c3-highmem-8 (8 vCPU, 64 GiB DDR5) + Hyperdisk Balanced High
warm_machine_type="${WARM_MACHINE_TYPE:-c3-highmem-8}"
warm_nodes_per_zone="${WARM_NODES_PER_ZONE:-1}"

# Client pool (Ingest + Coordinating): c3-standard-8 (8 vCPU, 32 GiB DDR5)
client_machine_type="${CLIENT_MACHINE_TYPE:-c3-standard-8}"
client_nodes_per_zone="${CLIENT_NODES_PER_ZONE:-1}"

# ML pool (autoscaled 0..3): c3-highmem-4 (4 vCPU, 32 GiB DDR5)
ml_machine_type="${ML_MACHINE_TYPE:-c3-highmem-4}"
ml_max_nodes_per_zone="${ML_MAX_NODES_PER_ZONE:-1}"

node_scopes="https://www.googleapis.com/auth/devstorage.read_only,https://www.googleapis.com/auth/logging.write,https://www.googleapis.com/auth/monitoring,https://www.googleapis.com/auth/servicecontrol,https://www.googleapis.com/auth/service.management.readonly,https://www.googleapis.com/auth/trace.append"

__usage() {
    cat <<EOF
Usage: ./bin/gke.sh <command> [args]

Commands:
  create                 Create 3-zone regional GKE cluster + dedicated ES node pools + init ECK/storage
  create-minimal         Create 3-zone regional GKE cluster with default-pool only (for single/all-role)
  create-pools           Create dedicated ES role node pools on an existing cluster
  init                   Configure kubectl, install ECK ${eck_version} (HA), PriorityClasses, and StorageClasses
  scale [pool] <count>   Resize a node pool (<count> nodes per zone; defaults to ${default_pool})
  delete [--yes]         Delete the GKE cluster (prompts unless --yes is passed)
EOF
}

__create_cluster_base() {
    local initial_nodes="$1"

    gcloud container \
        --project "${project_id}" clusters create "${cluster_name}" \
        --region "${region}" \
        --node-locations "${region}-a,${region}-b,${region}-c" \
        --enable-dataplane-v2 \
        --enable-gvnic \
        --release-channel "${release_channel}" \
        --cluster-version "${gke_version}" \
        --machine-type "${system_machine_type}" \
        --image-type "COS_CONTAINERD" \
        --disk-type "hyperdisk-balanced" \
        --disk-size "100" \
        --system-config-from-file "${SCRIPT_DIR}/conf/node-system-config.yaml" \
        --metadata disable-legacy-endpoints=true \
        --scopes "${node_scopes}" \
        --num-nodes "${initial_nodes}" \
        --logging=SYSTEM,WORKLOAD \
        --monitoring=SYSTEM \
        --enable-managed-prometheus \
        --enable-ip-alias \
        --network "projects/${project_id}/global/networks/default" \
        --subnetwork "projects/${project_id}/regions/${region}/subnetworks/default" \
        --default-max-pods-per-node "110" \
        --no-enable-master-authorized-networks \
        --addons HorizontalPodAutoscaling,HttpLoadBalancing,GcePersistentDiskCsiDriver \
        --maintenance-window-start "2026-01-01T02:00:00Z" \
        --maintenance-window-end "2026-01-01T06:00:00Z" \
        --maintenance-window-recurrence "FREQ=WEEKLY;BYDAY=SA,SU" \
        --enable-autoupgrade \
        --max-surge-upgrade 1 \
        --max-unavailable-upgrade 0 \
        --enable-autorepair
}

__create_node_pool() {
    local pool_name="$1"
    local mtype="$2"
    local num_nodes="$3"
    local taint="$4"
    shift 4

    echo "Creating node pool: ${pool_name} (${mtype}, ${num_nodes}/zone)..."
    gcloud container \
        --project "${project_id}" node-pools create "${pool_name}" \
        --cluster "${cluster_name}" \
        --region "${region}" \
        --node-locations "${region}-a,${region}-b,${region}-c" \
        --machine-type "${mtype}" \
        --image-type "COS_CONTAINERD" \
        --enable-gvnic \
        --disk-type "hyperdisk-balanced" \
        --disk-size "100" \
        --system-config-from-file "${SCRIPT_DIR}/conf/node-system-config.yaml" \
        --metadata disable-legacy-endpoints=true \
        --scopes "${node_scopes}" \
        --num-nodes "${num_nodes}" \
        --node-taints "${taint}" \
        --enable-autoupgrade \
        --max-surge-upgrade 1 \
        --max-unavailable-upgrade 0 \
        --enable-autorepair \
        "$@"
}

__create_pools() {
    # 1. Dedicated Master pool (3 zones x 1 = 3 quorum-safe masters)
    __create_node_pool \
        "es-master-pool" \
        "${master_machine_type}" \
        "${master_nodes_per_zone}" \
        "es-role=master:NoSchedule"

    # 2. Hot Data pool (Local NVMe SSD via --ephemeral-storage-local-ssd)
    __create_node_pool \
        "es-data-hot-pool" \
        "${hot_machine_type}" \
        "${hot_nodes_per_zone}" \
        "es-role=data-hot:NoSchedule" \
        --ephemeral-storage-local-ssd="count=${hot_local_ssd_count}"

    # 3. Warm Data pool (Hyperdisk Balanced High)
    __create_node_pool \
        "es-data-warm-pool" \
        "${warm_machine_type}" \
        "${warm_nodes_per_zone}" \
        "es-role=data-warm:NoSchedule"

    # 4. Client pool (Ingest + Coordinating)
    __create_node_pool \
        "es-client-pool" \
        "${client_machine_type}" \
        "${client_nodes_per_zone}" \
        "es-role=client:NoSchedule"

    # 5. ML pool (autoscaled 0..N so it costs $0 when unused)
    __create_node_pool \
        "es-ml-pool" \
        "${ml_machine_type}" \
        "0" \
        "es-role=ml:NoSchedule" \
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

# Setup the deployment environment for Elastic Stack
__init() {
    gcloud container clusters get-credentials "${cluster_name}" \
        --region "${region}" \
        --project "${project_id}"

    # Install ECK CRDs & Operator (server-side apply avoids 256KB annotation limit on large CRDs)
    if [ ! -f "${SCRIPT_DIR}/conf/crds.yaml" ]; then
        curl -fsSL "https://download.elastic.co/downloads/eck/${eck_version}/crds.yaml" \
            -o "${SCRIPT_DIR}/conf/crds.yaml"
    fi
    kubectl apply --server-side -f "${SCRIPT_DIR}/conf/crds.yaml"

    if [ ! -f "${SCRIPT_DIR}/conf/operator.yaml" ]; then
        curl -fsSL "https://download.elastic.co/downloads/eck/${eck_version}/operator.yaml" \
            -o "${SCRIPT_DIR}/conf/operator.yaml"
    fi
    kubectl apply -f "${SCRIPT_DIR}/conf/operator.yaml"

    # Configure ECK Operator HA (2 replicas + anti-affinity + PDB; leader-election is enabled in eck.yaml)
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
            }
          }
        }
      }
    }'
    kubectl apply -f "${SCRIPT_DIR}/conf/operator-ha.yml"

    # Apply PriorityClasses & StorageClasses idempotently
    kubectl apply -f "${SCRIPT_DIR}/conf/priority-classes.yml"
    kubectl apply -f "${SCRIPT_DIR}/conf/storage.yml"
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
