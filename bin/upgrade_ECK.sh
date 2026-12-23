#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Upgrade ECK CRDs (server-side apply) and Operator manifests, then re-apply HA PDB
kubectl apply --server-side -f "${SCRIPT_DIR}/conf/crds.yaml"
kubectl apply -f "${SCRIPT_DIR}/conf/operator.yaml"
kubectl -n elastic-system scale statefulset elastic-operator --replicas=2
kubectl apply -f "${SCRIPT_DIR}/conf/operator-ha.yml"
