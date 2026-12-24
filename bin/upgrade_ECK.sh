#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Upgrade ECK CRDs (server-side apply) and Operator manifests
kubectl apply --server-side -f "${SCRIPT_DIR}/conf/crds.yaml"
kubectl apply -f "${SCRIPT_DIR}/conf/operator.yaml"

# Re-enable GMP metrics port, HA 2-replica scale + anti-affinity, and PDB
cm_patch="$(kubectl -n elastic-system get configmap elastic-operator -o json \
    | python3 -c '
import json, sys
doc = json.load(sys.stdin)
cfg = doc.get("data", {}).get("eck.yaml", "").replace("metrics-port: 0", "metrics-port: 8080")
print(json.dumps({"data": {"eck.yaml": cfg}}))
')"
kubectl -n elastic-system patch configmap elastic-operator --type=merge -p "${cm_patch}"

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

# Re-apply fail-closed validating webhook policy via RFC 6902 JSON Patch (preserves caBundle)
wh_patch="$(kubectl get validatingwebhookconfiguration elastic-webhook.k8s.elastic.co -o json \
    | python3 -c '
import json, sys
doc = json.load(sys.stdin)
ns_sel = {
    "matchExpressions": [{
        "key": "kubernetes.io/metadata.name",
        "operator": "NotIn",
        "values": ["kube-system", "elastic-system"]
    }]
}
ops = []
for i, _ in enumerate(doc.get("webhooks", [])):
    ops.append({"op": "replace", "path": f"/webhooks/{i}/failurePolicy", "value": "Fail"})
    ops.append({"op": "add", "path": f"/webhooks/{i}/namespaceSelector", "value": ns_sel})
print(json.dumps(ops))
')"
kubectl patch validatingwebhookconfiguration elastic-webhook.k8s.elastic.co \
    --type=json -p "${wh_patch}"
