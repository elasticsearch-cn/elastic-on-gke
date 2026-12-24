locals {
  zones = [
    "${var.region}-a",
    "${var.region}-b",
    "${var.region}-c",
  ]

  es_sysctls = {
    "vm.max_map_count"               = "1048576"
    "vm.swappiness"                  = "1"
    "fs.file-max"                    = "2097152"
    "net.core.somaxconn"             = "32768"
    "net.core.netdev_max_backlog"    = "16384"
    "net.netfilter.nf_conntrack_max" = "524288"
  }
}

# Least-privilege Service Account for GKE nodes
resource "google_service_account" "gke_node_sa" {
  account_id   = "${var.elastic_cluster_name}-node-sa"
  display_name = "Least-privilege GKE Node SA for ${var.elastic_cluster_name}"
}

resource "google_project_iam_member" "gke_node_default" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = "serviceAccount:${google_service_account.gke_node_sa.email}"
}

resource "google_project_iam_member" "gke_node_ar_reader" {
  project = var.project_id
  role    = "roles/artifactregistry.reader"
  member  = "serviceAccount:${google_service_account.gke_node_sa.email}"
}

# Workload Identity Service Account & GCS Bucket for Elasticsearch snapshots (zero JSON keys)
resource "google_storage_bucket" "es_snapshots" {
  name                        = var.gcs_snapshot_bucket
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
}

resource "google_service_account" "es_gcs_sa" {
  account_id   = "${var.elastic_cluster_name}-gcs-sa"
  display_name = "Workload Identity SA for Elasticsearch GCS snapshots"
}

resource "google_storage_bucket_iam_member" "es_gcs_object_admin" {
  bucket = google_storage_bucket.es_snapshots.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.es_gcs_sa.email}"
}

resource "google_service_account_iam_member" "es_gcs_wi_binding" {
  service_account_id = google_service_account.es_gcs_sa.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[default/es-gcs-sa]"
}

# 3-Zone Regional Hardened GKE Cluster
resource "google_container_cluster" "primary" {
  name               = var.elastic_cluster_name
  location           = var.region
  node_locations     = local.zones
  min_master_version = var.gke_min_master_version

  release_channel {
    channel = var.gke_release_channel
  }

  # GKE 1.36+ supports creating clusters without an initial default node pool
  initial_node_count = 0

  network           = google_compute_network.vpc.id
  subnetwork        = google_compute_subnetwork.subnet.id
  datapath_provider = "ADVANCED_DATAPATH"

  ip_allocation_policy {
    cluster_secondary_range_name  = "gke-pods"
    services_secondary_range_name = "gke-services"
  }

  gateway_api_config {
    channel = "CHANNEL_STANDARD"
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  enable_shielded_nodes = true

  private_cluster_config {
    enable_private_nodes    = var.enable_private_nodes
    enable_private_endpoint = false
    master_ipv4_cidr_block  = var.master_ipv4_cidr_block
  }

  dynamic "master_authorized_networks_config" {
    for_each = length(var.master_authorized_networks) > 0 ? [1] : []
    content {
      dynamic "cidr_blocks" {
        for_each = var.master_authorized_networks
        content {
          cidr_block   = cidr_blocks.value.cidr_block
          display_name = cidr_blocks.value.display_name
        }
      }
    }
  }

  addons_config {
    http_load_balancing {
      disabled = false
    }
    horizontal_pod_autoscaling {
      disabled = false
    }
    gce_persistent_disk_csi_driver_config {
      enabled = true
    }
  }

  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS"]
  }

  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS", "CADVISOR"]
    managed_prometheus {
      enabled = true
    }
  }

  maintenance_policy {
    recurring_window {
      start_time = "2026-01-01T02:00:00Z"
      end_time   = "2026-01-01T06:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA,SU"
    }
  }
}

