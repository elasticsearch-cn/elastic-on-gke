## <span style="color:red"> This project is migrated from：https://github.com/bindiego/local_services/tree/develop/k8s/gke/elastic</span>

# Elastic Stack on k8s/GKE

Known production environment: 40 all role nodes evenly spread over 2 zones with 200TB data pd mounted.

## Prerequisites

Suppose you already have access to Google Cloud Platform with proper permissions. We use the [Official ECK](https://www.elastic.co/guide/en/cloud-on-k8s/current/k8s-quickstart.html) operator (`3.6.0`) with [Official Containers](https://www.docker.elastic.co) (`8.19.26`) on GKE (`1.36` Stable channel). ECK handles Elasticsearch node upgrades, rolling restarts, shard evacuation, and migrations gracefully.

Once you checked out this repo, stay in the repository root as your working directory.

In case you do **not** have `gcloud` installed, you can run `./bin/gcloud.sh install` to get it. This will have the cloud SDK installed in your `$HOME/google-cloud-sdk` directory. Add the full path of `bin` folder to your `$PATH` to make it works.

Run `./bin/gcloud.sh` for other usages, but importantly, make sure you have `kubectl` properly installed, or you can run `./bin/gcloud.sh kubectl` to have it setted up.

Now we are good to go!

---

## Quickstart 快速开始（一键启动，用于测试、演示、PoC）

By default, the GKE resources will be launched in `us-central1`, a.k.a [Iowa, USA](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/bin/demo.sh#L7), region as a zonal cluster in zone-a to minimize your demo/PoC costs. Feel free to change & [choose one](https://cloud.google.com/compute/docs/regions-zones) close to you.

**IMPORTANT**: `templates/es.demo.yml` exposes Elasticsearch via an **L4 Internal Passthrough LoadBalancer** (`networking.gke.io/load-balancer-type: "Internal"`, `externalTrafficPolicy: Local` on port `9200`), preserving end-to-end ECK TLS with zero anonymous authentication and no proxy-only subnet required. Remove the `Internal` annotation in [es.demo.yml](./templates/es.demo.yml) if you need public Internet access.

After that you are all set.

`./bin/demo.sh` will setup everything for you. Once completed, you should seen something similar to the following output

```
=================================

Elasticsearch status:
{
  "name" : "dingo-demo-es-zone-a-0",
  "cluster_name" : "dingo-demo",
  "cluster_uuid" : "YfgFnok7Q6uUjGiAzV-gzg",
  "version" : {
    "number" : "8.19.26",
    "build_flavor" : "default",
    "build_type" : "docker",
    "build_snapshot" : false
  },
  "tagline" : "You Know, for Search"
}
---------------------------------

Kibana public address:  https://35.201.182.178:5601
Elasticsearch public address:  https://35.234.3.182:9200
Elasticsearch internal address:  http://10.128.0.13
Username:  elastic
Password:  password
=================================
```

and you could always retrieve above information by running `./bin/demo.sh status`

如果最后的output里没有正确输出连接信息，可以等待几分钟时间再次尝试手动查询集群链接状态 `./bin/demo.sh status`

### Quick start for *6.8.23* (legacy compatibility)

> **Note:** ECK `3.x` dropped support for Elasticsearch `6.8.x`. Running the `6.8.23` compatibility templates requires installing an ECK `2.x` operator (`ECK_VERSION=2.16.1`).

`./bin/demo.sh 6.8` launches the legacy `6.8.23` Elastic Stack templates. Use `./bin/demo.sh status 6.8` to inspect status and `./bin/demo.sh clean 6.8` to tear down the `6.8` demo cluster.

Check the status by running the following command

```shell
passwd=$(kubectl get secret dingo-demo-6-es-elastic-user -o go-template='{{.data.elastic | base64decode}}')
lb_ip=`kubectl get services dingo-demo-6-es-http -o jsonpath='{.status.loadBalancer.ingress[0].ip}'`
kbn_ip=`kubectl get service dingo-demo-kbn-6-kb-http -o jsonpath='{.status.loadBalancer.ingress[0].ip}'`
kbn_url=https://${kbn_ip}:5601

curl -u "elastic:$passwd" -k "https://$lb_ip:9200"

echo "Kibana: " ${kbn_url}
echo "Elasticsearch: " "https://$lb_ip:9200"
echo "Username: " elastic
echo "Password: " ${passwd}
echo "================================="; echo
```

### clean up

To tidy things up and release all the created cloud resources, simply run `./bin/demo.sh clean` 

---

## Get Started 详细文档

Check the [Advanced topics](https://github.com/elasticsearch-cn/elastic-on-gke#advanced-topics) if you would like to:

- Customize the size of your k8s/GKE nodes and pools
- Elasticsearch topology
- k8s/GKE & Elasticsearch node sizing
- Use your own meaningful names for workloads/services/ingress etc.

Alternatives to start the deployment

- [terraform](https://github.com/elasticsearch-cn/elastic-on-gke/tree/develop/terraform)

OK, let's get down to the business.

### Preparations 准备工作

#### Setup your `project_id` & targeting region to deploy

[Locate the project ID](https://support.google.com/googleapi/answer/7014113?hl=en). Open the [GCP console](https://console.cloud.google.com/), it's on the top-left corner "Project info" card by default.

`./bin/gke.sh` reads your active `gcloud` project by default (`PROJECT_ID` env var overrides it).

For targeting region (`us-central1` by default), update or override via environment variable:

- `REGION=asia-east1 ./bin/gke.sh create` (or edit `region` in [./bin/gke.sh](./bin/gke.sh))
- `make init_prod region=asia-east1` (or edit `region` in [Makefile](./Makefile))

#### Choose a predefined Elasticsearch deployment 选择一个预置的集群架构

You can later adjust all these settings to achieve your own goal. We will discuss more in [Advanced topics](https://github.com/elasticsearch-cn/elastic-on-gke#advanced-topics).

##### Option 1: Single node 单节点（适合研发小伙伴）

Run `make init_single` (pair with `./bin/gke.sh create-minimal`).

##### Option 2: All-role deployments, 3 zones with forced shard allocation awareness 全角色节点部署（适合小规模多用途综合集群）

| zone-a | zone-b | zone-c |
| --- | --- | --- |
| ES x 1 | ES x 1 | ES x 1 |

Run `make init_allrole` (pair with `./bin/gke.sh create-minimal`; scale `default-pool` to 2 nodes/zone if co-locating Kibana + APM).

##### Option 3: Production deployments, 3-zone Hot/Warm role-isolated architecture with forced shard allocation awareness 生产级三可用区冷热分离+角色隔离部署

| Role | Node Pool & Machine Type | Storage | zone-a | zone-b | zone-c |
| --- | --- | --- | --- | --- | --- |
| **Master** | `es-master-pool` (`c3-standard-4`) | `dingo-hyperdisk-balanced` (80Gi) | 1 | 1 | 1 |
| **Hot Data** (`data_hot, data_content`) | `es-data-hot-pool` (`c3d-highmem-8-lssd`) | Local NVMe SSD (375Gi via `--ephemeral-storage-local-ssd`) | 1 | 1 | 1 |
| **Warm Data** (`data_warm`) | `es-data-warm-pool` (`c3-highmem-8`) | `dingo-hyperdisk-balanced-high` (512Gi) | 1 | 1 | 1 |
| **Ingest** (`ingest`) | `es-client-pool` (`c3-standard-8`) | `dingo-hyperdisk-balanced` (40Gi) | 1 | 1 | 1 |
| **Coordinating** (`[]`) | `es-client-pool` (`c3-standard-8`) | `dingo-hyperdisk-balanced` (40Gi) | 1 | 1 | 1 |
| **ML** (`ml`) | `es-ml-pool` (`c3-highmem-4`, autoscaled `0..3`) | `dingo-hyperdisk-balanced` (40Gi) | 1 (any zone) | — | — |
| **System / Kibana / APM / ECK HA** | `default-pool` (`c3-standard-4`) | `hyperdisk-balanced` boot disk | ECK/Kibana/APM spread across 3 zones | | |

> **Important (Hot Data Local NVMe Durability):** Because `es-data-hot-pool` mounts node-local NVMe SSDs via `emptyDir` for sub-millisecond I/O latency, any node reboot/replacement clears that node's local NVMe drive. All indices on the Hot tier **must** maintain `number_of_replicas >= 1` across the 3 zones (enforced by forced zone awareness) alongside scheduled GCS snapshots.

Run `make init_prod` (pair with `./bin/gke.sh create`).

#### GCP service account for GCS(Snapshots)

We use this credential for Elasticsearch cluster to manage it's snapshots. On GKE, we use [GCS](https://cloud.google.com/storage) (an object store on GCP) for that purpose.

Please consult [How to create & manage service accounts](https://cloud.google.com/iam/docs/creating-managing-service-accounts). Simply download the key, a json file, then name it `gcs.client.default.credentials_file` and put it into `conf` dir. We only need the permission to manipulate GCS, so make sure it has only the minimum permissions granted.

#### GCP Workload Identity for GCS Snapshots (Zero Static Keys)

Elasticsearch `8.x` / `9.x` bundles `repository-gcs` natively and authenticates to Google Cloud Storage via **GKE Workload Identity Federation** — no long-lived JSON private key files are created or mounted.

After creating your GKE cluster (`./bin/gke.sh create`), run:

```bash
GCS_BUCKET_NAME="<your-snapshot-bucket>" ./bin/gcs_serviceaccount.sh
```

This creates a hardened GCS bucket (uniform bucket-level access + public access prevention), grants bucket-scoped `roles/storage.objectAdmin` to a dedicated Google Service Account, binds `roles/iam.workloadIdentityUser` to Kubernetes ServiceAccount `default/es-gcs-sa`, and annotates `es-gcs-sa`.

---

### Launch GKE/k8s cluster 部署 GKE/k8s 资源池

By default, `./bin/gke.sh create` provisions a **hardened 3-zone regional GKE cluster** (`1.36` `stable` channel):
- **Private Nodes + Cloud NAT + Master Authorized Networks** (`ENABLE_PRIVATE_NODES=true`; override with `ENABLE_PRIVATE_NODES=false` for quick public dev clusters, or supply `MASTER_AUTHORIZED_CIDRS="x.x.x.x/32"`).
- **Shielded Nodes** (Secure Boot + Integrity Monitoring), **Workload Identity Federation**, **Dataplane V2** (with `conf/network-policies.yml`), **Gateway API** (`standard`), **Image Streaming**, and **Managed Service for Prometheus** (`conf/pod-monitoring.yml`, `conf/gmp-alert-rules.yml`).
- Dedicated least-privilege node SA support (`./bin/gke.sh create-node-sa`, then export `NODE_SERVICE_ACCOUNT`).
- **Blue-Green node pool upgrades** (`batch-node-count=1`, `batch-soak-duration=300s`, `node-pool-soak-duration=600s`) on Hot (`c3d-highmem-8-lssd`) and Warm (`c3-highmem-8`) Data pools.
- **ECK `3.6.0` HA** (`replicas: 2` + PDB + GMP metrics on `:8080` + fail-closed `ValidatingWebhookConfiguration`).

For production (`init_prod`), run `./bin/gke.sh create`.
For single-node or all-role clusters (`init_single` / `init_allrole`), run `./bin/gke.sh create-minimal`.

#### Think about the Gateway / Load Balancer

##### Option 1: GKE Gateway API (Global External L7 HTTPS + TCP HealthCheck + Cloud Armor) (**Recommended**)

[templates/lb.yml](./templates/lb.yml) uses **GKE Gateway API** (`gke-l7-global-external-managed`) with `appProtocol: HTTPS` for end-to-end TLS, **TCP `HealthCheckPolicy`** on Elasticsearch (`:9200`) and APM (`:8200`) (requiring **zero anonymous authentication** on Elasticsearch), `HTTPS /login` health check on Kibana (`:5601`), tuned `GCPBackendPolicy` timeouts/draining, and optional **Cloud Armor** WAF/rate limiting.

1. Reserve a global static IP and point your DNS **A** records (`k8na`, `k8es.ingest`, `k8es.client`, `k8apm`) to it:
   ```bash
   ./bin/glb.sh reserve
   ```
2. Provision Google Cloud Certificate Manager map (`dingo-es-cert-map`):
   ```bash
   DOMAINS="k8es.ingest.<domain>,k8es.client.<domain>,k8na.<domain>,k8apm.<domain>" ./bin/glb.sh cert-map
   ```
3. (Optional, recommended) Create the baseline Cloud Armor WAF & rate-limiting policy and uncomment `securityPolicy: dingo-es-armor-policy` in `./deploy/lb.yml`:
   ```bash
   ALLOWED_CIDRS="<your-office-cidr>" ./bin/glb.sh armor
   ```
4. Update hostnames in `./deploy/lb.yml`, then deploy after Elasticsearch/Kibana/APM are up:
   ```bash
   ./bin/glb.sh deploy
   ```

##### Option 2: Regional L4 TCP LoadBalancer

Uncomment `spec.http.service.spec.type: LoadBalancer` in `./deploy/es.yml` or `./deploy/kbn.yml` (add `networking.gke.io/load-balancer-type: "Internal"` for VPC-internal L4 TLS access).

When connecting programmatically to ECK's built-in CA-signed TLS certificates, **never disable certificate verification** (`X509TrustManager` no-op / `NoopHostnameVerifier`). Instead, extract ECK's CA certificate (`kubectl get secret dingo-es-http-certs-public -o go-template='{{index .data "ca.crt" | base64decode}}' > ca.crt`) and load it into a proper `TrustManagerFactory`:

```java
CertificateFactory cf = CertificateFactory.getInstance("X.509");
Certificate caCert;
try (InputStream is = Files.newInputStream(Paths.get("/mnt/elastic/ca/ca.crt"))) {
    caCert = cf.generateCertificate(is);
}
KeyStore trustStore = KeyStore.getInstance(KeyStore.getDefaultType());
trustStore.load(null, null);
trustStore.setCertificateEntry("es-ca", caCert);

TrustManagerFactory tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
tmf.init(trustStore);

SSLContext sslContext = SSLContext.getInstance("TLS");
sslContext.init(null, tmf.getTrustManagers(), null);
// Pass sslContext to RestClient / Elasticsearch Java Client with default hostname verification enabled.
```

##### Option 3: Internal access only

[infini gateway](https://hub.docker.com/r/medcl/infini-gateway)

### Deploy Elasticsearch Cluster

`./bin/es.sh deploy`

Services may take a little while (1min or 2) to in a ready status. Check it in the GCP console or by `kubectl` commands.

#### Get user *elastic* credentials

`./bin/es.sh password`

You will need this credential to login to Kibana or talking to Elasticsearch cluster. For the latest version, when interacting with Elasticsearch, you may want a [token based authentication](https://www.elastic.co/guide/en/elasticsearch/reference/master/token-authentication-services.html) rather than embeded usernname & password.

### Deploy Kibana

`./bin/kbn.sh deploy`

#### Kibana health check

[Proposed fix](https://github.com/bindiego/local_services/commit/c1bf7d51a7fa9e90e7e8b113628f49e7d17f04bd#diff-17354ce2a6ce77a7239a4a671ef0308a)

Or manually edit the Health Check, replace `/` with `/login` after you deployed the *ingress*.

### Deploy the GLB for ingress

`./bin/glb.sh deploy`

After this you should be able to test your cluster, assume the domain is `bindiego.com`

1. Access Kibana via `k8na.bindiego.com` with username `elastic` and password from `./bin/es.sh password`

2. Test Elasticsearch ingest nodes

```
curl -u "elastic:<passwd>" -k "https://k8es.ingest.bindiego.com"
```

3. Test Elasticsearch coordinating nodes

```
curl -u "elastic:<passwd>" -k "https://k8es.client.bindiego.com"
```

Feel free to remove `-k` option since your certificate is managed by Google.

We done by now. Further things todo:

- Setup the file repo & snapshots to backup your data 
- Go to [Advanced topics](https://github.com/bindiego/local_services/tree/develop/k8s/gke/elastic#advanced-topics) for more complex setups, mostly about manipulating yml files.

### Post-Deploy Bootstrap: GCS Snapshots (SLM), Hot->Warm ILM, Least-Privilege API Keys & GMP Metrics

Run the declarative bootstrap script after Elasticsearch is green:

```bash
GCS_BUCKET_NAME="<your-snapshot-bucket>" ./bin/bootstrap_ilm_slm.sh
```

This connects over CA-verified TLS (`dingo-es-http-certs-public`) to:
1. Register & verify `dingo_gcs_repo` using GKE Workload Identity (no JSON key file).
2. Create `dingo-hot-warm-ilm` (Hot NVMe → Warm Hyperdisk Balanced rollover at 50GB / 7d, delete at 90d) and default index template `dingo-hot-warm-defaults` enforcing `number_of_replicas: 1` + `data_hot` routing.
3. Configure native SLM (`daily-gcs-snapshots`, 30d retention).
4. Mint least-privilege API keys (`dingo-snapshot-api-key` for `deploy/snapshotter.yml` and `dingo-metrics-api-key` for `conf/elasticsearch-exporter.yml`) and deploy the Prometheus Elasticsearch Exporter + GMP `PodMonitoring` + `conf/gmp-alert-rules.yml`.

## Kibana

### Connect an Elasticsearch somewhere else

```
kubectl create secret generic kibana-elasticsearch-credentials --from-literal=elasticsearch.password=$PASSWORD
```

```
apiVersion: kibana.k8s.elastic.co/v1
kind: Kibana
metadata:
  name: kbn
  spec:
    version: 8.15.5
    count: 1
    config:
      elasticsearch.hosts:
        - https://elasticsearch.example.com:9200
      elasticsearch.username: elastic
    secureSettings:
      - secretName: kibana-elasticsearch-credentials
```

or the Elasticsearch cluster is using a slef-signed certificate, create a k8s secret containing the CA certificate and mount to the Kibana container as follows

```
apiVersion: kibana.k8s.elastic.co/v1
kind: Kibana
metadata:
  name: kbn
spec:
  version: 8.15.5
  count: 1
  config:
    elasticsearch.hosts:
      - https://elasticsearch-sample-es-http:9200
    elasticsearch.username: elastic
    elasticsearch.ssl.certificateAuthorities: /etc/certs/ca.crt
  secureSettings:
    - secretName: kibana-elasticsearch-credentials
  podTemplate:
    spec:
      volumes:
        - name: elasticsearch-certs
          secret:
            secretName: elasticsearch-certs-secret
      containers:
        - name: kibana
          volumeMounts:
            - name: elasticsearch-certs
              mountPath: /etc/certs
              readOnly: true
```

## APM Server

Use the `./bin/apm.sh` script for `deploy`, `clean`, `password`

---

## Utils 工具

### Retrieve Elasticsearch `elastic` user password 查询 `elastic` 用户密码

`./bin/es.sh pw`

### Reset / Rotate `elastic` user password 重制 `elastic` 用户密码

`./bin/es.sh pwreset`

## Advanced topics

### Storage 存储选项

All production StorageClasses in [conf/storage.yml](./conf/storage.yml) use `pd.csi.storage.gke.io`, `reclaimPolicy: Retain` (preventing accidental disk deletion), `mountOptions: [noatime]`, `allowVolumeExpansion: true`, and `volumeBindingMode: WaitForFirstConsumer`.

[Detailed disk specifications](https://cloud.google.com/compute/docs/disks)

1. **Local NVMe SSD** (`c3d-highmem-8-lssd` via `--ephemeral-storage-local-ssd`, used by `es-data-hot-pool`): sub-millisecond I/O for Hot Data nodes (`number_of_replicas >= 1` required across 3 zones).
2. **`dingo-hyperdisk-balanced-high`** (`hyperdisk-balanced`, 16,000 IOPS / 800 MiB/s): best for durable Warm/Hot Data nodes on C3/C3D/N4.
3. **`dingo-hyperdisk-balanced`** (`hyperdisk-balanced`, 6,000 IOPS / 300 MiB/s): best for dedicated Master, Ingest, Coordinating, ML, and All-Role nodes on C3/C3D/N4.
4. **`dingo-hyperdisk-balanced-ha`** (`hyperdisk-balanced-high-availability`, 10,000 IOPS / 500 MiB/s): regional synchronously replicated Hyperdisk for high-availability block storage across two zones.
5. **`dingo-pdssd-extreme`** (`pd-extreme`, zonal-only, 30,000 IOPS): legacy zonal Extreme PD (not supported as regional).
6. **`dingo-pdssd` / `dingo-pdssd-ha`**: zonal / regional SSD Persistent Disk.
7. **`dingo-pdssd-balanced` / `dingo-pdssd-balanced-ha`**: zonal / regional Balanced Persistent Disk (`dingo-pdssd-balanced-demo` uses `reclaimPolicy: Delete` for ephemeral demo clusters).
8. **`dingo-pdhdd` / `dingo-pdhdd-ha`**: zonal / regional Standard HDD (for N2/E2 cold tiers only — note that C3/C3D/N4 do not support `pd-standard`).

### Node System & Kernel Tuning (`conf/node-system-config.yaml`)

Instead of running a privileged DaemonSet to loop `sysctl`, GKE natively applies [conf/node-system-config.yaml](./conf/node-system-config.yaml) at node pool creation via `--system-config-from-file`:

- `kubeletConfig.cpuManagerPolicy: static` (paired with integer `Guaranteed` CPU requests/limits on ES pods for exclusive CPU core pinning without CFS throttling)
- `linuxConfig.cgroupMode: CGROUP_MODE_V2`
- `transparentHugepageEnabled: NEVER` & `transparentHugepageDefrag: NEVER`
- `vm.max_map_count: "1048576"`, `vm.swappiness: "1"`, `fs.file-max: "2097152"`, `net.core.somaxconn: "32768"`, `net.core.netdev_max_backlog: "16384"`, `net.netfilter.nf_conntrack_max: "524288"`

### Benchmarking & Chaos Drills 性能压测与容灾演练

Use Elastic's official **Rally** harness in [bench/README.md](./bench/README.md) (`./bin/bench.sh run` / `./bin/bench.sh logs`) with CA-verified TLS, `request_cache_enabled: false`, `number_of_replicas: 1`, and `--on-error=abort` for reproducible P50/P95/P99 latency and zone/node-kill failover validation.

### Regional Artifact Registry Mirroring (Optional)

For private clusters and faster GKE Image Streaming pulls, mirror all Elastic/ECK images into Artifact Registry:

```bash
REGION=us-central1 ./bin/mirror_images.sh
make init_prod region=us-central1 image_registry=us-central1-docker.pkg.dev/<PROJECT_ID>/elastic-stack
```

### Opt-In Local NVMe Raw-Block Persistence (`HOT_STORAGE_MODE=block`)

By default `es-data-hot-pool` uses `--ephemeral-storage-local-ssd` (`emptyDir`, zero extra provisioners; requires `number_of_replicas >= 1`). If you want Hot Data pods to retain NVMe data across same-node container restarts, provision with `HOT_STORAGE_MODE=block ./bin/gke.sh create` (`--local-nvme-ssd-block`) and pair `dingo-local-nvme` in [conf/storage.yml](./conf/storage.yml) with the Kubernetes Local Volume Static Provisioner or DirectPV.

### Opt-In Elastic Stack 9.6.0 Track

`8.19.26` is the default release. To generate `9.6.0` manifests (all Kibana `requestHeadersAllowlist` and built-in `repository-gcs` prerequisites are already met):

```bash
make init_prod region=us-central1 version=9.6.0
```

> Before upgrading an existing `8.19.x` cluster to `9.6.0`, run Kibana's **Upgrade Assistant** and ensure no `7.x`-created indices remain.

### Elasticsearch nodes topology, affinity & node/pool selection

Topology is defined by `spec.nodeSets`, you may adjust accordingly to your design apart from the [predefined ones](https://github.com/elasticsearch-cn/elastic-on-gke#choose-a-predefined-elasticsearch-deployment)

Affnity is controlled in [deployment yaml](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/templates/es.prod.yml#L85), used to do shard allocation awareness etc. 

GKE specific **node pool** selection is configured in [deployment yaml](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/templates/es.prod.yml#L83), this could speparate different roles with different k8s/GKE nodes. E.g. Kibana, APM server and various Elasticsearch nodes.

### k8s/GKE cluster node & Elasticsearch node sizing

This could be a long topic to discuss, we actually want to hide the size of GKE node under the hood, let it depends on the Elasticsearch node's size. Let's skip the details and directly draw the conclusion,

- We have set the ES nodeSet affinity so data nodes will try to avoid host on the same machine (VM)
- If we can limit the GKE node size slightly larger than ES node, then we may avoid sharing compute resources across different nodeSets / roles
- For all role ES nodes, [Pod Topology Spread Constraints](https://kubernetes.io/docs/concepts/workloads/pods/pod-topology-spread-constraints/) is another way to evenly ditribute ES nodes rather than set `affinity`. In that way we may not be able to do the *shared allocation awarenness* by using current version of ECK.

#### Scale GKE cluster node pools

`./bin/gke.sh scale [pool-name] <number>`

Examples:
- `./bin/gke.sh scale es-data-hot-pool 2`
- `./bin/gke.sh scale es-data-warm-pool 2`
- `./bin/gke.sh scale 2` (defaults to `default-pool`)

NOTE: `<number>` is the number of nodes in **each zone** (3 zones total).

#### Scale the workloads

1. Elasticsearch

Update `spec.nodeSets.count` for the specific group of nodes, then `./bin/es.sh deploy`

2. All others

Update `spec.count`, then `./bin/kbn.sh deploy` for Kibana and so on so forth.

#### Workloads sizing

1. Elasticsearch

Node memory: `spec.nodeSets.podTemplate.spec.containers.resources.requests.memory` & `spec.nodeSets.podTemplate.spec.containers.resources.limits.memory`

JVM heap size: `spec.nodeSets.podTemplate.spec.containers.env`for variable `ES_JAVA_OPTS`

We generally double the total memory upon JVM heap for `Data nodes` with 64GB maximum. [Here](https://gist.github.com/bindiego/3a0e73aa2e7ec17188f1c9c4cc8b7198) is the reason and why you should keep the heap size between 26GB and 31GB.

Other nodes we only add 1GB extra above the heap size, hence uaually 32GB maxinum. Very occasionally, you may need your coordinating nodes beyond that, consult our ES experts you could reach out :)

2. All others

Memory: `spec.podTemplate.spec.containers.resources.requests.memory` & `spec.podTemplate.spec.containers.resources.limits.memory`

### Upgrade Elastic Stack 升级Elasticsearch

Simply update `spec.version` in yaml and `make <your choice of topology>`, then run `./deploy/es.sh deploy` and you done. All other services, e.g. Kibana, APM are the same.

只要把部署yaml文件里的版本升级到目标版本，再次 deploy 就可以了。整个升级动作会由operator自动操作完成，过程根据情况可能很快也会比较漫长。

NOTE: downgrade is **NOT** supported 降级是不支持的

Production templates configure cluster-level `spec.updateStrategy.changeBudget` (`maxSurge: 1`, `maxUnavailable: 1`) and `spec.volumeClaimDeletePolicy: DeleteOnScaledownOnly`, alongside ECK's managed `PodDisruptionBudget` and `PriorityClass` tiers (`es-master-critical`, `es-data-high`, `es-client-medium`).

With 3 dedicated master nodes spread across 3 zones (`zone-a/b/c-master`), ECK upgrades one node at a time while preserving Raft quorum.

#### Troubleshooting 升级过程中的问题排查

1. In case the pod is stucking in "Terminating" status, you could force delete it. Use command `kubectl get pod` to check the status and name of the pod. Then delete with `kubectl delete pods <pod> --grace-period=0 --force`. [More details](https://kubernetes.io/docs/tasks/run-application/force-delete-stateful-set-pod/).

### Upgrade ECK 升级ECK operator

This will trigger a rolling restart on all managed pods.

```
git pull
./bin/upgrade_ECK.sh
```

### Miscs

#### Delete unassigned shards to restore cluster health

**Cautious:** deleteing the unassigned shard is the one last bet to fix your cluster health. You should always try to reaasign or recover the data instead. Here lets only focus on deletion.

- check unassigned shards & allocation explanation first (always attempt reroute/recovery before deleting):

```shell
curl -k -u "elastic:<password>" "https://<elastichost>:9200/_cluster/allocation/explain?pretty"
curl -k -u "elastic:<password>" "https://<elastichost>:9200/_cluster/health?pretty" | grep unassigned_shards
```

- inspect unassigned shards:

```shell
curl -k -u "elastic:<password>" "https://<elastichost>:9200/_cat/shards?v" | grep UNASSIGNED
```

- as a last resort, explicitly delete only the verified broken index by name:

```shell
curl -k -u "elastic:<password>" -XDELETE "https://<elastichost>:9200/<specific-index-name>"
```

#### Clean up
