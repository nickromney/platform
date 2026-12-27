#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="${STACK_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../../.." && pwd)}"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/platform-env.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/operator-facts.sh"

# The cluster to sync. Only --target sets it: there is no default, and nothing
# another cluster's session left in the environment can stand in for it.
SYNC_TARGET=""

usage() {
  cat <<EOF
Usage: ${0##*/} --target NAME [--dry-run] [--execute]

Renders the policies repository with the settings of the last apply and pushes
it to the Gitea of one local cluster. sync-gitea-policies.sh does the rendering,
from the same contract file, when Terraform runs it too.

The usual way to run it is the Makefile of the cluster:
  make -C kubernetes/kind gitea-sync
  make -C kubernetes/lima gitea-sync

  --target NAME  The cluster to sync: kind or lima. Required with --execute.
                 The operator facts, render contract and deploy key are read
                 from terraform/kubernetes/.run/NAME, where an apply writes
                 them, whatever the environment says.

Environment:
  KUBECONFIG_CONTEXT             The kubeconfig context of that cluster. Required.
  GITEA_SYNC_TARGET_TFVARS_FILE  A tfvars file whose image refs replace those of
                                 the last apply, for images built since.

The sync stops before it changes anything when a file is missing or unreadable,
or belongs to another cluster.

$(shell_cli_standard_options)
EOF
}

preview() {
  shell_cli_print_dry_run_summary "would check the operator facts, render contract and deploy key of target ${SYNC_TARGET:-(none given)}, then run sync-gitea-policies.sh"
}

stop() {
  echo "sync-gitea.sh: $*" >&2
  echo "sync-gitea.sh: nothing was changed" >&2
  exit 1
}

parse_args() {
  shell_cli_init_standard_flags
  while [[ $# -gt 0 ]]; do
    if shell_cli_handle_standard_flag usage "$1"; then
      shift
      continue
    fi
    case "$1" in
      --target)
        [[ -n "${2:-}" ]] || { shell_cli_missing_value "$(shell_cli_script_name)" "$1"; exit 2; }
        SYNC_TARGET="$2"
        shift 2
        ;;
      -*) shell_cli_unknown_flag "$(shell_cli_script_name)" "$1"; exit 2 ;;
      *) shell_cli_unexpected_arg "$(shell_cli_script_name)" "$1"; exit 2 ;;
    esac
  done
}

