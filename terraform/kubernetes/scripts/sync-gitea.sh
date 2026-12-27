#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="${STACK_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../../.." && pwd)}"
export VARIABLES_FILE="${STACK_DIR}/variables.tf"
DEFAULT_GITEA_SYNC_TFVARS_FILE="${REPO_ROOT}/kubernetes/kind/stages/900-sso.tfvars"
GITEA_SYNC_TFVARS_FILE="${GITEA_SYNC_TFVARS_FILE:-${DEFAULT_GITEA_SYNC_TFVARS_FILE}}"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/platform-env.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/tf-defaults.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/operator-facts.sh"

usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute]

Compatibility wrapper for manual policies syncs. This script resolves the
expected environment from stage tfvars, then delegates to sync-gitea-policies.sh
so manual syncs and Terraform-driven syncs render the same repository state.

$(shell_cli_standard_options)
EOF
}

# GITEA_SYNC_TFVARS_FILE is a single file -- the stage tfvars -- so it does not
# see the operator profile or the operator overrides. Rendering from it alone
# means `make gitea-sync` re-renders at stage defaults and drifts the cluster
# away from the profile that built it: with enable_grafana and enable_headlamp
# false in the profile, a manual sync still published their routes, and the
# gateway then returned 500 for backends that were never deployed.
#
# Operator facts are written by the last apply and already outrank tfvars
# everywhere else, so prefer them and fall back to the stage file.
tfvar_bool_or_default() {
  local key="$1"
  local default_value="$2"
  local fact=""

  if [[ -n "${OPERATOR_FACTS_FILE:-}" && -f "${OPERATOR_FACTS_FILE}" ]]; then
    fact="$(jq -r --arg key "${key}" '
      if has($key) and (.[$key] != null) then (.[$key] | tostring) else empty end
    ' "${OPERATOR_FACTS_FILE}" 2>/dev/null || true)"
    if [[ "${fact}" == "true" || "${fact}" == "false" ]]; then
      printf '%s\n' "${fact}"
      return 0
    fi
  fi

  tfvar_bool_from_file_or_default "${GITEA_SYNC_TFVARS_FILE}" "${key}" "${default_value}"
}

tfvar_bool_from_file_or_default() {
  local file="$1"
  local key="$2"
  local default_value="$3"

  if [[ ! -f "${file}" ]]; then
    printf '%s\n' "${default_value}"
    return 0
  fi

  local value
  value="$(operator_facts_scalar_from_file "${file}" "${key}")"
  case "${value}" in
    true|false)
      printf '%s\n' "${value}"
      ;;
    *)
      printf '%s\n' "${default_value}"
      ;;
  esac
}

tfvar_string_or_default() {
  local key="$1"
  local default_value="$2"

  if [[ ! -f "${GITEA_SYNC_TFVARS_FILE}" ]]; then
    printf '%s\n' "${default_value}"
    return 0
  fi

  local value
  value="$(operator_facts_scalar_from_file "${GITEA_SYNC_TFVARS_FILE}" "${key}")"
  if [[ -n "${value}" ]]; then
    printf '%s\n' "${value}"
  else
    printf '%s\n' "${default_value}"
  fi
}

tfvar_map_string_or_default() {
  operator_facts_map_get "$1" "$2" "$3" "$4"
}

target_tfvars_file_or_empty() {
  if [[ -n "${GITEA_SYNC_TARGET_TFVARS_FILE:-}" ]]; then
    printf '%s\n' "${GITEA_SYNC_TARGET_TFVARS_FILE}"
    return 0
  fi

  if [[ ! -f "${GITEA_SYNC_TFVARS_FILE}" ]]; then
    return 0
  fi

  local target_root
  local target_name
  local candidate

  target_root="$(cd "$(dirname "${GITEA_SYNC_TFVARS_FILE}")/.." && pwd)"
  target_name="$(basename "${target_root}")"
  candidate="${target_root}/targets/${target_name}.tfvars"

  if [[ -f "${candidate}" ]]; then
    printf '%s\n' "${candidate}"
  fi
}

resolve_bool() {
  local env_name="$1"
  local tfvar_key="$2"
  local default_value="$3"
  local current="${!env_name:-}"

  if [[ -n "${current}" ]]; then
    printf '%s\n' "${current}"
    return 0
  fi

  tfvar_bool_or_default "${tfvar_key}" "${default_value}"
}

