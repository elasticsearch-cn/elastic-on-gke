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

**IMPORTANT**: It exposes Elasticsearh through Internal Load Balancer by default, change [es.demo.yml](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/templates/es.demo.yml#L15-L17) configuration to `LoadBalancer` *and* **remove** `Ingress` & `BackendConfig` settings for public Internet access with https. The Internal LB front end uses http with port 80. It's critical to make sure this [demo.sh](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/bin/demo.sh#L72) IPv4 proxy network range for L7 ILB correctly overlapped according to your network configurations.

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

or Run `./bin/gcs_serviceaccount.sh` to create a service account and generate the json file to `./conf/gcs.client.default.credentials_file`. Please change the varialbes in the `./bin/gcs_serviceaccount.sh` for your environment.

By now, in your *working directory*, you should be able to run `cat ./conf/gcs.client.default.credentials_file` to check the existence and the contents of the file. If you didn't do this, the auto script will later use `$GOOGLE_APPLICATION_CREDENTIALS`  environment variable to copy that file to the destination. You cannot skip this by now let's talk about how to disble in [Advanced topics](https://github.com/elasticsearch-cn/elastic-on-gke#advanced-topics) if you really have to. 

---

### Launch GKE/k8s cluster 部署 GKE/k8s 资源池

For production (`init_prod`), run `./bin/gke.sh create` (creates the 3-zone regional GKE cluster on the `stable` channel with native `conf/node-system-config.yaml` kernel/kubelet tuning, all dedicated tainted ES pools, ECK `3.6.0` HA with 2 replicas + PDB, PriorityClasses, and StorageClasses).

For single-node or all-role clusters (`init_single` / `init_allrole`), run `./bin/gke.sh create-minimal`.

#### Think about the ingress by now

You can easily change whatever you want, but you'd better think about this by now since you may need to update the deployment files.

We enabled all data security options, so all the communications are secured too.

##### Option 1: GLB with forced https (**Highly recommended** because of **security**)

The only prerequisite here is you need a domain name, let's assume it is `bindiego.com`.

Let's take an overview of the connections,

Data ---https---> Global Load Balancer ---https---> Ingest nodes

Clients ---https---> Global Load Balancer ---https---> Coordinating nodes

Kibana --https---> Global Load Balancer ---https---> Kibana(s)

As you can see, we don't terminate the `https` protocol  for the LB's backends. You can certainly do by updating the yml files accordingly, let's talk about that later.

It's the time to reserve an Internet IP address for your domain. 

Run `./bin/glb.sh reserve`, this should print out the actual IP address for you. If you missed for whatever reason, you will always be able to retrieve it by `./bin/glb.sh status`

OK, time to configure your DNS

I have added 3 sub-domains for Kibana, Elasticsearch ingest & Elasticsearch client respectively. You can do that by adding 3 **A** records 

- k8na.bindiego.com
- k8es.ingest.bindiego.com
- k8es.client.bindiego.com

all pointing to the static IP address you just reserved.

Optionally, you may want to add a DNS **CAA** record to specify the authority who sign the certificate. This is super important for China mainland users, since in this *quickstart* sample we are going to use [Google managed certificate](https://cloud.google.com/load-balancing/docs/ssl-certificates/google-managed-certs?hl=hu-HU) for simplicity. Or Google signed ones will have the keyword **Google** and potentially could be blocked by the [GFW](https://en.wikipedia.org/wiki/Great_Firewall). 

- Google `CAA 0 issue "pki.goog"`
- Letsencrypt `CAA 0 issue "letsencrypt.org"`

You will need to update 2 files now,

- `./deploy/cert.yml` consult the template [`cert.yml`](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/templates/cert.yml)
- `./deploy/lb.yml` consult the template [`lb.yml`](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/templates/lb.yml)

Better do a quick `find & replace` in the text editor of your choice to have those domains configured properly according to your environment.

Once you done, it's the time to run `./bin/glb.sh cert`, wait the last step to deploy the GLB.

##### Option 2: Regional TCP LB

This one is really simple, depends on which service you would like to expose, simply uncomment the `spec.http` sections in either [`./deploy/es.yml`](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/templates/es.all_role.yml#L7-L10) or [`./deploy/kbn.yml`](https://github.com/elasticsearch-cn/elastic-on-gke/blob/develop/templates/kbn.yml#L8-L11) or both. And you **do not** need to deploy the GLB in the end as you will do for option 1.

This will setup up regional TCP LB for your deployments respectively. Make sure you access the `ip:port` by using **`https`** protocol.

Be cautious if you didn't setup the certificates properly or used the default custom ones, when you try to connect to this secured (ssl enabled) cluster. You could simply bypass the verification in curl by using `curl --insecure` option. But for encrypted communication in code, here let's use java as an example, you could consult the [official docs](https://www.elastic.co/guide/en/elasticsearch/client/java-rest/current/_encrypted_communication.html)

这里要非常注意的就是如果你自己生成的证书，或者使用默认的证书，你应该会遇到下面的问题，我们这里提供了解决方法。

As you could see in the [sample code](https://github.com/elastic/elasticsearch/blob/master/client/rest/src/test/java/org/elasticsearch/client/documentation/RestClientDocumentation.java#L406), you will need to **craft** an [`SSLContext`](https://docs.oracle.com/en/java/javase/11/docs/api/java.base/javax/net/ssl/SSLContext.html), something like this:

```java
try {
    // SSLContext context = SSLContext.getInstance("SSL");
    SSLContext context = SSLContext.getInstance("TLS");

    context.init(null, new TrustManager[] {
        new X509TrustManager() {
            public void checkClientTrusted(X509Certificate[] chain, String authType) {}

            public void checkServerTrusted(X509Certificate[] chain, String authType) {}

            public X509Certificate[] getAcceptedIssuers() { return null; }
        }
    }, null);

    httpAsyncClientBuilder.setSSLContext(context)
        .setSSLHostnameVerifier(NoopHostnameVerifier.INSTANCE);
} catch (NoSuchAlgorithmException ex) {
    logger.error("Error when setup dummy SSLContext", ex);
} catch (KeyManagementException ex) {
    logger.error("Error when setup dummy SSLContext", ex);
} catch (Exception ex) {
    logger.error("Error when setup dummy SSLContext", ex);
}
```

Basically, the above code does two things

- A Dummy SSL context
- Turn off the Hostname verifier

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

### Setup file repository & snapshots

Configure GCS (Google Cloud Storage) bucket

```
PUT /_snapshot/dingo_gcs_repo
{
    "type": "gcs",
    "settings": {
      "bucket": "bucket_name",
      "base_path": "es_backup",
      "compress": true
    }
}
```

or

```
curl -X PUT \
  -u "elastic:<password>" \
  "https://k8es.client.bindiego.com/_snapshot/dingo_gcs_repo" \
  -H "Content-Type: application/json" -d '{
    "type": "gcs",
      "settings": {
        "bucket": "bucket_name",
        "base_path": "es_backup",
        "compress": true
      }
  }' 
```

Test snapshot

```
PUT /_snapshot/dingo_gcs_repo/test-snapshot
```

or, configure native **Snapshot Lifecycle Management (SLM)** (recommended over external CronJobs for automated retention & pruning):

```
PUT /_slm/policy/daily-gcs-snapshots
{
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
}
```

Alternatively, a Kubernetes CronJob template is provided at `deploy/snapshotter.yml` (copied by `make init`).

More details about [Snapshot & restore](https://www.elastic.co/guide/en/elasticsearch/reference/current/snapshot-restore.html) and lifecycle policies etc.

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

### Benchmarking 性能压测

Use Elastic's official [Rally](https://github.com/elastic/rally) benchmarking suite for reproducible P50/P95/P99 latency, indexing throughput, and error-rate testing (the legacy `dingoperf` loader has been retired).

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
