#!/bin/bash
set -euo pipefail

# Configure GKE Workload Identity Federation for Elasticsearch GCS snapshots (ZERO static JSON keys).
# Grants least-privilege bucket-scoped roles/storage.objectAdmin instead of legacyBucketOwner.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project)}"
REGION="${REGION:-us-central1}"
SERVICE_ACCOUNT_NAME="${SERVICE_ACCOUNT_NAME:-es-gke-sa}"
GCS_BUCKET_NAME="${GCS_BUCKET_NAME:-${PROJECT_ID}-es-snapshots}"
K8S_NAMESPACE="${K8S_NAMESPACE:-default}"
KSA_NAME="${KSA_NAME:-es-gcs-sa}"

GSA_EMAIL="${SERVICE_ACCOUNT_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

echo "Configuring Workload Identity for GCS snapshots:"
echo "  Project:       ${PROJECT_ID}"
echo "  GCS Bucket:    gs://${GCS_BUCKET_NAME}"
echo "  GCP SA (GSA):  ${GSA_EMAIL}"
echo "  K8s SA (KSA):  ${K8S_NAMESPACE}/${KSA_NAME}"

# 1. Create GCS bucket if it does not already exist (uniform bucket-level access + PAP)
if ! gcloud storage buckets describe "gs://${GCS_BUCKET_NAME}" --project "${PROJECT_ID}" >/dev/null 2>&1; then
    gcloud storage buckets create "gs://${GCS_BUCKET_NAME}" \
        --project "${PROJECT_ID}" \
        --location "${REGION}" \
        --uniform-bucket-level-access \
        --public-access-prevention
fi

# 2. Create Google Service Account (idempotent)
if ! gcloud iam service-accounts describe "${GSA_EMAIL}" --project "${PROJECT_ID}" >/dev/null 2>&1; then
    gcloud iam service-accounts create "${SERVICE_ACCOUNT_NAME}" \
        --project "${PROJECT_ID}" \
        --display-name "Workload Identity SA for Elasticsearch GCS snapshots"
fi

# 3. Grant bucket-scoped roles/storage.objectAdmin (replaces broad legacyBucketOwner)
gcloud storage buckets add-iam-policy-binding "gs://${GCS_BUCKET_NAME}" \
    --project "${PROJECT_ID}" \
    --member "serviceAccount:${GSA_EMAIL}" \
    --role "roles/storage.objectAdmin" \
    --quiet >/dev/null

# 4. Bind KSA -> GSA via GKE Workload Identity Federation
gcloud iam service-accounts add-iam-policy-binding "${GSA_EMAIL}" \
    --project "${PROJECT_ID}" \
    --role "roles/iam.workloadIdentityUser" \
    --member "serviceAccount:${PROJECT_ID}.svc.id.goog[${K8S_NAMESPACE}/${KSA_NAME}]" \
    --quiet >/dev/null

# 5. Apply and annotate the Kubernetes ServiceAccount
kubectl apply -f "${SCRIPT_DIR}/conf/service-accounts.yml"
kubectl -n "${K8S_NAMESPACE}" annotate serviceaccount "${KSA_NAME}" \
    "iam.gke.io/gcp-service-account=${GSA_EMAIL}" \
    --overwrite

echo "Workload Identity ready. Register GCS snapshot repo via ./bin/bootstrap_ilm_slm.sh (no JSON key file needed)."