resolve_string() {
  local env_name="$1"
  local tfvar_key="$2"
  local default_value="$3"
  local current="${!env_name:-}"

  if [[ -n "${current}" ]]; then
    printf '%s\n' "${current}"
    return 0
  fi

  tfvar_string_or_default "${tfvar_key}" "${default_value}"
}

resolve_bool_target_or_stage() {
  local env_name="$1"
  local tfvar_key="$2"
  local default_value="$3"
  local current="${!env_name:-}"
  local target_file
  local value

  if [[ -n "${current}" ]]; then
    printf '%s\n' "${current}"
    return 0
  fi

  target_file="$(target_tfvars_file_or_empty)"
  if [[ -n "${target_file}" ]]; then
    value="$(tfvar_bool_from_file_or_default "${target_file}" "${tfvar_key}" "")"
    if [[ -n "${value}" ]]; then
      printf '%s\n' "${value}"
      return 0
    fi
  fi

  tfvar_bool_or_default "${tfvar_key}" "${default_value}"
}

resolve_external_platform_image() {
  local env_name="$1"
  local map_key="$2"
  local current="${!env_name:-}"
  local target_file
  local value

  if [[ -n "${current}" ]]; then
    printf '%s\n' "${current}"
    return 0
  fi

  target_file="$(target_tfvars_file_or_empty)"
  if [[ -n "${target_file}" ]]; then
    value="$(tfvar_map_string_or_default "${target_file}" external_platform_image_refs "${map_key}" "")"
    if [[ -n "${value}" ]]; then
      printf '%s\n' "${value}"
      return 0
    fi
  fi

  tfvar_map_string_or_default "${GITEA_SYNC_TFVARS_FILE}" external_platform_image_refs "${map_key}" ""
}

resolve_external_workload_image() {
  local env_name="$1"
  local map_key="$2"
  local current="${!env_name:-}"
  local target_file
  local value

  if [[ -n "${current}" ]]; then
    printf '%s\n' "${current}"
    return 0
  fi

  target_file="$(target_tfvars_file_or_empty)"
  if [[ -n "${target_file}" ]]; then
    value="$(tfvar_map_string_or_default "${target_file}" external_workload_image_refs "${map_key}" "")"
    if [[ -n "${value}" ]]; then
      printf '%s\n' "${value}"
      return 0
    fi
  fi

  tfvar_map_string_or_default "${GITEA_SYNC_TFVARS_FILE}" external_workload_image_refs "${map_key}" ""
}

export_resolved_bool() {
  local env_name="$1"
  local tfvar_key="$2"
  local default_value="$3"
  local resolved_value=""

  resolved_value="$(resolve_bool "${env_name}" "${tfvar_key}" "${default_value}")"
  printf -v "${env_name}" '%s' "${resolved_value}"
  export "${env_name?}"
}

export_resolved_string() {
  local env_name="$1"
  local tfvar_key="$2"
  local default_value="$3"
  local resolved_value=""

  resolved_value="$(resolve_string "${env_name}" "${tfvar_key}" "${default_value}")"
  printf -v "${env_name}" '%s' "${resolved_value}"
  export "${env_name?}"
}

export_resolved_bool_target_or_stage() {
  local env_name="$1"
  local tfvar_key="$2"
  local default_value="$3"
  local resolved_value=""

  resolved_value="$(resolve_bool_target_or_stage "${env_name}" "${tfvar_key}" "${default_value}")"
  printf -v "${env_name}" '%s' "${resolved_value}"
  export "${env_name?}"
}

export_external_platform_image() {
  local env_name="$1"
  local map_key="$2"
  local resolved_value=""

  resolved_value="$(resolve_external_platform_image "${env_name}" "${map_key}")"
  printf -v "${env_name}" '%s' "${resolved_value}"
  export "${env_name?}"
}

export_external_workload_image() {
  local env_name="$1"
  local map_key="$2"
  local resolved_value=""

  resolved_value="$(resolve_external_workload_image "${env_name}" "${map_key}")"
  printf -v "${env_name}" '%s' "${resolved_value}"
  export "${env_name?}"
}

