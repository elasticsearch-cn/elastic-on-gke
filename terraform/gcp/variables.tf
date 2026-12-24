variable "project_id" {
  description = "GCP Project ID"
  type        = string
}

variable "region" {
  description = "GCP Region for the 3-zone regional GKE cluster"
  type        = string
  default     = "us-central1"
}

variable "elastic_vpc" {
  description = "Dedicated VPC name for Elastic Stack on GKE"
  type        = string
  default     = "elastic-vpc"
}

variable "elastic_subnet" {
  description = "Dedicated subnet name for Elastic Stack on GKE"
  type        = string
  default     = "elastic-subnet"
}

variable "subnet_cidr" {
  description = "Primary IPv4 CIDR range for GKE nodes"
  type        = string
  default     = "10.10.0.0/20"
}

variable "pods_cidr" {
  description = "Secondary IPv4 CIDR range for GKE pods"
  type        = string
  default     = "10.20.0.0/16"
}

variable "services_cidr" {
  description = "Secondary IPv4 CIDR range for GKE services"
  type        = string
  default     = "10.30.0.0/20"
}

variable "elastic_cluster_name" {
  description = "GKE cluster name"
  type        = string
  default     = "elk-tf"
}

variable "gke_release_channel" {
  description = "GKE release channel (STABLE, REGULAR, RAPID, EXTENDED)"
  type        = string
  default     = "STABLE"
}

variable "gke_min_master_version" {
  description = "Optional minimum GKE control plane version (leave null to track release channel default)"
  type        = string
  default     = null
}

variable "enable_private_nodes" {
  description = "Deploy GKE nodes without public IPs (with Cloud NAT for outbound egress)"
  type        = bool
  default     = true
}

variable "master_ipv4_cidr_block" {
  description = "Private /28 CIDR for the GKE control plane"
  type        = string
  default     = "172.16.0.0/28"
}

variable "master_authorized_networks" {
  description = "Authorized CIDR blocks allowed to reach the GKE control plane endpoint"
  type = list(object({
    cidr_block   = string
    display_name = string
  }))
  default = []
}

variable "gcs_snapshot_bucket" {
  description = "GCS bucket name for Elasticsearch Workload Identity snapshots"
  type        = string
}

variable "hot_local_ssd_count" {
  description = "Number of 375 GiB Local NVMe SSDs on the Hot Data pool (1 for c3d-highmem-8-lssd, 2 for c3d-highmem-16-lssd)"
  type        = number
  default     = 1
}

variable "hot_machine_type" {
  description = "Machine type for Hot Data pool (C3D Local NVMe)"
  type        = string
  default     = "c3d-highmem-8-lssd"
}

variable "warm_machine_type" {
  description = "Machine type for Warm Data pool (C3 highmem + Hyperdisk Balanced High)"
  type        = string
  default     = "c3-highmem-8"
}