require_target() {
  if [[ ! "${SYNC_TARGET}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "sync-gitea.sh: --target is required: name the cluster to sync, kind or lima" >&2
    usage >&2
    exit 2
  fi
  if [[ -z "${KUBECONFIG_CONTEXT:-}" ]]; then
    echo "sync-gitea.sh: KUBECONFIG_CONTEXT is required: the kubeconfig context of target ${SYNC_TARGET}" >&2
    usage >&2
    exit 2
  fi
}

# use_target_value NAME VALUE: export the target's own value, and say so when
# the environment held another.
use_target_value() {
  local name="$1" value="$2"
  if [[ -n "${!name:-}" && "${!name}" != "${value}" ]]; then
    echo "WARN sync-gitea.sh: ignoring ${name}=${!name} from the environment; target ${SYNC_TARGET} uses ${value}" >&2
  fi
  printf -v "${name}" '%s' "${value}"
  export "${name?}"
}

apply_hint() {
  printf 'Apply it first: make -C kubernetes/%s 900 apply' "${SYNC_TARGET}"
}

# require_own_record LABEL FILE: FILE is a JSON object that an apply of this
# target wrote, for the cluster KUBECONFIG_CONTEXT names.
require_own_record() {
  local label="$1" file="$2" target cluster
  [[ -f "${file}" ]] || stop "no ${label} for target ${SYNC_TARGET}: ${file}. $(apply_hint)"
  jq -e 'type == "object"' "${file}" >/dev/null 2>&1 ||
    stop "cannot read the ${label}, which should be a JSON object: ${file}. $(apply_hint)"

  target="$(record_value "${file}" target)"
  cluster="$(record_value "${file}" cluster_name)"
  [[ -n "${target}" && -n "${cluster}" ]] ||
    stop "the ${label} does not say which cluster it is for, so an older version wrote it: ${file}. $(apply_hint)"
  [[ "${target}" == "${SYNC_TARGET}" ]] ||
    stop "the ${label} is for target ${target}, not ${SYNC_TARGET}: ${file}"
  # kind names its contexts kind-CLUSTER; the others use the cluster's own name.
  [[ "${KUBECONFIG_CONTEXT}" == "${cluster}" || "${KUBECONFIG_CONTEXT}" == "kind-${cluster}" ]] ||
    stop "the ${label} is for cluster ${cluster}, but KUBECONFIG_CONTEXT is ${KUBECONFIG_CONTEXT}: ${file}"
}

# record_value FILE KEY prints the value, or nothing when it is absent or null.
record_value() {
  jq -r --arg key "$2" '.[$key] | if . == null then "" else tostring end' "$1"
}

# require_value LABEL FILE KEY: as record_value, but a value has to be there.
require_value() {
  local value
  value="$(record_value "$2" "$3")"
  [[ -n "${value}" ]] || stop "the $1 has no $3, so an older version wrote it: $2. $(apply_hint)"
  printf '%s\n' "${value}"
}

# Settle on this target's files and check them. What follows may trust them.
load_target_record() {
  local runtime_dir="${STACK_DIR}/.run/${SYNC_TARGET}"
  use_target_value OPERATOR_FACTS_FILE "${runtime_dir}/operator-facts.json"
  use_target_value GITOPS_RENDER_CONTRACT_FILE "${runtime_dir}/gitops-render-contract.json"
  use_target_value SSH_PRIVATE_KEY_PATH "${runtime_dir}/policies-repo.id_ed25519"

  require_own_record "operator facts" "${OPERATOR_FACTS_FILE}"
  require_own_record "render contract" "${GITOPS_RENDER_CONTRACT_FILE}"
  [[ -f "${SSH_PRIVATE_KEY_PATH}" ]] ||
    stop "no deploy key for target ${SYNC_TARGET}: ${SSH_PRIVATE_KEY_PATH}. $(apply_hint)"
}

# Where this target's Gitea is, and which repository in it to write. gitops.tf
# passes the renderer the same names.
export_gitea_access() {
  local http_port ssh_port ssh_username admin_username repo_owner repo_is_org public_key

  http_port="$(require_value "operator facts" "${OPERATOR_FACTS_FILE}" gitea_http_node_port)" || exit 1
  ssh_port="$(require_value "operator facts" "${OPERATOR_FACTS_FILE}" gitea_ssh_node_port)" || exit 1
  ssh_username="$(require_value "operator facts" "${OPERATOR_FACTS_FILE}" gitea_ssh_username)" || exit 1
  admin_username="$(require_value "operator facts" "${OPERATOR_FACTS_FILE}" gitea_admin_username)" || exit 1
  repo_owner="$(require_value "render contract" "${GITOPS_RENDER_CONTRACT_FILE}" repo_owner)" || exit 1
  repo_is_org="$(require_value "render contract" "${GITOPS_RENDER_CONTRACT_FILE}" repo_is_org)" || exit 1
  public_key="$(ssh-keygen -y -P "" -f "${SSH_PRIVATE_KEY_PATH}" 2>/dev/null)" ||
    stop "cannot read the deploy key of target ${SYNC_TARGET}: ${SSH_PRIVATE_KEY_PATH}"

  use_target_value GITEA_HTTP_NODE_PORT "${http_port}"
  use_target_value GITEA_HTTP_BASE "http://127.0.0.1:${http_port}"
  use_target_value GITEA_SSH_NODE_PORT "${ssh_port}"
  use_target_value GITEA_SSH_HOST 127.0.0.1
  use_target_value GITEA_SSH_PORT "${ssh_port}"
  use_target_value GITEA_SSH_USERNAME "${ssh_username}"
  use_target_value GITEA_ADMIN_USERNAME "${admin_username}"
  use_target_value GITEA_REPO_OWNER "${repo_owner}"
  use_target_value GITEA_REPO_OWNER_IS_ORG "${repo_is_org}"
  if [[ "${repo_is_org}" == "true" ]]; then
    use_target_value GITEA_REPO_OWNER_FALLBACK "${admin_username}"
  else
    use_target_value GITEA_REPO_OWNER_FALLBACK ""
  fi
  use_target_value GITEA_REPO_NAME policies
  use_target_value DEPLOY_KEY_TITLE argocd-policies-repo-key
  use_target_value DEPLOY_PUBLIC_KEY "${public_key}"
  export GITEA_LOCAL_ACCESS_MODE="${GITEA_LOCAL_ACCESS_MODE:-nodeport}"
}

export_admin_password() {
  if [[ -z "${GITEA_ADMIN_PWD:-}" ]]; then
    platform_require_vars PLATFORM_ADMIN_PASSWORD || exit 1
    GITEA_ADMIN_PWD="${PLATFORM_ADMIN_PASSWORD}"
  fi
  export GITEA_ADMIN_PWD
}

# newer_image_ref ENV_NAME MAP KEY: an image rebuilt since the last apply has a
# new tag in the operator's tfvars. The environment comes before that file, and
# the contract supplies whatever neither names.
newer_image_ref() {
  local env_name="$1" value="${!1:-}"
  [[ -n "${value}" || -z "${GITEA_SYNC_TARGET_TFVARS_FILE:-}" ]] ||
    value="$(operator_facts_map_get "${GITEA_SYNC_TARGET_TFVARS_FILE}" "$2" "$3" "")"
  printf -v "${env_name}" '%s' "${value}"
  export "${env_name?}"
}

export_newer_image_refs() {
  newer_image_ref EXTERNAL_PLATFORM_IMAGE_GRAFANA external_platform_image_refs grafana
  newer_image_ref EXTERNAL_PLATFORM_IMAGE_IDP_CORE external_platform_image_refs idp-core
  newer_image_ref EXTERNAL_PLATFORM_IMAGE_PLATFORM_MCP external_platform_image_refs platform-mcp
  newer_image_ref EXTERNAL_PLATFORM_IMAGE_AUTH_CHAT external_platform_image_refs auth-chat
  newer_image_ref EXTERNAL_PLATFORM_IMAGE_CHATGPT_SIM external_platform_image_refs chatgpt-sim
  newer_image_ref EXTERNAL_PLATFORM_IMAGE_ARGO_ROLLOUTS_GATEWAYAPI_PLUGIN external_platform_image_refs argo-rollouts-gatewayapi-plugin
  newer_image_ref EXTERNAL_IMAGE_SENTIMENT_API external_workload_image_refs sentiment-api
  newer_image_ref EXTERNAL_IMAGE_SENTIMENT_AUTH_UI external_workload_image_refs sentiment-auth-ui
  newer_image_ref EXTERNAL_IMAGE_SUBNETCALC_API external_workload_image_refs subnetcalc-api
  newer_image_ref EXTERNAL_IMAGE_SUBNETCALC_APIM_SIMULATOR external_workload_image_refs subnetcalc-apim-simulator
  newer_image_ref EXTERNAL_IMAGE_SUBNETCALC_FRONTEND external_workload_image_refs subnetcalc-frontend
}

main() {
  local delegate="${SCRIPT_DIR}/sync-gitea-policies.sh"

  parse_args "$@"
  shell_cli_maybe_execute_or_preview usage preview
  require_target
  command -v jq >/dev/null 2>&1 || stop "jq not found in PATH"
  [[ -x "${delegate}" ]] || stop "missing ${delegate}"
  # Before the target's own values, so that nothing in it can replace them.
  platform_load_env
  load_target_record
  export STACK_DIR
  export_gitea_access
  export_admin_password
  export_newer_image_refs

  exec "${delegate}" --execute
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
