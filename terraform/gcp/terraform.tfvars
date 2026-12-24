# Replace placeholders before running `terraform plan` / `terraform apply`
project_id          = "YOUR_GCP_PROJECT_ID"
region              = "us-central1"
gcs_snapshot_bucket = "YOUR_GCP_PROJECT_ID-es-snapshots"

elastic_vpc          = "elastic-vpc"
elastic_subnet       = "elastic-subnet"
elastic_cluster_name = "elk-tf"

enable_private_nodes = true
master_authorized_networks = [
  {
    cidr_block   = "203.0.113.0/32"
    display_name = "operator-workstation"
  }
]