# System Pool (ECK Operator HA, Kibana, APM, Prometheus Exporter)
resource "google_container_node_pool" "default_pool" {
  name           = "default-pool"
  cluster        = google_container_cluster.primary.name
  location       = var.region
  node_locations = local.zones
  node_count     = 1

  node_config {
    machine_type    = "c3-standard-4"
    image_type      = "COS_CONTAINERD"
    disk_type       = "hyperdisk-balanced"
    disk_size_gb    = 100
    service_account = google_service_account.gke_node_sa.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    gvnic {
      enabled = true
    }

    gcfs_config {
      enabled = true
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    kubelet_config {
      cpu_manager_policy = "static"
    }

    linux_node_config {
      cgroup_mode                  = "CGROUP_MODE_V2"
      transparent_hugepage_enabled = "TRANSPARENT_HUGEPAGE_ENABLED_NEVER"
      transparent_hugepage_defrag  = "TRANSPARENT_HUGEPAGE_DEFRAG_NEVER"
      sysctls                      = local.es_sysctls
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    strategy        = "SURGE"
    max_surge       = 1
    max_unavailable = 0
  }
}

# Dedicated Master Pool (3 zones x 1 node = 3 quorum-safe masters)
resource "google_container_node_pool" "es_master_pool" {
  name           = "es-master-pool"
  cluster        = google_container_cluster.primary.name
  location       = var.region
  node_locations = local.zones
  node_count     = 1

  node_config {
    machine_type    = "c3-standard-4"
    image_type      = "COS_CONTAINERD"
    disk_type       = "hyperdisk-balanced"
    disk_size_gb    = 100
    service_account = google_service_account.gke_node_sa.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    taint {
      key    = "es-role"
      value  = "master"
      effect = "NO_SCHEDULE"
    }

    gvnic {
      enabled = true
    }

    gcfs_config {
      enabled = true
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    kubelet_config {
      cpu_manager_policy = "static"
    }

    linux_node_config {
      cgroup_mode                  = "CGROUP_MODE_V2"
      transparent_hugepage_enabled = "TRANSPARENT_HUGEPAGE_ENABLED_NEVER"
      transparent_hugepage_defrag  = "TRANSPARENT_HUGEPAGE_DEFRAG_NEVER"
      sysctls                      = local.es_sysctls
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    strategy        = "SURGE"
    max_surge       = 1
    max_unavailable = 0
  }
}

# Hot Data Pool (C3D Local NVMe SSD + Blue-Green Upgrades)
resource "google_container_node_pool" "es_data_hot_pool" {
  name           = "es-data-hot-pool"
  cluster        = google_container_cluster.primary.name
  location       = var.region
  node_locations = local.zones
  node_count     = 1

  node_config {
    machine_type    = var.hot_machine_type
    image_type      = "COS_CONTAINERD"
    disk_type       = "hyperdisk-balanced"
    disk_size_gb    = 100
    service_account = google_service_account.gke_node_sa.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    ephemeral_storage_local_ssd_config {
      local_ssd_count = var.hot_local_ssd_count
    }

    taint {
      key    = "es-role"
      value  = "data-hot"
      effect = "NO_SCHEDULE"
    }

    gvnic {
      enabled = true
    }

    gcfs_config {
      enabled = true
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    kubelet_config {
      cpu_manager_policy = "static"
    }

    linux_node_config {
      cgroup_mode                  = "CGROUP_MODE_V2"
      transparent_hugepage_enabled = "TRANSPARENT_HUGEPAGE_ENABLED_NEVER"
      transparent_hugepage_defrag  = "TRANSPARENT_HUGEPAGE_DEFRAG_NEVER"
      sysctls                      = local.es_sysctls
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    strategy = "BLUE_GREEN"
    blue_green_settings {
      node_pool_soak_duration = "600s"
      standard_rollout_policy {
        batch_node_count    = 1
        batch_soak_duration = "300s"
      }
    }
  }
}

# Warm Data Pool (C3 Highmem + Hyperdisk Balanced High + Blue-Green Upgrades)
resource "google_container_node_pool" "es_data_warm_pool" {
  name           = "es-data-warm-pool"
  cluster        = google_container_cluster.primary.name
  location       = var.region
  node_locations = local.zones
  node_count     = 1

  node_config {
    machine_type    = var.warm_machine_type
    image_type      = "COS_CONTAINERD"
    disk_type       = "hyperdisk-balanced"
    disk_size_gb    = 100
    service_account = google_service_account.gke_node_sa.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    taint {
      key    = "es-role"
      value  = "data-warm"
      effect = "NO_SCHEDULE"
    }

    gvnic {
      enabled = true
    }

    gcfs_config {
      enabled = true
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    kubelet_config {
      cpu_manager_policy = "static"
    }

    linux_node_config {
      cgroup_mode                  = "CGROUP_MODE_V2"
      transparent_hugepage_enabled = "TRANSPARENT_HUGEPAGE_ENABLED_NEVER"
      transparent_hugepage_defrag  = "TRANSPARENT_HUGEPAGE_DEFRAG_NEVER"
      sysctls                      = local.es_sysctls
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    strategy = "BLUE_GREEN"
    blue_green_settings {
      node_pool_soak_duration = "600s"
      standard_rollout_policy {
        batch_node_count    = 1
        batch_soak_duration = "300s"
      }
    }
  }
}

# Client Pool (Ingest + Coordinating)
resource "google_container_node_pool" "es_client_pool" {
  name           = "es-client-pool"
  cluster        = google_container_cluster.primary.name
  location       = var.region
  node_locations = local.zones
  node_count     = 1

  node_config {
    machine_type    = "c3-standard-8"
    image_type      = "COS_CONTAINERD"
    disk_type       = "hyperdisk-balanced"
    disk_size_gb    = 100
    service_account = google_service_account.gke_node_sa.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    taint {
      key    = "es-role"
      value  = "client"
      effect = "NO_SCHEDULE"
    }

    gvnic {
      enabled = true
    }

    gcfs_config {
      enabled = true
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    kubelet_config {
      cpu_manager_policy = "static"
    }

    linux_node_config {
      cgroup_mode                  = "CGROUP_MODE_V2"
      transparent_hugepage_enabled = "TRANSPARENT_HUGEPAGE_ENABLED_NEVER"
      transparent_hugepage_defrag  = "TRANSPARENT_HUGEPAGE_DEFRAG_NEVER"
      sysctls                      = local.es_sysctls
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    strategy        = "SURGE"
    max_surge       = 1
    max_unavailable = 0
  }
}

# ML Pool (autoscaled 0..1 per zone so idle cost is $0)
resource "google_container_node_pool" "es_ml_pool" {
  name               = "es-ml-pool"
  cluster            = google_container_cluster.primary.name
  location           = var.region
  node_locations     = local.zones
  initial_node_count = 0

  autoscaling {
    min_node_count = 0
    max_node_count = 1
  }

  node_config {
    machine_type    = "c3-highmem-4"
    image_type      = "COS_CONTAINERD"
    disk_type       = "hyperdisk-balanced"
    disk_size_gb    = 100
    service_account = google_service_account.gke_node_sa.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    taint {
      key    = "es-role"
      value  = "ml"
      effect = "NO_SCHEDULE"
    }

    gvnic {
      enabled = true
    }

    gcfs_config {
      enabled = true
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    kubelet_config {
      cpu_manager_policy = "static"
    }

    linux_node_config {
      cgroup_mode                  = "CGROUP_MODE_V2"
      transparent_hugepage_enabled = "TRANSPARENT_HUGEPAGE_ENABLED_NEVER"
      transparent_hugepage_defrag  = "TRANSPARENT_HUGEPAGE_DEFRAG_NEVER"
      sysctls                      = local.es_sysctls
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    strategy        = "SURGE"
    max_surge       = 1
    max_unavailable = 0
  }
}
