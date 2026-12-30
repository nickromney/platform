#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../../.." && pwd)}"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"

write_empty_kubeconfig() {
  local kubeconfig_path="$1"

  mkdir -p "$(dirname "${kubeconfig_path}")"
  umask 077
  cat >"${kubeconfig_path}" <<'EOF'
apiVersion: v1
kind: Config
preferences: {}
clusters: []
contexts: []
users: []
current-context: ""
EOF
}

is_empty_null_kubeconfig() {
  local raw_config="$1"

  grep -Eq '^clusters: null$' <<<"${raw_config}" && \
    grep -Eq '^contexts: null$' <<<"${raw_config}" && \
    grep -Eq '^users: null$' <<<"${raw_config}"
}

# An unusable kubectl says nothing about the file it was asked to read, so the
# file must not be judged, moved or deleted on its word.
require_working_kubectl() {
  KUBECONFIG=/dev/null kubectl config view >/dev/null 2>&1 || {
    echo "FAIL kubectl does not run; ${1} was left as it is" >&2
    exit 1
  }
}

kubeconfig_parses() {
  KUBECONFIG="$1" kubectl config view --raw >/dev/null 2>&1
}

# A current-context that names nothing is ordinary: "kubectl config
# delete-context" leaves one behind. The other contexts are still good.
kubeconfig_is_usable() {
  local kubeconfig_path="$1"

  kubeconfig_parses "${kubeconfig_path}" || return 1
  [[ -z "$(get_current_context "${kubeconfig_path}")" || -n "$(list_context_refs "${kubeconfig_path}")" ]]
}

count_named_entries() {
  local kubeconfig_path="$1" kind="$2"

  KUBECONFIG="${kubeconfig_path}" kubectl config view --raw -o jsonpath="{range .${kind}[*]}{.name}{\"\\n\"}{end}" | grep -c . || true
}

list_context_refs() {
  local kubeconfig_path="$1"

  KUBECONFIG="${kubeconfig_path}" kubectl config view --raw -o jsonpath='{range .contexts[*]}{.name}{"\t"}{.context.cluster}{"\t"}{.context.user}{"\n"}{end}' 2>/dev/null || true
}

