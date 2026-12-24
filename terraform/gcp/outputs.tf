output "region" {
  value       = var.region
  description = "GCP Region"
}

output "project_id" {
  value       = var.project_id
  description = "GCP Project ID"
}

output "kubernetes_cluster_name" {
  value       = google_container_cluster.primary.name
  description = "GKE Cluster Name"
}

output "kubernetes_cluster_host" {
  value       = google_container_cluster.primary.endpoint
  description = "GKE Control Plane Endpoint"
}

output "gke_node_service_account" {
  value       = google_service_account.gke_node_sa.email
  description = "Least-privilege Service Account attached to GKE nodes"
}

output "es_gcs_workload_identity_sa" {
  value       = google_service_account.es_gcs_sa.email
  description = "GCP Service Account bound to default/es-gcs-sa via Workload Identity"
}

output "es_snapshot_bucket" {
  value       = google_storage_bucket.es_snapshots.name
  description = "GCS bucket for Elasticsearch snapshots"
}
