#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
glb_name="${GLB_NAME:-elk-static-ip}"

__usage() {
    echo "Usage: ./bin/glb.sh {reserve|release|status|cert|deploy|clean}"
}

__reserve_ip() {
    gcloud compute addresses create "${glb_name}" --global
    gcloud compute addresses describe "${glb_name}" --global --format="value(address)"
}

__release_ip() {
    gcloud compute addresses delete "${glb_name}" --global --quiet
}

__cert() {
    # Apply in-place without deleting an active ManagedCertificate (avoids 15-60m TLS outage).
    # Note: ManagedCertificate domains are immutable; to rotate domains, create a new
    # ManagedCertificate resource and swap the Ingress annotation before deleting the old one.
    kubectl apply -f "${SCRIPT_DIR}/deploy/cert.yml"
}

__status() {
    gcloud compute addresses describe "${glb_name}" --global
}

__deploy() {
    kubectl apply -f "${SCRIPT_DIR}/deploy/lb.yml"
}

__clean() {
    kubectl delete -f "${SCRIPT_DIR}/deploy/lb.yml"
}

__main() {
    if [ $# -eq 0 ]; then
        __usage
        exit 1
    fi

    case "$1" in
        reserve|r)
            __reserve_ip
            ;;
        release)
            __release_ip
            ;;
        status|s)
            __status
            ;;
        cert)
            __cert
            ;;
        deploy|d)
            __deploy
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
