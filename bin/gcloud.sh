#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

__usage() {
    echo "Usage: ./bin/gcloud.sh {install|init|update|kubectl}"
}

# https://cloud.google.com/sdk/docs/downloads-interactive
__inst_quiet() {
    local installer="${SCRIPT_DIR}/bin/gcloud_install.sh"
    curl -fsSL https://sdk.cloud.google.com -o "${installer}"
    bash "${installer}" --disable-prompts
    rm -f "${installer}"

    echo "Google Cloud SDK installed. Reload your shell (or add \$HOME/google-cloud-sdk/bin to PATH) and run './bin/gcloud.sh init'."
}

__init() {
    gcloud init
}

__update() {
    gcloud components update
}

__kubectl() {
    gcloud components install kubectl
}

__main() {
    if [ $# -eq 0 ]; then
        __usage
        exit 1
    fi

    case "$1" in
        install)
            __inst_quiet
            ;;
        init)
            __init
            ;;
        update)
            __update
            ;;
        kubectl)
            __kubectl
            ;;
        *)
            __usage
            exit 1
            ;;
    esac
}

__main "$@"