main() {
  shell_cli_handle_standard_no_args usage "would resolve Gitea sync inputs and delegate to sync-gitea-policies.sh" "$@"
  platform_load_env

  # tfvar_bool_or_default reads a failure as "not in the facts", so an
  # unreadable file would otherwise sync, and prune, from defaults.
  if [[ -n "${OPERATOR_FACTS_FILE:-}" && -f "${OPERATOR_FACTS_FILE}" ]]; then
    jq -e 'type == "object"' "${OPERATOR_FACTS_FILE}" >/dev/null || {
      echo "sync-gitea.sh: cannot read operator facts: ${OPERATOR_FACTS_FILE}" >&2
      exit 1
    }
  fi

  local delegate="${SCRIPT_DIR}/sync-gitea-policies.sh"
  [[ -x "${delegate}" ]] || { echo "sync-gitea.sh: missing ${delegate}" >&2; exit 1; }

  local gitea_http_port
  local gitea_admin_username
  local gitea_admin_pwd
  local gitea_ssh_username
  local gitea_local_access_mode
  local gitea_ssh_port
  local gitea_repo_owner
  local gitea_repo_owner_is_org
  local gitea_repo_owner_fallback
  local ssh_private_key_path
  local deploy_public_key

  gitea_http_port="$(resolve_string GITEA_HTTP_NODE_PORT gitea_http_node_port 30090)"
  gitea_admin_username="$(resolve_string GITEA_ADMIN_USERNAME gitea_admin_username gitea-admin)"
  gitea_admin_pwd="$(resolve_string GITEA_ADMIN_PWD gitea_admin_pwd "${PLATFORM_ADMIN_PASSWORD:-}")"
  gitea_ssh_username="$(resolve_string GITEA_SSH_USERNAME gitea_ssh_username git)"
  gitea_local_access_mode="$(resolve_string GITEA_LOCAL_ACCESS_MODE gitea_local_access_mode nodeport)"
  gitea_ssh_port="$(resolve_string GITEA_SSH_PORT gitea_ssh_node_port 30022)"
  gitea_repo_owner="$(resolve_string GITEA_REPO_OWNER gitea_repo_owner "")"
  gitea_repo_owner_is_org="$(resolve_bool GITEA_REPO_OWNER_IS_ORG gitea_repo_owner_is_org false)"

  if [[ -z "${gitea_admin_pwd}" ]]; then
    platform_require_vars PLATFORM_ADMIN_PASSWORD || exit 1
    gitea_admin_pwd="${PLATFORM_ADMIN_PASSWORD}"
  fi

  if [[ -z "${gitea_repo_owner}" ]]; then
    gitea_repo_owner="${gitea_admin_username}"
  fi

  if [[ -n "${GITEA_REPO_OWNER_FALLBACK:-}" ]]; then
    gitea_repo_owner_fallback="${GITEA_REPO_OWNER_FALLBACK}"
  elif [[ "${gitea_repo_owner_is_org}" == "true" ]]; then
    gitea_repo_owner_fallback="${gitea_admin_username}"
  else
    gitea_repo_owner_fallback=""
  fi

  ssh_private_key_path="${SSH_PRIVATE_KEY_PATH:-${STACK_DIR}/.run/policies-repo.id_ed25519}"
  [[ -f "${ssh_private_key_path}" ]] || {
    echo "sync-gitea.sh: missing SSH private key at ${ssh_private_key_path}" >&2
    exit 1
  }

  deploy_public_key="${DEPLOY_PUBLIC_KEY:-$(ssh-keygen -y -f "${ssh_private_key_path}" 2>/dev/null)}"
  [[ -n "${deploy_public_key}" ]] || {
    echo "sync-gitea.sh: could not derive public key from ${ssh_private_key_path}" >&2
    exit 1
  }

  export STACK_DIR
  export GITEA_LOCAL_ACCESS_MODE="${gitea_local_access_mode}"
  export GITEA_HTTP_NODE_PORT="${gitea_http_port}"
  export GITEA_HTTP_BASE="${GITEA_HTTP_BASE:-http://127.0.0.1:${gitea_http_port}}"
  export GITEA_ADMIN_USERNAME="${gitea_admin_username}"
  export GITEA_ADMIN_PWD="${gitea_admin_pwd}"
  export GITEA_SSH_USERNAME="${gitea_ssh_username}"
  export GITEA_SSH_NODE_PORT="${gitea_ssh_port}"
  export GITEA_SSH_HOST="${GITEA_SSH_HOST:-127.0.0.1}"
  export GITEA_SSH_PORT="${gitea_ssh_port}"
  export GITEA_REPO_OWNER="${gitea_repo_owner}"
  export GITEA_REPO_OWNER_IS_ORG="${gitea_repo_owner_is_org}"
  export GITEA_REPO_OWNER_FALLBACK="${gitea_repo_owner_fallback}"
  export GITEA_REPO_NAME="${GITEA_REPO_NAME:-policies}"
  export DEPLOY_KEY_TITLE="${DEPLOY_KEY_TITLE:-argocd-policies-repo-key}"
  export DEPLOY_PUBLIC_KEY="${deploy_public_key}"
  export SSH_PRIVATE_KEY_PATH="${ssh_private_key_path}"
  export_resolved_bool ENABLE_POLICIES enable_policies true
  export_resolved_bool ENABLE_GATEWAY_TLS enable_gateway_tls true
  # The renderer turns this into "needed" once it knows about gateway TLS too.
  export_resolved_bool ENABLE_CERT_MANAGER enable_cert_manager true
  export_resolved_bool_target_or_stage ENABLE_ACTIONS_RUNNER enable_actions_runner true
  export_resolved_bool ENABLE_APP_REPO_SENTIMENT enable_app_repo_sentiment true
  export_resolved_bool ENABLE_APP_REPO_SUBNETCALC enable_app_repo_subnetcalc true
  export_resolved_bool ENABLE_SUBNETCALC_APIM_GATEWAY enable_subnetcalc_apim_gateway true
  export_resolved_bool ENABLE_PROMETHEUS enable_prometheus true
  export_resolved_bool ENABLE_ALERTMANAGER enable_alertmanager false
  export_resolved_bool ENABLE_GRAFANA enable_grafana true
  export_resolved_bool ENABLE_VICTORIA_LOGS enable_victoria_logs true
  export_resolved_bool ENABLE_OTEL_GATEWAY enable_otel_gateway false
  export_resolved_bool ENABLE_OBSERVABILITY_AGENT enable_observability_agent false
  export_resolved_bool ENABLE_HEADLAMP enable_headlamp true
  export_resolved_bool ENABLE_SSO enable_sso false
  export_resolved_bool HEADLAMP_OIDC_SKIP_TLS_VERIFY headlamp_oidc_skip_tls_verify true
  export_resolved_bool ENABLE_AGENTGATEWAY_AI_GATEWAY enable_agentgateway_ai_gateway false
  # No default here: an empty value leaves the choice to the render contract,
  # then to the renderer's own default.
  export_resolved_bool ENABLE_HUBBLE enable_hubble ""
  export_resolved_bool ENABLE_IMAGE_SIGNING enable_image_signing ""
  export_resolved_bool ENABLE_UAT_APPS enable_uat_apps ""
  export_resolved_bool ENABLE_APIM_SIMULATOR enable_apim_simulator ""
  export_resolved_bool ENABLE_METRICS_SERVER enable_metrics_server ""
  export_resolved_bool ENABLE_EXTERNAL_SECRETS enable_external_secrets ""
  export_resolved_bool ENABLE_PROGRESSIVE_DELIVERY enable_progressive_delivery ""
  export_resolved_bool HEADLAMP_CLUSTER_ROLE_BINDING_CREATE headlamp_cluster_role_binding_create ""
  export_resolved_bool_target_or_stage PREFER_EXTERNAL_PLATFORM_IMAGES prefer_external_platform_images false
  export_resolved_bool_target_or_stage PREFER_EXTERNAL_WORKLOAD_IMAGES prefer_external_workload_images false
  export_external_platform_image EXTERNAL_PLATFORM_IMAGE_GRAFANA grafana
  export_external_platform_image EXTERNAL_PLATFORM_IMAGE_IDP_CORE idp-core
  export_external_platform_image EXTERNAL_PLATFORM_IMAGE_PLATFORM_MCP platform-mcp
  export_external_platform_image EXTERNAL_PLATFORM_IMAGE_AUTH_CHAT auth-chat
  export_external_platform_image EXTERNAL_PLATFORM_IMAGE_CHATGPT_SIM chatgpt-sim
  export_external_platform_image EXTERNAL_PLATFORM_IMAGE_ARGO_ROLLOUTS_GATEWAYAPI_PLUGIN argo-rollouts-gatewayapi-plugin
  export_external_workload_image EXTERNAL_IMAGE_SENTIMENT_API sentiment-api
  export_external_workload_image EXTERNAL_IMAGE_SENTIMENT_AUTH_UI sentiment-auth-ui
  export_external_workload_image EXTERNAL_IMAGE_SUBNETCALC_API subnetcalc-api
  export_external_workload_image EXTERNAL_IMAGE_SUBNETCALC_APIM_SIMULATOR subnetcalc-apim-simulator
  export_external_workload_image EXTERNAL_IMAGE_SUBNETCALC_FRONTEND subnetcalc-frontend
  export_resolved_string APIM_PUBLIC_HOST apim_public_host ""
  export_resolved_string SSO_PUBLIC_URL sso_public_url ""
  export_resolved_string HEADLAMP_PUBLIC_HOST headlamp_public_host ""
  export_resolved_string HEADLAMP_OIDC_CLIENT_SECRET headlamp_oidc_client_secret ""
  export_resolved_string HARDENED_IMAGE_REGISTRY hardened_image_registry dhi.io
  export POLICIES_REPO_URL_CLUSTER="${POLICIES_REPO_URL_CLUSTER:-ssh://${gitea_ssh_username}@gitea-ssh.gitea.svc.cluster.local:22/${gitea_repo_owner}/${GITEA_REPO_NAME:-policies}.git}"
  # Terraform writes the render contract beside the operator facts, so the facts
  # file says which cluster's contract this is.
  local contract_file
  contract_file="$(dirname "${OPERATOR_FACTS_FILE:-${STACK_DIR}/.run/kind/operator-facts.json}")/gitops-render-contract.json"
  if [[ -z "${GITOPS_RENDER_CONTRACT_FILE:-}" && -f "${contract_file}" ]]; then
    export GITOPS_RENDER_CONTRACT_FILE="${contract_file}"
  fi
  export_resolved_string CERT_MANAGER_CHART_VERSION cert_manager_chart_version "$(tf_default_from_variables cert_manager_chart_version)"
  export_resolved_string GRAFANA_CHART_VERSION grafana_chart_version "$(tf_default_from_variables grafana_chart_version)"
  export_resolved_string ARGO_ROLLOUTS_GATEWAYAPI_PLUGIN_IMAGE argo_rollouts_gatewayapi_plugin_image "$(tf_default_from_variables argo_rollouts_gatewayapi_plugin_image)"
  export_resolved_string HEADLAMP_CHART_VERSION headlamp_chart_version "$(tf_default_from_variables headlamp_chart_version)"
  export_resolved_string KYVERNO_CHART_VERSION kyverno_chart_version "$(tf_default_from_variables kyverno_chart_version)"
  export_resolved_string OAUTH2_PROXY_CHART_VERSION oauth2_proxy_chart_version "$(tf_default_from_variables oauth2_proxy_chart_version)"
  export_resolved_string OPENTELEMETRY_COLLECTOR_CHART_VERSION opentelemetry_collector_chart_version "$(tf_default_from_variables opentelemetry_collector_chart_version)"
  export_resolved_string POLICY_REPORTER_CHART_VERSION policy_reporter_chart_version "$(tf_default_from_variables policy_reporter_chart_version)"
  export_resolved_string PROMETHEUS_CHART_VERSION prometheus_chart_version "$(tf_default_from_variables prometheus_chart_version)"
  export_resolved_string VICTORIA_LOGS_CHART_VERSION victoria_logs_chart_version "$(tf_default_from_variables victoria_logs_chart_version)"
  export_resolved_string AGENTGATEWAY_CHART_VERSION agentgateway_chart_version "$(tf_default_from_variables agentgateway_chart_version)"
  export_resolved_string AGENTGATEWAY_AI_GATEWAY_MODEL agentgateway_ai_gateway_model ""
  export_resolved_string AGENTGATEWAY_AI_GATEWAY_PUBLIC_HOST agentgateway_ai_gateway_public_host ""

  exec "${delegate}" --execute
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
