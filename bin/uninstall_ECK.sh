#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ "${1:-}" != "--yes" ] && [ "${1:-}" != "-y" ]; then
    read -r -p "WARNING: This deletes ALL Elastic resources across ALL namespaces and uninstalls ECK. Continue? [y/N] " confirm
    if [[ ! "${confirm}" =~ ^[Yy]$ ]]; then
        echo "Aborted."
        exit 0
    fi
fi

# Delete all underlying Elastic resources across namespaces
kubectl get namespaces --no-headers -o custom-columns=:metadata.name \
    | xargs -n1 kubectl delete elastic --all -n

kubectl delete -f "${SCRIPT_DIR}/conf/operator-ha.yml" --ignore-not-found
kubectl delete -f "${SCRIPT_DIR}/conf/operator.yaml" --ignore-not-found
kubectl delete -f "${SCRIPT_DIR}/conf/crds.yaml" --ignore-not-found
