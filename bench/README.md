# Elastic Rally Benchmarking & Chaos Failover Runbook

This directory replaces the retired `dingoperf` loader with Elastic's official **Rally** benchmark suite and a structured chaos failover checklist.

## 1. Run an Empirical Rally Benchmark

```bash
# Default track: http_logs (append-no-conflicts) with replicas=1 and index.requests.cache.enable=false
./bin/bench.sh run
./bin/bench.sh logs

# Custom track example (nyc_taxis or geonames):
TRACK=nyc_taxis CHALLENGE=append-no-conflicts ./bin/bench.sh run
```

**Verification Bar (Zero-Mocking Standard):**
- `error rate` must be `0.00%` across all bulk and search operations (`--on-error=abort`).
- Record cold vs. warm P50 / P95 / P99 latencies and indexing throughput (docs/s).
- Confirm zero CFS CPU throttling (`ElasticsearchCpuThrottling` alert silent) and JVM heap < 80% in GMP during peak load.

## 2. Zone & Node-Kill Chaos Failover Drills

Verify 3-zone Raft quorum and Hot NVMe replica recovery under active load:

1. **Dedicated Master Node Drain (Quorum Test):**
   ```bash
   MASTER_NODE=$(kubectl get pod dingo-es-zone-a-master-0 -o jsonpath='{.spec.nodeName}')
   kubectl drain "${MASTER_NODE}" --ignore-daemonsets --delete-emptydir-data
   # Verify cluster stays GREEN and leader re-elects within <15s:
   kubectl get elasticsearch dingo -w
   kubectl uncordon "${MASTER_NODE}"
   ```
2. **Hot Local NVMe Data Node Termination (Replica Recovery Test):**
   ```bash
   kubectl delete pod dingo-es-zone-a-data-hot-0
   # Verify cluster transitions GREEN -> YELLOW (zero data loss, all queries succeed) -> GREEN
   # as replicas from zone-b and zone-c re-hydrate the fresh Local NVMe volume.
   kubectl get elasticsearch dingo -w
   ```
3. **Clean up Benchmark Job:**
   ```bash
   ./bin/bench.sh clean
   ```
