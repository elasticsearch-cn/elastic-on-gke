#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
apm_name="${APM_NAME:-dingo-apm}"

__usage() {
    echo "Usage: ./bin/apm.sh {deploy|password|pwreset|status|clean}"
}

__deploy() {
    kubectl apply -f "${SCRIPT_DIR}/deploy/apm.yml"
}

__clean() {
    kubectl delete -f "${SCRIPT_DIR}/deploy/apm.yml"
}

__status() {
    kubectl get service --selector='common.k8s.elastic.co/type=apm-server'

    local lb_ip
    lb_ip="$(kubectl get services "${apm_name}-apm-http" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    if [ -n "${lb_ip}" ]; then
        echo "https://${lb_ip}:8200"
    fi
}

__password() {
    kubectl get secret "${apm_name}-apm-token" \
        -o go-template='{{index .data "secret-token" | base64decode}}'
}

__password_reset() {
    kubectl delete secret "${apm_name}-apm-token"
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
