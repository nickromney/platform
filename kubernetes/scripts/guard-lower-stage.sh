#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../.." && pwd)}"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"

usage() {
  cat <<EOF
Usage: ${0##*/} --action check|record --record-file PATH --stage N [--facts-file PATH] [--state-file PATH]
       [--auto-approve 0|1] [--dry-run] [--execute]

Stages are cumulative, so applying a lower stage than the cluster already has
removes what the higher stages added. This keeps the applied stage in a file
beside the other runtime files, and asks before an apply goes down. Without a
usable record it goes by the operator facts, and asks when those do not say.

Options:
  --action check         Warn, and ask, when --stage is lower than the applied
                         one or that one is not known; remember it when it is not
  --action record        Remember --stage as the applied stage
  --record-file PATH     Where the applied stage is kept
  --facts-file PATH      operator-facts.json, for when there is no usable record
  --state-file PATH      Terraform state; when it holds nothing, there is nothing
                         to remove
  --stage N              The stage being applied
  --auto-approve 0|1     1 when nothing later will ask before the apply (default: 0)

Environment:
  ALLOW_LOWER_STAGE=1    Go on without asking

$(shell_cli_standard_options)
EOF
}

action=""
record_file=""
facts_file=""
state_file=""
stage=""
auto_approve="0"

shell_cli_init_standard_flags
while [[ $# -gt 0 ]]; do
  if shell_cli_handle_standard_flag usage "$1"; then
    shift
    continue
  fi
  case "$1" in
    --action | --record-file | --facts-file | --state-file | --stage | --auto-approve)
      [[ $# -ge 2 ]] || {
        shell_cli_missing_value "$(shell_cli_script_name)" "$1"
        exit 1
      }
      option="${1#--}"
      printf -v "${option//-/_}" '%s' "$2"
      shift 2
      ;;
    *)
      shell_cli_unknown_flag "$(shell_cli_script_name)" "$1"
      exit 1
      ;;
  esac
done

shell_cli_maybe_execute_or_preview_summary usage \
  "would ${action:-check} the applied stage in ${record_file:-<required --record-file>}"

[[ -n "${record_file}" && "${stage}" =~ ^[0-9]+$ ]] || {
  usage >&2
  exit 64
}

record_stage() {
  mkdir -p "$(dirname "${record_file}")"
  printf '%s\n' "${stage}" >"${record_file}"
}

# The stage whose components the operator facts list; nothing when they are
# missing or do not say.
stage_from_facts() {
  [[ -f "${facts_file}" ]] || return 0
  jq -r '
    if (type != "object") or (has("enable_sso") | not) then empty
    elif .enable_sso then 900
    elif .enable_gateway_tls then 800
    elif .enable_app_repo_subnetcalc or .enable_app_repo_sentiment then 700
    elif .enable_policies then 600
    elif .enable_gitea then 500
    elif .enable_argocd then 400
    elif .enable_hubble then 300
    elif .enable_cilium then 200
    else 100 end' "${facts_file}" 2>/dev/null || true
}

# Terraform removes only what its state holds.
state_is_empty() {
  [[ -n "${state_file}" ]] || return 1
  [[ -e "${state_file}" ]] || return 0
  jq -e '.resources == []' "${state_file}" >/dev/null 2>&1
}

check_stage() {
  local applied="" answer="" known=""

  if [[ -f "${record_file}" ]]; then
    applied="$(tr -d '[:space:]' <"${record_file}")"
  fi
  if [[ "${applied}" =~ ^[0-9]+$ ]]; then
    known="the last apply recorded here was stage ${applied}"
  else
    applied="$(stage_from_facts)"
    known="${facts_file} shows stage ${applied}"
  fi

  # Remembered before the apply, because one that fails halfway has still added
  # things.
  if [[ -n "${applied}" ]] && ((10#${stage} >= 10#${applied})); then
    record_stage
    return 0
  fi
  if [[ -z "${applied}" ]] && state_is_empty; then
    record_stage
    return 0
  fi

  {
    if [[ -n "${applied}" ]]; then
      echo "WARN ${known}, and stage ${stage} is lower."
    else
      echo "WARN the stage of this cluster is not known: ${record_file} does not say."
    fi
    echo "WARN Applying stage ${stage} removes what later stages added to this cluster, with the data it holds."
  } >&2
  if [[ "${ALLOW_LOWER_STAGE:-0}" == "1" || "${auto_approve}" != "1" ]]; then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    echo "ABORTED: nothing was removed. If that is what you want, or the cluster was made again since, set ALLOW_LOWER_STAGE=1." >&2
    exit 2
  fi
  printf 'Apply stage %s? [y/N] ' "${stage}"
  read -r answer || true
  if [[ "${answer}" != "y" && "${answer}" != "Y" ]]; then
    echo "ABORTED: cancelled. Nothing was removed." >&2
    exit 2
  fi
}

case "${action}" in
  check) check_stage ;;
  record) record_stage ;;
  *)
    usage >&2
    exit 64
    ;;
esac