get_current_context() {
  local kubeconfig_path="$1"
  local current_context=""

  current_context="$(KUBECONFIG="${kubeconfig_path}" kubectl config view --raw -o jsonpath='{.current-context}' 2>/dev/null || true)"
  if [[ -n "${current_context}" ]]; then
    printf '%s\n' "${current_context}"
    return 0
  fi

  current_context="$(grep -E '^current-context:' "${kubeconfig_path}" 2>/dev/null | head -n1 | sed -E 's/^current-context:[[:space:]]*"?([^"]*)"?.*$/\1/' || true)"
  if [[ "${current_context}" == "null" ]]; then
    current_context=""
  fi
  printf '%s\n' "${current_context}"
}

is_repo_owned_context() {
  local context_name="$1"
  local repo_contexts_csv="${KUBECONFIG_REPO_CONTEXTS:-kind-kind-local,limavm-k3s}"
  local repo_context

  IFS=',' read -r -a repo_contexts <<<"${repo_contexts_csv}"
  for repo_context in "${repo_contexts[@]}"; do
    if [[ "${repo_context}" == "${context_name}" ]]; then
      return 0
    fi
  done

  return 1
}

find_repo_owned_singleton_context() {
  local kubeconfig_path="$1"
  local context_refs=""
  local current_context=""
  local candidate_context=""
  local context_name=""

  # What cannot be read, or holds more than one cluster or user, may hold
  # somebody else's credentials.
  kubeconfig_parses "${kubeconfig_path}" || return 1
  [[ "$(count_named_entries "${kubeconfig_path}" clusters)" -le 1 ]] || return 1
  [[ "$(count_named_entries "${kubeconfig_path}" users)" -le 1 ]] || return 1

  context_refs="$(list_context_refs "${kubeconfig_path}")"
  while IFS=$'\t' read -r context_name _ _; do
    [[ -n "${context_name}" ]] || continue
    if [[ -z "${candidate_context}" ]]; then
      candidate_context="${context_name}"
      continue
    fi
    if [[ "${candidate_context}" != "${context_name}" ]]; then
      return 1
    fi
  done <<<"${context_refs}"

  current_context="$(get_current_context "${kubeconfig_path}")"
  if [[ -n "${current_context}" ]]; then
    if [[ -z "${candidate_context}" ]]; then
      candidate_context="${current_context}"
    elif [[ "${candidate_context}" != "${current_context}" ]]; then
      return 1
    fi
  fi

  [[ -n "${candidate_context}" ]] || return 1
  is_repo_owned_context "${candidate_context}" || return 1

  printf '%s\n' "${candidate_context}"
}

backup_invalid_kubeconfig() {
  local kubeconfig_path="$1"
  local recreate_file="${2:-1}"
  local backup_path=""

  backup_path="${kubeconfig_path}.broken.$(date +%Y%m%d%H%M%S)"
  mv "${kubeconfig_path}" "${backup_path}"
  echo "WARN kubeconfig ${kubeconfig_path} was invalid; backed up to ${backup_path}" >&2

  if [[ "${recreate_file}" == "1" ]]; then
    write_empty_kubeconfig "${kubeconfig_path}"
  fi
}

ensure_valid_kubeconfig() {
  local kubeconfig_path="$1"
  local create_if_missing="${2:-1}"
  local raw_config=""

  if [[ ! -e "${kubeconfig_path}" ]]; then
    if [[ "${create_if_missing}" == "1" ]]; then
      write_empty_kubeconfig "${kubeconfig_path}"
    fi
    return 0
  fi

  if [[ ! -s "${kubeconfig_path}" ]]; then
    write_empty_kubeconfig "${kubeconfig_path}"
    return 0
  fi

  raw_config="$(cat "${kubeconfig_path}" 2>/dev/null || true)"
  if [[ -n "${raw_config}" ]] && is_empty_null_kubeconfig "${raw_config}"; then
    write_empty_kubeconfig "${kubeconfig_path}"
    return 0
  fi

  if ! kubeconfig_parses "${kubeconfig_path}"; then
    echo "WARN kubectl cannot read kubeconfig ${kubeconfig_path}; it was left as it is" >&2
    return 0
  fi
  if kubeconfig_is_usable "${kubeconfig_path}"; then
    return 0
  fi

  backup_invalid_kubeconfig "${kubeconfig_path}" "${create_if_missing}"
}

count_contexts() {
  local kubeconfig_path="$1"

  ensure_valid_kubeconfig "${kubeconfig_path}" 1
  list_context_refs "${kubeconfig_path}" | sed '/^[[:space:]]*$/d' | wc -l | tr -d ' '
}

prepare_reset_kubeconfig() {
  local kubeconfig_path="$1"
  local raw_config=""
  local repo_owned_context=""
  local confirm=""

  if [[ ! -e "${kubeconfig_path}" ]]; then
    return 0
  fi

  if [[ ! -s "${kubeconfig_path}" ]]; then
    rm -f "${kubeconfig_path}"
    return 0
  fi

  raw_config="$(cat "${kubeconfig_path}" 2>/dev/null || true)"
  if [[ -n "${raw_config}" ]] && is_empty_null_kubeconfig "${raw_config}"; then
    rm -f "${kubeconfig_path}"
    return 0
  fi

  require_working_kubectl "${kubeconfig_path}"
  if kubeconfig_is_usable "${kubeconfig_path}"; then
    return 0
  fi

  # Whose credentials are in a file that cannot be read is not known either.
  if ! kubeconfig_parses "${kubeconfig_path}"; then
    echo "WARN kubectl cannot read kubeconfig ${kubeconfig_path}; it was left as it is" >&2
    return 0
  fi

  repo_owned_context="$(find_repo_owned_singleton_context "${kubeconfig_path}" || true)"
  if [[ -n "${repo_owned_context}" ]]; then
    if [[ "${KUBECONFIG_RESET_AUTO_APPROVE:-0}" == "1" ]]; then
      rm -f "${kubeconfig_path}"
      echo "WARN kubeconfig ${kubeconfig_path} was invalid and only contained repo-owned context ${repo_owned_context}; deleted it instead of backing it up" >&2
      return 0
    fi

    if [[ -t 0 ]]; then
      printf 'WARN kubeconfig %s is invalid and only contains repo-owned context %s. Delete it instead of backing it up? [y/N] ' "${kubeconfig_path}" "${repo_owned_context}" >&2
      read -r confirm || true
      if [[ "${confirm}" == "y" || "${confirm}" == "Y" ]]; then
        rm -f "${kubeconfig_path}"
        echo "OK   Deleted stale kubeconfig ${kubeconfig_path}" >&2
        return 0
      fi
    fi
  fi

  backup_invalid_kubeconfig "${kubeconfig_path}" 0
}

extract_context_kubeconfig() {
  local source_kubeconfig="$1"
  local target_context="$2"
  local output_kubeconfig="$3"

  if [[ -n "${target_context}" ]]; then
    KUBECONFIG="${source_kubeconfig}" kubectl config view --raw --minify --context "${target_context}" >"${output_kubeconfig}"
  else
    cat "${source_kubeconfig}" >"${output_kubeconfig}"
  fi

  chmod 600 "${output_kubeconfig}"
}

normalize_repo_context_refs() {
  local kubeconfig_path="$1"
  local target_context="$2"
  local resolved_context=""
  local resolved_cluster=""
  local resolved_user=""
  local new_cluster=""
  local new_user=""
  local tmp_file=""

  [[ -n "${target_context}" ]] || return 0
  is_repo_owned_context "${target_context}" || return 0

  resolved_context="$(awk -F '\t' -v ctx="${target_context}" '$1 == ctx {print; exit}' <<<"$(list_context_refs "${kubeconfig_path}")")"
  [[ -n "${resolved_context}" ]] || return 0
  IFS=$'\t' read -r _ resolved_cluster resolved_user <<<"${resolved_context}"

  new_cluster="${resolved_cluster}"
  new_user="${resolved_user}"
  if [[ "${resolved_cluster}" == "default" ]]; then
    new_cluster="${target_context}-cluster"
  fi
  if [[ "${resolved_user}" == "default" ]]; then
    new_user="${target_context}-user"
  fi

  if [[ "${new_cluster}" == "${resolved_cluster}" && "${new_user}" == "${resolved_user}" ]]; then
    return 0
  fi

  # Beside the working copy, so it goes when that does.
  tmp_file="${kubeconfig_path}.normalized"
  awk \
    -v old_cluster="${resolved_cluster}" \
    -v new_cluster="${new_cluster}" \
    -v old_user="${resolved_user}" \
    -v new_user="${new_user}" '
    /^clusters:$/ { section = "clusters"; print; next }
    /^contexts:$/ { section = "contexts"; print; next }
    /^users:$/ { section = "users"; print; next }
    {
      line = $0
      trimmed = $0
      sub(/^[[:space:]]+/, "", trimmed)

      if (section == "clusters" && trimmed == "name: " old_cluster) {
        match(line, /^[[:space:]]*/)
        line = substr(line, RSTART, RLENGTH) "name: " new_cluster
      } else if (section == "contexts" && trimmed == "cluster: " old_cluster) {
        match(line, /^[[:space:]]*/)
        line = substr(line, RSTART, RLENGTH) "cluster: " new_cluster
      } else if (section == "contexts" && trimmed == "user: " old_user) {
        match(line, /^[[:space:]]*/)
        line = substr(line, RSTART, RLENGTH) "user: " new_user
      } else if (section == "users" && trimmed == "- name: " old_user) {
        match(line, /^[[:space:]]*/)
        line = substr(line, RSTART, RLENGTH) "- name: " new_user
      }

      print line
    }' "${kubeconfig_path}" >"${tmp_file}"
  chmod 600 "${tmp_file}"
  mv "${tmp_file}" "${kubeconfig_path}"
}

# Follow links, so that writing the result keeps a linked kubeconfig a link.
resolve_link() {
  local path="$1" target=""

  while [[ -L "${path}" ]]; do
    target="$(readlink "${path}")"
    [[ "${target}" == /* ]] || target="$(dirname "${path}")/${target}"
    path="${target}"
  done
  printf '%s\n' "${path}"
}

merge_kubeconfig() {
  local source_kubeconfig="$1"
  local target_kubeconfig="$2"
  local target_context="${3:-}"
  local source_for_merge=""
  local target_for_merge=""
  local tmp_file=""
  local work_dir=""

  ensure_valid_kubeconfig "${source_kubeconfig}" 0
  [[ -f "${source_kubeconfig}" ]] || {
    echo "Source kubeconfig not found: ${source_kubeconfig}" >&2
    exit 1
  }

  ensure_valid_kubeconfig "${target_kubeconfig}" 1

  if [[ "${source_kubeconfig}" == "${target_kubeconfig}" ]]; then
    if [[ -n "${target_context}" ]]; then
      KUBECONFIG="${target_kubeconfig}" kubectl config use-context "${target_context}" >/dev/null 2>&1 || true
    fi
    return 0
  fi

  # The working copies hold credentials, so they go however this ends.
  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/kubeconfig-merge.XXXXXX")"
  # shellcheck disable=SC2064 # work_dir is local, so it is expanded now
  trap "rm -rf '${work_dir}'" EXIT
  source_for_merge="${work_dir}/source"
  target_for_merge="${work_dir}/target"
  tmp_file="${work_dir}/merged"

  extract_context_kubeconfig "${source_kubeconfig}" "${target_context}" "${source_for_merge}"
  normalize_repo_context_refs "${source_for_merge}" "${target_context}"

  cp "${target_kubeconfig}" "${target_for_merge}"
  chmod 600 "${target_for_merge}"
  if [[ -n "${target_context}" ]]; then
    delete_context "${target_for_merge}" "${target_context}" "${target_context}" "${target_context}" 0
  fi

  KUBECONFIG="${target_for_merge}:${source_for_merge}" kubectl config view --flatten >"${tmp_file}"
  chmod 600 "${tmp_file}"

  if [[ -n "${target_context}" ]]; then
    KUBECONFIG="${tmp_file}" kubectl config use-context "${target_context}" >/dev/null 2>&1 || true
  fi

  mv "${tmp_file}" "$(resolve_link "${target_kubeconfig}")"
  rm -rf "${work_dir}"
  trap - EXIT
}

# Delete the named cluster or user entries that no remaining context refers to.
# column is where list_context_refs puts that kind: 2 for clusters, 3 for users.
delete_unreferenced() {
  local kubeconfig_path="$1" kind="$2" column="$3"
  local entry="" refs=""
  shift 3

  refs="$(list_context_refs "${kubeconfig_path}" | cut -f"${column}")"
  for entry in "$@"; do
    [[ -n "${entry}" ]] || continue
    grep -Fqx -- "${entry}" <<<"${refs}" ||
      KUBECONFIG="${kubeconfig_path}" kubectl config "delete-${kind}" "${entry}" >/dev/null 2>&1 || true
  done
}

delete_context() {
  local kubeconfig_path="$1"
  local context_name="$2"
  local cluster_name="${3:-${context_name}}"
  local user_name="${4:-${context_name}}"
  local delete_file_if_empty="${5:-0}"
  local resolved_cluster="" resolved_user=""

  [[ -e "${kubeconfig_path}" ]] || return 0
  ensure_valid_kubeconfig "${kubeconfig_path}" 1
  kubeconfig_parses "${kubeconfig_path}" || return 0

  IFS=$'\037' read -r resolved_cluster resolved_user < <(
    list_context_refs "${kubeconfig_path}" |
      awk -F '\t' -v ctx="${context_name}" '$1 == ctx { print $2 "\037" $3; exit }'
  ) || true

  if [[ "$(get_current_context "${kubeconfig_path}")" == "${context_name}" ]]; then
    KUBECONFIG="${kubeconfig_path}" kubectl config unset current-context >/dev/null 2>&1 || true
  fi
  if command -v kubectx >/dev/null 2>&1 && [[ "${kubeconfig_path}" == "${HOME}/.kube/config" ]]; then
    KUBECONFIG="${kubeconfig_path}" kubectx -d "${context_name}" >/dev/null 2>&1 || true
  fi
  KUBECONFIG="${kubeconfig_path}" kubectl config delete-context "${context_name}" >/dev/null 2>&1 || true

  delete_unreferenced "${kubeconfig_path}" cluster 2 "${resolved_cluster}" "${cluster_name}"
  delete_unreferenced "${kubeconfig_path}" user 3 "${resolved_user}" "${user_name}"

  # Clusters and users without a context are still somebody's.
  if [[ "${delete_file_if_empty}" == "1" && "$(count_contexts "${kubeconfig_path}")" == "0" &&
    "$(count_named_entries "${kubeconfig_path}" clusters)" == "0" &&
    "$(count_named_entries "${kubeconfig_path}" users)" == "0" ]]; then
    rm -f "${kubeconfig_path}"
  fi
}

usage() {
  cat <<EOF
Usage:
  manage-kubeconfig.sh --action ensure-valid --kubeconfig PATH [--dry-run] [--execute]
  manage-kubeconfig.sh --action prepare-for-reset --kubeconfig PATH [--dry-run] [--execute]
  manage-kubeconfig.sh --action count-contexts --kubeconfig PATH [--dry-run] [--execute]
  manage-kubeconfig.sh --action lint [--dry-run] [--execute]
  manage-kubeconfig.sh --action merge --source-kubeconfig PATH --target-kubeconfig PATH [--context NAME] [--dry-run] [--execute]
  manage-kubeconfig.sh --action delete-context --kubeconfig PATH --context NAME [--cluster NAME] [--user NAME] [--delete-file-if-empty] [--dry-run] [--execute]

Legacy positional forms remain supported:
  manage-kubeconfig.sh ensure-valid <kubeconfig>
  manage-kubeconfig.sh prepare-for-reset <kubeconfig>
  manage-kubeconfig.sh count-contexts <kubeconfig>
  manage-kubeconfig.sh lint
  manage-kubeconfig.sh merge <source-kubeconfig> <target-kubeconfig> [context]
  manage-kubeconfig.sh delete-context <kubeconfig> <context> [cluster] [user] [delete_file_if_empty]

$(shell_cli_standard_options)
EOF
}

print_dry_run_preview() {
  local preview_command="${command:-}"
  local preview_kubeconfig=""
  local preview_source=""
  local preview_target=""
  local preview_context=""

  case "${preview_command}" in
    ensure-valid)
      preview_kubeconfig="${kubeconfig_path:-${positional[0]:-<unspecified>}}"
      shell_cli_print_dry_run_summary "would ensure kubeconfig ${preview_kubeconfig} is valid"
      ;;
    prepare-for-reset)
      preview_kubeconfig="${kubeconfig_path:-${positional[0]:-<unspecified>}}"
      shell_cli_print_dry_run_summary "would prepare kubeconfig ${preview_kubeconfig} for reset"
      ;;
    count-contexts)
      preview_kubeconfig="${kubeconfig_path:-${positional[0]:-<unspecified>}}"
      shell_cli_print_dry_run_summary "would count contexts in kubeconfig ${preview_kubeconfig}"
      ;;
    lint)
      shell_cli_print_dry_run_summary "would lint kubeconfig tooling state with kubie if available"
      ;;
    merge)
      preview_source="${source_kubeconfig:-${positional[0]:-<unspecified>}}"
      preview_target="${target_kubeconfig:-${positional[1]:-<unspecified>}}"
      preview_context="${context_name:-${positional[2]:-}}"
      shell_cli_print_dry_run_summary "would merge ${preview_source} into ${preview_target}${preview_context:+ for context ${preview_context}}"
      ;;
    delete-context)
      preview_kubeconfig="${kubeconfig_path:-${positional[0]:-<unspecified>}}"
      preview_context="${context_name:-${positional[1]:-<unspecified>}}"
      shell_cli_print_dry_run_summary "would delete context ${preview_context} from ${preview_kubeconfig}"
      ;;
    *)
      shell_cli_print_dry_run_summary "would manage kubeconfig state"
      ;;
  esac
}

lint_with_kubie() {
  if ! command -v kubie >/dev/null 2>&1; then
    return 0
  fi

  kubie lint
}

usage_error() {
  usage >&2
  exit 1
}

# Fills the variables main declares: each value option is named after its own.
parse_arguments() {
  local option=""

  while [[ $# -gt 0 ]]; do
    if shell_cli_handle_standard_flag usage "$1"; then
      shift
      continue
    fi

    case "$1" in
      --action|--kubeconfig|--source-kubeconfig|--target-kubeconfig|--context|--cluster|--user)
        [[ $# -ge 2 ]] || {
          shell_cli_missing_value "$(shell_cli_script_name)" "$1"
          exit 1
        }
        option="${1#--}"
        printf -v "${option//-/_}" '%s' "$2"
        shift
        ;;
      --delete-file-if-empty) delete_file_if_empty="1" ;;
      --keep-file-if-empty) delete_file_if_empty="0" ;;
      --)
        shift
        positional+=("$@")
        return 0
        ;;
      -*)
        shell_cli_unknown_flag "$(shell_cli_script_name)" "$1"
        exit 1
        ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
}

require_positional_count() {
  [[ "${#positional[@]}" -ge "$1" && "${#positional[@]}" -le "$2" ]] || usage_error
}

# One kubeconfig, from --kubeconfig or as the only positional argument.
take_kubeconfig() {
  if [[ -n "${kubeconfig}" ]]; then
    require_positional_count 0 0
  else
    require_positional_count 1 1
    kubeconfig="${positional[0]}"
  fi
}

run_merge() {
  if [[ -n "${source_kubeconfig}" ]]; then
    [[ -n "${target_kubeconfig}" ]] || usage_error
    require_positional_count 0 0
  else
    require_positional_count 2 3
    source_kubeconfig="${positional[0]}"
    target_kubeconfig="${positional[1]}"
    context="${positional[2]:-}"
  fi
  merge_kubeconfig "${source_kubeconfig}" "${target_kubeconfig}" "${context}"
}

run_delete_context() {
  if [[ -n "${kubeconfig}" ]]; then
    [[ -n "${context}" ]] || usage_error
    require_positional_count 0 0
  else
    require_positional_count 2 5
    kubeconfig="${positional[0]}"
    context="${positional[1]}"
    cluster="${positional[2]:-}"
    user="${positional[3]:-}"
    delete_file_if_empty="${positional[4]:-0}"
  fi
  delete_context "${kubeconfig}" "${context}" "${cluster}" "${user}" "${delete_file_if_empty}"
}

run_action() {
  case "$1" in
    ensure-valid)
      take_kubeconfig
      ensure_valid_kubeconfig "${kubeconfig}" 1
      ;;
    prepare-for-reset)
      take_kubeconfig
      prepare_reset_kubeconfig "${kubeconfig}"
      ;;
    count-contexts)
      take_kubeconfig
      count_contexts "${kubeconfig}"
      ;;
    lint)
      require_positional_count 0 0
      lint_with_kubie
      ;;
    merge) run_merge ;;
    delete-context) run_delete_context ;;
    *) usage_error ;;
  esac
}

main() {
  local action="" kubeconfig="" source_kubeconfig="" target_kubeconfig=""
  local context="" cluster="" user="" delete_file_if_empty="0"
  local positional=()

  shell_cli_init_standard_flags
  parse_arguments "$@"

  # The older form, `manage-kubeconfig.sh merge A B`, runs without --execute.
  if [[ -z "${action}" && "${#positional[@]}" -gt 0 ]]; then
    action="${positional[0]}"
    positional=("${positional[@]:1}")
    if [[ "${SHELL_CLI_DRY_RUN}" -ne 1 ]]; then
      # shellcheck disable=SC2034 # read by scripts/lib/shell-cli.sh after this assignment
      SHELL_CLI_EXECUTE=1
    fi
  fi

  shell_cli_maybe_execute_or_preview usage print_dry_run_preview
  run_action "${action}"
}

main "$@"
