#!/bin/bash
set -euo pipefail

# Mirror Elastic Stack, ECK operator, and supporting images into a regional GCP Artifact Registry
# repository for private-cluster compatibility, GKE Image Streaming, and SHA256 digest pinning.

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project)}"
REGION="${REGION:-us-central1}"
AR_REPO="${AR_REPO:-elastic-stack}"
ELASTIC_VERSION="${ELASTIC_VERSION:-8.19.26}"
ECK_VERSION="${ECK_VERSION:-3.6.0}"
EXPORTER_VERSION="${EXPORTER_VERSION:-v1.8.0}"
CURL_VERSION="${CURL_VERSION:-8.11.1}"

TARGET_REGISTRY="${REGION}-docker.pkg.dev/${PROJECT_ID}/${AR_REPO}"

__ensure_repo() {
    if ! gcloud artifacts repositories describe "${AR_REPO}" \
        --project "${PROJECT_ID}" --location "${REGION}" >/dev/null 2>&1; then
        echo "Creating Artifact Registry repository '${AR_REPO}' in ${REGION}..."
        gcloud artifacts repositories create "${AR_REPO}" \
            --project "${PROJECT_ID}" \
            --location "${REGION}" \
            --repository-format "docker" \
            --description "Mirrored Elastic Stack and ECK images for GKE"
    fi
}

__copy_image() {
    local src="$1"
    local dst="$2"
    echo "Mirroring ${src} -> ${dst}..."
    if command -v crane >/dev/null 2>&1; then
        crane copy "${src}" "${dst}"
        local digest
        digest="$(crane digest "${dst}")"
        echo "  Pinned: ${dst}@${digest}"
    else
        docker pull "${src}"
        docker tag "${src}" "${dst}"
        docker push "${dst}"
    fi
}

__ensure_repo
gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet

__copy_image "docker.elastic.co/elasticsearch/elasticsearch:${ELASTIC_VERSION}" "${TARGET_REGISTRY}/elasticsearch:${ELASTIC_VERSION}"
__copy_image "docker.elastic.co/kibana/kibana:${ELASTIC_VERSION}" "${TARGET_REGISTRY}/kibana:${ELASTIC_VERSION}"
__copy_image "docker.elastic.co/apm/apm-server:${ELASTIC_VERSION}" "${TARGET_REGISTRY}/apm-server:${ELASTIC_VERSION}"
__copy_image "docker.elastic.co/eck/eck-operator:${ECK_VERSION}" "${TARGET_REGISTRY}/eck-operator:${ECK_VERSION}"
__copy_image "quay.io/prometheuscommunity/elasticsearch-exporter:${EXPORTER_VERSION}" "${TARGET_REGISTRY}/elasticsearch-exporter:${EXPORTER_VERSION}"
__copy_image "curlimages/curl:${CURL_VERSION}" "${TARGET_REGISTRY}/curl:${CURL_VERSION}"

echo ""
echo "Done. Generate manifests pointing to your regional mirror via:"
echo "  make init_prod region=${REGION} version=${ELASTIC_VERSION} image_registry=${TARGET_REGISTRY}"
