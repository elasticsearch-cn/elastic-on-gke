#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
kbn_name="${KBN_NAME:-dingo-kbn}"

__usage() {
    echo "Usage: ./bin/kbn.sh {deploy|status|clean}"
}

__deploy() {
    kubectl apply -f "${SCRIPT_DIR}/deploy/kbn.yml"
}

__clean() {
    kubectl delete -f "${SCRIPT_DIR}/deploy/kbn.yml"
}

__status() {
    local lb_ip
    lb_ip="$(kubectl get services "${kbn_name}-kb-http" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')"

    if [ -z "${lb_ip}" ]; then
        kubectl get kibana "${kbn_name}"
        return 0
    fi

    echo "https://${lb_ip}:5601"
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
