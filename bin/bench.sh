#!/bin/bash
set -euo pipefail

# Launch and stream an Elastic Rally benchmark Job inside GKE against dingo-coord-svc.
# Enforces CA-verified TLS and fair benchmarking (use_query_cache=false, P50/P95/P99 latency, 0% errors).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
K8S_NAMESPACE="${K8S_NAMESPACE:-default}"
TRACK="${TRACK:-http_logs}"
CHALLENGE="${CHALLENGE:-append-no-conflicts}"

__usage() {
    cat <<EOF
Usage: ./bin/bench.sh {run|logs|clean}

Environment overrides:
  TRACK=http_logs|nyc_taxis|geonames   CHALLENGE=append-no-conflicts
EOF
}

__run() {
    kubectl -n "${K8S_NAMESPACE}" delete job es-rally-bench --ignore-not-found
    sed -e "s|__RALLY_TRACK__|${TRACK}|g" \
        -e "s|__RALLY_CHALLENGE__|${CHALLENGE}|g" \
        "${SCRIPT_DIR}/bench/rally-job.yml" \
        | kubectl -n "${K8S_NAMESPACE}" apply -f -
    echo "Elastic Rally Job 'es-rally-bench' started (track=${TRACK}, challenge=${CHALLENGE})."
    echo "Follow results with: ./bin/bench.sh logs"
}

__logs() {
    kubectl -n "${K8S_NAMESPACE}" wait --for=condition=Ready pod -l app=es-rally-bench --timeout=180s || true
    kubectl -n "${K8S_NAMESPACE}" logs -f job/es-rally-bench
}

__clean() {
    kubectl -n "${K8S_NAMESPACE}" delete job es-rally-bench --ignore-not-found
}

if [ $# -eq 0 ]; then
    __usage
    exit 1
fi

case "$1" in
    run)   __run ;;
    logs)  __logs ;;
    clean) __clean ;;
    *)     __usage; exit 1 ;;
esac
