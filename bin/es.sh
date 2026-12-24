#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
es_cluster_name="${ES_CLUSTER_NAME:-dingo}"

__usage() {
    echo "Usage: ./bin/es.sh {deploy|password|pwreset|status|clean}"
}

__deploy() {
    # Ensure Workload Identity KSA exists before deploying Elasticsearch
    kubectl apply -f "${SCRIPT_DIR}/conf/service-accounts.yml"
    kubectl apply -f "${SCRIPT_DIR}/deploy/es.yml"
}

__clean() {
    kubectl delete -f "${SCRIPT_DIR}/deploy/es.yml"
}

__status() {
    local passwd lb_ip ca_file
    passwd="$(__password)"
    lb_ip="$(kubectl get services "${es_cluster_name}-es-http" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"

    if [ -z "${lb_ip}" ]; then
        kubectl get elasticsearch "${es_cluster_name}"
        echo "No external LoadBalancer IP found on service ${es_cluster_name}-es-http (check Gateway or port-forward)."
        return 0
    fi

    ca_file="$(mktemp)"
    trap 'rm -f "${ca_file:-}"' RETURN
    kubectl get secret "${es_cluster_name}-es-http-certs-public" \
        -o go-template='{{index .data "ca.crt" | base64decode}}' > "${ca_file}"

    curl --cacert "${ca_file}" -u "elastic:${passwd}" "https://${lb_ip}:9200"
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
