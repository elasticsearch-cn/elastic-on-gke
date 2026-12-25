#!/bin/bash
set -euo pipefail

# Declarative post-deploy bootstrap for Elasticsearch on GKE:
# 1. Registers & verifies Workload Identity GCS snapshot repository (`dingo_gcs_repo`, zero JSON keys)
# 2. Creates Hot (Local NVMe) -> Warm (Hyperdisk Balanced) ILM lifecycle policy (`dingo-hot-warm-ilm`)
# 3. Creates default index template enforcing `number_of_replicas: 1` + `data_hot` routing (critical for NVMe durability)
# 4. Configures native Snapshot Lifecycle Management (`daily-gcs-snapshots`, 30d retention)
# 5. Mints least-privilege API keys (`dingo-snapshot-api-key` and `dingo-metrics-api-key`) as Kubernetes Secrets
# 6. Deploys `conf/elasticsearch-exporter.yml` for full GMP observability

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project)}"
K8S_NAMESPACE="${K8S_NAMESPACE:-default}"
ES_CLUSTER_NAME="${ES_CLUSTER_NAME:-dingo}"
GCS_BUCKET_NAME="${GCS_BUCKET_NAME:-${PROJECT_ID}-es-snapshots}"
GCS_BASE_PATH="${GCS_BASE_PATH:-es_backup}"
LOCAL_PORT="${LOCAL_PORT:-19200}"
DEPLOY_EXPORTER="${DEPLOY_EXPORTER:-true}"

CA_FILE="$(mktemp)"
PF_LOG="$(mktemp)"
PF_PID=""

cleanup() {
    if [ -n "${PF_PID}" ]; then
        kill "${PF_PID}" >/dev/null 2>&1 || true
    fi
    rm -f "${CA_FILE}" "${PF_LOG}"
}
trap cleanup EXIT

kubectl -n "${K8S_NAMESPACE}" get secret "${ES_CLUSTER_NAME}-es-http-certs-public" \
    -o go-template='{{index .data "ca.crt" | base64decode}}' > "${CA_FILE}"

ES_PASS="$(kubectl -n "${K8S_NAMESPACE}" get secret "${ES_CLUSTER_NAME}-es-elastic-user" \
    -o go-template='{{.data.elastic | base64decode}}')"

kubectl -n "${K8S_NAMESPACE}" port-forward "svc/${ES_CLUSTER_NAME}-es-http" "${LOCAL_PORT}:9200" >"${PF_LOG}" 2>&1 &
PF_PID=$!

ES_URL="https://127.0.0.1:${LOCAL_PORT}"
ready=false
for _ in $(seq 1 30); do
    if curl -fsS --cacert "${CA_FILE}" -u "elastic:${ES_PASS}" "${ES_URL}/_cluster/health" >/dev/null 2>&1; then
        ready=true
        break
    fi
    sleep 1
done

if [ "${ready}" != "true" ]; then
    echo "Error: Elasticsearch unreachable via ${ES_URL} after 30s (verify TLS SANs include 127.0.0.1 and service is Ready)." >&2
    cat "${PF_LOG}" >&2 || true
    exit 1
fi

es_api() {
    local method="$1"
    local path="$2"
    local body="${3:-}"
    if [ -n "${body}" ]; then
        curl -fsS --cacert "${CA_FILE}" -u "elastic:${ES_PASS}" \
            -X "${method}" "${ES_URL}${path}" \
            -H "Content-Type: application/json" \
            -d "${body}"
    else
        curl -fsS --cacert "${CA_FILE}" -u "elastic:${ES_PASS}" \
            -X "${method}" "${ES_URL}${path}"
    fi
}

