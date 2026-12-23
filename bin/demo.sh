#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cluster_name="${CLUSTER_NAME:-elastic-demo}"
region="${REGION:-us-central1}"
project_id="${PROJECT_ID:-$(gcloud config get-value project)}"
nodes_per_zone="${NODES_PER_ZONE:-3}"
machine_type="${MACHINE_TYPE:-e2-standard-4}"
release_channel="${RELEASE_CHANNEL:-stable}"
gke_version="${GKE_VERSION:-1.36}"
eck_version="${ECK_VERSION:-3.6.0}"
es_cluster_name="dingo-demo"
kbn_cluster_name="dingo-demo-kbn"

node_scopes="https://www.googleapis.com/auth/devstorage.read_only,https://www.googleapis.com/auth/logging.write,https://www.googleapis.com/auth/monitoring,https://www.googleapis.com/auth/servicecontrol,https://www.googleapis.com/auth/service.management.readonly,https://www.googleapis.com/auth/trace.append"

__configure_mode() {
    if [ "${1:-}" = "6.8" ]; then
        cluster_name="elastic-demo-6"
        es_cluster_name="dingo-demo-6"
        kbn_cluster_name="dingo-demo-kbn-6"
    fi
}

__create_gke() {
    __configure_mode "${1:-}"

    gcloud container \
        --project "${project_id}" clusters create "${cluster_name}" \
        --zone "${region}-a" \
        --node-locations "${region}-a" \
        --enable-dataplane-v2 \
        --release-channel "${release_channel}" \
        --cluster-version "${gke_version}" \
        --machine-type "${machine_type}" \
        --image-type "COS_CONTAINERD" \
        --disk-type "pd-ssd" \
        --disk-size "50" \
        --system-config-from-file "${SCRIPT_DIR}/conf/node-system-config-demo.yaml" \
        --metadata disable-legacy-endpoints=true \
        --scopes "${node_scopes}" \
        --num-nodes "${nodes_per_zone}" \
        --logging=SYSTEM,WORKLOAD \
        --monitoring=SYSTEM \
        --enable-managed-prometheus \
        --enable-ip-alias \
        --network "projects/${project_id}/global/networks/default" \
        --subnetwork "projects/${project_id}/regions/${region}/subnetworks/default" \
        --default-max-pods-per-node "110" \
        --no-enable-master-authorized-networks \
        --addons HorizontalPodAutoscaling,HttpLoadBalancing,GcePersistentDiskCsiDriver \
        --enable-autoupgrade \
        --max-surge-upgrade 1 \
        --max-unavailable-upgrade 0 \
        --enable-autorepair

    __init_internal_loadbalancer
    __init
}

__init_internal_loadbalancer() {
    # GCE internal load balancer requires a proxy-only subnet in the same region and VPC.
    # IMPORTANT: this IPv4 range is for GCP default us-central1; update to match your VPC.
    if ! gcloud compute networks subnets describe proxy-only-subnet \
        --project="${project_id}" --region="${region}" --network=default >/dev/null 2>&1; then
        echo "Creating proxy-only subnet for internal load balancer..."
        gcloud compute networks subnets create proxy-only-subnet \
            --project="${project_id}" \
            --purpose=REGIONAL_MANAGED_PROXY --role=ACTIVE --region="${region}" \
            --network=default --range=10.120.0.0/23
    else
        echo "proxy-only-subnet already exists, skipping creation."
    fi
}

__init() {
    gcloud container clusters get-credentials "${cluster_name}" \
        --zone "${region}-a" \
        --project "${project_id}"

    # Install ECK CRDs & Operator
    if [ ! -f "${SCRIPT_DIR}/conf/crds.yaml" ]; then
        curl -fsSL "https://download.elastic.co/downloads/eck/${eck_version}/crds.yaml" \
            -o "${SCRIPT_DIR}/conf/crds.yaml"
    fi
    if [ ! -f "${SCRIPT_DIR}/conf/operator.yaml" ]; then
        curl -fsSL "https://download.elastic.co/downloads/eck/${eck_version}/operator.yaml" \
            -o "${SCRIPT_DIR}/conf/operator.yaml"
    fi
    kubectl apply --server-side -f "${SCRIPT_DIR}/conf/crds.yaml"
    kubectl apply -f "${SCRIPT_DIR}/conf/operator.yaml"

    # Apply StorageClasses idempotently
    kubectl apply -f "${SCRIPT_DIR}/conf/storage.yml"
}

