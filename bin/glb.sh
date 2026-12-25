#!/bin/bash
set -euo pipefail

# Author: Bin Wu <binwu@google.com>
# Manage Global External Application Load Balancer assets for GKE Gateway API:
# - Static global IP reservation
# - Google Cloud Certificate Manager map (`cert-map`)
# - Google Cloud Armor baseline WAF/rate-limiting policy (`armor`)
# - Gateway, HTTPRoute, GCPBackendPolicy, and TCP HealthCheckPolicy deployment (`deploy`)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project_id="${PROJECT_ID:-$(gcloud config get-value project)}"
glb_name="${GLB_NAME:-elk-static-ip}"
cert_map_name="${CERT_MAP_NAME:-dingo-es-cert-map}"
armor_policy_name="${ARMOR_POLICY_NAME:-dingo-es-armor-policy}"
allowed_cidrs="${ALLOWED_CIDRS:-}"
domains="${DOMAINS:-k8es.ingest.bindiego.com,k8es.client.bindiego.com,k8na.bindiego.com,k8apm.bindiego.com}"

__usage() {
    cat <<EOF
Usage: ./bin/glb.sh <command>

Commands:
  reserve    Reserve global static IP (${glb_name})
  release    Release global static IP (${glb_name})
  status     Show global static IP and Gateway status
  cert-map   Provision Certificate Manager map (${cert_map_name}) for GKE Gateway API
  armor      Provision Cloud Armor WAF/rate-limit policy (${armor_policy_name})
  cert       (Legacy Ingress) Apply deploy/cert.yml ManagedCertificate in-place
  deploy     Apply deploy/lb.yml (Gateway, HTTPRoutes, GCPBackendPolicies, TCP HealthCheckPolicies)
  clean      Delete deploy/lb.yml resources

Environment overrides:
  DOMAINS="ingest.example.com,client.example.com,kibana.example.com,apm.example.com"
  ALLOWED_CIDRS="203.0.113.0/24,198.51.100.10/32"  (optional IP allowlist for Cloud Armor)
EOF
}

__reserve_ip() {
    gcloud compute addresses create "${glb_name}" --project "${project_id}" --global
    gcloud compute addresses describe "${glb_name}" --project "${project_id}" --global --format="value(address)"
}

__release_ip() {
    gcloud compute addresses delete "${glb_name}" --project "${project_id}" --global --quiet
}

__cert_map() {
    if ! gcloud certificate-manager maps describe "${cert_map_name}" --project "${project_id}" >/dev/null 2>&1; then
        gcloud certificate-manager maps create "${cert_map_name}" --project "${project_id}"
    fi

    IFS=',' read -r -a domain_list <<< "${domains}"
    for domain in "${domain_list[@]}"; do
        local slug="${domain//./-}"
        local cert_name="cert-${slug}"
        local entry_name="entry-${slug}"

        if ! gcloud certificate-manager certificates describe "${cert_name}" --project "${project_id}" >/dev/null 2>&1; then
            gcloud certificate-manager certificates create "${cert_name}" \
                --project "${project_id}" \
                --domains="${domain}"
        fi

        if ! gcloud certificate-manager maps entries describe "${entry_name}" \
            --map="${cert_map_name}" --project "${project_id}" >/dev/null 2>&1; then
            gcloud certificate-manager maps entries create "${entry_name}" \
                --project "${project_id}" \
                --map="${cert_map_name}" \
                --certificates="${cert_name}" \
                --hostname="${domain}"
        fi
    done

    echo "Certificate Manager map '${cert_map_name}' configured for: ${domains}"
}

__armor() {
    if ! gcloud compute security-policies describe "${armor_policy_name}" --project "${project_id}" >/dev/null 2>&1; then
        gcloud compute security-policies create "${armor_policy_name}" \
            --project "${project_id}" \
            --description "Baseline Cloud Armor WAF and rate-limiting policy for Elastic on GKE"
    fi

    # Preconfigured WAF protections (SQLi & XSS)
    local rule1000_op="create"
    if gcloud compute security-policies rules describe 1000 \
        --project "${project_id}" --security-policy "${armor_policy_name}" >/dev/null 2>&1; then
        rule1000_op="update"
    fi
    gcloud compute security-policies rules "${rule1000_op}" 1000 \
        --project "${project_id}" \
        --security-policy "${armor_policy_name}" \
        --expression "evaluatePreconfiguredWaf('sqli-v33-stable') || evaluatePreconfiguredWaf('xss-v33-stable')" \
        --action "deny-403" \
        --description "Block common SQLi and XSS payloads"

    # Remove legacy priority-500 allow rule if present so WAF & throttling apply to all allowed CIDRs
    if gcloud compute security-policies rules describe 500 \
        --project "${project_id}" --security-policy "${armor_policy_name}" >/dev/null 2>&1; then
        gcloud compute security-policies rules delete 500 \
            --project "${project_id}" --security-policy "${armor_policy_name}" --quiet
    fi

    # Per-IP rate limiting scoped to ALLOWED_CIDRS when set (else '*'), evaluated after WAF
    local rate_limit_cidrs="${allowed_cidrs:-*}"
    local rule2000_op="create"
    if gcloud compute security-policies rules describe 2000 \
        --project "${project_id}" --security-policy "${armor_policy_name}" >/dev/null 2>&1; then
        rule2000_op="update"
    fi
    gcloud compute security-policies rules "${rule2000_op}" 2000 \
        --project "${project_id}" \
        --security-policy "${armor_policy_name}" \
        --src-ip-ranges "${rate_limit_cidrs}" \
        --action "throttle" \
        --rate-limit-threshold-count 600 \
        --rate-limit-threshold-interval-sec 60 \
        --conform-action "allow" \
        --exceed-action "deny-429" \
        --enforce-on-key "IP" \
        --description "Throttle >600 req/min per allowed source IP"

    # Optional strict IP allowlist (denies all other traffic when ALLOWED_CIDRS is supplied)
    local default_action="allow"
    if [ -n "${allowed_cidrs}" ]; then
        default_action="deny-403"
    fi
    gcloud compute security-policies rules update 2147483647 \
        --project "${project_id}" \
        --security-policy "${armor_policy_name}" \
        --action "${default_action}"

    echo "Cloud Armor policy '${armor_policy_name}' is ready."
    echo "Uncomment 'securityPolicy: ${armor_policy_name}' in deploy/lb.yml and run './bin/glb.sh deploy'."
}

__cert() {
    # Legacy Ingress ManagedCertificate apply in-place (avoids deleting active certs)
    kubectl apply -f "${SCRIPT_DIR}/deploy/cert.yml"
}

__status() {
    gcloud compute addresses describe "${glb_name}" --project "${project_id}" --global
    kubectl get gateway,httproute,gcpbackendpolicy,healthcheckpolicy 2>/dev/null || true
}

__deploy() {
    kubectl apply -f "${SCRIPT_DIR}/deploy/lb.yml"
}

__clean() {
    kubectl delete -f "${SCRIPT_DIR}/deploy/lb.yml"
}

__main() {
    if [ $# -eq 0 ]; then
        __usage
        exit 1
    fi

    case "$1" in
        reserve|r)
            __reserve_ip
            ;;
        release)
            __release_ip
            ;;
        status|s)
            __status
            ;;
        cert-map)
            __cert_map
            ;;
        armor)
            __armor
            ;;
        cert)
            __cert
            ;;
        deploy|d)
            __deploy
            ;;
        clean)
            __clean
            ;;
        *)
            __usage
            exit 1
            ;;
    esac
}

__main "$@"