echo "1. Registering Workload Identity GCS snapshot repository 'dingo_gcs_repo' (bucket=${GCS_BUCKET_NAME})..."
es_api PUT "/_snapshot/dingo_gcs_repo" "{
  \"type\": \"gcs\",
  \"settings\": {
    \"bucket\": \"${GCS_BUCKET_NAME}\",
    \"base_path\": \"${GCS_BASE_PATH}\",
    \"compress\": true
  }
}"
echo ""
es_api POST "/_snapshot/dingo_gcs_repo/_verify"
echo ""

echo "2. Creating Hot -> Warm ILM policy 'dingo-hot-warm-ilm'..."
es_api PUT "/_ilm/policy/dingo-hot-warm-ilm" '{
  "policy": {
    "phases": {
      "hot": {
        "min_age": "0ms",
        "actions": {
          "rollover": {
            "max_primary_shard_size": "50gb",
            "max_age": "7d"
          },
          "set_priority": { "priority": 100 }
        }
      },
      "warm": {
        "min_age": "7d",
        "actions": {
          "forcemerge": { "max_num_segments": 1 },
          "set_priority": { "priority": 50 }
        }
      },
      "delete": {
        "min_age": "90d",
        "actions": { "delete": {} }
      }
    }
  }
}'
echo ""

echo "3. Creating default data stream index template enforcing number_of_replicas=1 and data_hot routing..."
es_api PUT "/_index_template/dingo-hot-warm-defaults" '{
  "index_patterns": ["app-logs-*", "app-metrics-*"],
  "priority": 250,
  "data_stream": {},
  "template": {
    "settings": {
      "number_of_shards": 3,
      "number_of_replicas": 1,
      "index.lifecycle.name": "dingo-hot-warm-ilm",
      "index.routing.allocation.include._tier_preference": "data_hot"
    }
  }
}'
echo ""

echo "4. Creating native SLM policy 'daily-gcs-snapshots'..."
es_api PUT "/_slm/policy/daily-gcs-snapshots" '{
  "schedule": "0 30 1 * * ?",
  "name": "<daily-snap-{now/d}>",
  "repository": "dingo_gcs_repo",
  "config": {
    "indices": ["*"],
    "include_global_state": true
  },
  "retention": {
    "expire_after": "30d",
    "min_count": 5,
    "max_count": 50
  }
}'
echo ""

echo "5. Minting least-privilege API keys for snapshotter and Prometheus exporter..."
es_api DELETE "/_security/api_key" '{"name": "dingo-snapshotter"}' >/dev/null 2>&1 || true
snap_key="$(es_api POST "/_security/api_key" '{
  "name": "dingo-snapshotter",
  "role_descriptors": {
    "snapshot_only": {
      "cluster": ["create_snapshot"],
      "indices": [{"names": ["*"], "privileges": ["monitor", "view_index_metadata"]}]
    }
  }
}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["encoded"])')"

kubectl -n "${K8S_NAMESPACE}" create secret generic dingo-snapshot-api-key \
    --from-literal="api_key=${snap_key}" \
    --dry-run=client -o yaml | kubectl apply -f -

es_api DELETE "/_security/api_key" '{"name": "dingo-prometheus-exporter"}' >/dev/null 2>&1 || true
metrics_key="$(es_api POST "/_security/api_key" '{
  "name": "dingo-prometheus-exporter",
  "role_descriptors": {
    "metrics_reader": {
      "cluster": ["monitor", "monitor_snapshot"],
      "indices": [{"names": ["*"], "privileges": ["monitor", "view_index_metadata"]}]
    }
  }
}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["encoded"])')"

kubectl -n "${K8S_NAMESPACE}" create secret generic dingo-metrics-api-key \
    --from-literal="api_key=${metrics_key}" \
    --dry-run=client -o yaml | kubectl apply -f -

if [ "${DEPLOY_EXPORTER}" = "true" ]; then
    echo "6. Deploying Prometheus Elasticsearch Exporter + GMP PodMonitoring..."
    kubectl -n "${K8S_NAMESPACE}" apply -f "${SCRIPT_DIR}/conf/elasticsearch-exporter.yml"
fi

echo "Bootstrap complete."