__init_gcp_credentials() {
    # FIXME: use minimum-privilege GCS service account or Workload Identity in security phase
    if [ ! -f "${SCRIPT_DIR}/conf/gcs.client.default.credentials_file" ]; then
        if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ] && [ -f "${GOOGLE_APPLICATION_CREDENTIALS}" ]; then
            cp "${GOOGLE_APPLICATION_CREDENTIALS}" "${SCRIPT_DIR}/conf/gcs.client.default.credentials_file"
        else
            echo "Error: missing conf/gcs.client.default.credentials_file and GOOGLE_APPLICATION_CREDENTIALS" >&2
            exit 1
        fi
    fi

    kubectl create secret generic gcs-credentials \
        --from-file="${SCRIPT_DIR}/conf/gcs.client.default.credentials_file" \
        --dry-run=client -o yaml | kubectl apply -f -
}

__deploy_elastic() {
    __init_gcp_credentials
    echo "Deploying Elastic Stack 8.19.26..."
    kubectl apply -f "${SCRIPT_DIR}/templates/es.demo.yml"
    kubectl apply -f "${SCRIPT_DIR}/templates/kbn.demo.yml"
}

__deploy_elastic_6_8() {
    __init_gcp_credentials
    echo "WARNING: Elasticsearch 6.8.23 requires ECK 2.x (dropped in ECK 3.x)."
    echo "Deploying Elastic Stack v6.8.23..."
    kubectl apply -f "${SCRIPT_DIR}/templates/es.demo.6.8.yml"
    kubectl apply -f "${SCRIPT_DIR}/templates/kbn.demo.6.8.yml"
}

__wait_ready() {
    echo "Waiting for Elasticsearch cluster '${es_cluster_name}' to become green (up to 10m)..."
    kubectl wait --for=jsonpath='{.status.health}'=green \
        "elasticsearch/${es_cluster_name}" --timeout=600s || true
}

__deploy_demo() {
    __create_gke "${1:-}"
    case "${1:-}" in
        6.8)
            __deploy_elastic_6_8
            ;;
        *)
            __deploy_elastic
            ;;
    esac
    __wait_ready
}

__password() {
    kubectl get secret "${es_cluster_name}-es-elastic-user" \
        -o go-template='{{.data.elastic | base64decode}}'
}

__password_reset() {
    kubectl delete secret "${es_cluster_name}-es-elastic-user"
}

__status() {
    __configure_mode "${1:-}"

    local passwd lb_ip ilb_ip kbn_ip kbn_port kbn_url
    passwd="$(__password)"
    lb_ip="$(kubectl get services "${es_cluster_name}-es-http" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    ilb_ip="$(kubectl get ingress "${es_cluster_name}-es-ingress" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    kbn_ip="$(kubectl get service "${kbn_cluster_name}-kb-http" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    kbn_port="5601"
    kbn_url="https://${kbn_ip}:${kbn_port}"

    echo; echo "================================="; echo
    echo "Elasticsearch status:"
    if [ -n "${lb_ip}" ]; then
        curl -u "elastic:${passwd}" -k "https://${lb_ip}:9200" || true
    fi
    if [ -n "${ilb_ip}" ]; then
        curl -u "elastic:${passwd}" "http://${ilb_ip}" || true
    fi

    echo; echo "---------------------------------"; echo

    echo "Kibana public address: ${kbn_url}"
    [ -n "${lb_ip}" ] && echo "Elasticsearch public address: https://${lb_ip}:9200"
    [ -n "${ilb_ip}" ] && echo "Elasticsearch internal address: http://${ilb_ip}"
    echo "Username: elastic"
    echo "Password: ${passwd}"
    echo "================================="; echo
}

__clean() {
    __configure_mode "${1:-}"
    gcloud container clusters delete "${cluster_name}" \
        --project "${project_id}" \
        --zone "${region}-a" \
        --quiet
}

__main() {
    if [ $# -eq 0 ]; then
        __deploy_demo
        __status
    else
        case "$1" in
            password|pwd|pw|p)
                __configure_mode "${2:-}"
                __password
                ;;
            pwdreset|pwreset)
                __configure_mode "${2:-}"
                __password_reset
                ;;
            status|s)
                __status "${2:-}"
                ;;
            clean)
                __clean "${2:-}"
                ;;
            6.8)
                __deploy_demo "6.8"
                __status "6.8"
                ;;
            *)
                echo "Usage: ./bin/demo.sh [6.8|status [6.8]|password [6.8]|pwreset [6.8]|clean [6.8]]"
                exit 1
                ;;
        esac
    fi
}

__main "$@"
