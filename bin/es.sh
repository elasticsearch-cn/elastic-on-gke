#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
es_cluster_name="${ES_CLUSTER_NAME:-dingo}"

__usage() {
    echo "Usage: ./bin/es.sh {deploy|password|pwreset|status|clean}"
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

__deploy() {
    __init_gcp_credentials
    kubectl apply -f "${SCRIPT_DIR}/deploy/es.yml"
}

__clean() {
    kubectl delete -f "${SCRIPT_DIR}/deploy/es.yml"
}

__status() {
    local passwd lb_ip
    passwd="$(__password)"
    lb_ip="$(kubectl get services "${es_cluster_name}-es-http" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')"

    if [ -z "${lb_ip}" ]; then
        kubectl get elasticsearch "${es_cluster_name}"
        echo "No external LoadBalancer IP found on service ${es_cluster_name}-es-http (check Ingress or cluster-internal service)."
        return 0
    fi

    curl -u "elastic:${passwd}" -k "https://${lb_ip}:9200"
}

__password() {
    kubectl get secret "${es_cluster_name}-es-elastic-user" \
        -o go-template='{{.data.elastic | base64decode}}'
}

__password_reset() {
    kubectl delete secret "${es_cluster_name}-es-elastic-user"
}

__main() {
    if [ $# -eq 0 ]; then
        __usage
        exit 1
    fi

    case "$1" in
        deploy|d)
            __deploy
            ;;
        password|pwd|pw|p)
            __password
            ;;
        pwdreset|pwreset)
            __password_reset
            ;;
        status|s)
            __status
            ;;
        clean)
            __clean
            ;;
        *)
            __usage
            exit 1
            ;;
    esac
}

__main "$@"
