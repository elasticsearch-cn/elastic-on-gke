provider "google" {
  project = var.project_id
  region  = var.region
}

# Dedicated VPC (no auto-created default subnets/firewall rules)
resource "google_compute_network" "vpc" {
  name                    = var.elastic_vpc
  auto_create_subnetworks = false
}

# VPC-native Subnet with secondary IP ranges for Pods and Services + Private Google Access
resource "google_compute_subnetwork" "subnet" {
  name                     = var.elastic_subnet
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "gke-pods"
    ip_cidr_range = var.pods_cidr
  }

  secondary_ip_range {
    range_name    = "gke-services"
    ip_cidr_range = var.services_cidr
  }
}

# Cloud Router & Cloud NAT for outbound egress from private GKE nodes
resource "google_compute_router" "nat_router" {
  name    = "${var.elastic_cluster_name}-nat-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "nat_gw" {
  name                               = "${var.elastic_cluster_name}-nat-gw"
  router                             = google_compute_router.nat_router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
}
