# Terraform — Production 3-Zone Hardened GKE Cluster for Elastic Stack

Mirrors the modernized `bin/gke.sh` production architecture in declarative Terraform:

- **Dedicated VPC-native networking** with secondary Pod/Service ranges, Private Google Access, Cloud Router, and Cloud NAT.
- **3-zone regional GKE cluster** (`STABLE` channel, weekend maintenance window, Dataplane V2, Gateway API `CHANNEL_STANDARD`, Shielded Nodes, Workload Identity Federation, Managed Service for Prometheus).
- **Private Nodes + Master Authorized Networks** enabled by default (`enable_private_nodes = true`).
- **Least-privilege IAM**: dedicated GKE node Service Account (`roles/container.defaultNodeServiceAccount` + `roles/artifactregistry.reader`) and Workload Identity GCS snapshot Service Account (`roles/storage.objectAdmin` scoped to the snapshot bucket — zero JSON keys).
- **Role-isolated tainted C3/C3D node pools** with `cpu_manager_policy = "static"`, `CGROUP_MODE_V2`, THP disabled, `vm.max_map_count = 1048576`, Image Streaming, gVNIC, and **Blue-Green upgrades** on Hot (`c3d-highmem-8-lssd` Local NVMe) and Warm (`c3-highmem-8` Hyperdisk Balanced High) Data pools.

## Usage

1. Edit [terraform.tfvars](./terraform.tfvars) with your `project_id`, `gcs_snapshot_bucket`, and `master_authorized_networks` CIDR.
2. Provision GKE:
   ```bash
   make gke
   ```
3. Bootstrap ECK 3.6.0, StorageClasses, PriorityClasses, NetworkPolicies, and Workload Identity annotation:
   ```bash
   cd ../..
   CLUSTER_NAME=elk-tf REGION=us-central1 ./bin/gke.sh init
   kubectl annotate sa es-gcs-sa iam.gke.io/gcp-service-account="$(terraform -chdir=terraform/gcp output -raw es_gcs_workload_identity_sa)" --overwrite
   ```
