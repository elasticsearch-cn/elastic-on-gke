#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Upgrade ECK CRDs (server-side apply) and Operator manifests
kubectl apply --server-side -f "${SCRIPT_DIR}/conf/crds.yaml"
kubectl apply -f "${SCRIPT_DIR}/conf/operator.yaml"

# Re-enable GMP metrics port, HA 2-replica scale + anti-affinity, and PDB
kubectl -n elastic-system get configmap elastic-operator -o json \
    | sed 's/metrics-port: 0/metrics-port: 8080/' \
    | kubectl apply -f -

kubectl -n elastic-system patch statefulset elastic-operator --type=strategic -p '{
  "spec": {
    "replicas": 2,
    "template": {
      "spec": {
        "affinity": {
          "podAntiAffinity": {
            "preferredDuringSchedulingIgnoredDuringExecution": [{
              "weight": 100,
              "podAffinityTerm": {
                "labelSelector": {
                  "matchLabels": {"control-plane": "elastic-operator"}
                },
                "topologyKey": "kubernetes.io/hostname"
              }
            }]
          }
        },
        "containers": [{
          "name": "manager",
          "ports": [{"containerPort": 8080, "name": "metrics", "protocol": "TCP"}]
        }]
      }
    }
  }
}'
kubectl apply -f "${SCRIPT_DIR}/conf/operator-ha.yml"
kubectl apply -f "${SCRIPT_DIR}/conf/pod-monitoring.yml"

kubectl -n elastic-system rollout status statefulset/elastic-operator --timeout=180s

# Re-apply fail-closed validating webhook policy (excluding kube-system & elastic-system)
wh_patch="$(kubectl get validatingwebhookconfiguration elastic-webhook.k8s.elastic.co -o json \
    | python3 -c '
import json, sys
doc = json.load(sys.stdin)
for wh in doc.get("webhooks", []):
    wh["failurePolicy"] = "Fail"
    wh["namespaceSelector"] = {
        "matchExpressions": [{
            "key": "kubernetes.io/metadata.name",
            "operator": "NotIn",
            "values": ["kube-system", "elastic-system"]
        }]
    }
print(json.dumps(doc))
')"
printf '%s\n' "${wh_patch}" | kubectl apply -f -
