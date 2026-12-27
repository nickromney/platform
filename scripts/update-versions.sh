#!/usr/bin/env bash
# shellcheck disable=SC2329
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/toolchain-pins.sh"

MODE="report"
APPLY=0
ONLY="tools,devcontainer,charts,packages,providers,images"

TOOLCHAIN_VERSIONS_FILE="${TOOLCHAIN_VERSIONS_FILE:-${REPO_ROOT}/.devcontainer/toolchain-versions.sh}"
TOOLCHAIN_SOURCES_FILE="${TOOLCHAIN_SOURCES_FILE:-${REPO_ROOT}/.devcontainer/toolchain-sources.tsv}"
DEVCONTAINER_DOCKERFILE="${DEVCONTAINER_DOCKERFILE:-${REPO_ROOT}/.devcontainer/Dockerfile}"
DEVCONTAINER_CONFIG="${DEVCONTAINER_CONFIG:-${REPO_ROOT}/.devcontainer/devcontainer.json}"
UPDATE_VERSIONS_GITHUB_API_BASE="${UPDATE_VERSIONS_GITHUB_API_BASE:-https://api.github.com}"
UPDATE_VERSIONS_MCR_API_BASE="${UPDATE_VERSIONS_MCR_API_BASE:-https://mcr.microsoft.com}"
UPDATE_VERSIONS_MIN_RELEASE_AGE_SECONDS="${UPDATE_VERSIONS_MIN_RELEASE_AGE_SECONDS:-604800}"
UPDATE_VERSIONS_ALLOW_UNKNOWN_COOLDOWN="${UPDATE_VERSIONS_ALLOW_UNKNOWN_COOLDOWN:-0}"
MISE_CONFIG_FILE="${MISE_CONFIG_FILE:-${REPO_ROOT}/mise.toml}"
PRELOAD_IMAGE_LISTS="${PRELOAD_IMAGE_LISTS:-${REPO_ROOT}/kubernetes/kind/preload-images.txt ${REPO_ROOT}/kubernetes/lima/preload-images.txt ${REPO_ROOT}/kubernetes/docker-desktop/preload-images.txt}"
UPDATE_VERSIONS_MISE_CMD="${UPDATE_VERSIONS_MISE_CMD:-mise}"
UPDATE_VERSIONS_CHECKSUMS_CMD="${UPDATE_VERSIONS_CHECKSUMS_CMD:-${REPO_ROOT}/.devcontainer/refresh-toolchain-checksums.sh --execute}"
UPDATE_VERSIONS_VERIFY_MISE_INSTALL="${UPDATE_VERSIONS_VERIFY_MISE_INSTALL:-1}"

COMPONENT_REPORT_FILE=""
PROVIDER_REPORT_FILE=""
ERRORS=0

usage() {
  cat <<EOF
$(shell_cli_usage_line " [--dry-run] [--execute] [--apply] [--only tools,devcontainer,charts,packages,providers,images]")

Reports and optionally applies eligible dependency updates across the platform
version domains.

Options:
  --apply      With --execute, apply eligible updates per domain, then rerun
               the existing version audits.
  --only LIST  Comma-separated domain filter. Domains: tools, devcontainer,
               charts, packages, providers, images.

Environment:
  GITHUB_TOKEN / GH_TOKEN  Optional GitHub API token for release lookups;
                           falls back to 'gh auth token', then anonymous
                           requests (60/hour rate limit).
  UPDATE_VERSIONS_VERIFY_MISE_INSTALL
                           Default 1. Before bumping a tool that mise.toml
                           also pins, install that version with mise in a
                           throwaway data dir (which runs mise's checksum and
                           signature checks); skip the bump if it fails, and
                           keep mise.toml in step when it passes. Set 0 to
                           skip the install check.

$(shell_cli_standard_options)
EOF
}

shell_cli_init_standard_flags
while [[ $# -gt 0 ]]; do
  if shell_cli_handle_standard_flag usage "$1"; then
    shift
    continue
  fi

  case "$1" in
    --apply)
      APPLY=1
      shift
      ;;
    --only)
      [[ $# -ge 2 ]] || {
        shell_cli_missing_value "$(shell_cli_script_name)" "--only"
        exit 1
      }
      ONLY="$2"
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      shell_cli_unknown_flag "$(shell_cli_script_name)" "$1"
      exit 1
      ;;
    *)
      shell_cli_unexpected_arg "$(shell_cli_script_name)" "$1"
      exit 1
      ;;
  esac
done

if [[ $# -gt 0 ]]; then
  shell_cli_unexpected_arg "$(shell_cli_script_name)" "$1"
  exit 1
fi

if [[ "${SHELL_CLI_DRY_RUN}" -eq 1 ]]; then
  usage
  shell_cli_print_dry_run_summary "would report available version updates across domains (${ONLY})"
  exit 0
fi

shell_cli_maybe_execute_or_preview_summary usage \
  "would report available version updates across domains (${ONLY})"

if [[ "${APPLY}" -eq 1 ]]; then
  MODE="apply"
fi

contains_domain() {
  local needle="$1"
  case ",${ONLY}," in
    *",${needle},"*) return 0 ;;
    *) return 1 ;;
  esac
}

validate_domains() {
  local item rest="${ONLY}"
  while [[ -n "${rest}" ]]; do
    item="${rest%%,*}"
    if [[ "${rest}" == "${item}" ]]; then
      rest=""
    else
      rest="${rest#*,}"
    fi
    case "${item}" in
      tools|devcontainer|charts|packages|providers|images) ;;
      *)
        printf 'update-versions.sh: unknown domain in --only: %s\n' "${item}" >&2
        exit 1
        ;;
    esac
  done
}

require() {
  local bin="$1"
  command -v "${bin}" >/dev/null 2>&1 || {
    printf '%s not found in PATH\n' "${bin}" >&2
    return 1
  }
}

run_shell_command() {
  local command_text="$1"
  /bin/bash -lc "${command_text}"
}

component_report_cmd() {
  if [[ -n "${UPDATE_VERSIONS_COMPONENT_REPORT_CMD:-}" ]]; then
    printf '%s\n' "${UPDATE_VERSIONS_COMPONENT_REPORT_CMD}"
    return 0
  fi

  printf '%s\n' \
    "CHECK_VERSION_FORMAT=json CHECK_VERSION_CI_MODE=1 '${REPO_ROOT}/terraform/kubernetes/scripts/check-component-version.sh' --execute --ci"
}

provider_report_cmd() {
  if [[ -n "${UPDATE_VERSIONS_PROVIDER_REPORT_CMD:-}" ]]; then
    printf '%s\n' "${UPDATE_VERSIONS_PROVIDER_REPORT_CMD}"
    return 0
  fi

  printf '%s\n' \
    "CHECK_VERSION_FORMAT=json '${REPO_ROOT}/terraform/kubernetes/scripts/check-provider-version.sh' --execute"
}

ensure_component_report() {
  if [[ -n "${COMPONENT_REPORT_FILE}" ]]; then
    return 0
  fi

  COMPONENT_REPORT_FILE="$(mktemp "${TMPDIR:-/tmp}/update-versions-components.XXXXXX")"
  if ! run_shell_command "$(component_report_cmd)" >"${COMPONENT_REPORT_FILE}"; then
    printf 'ERROR components: failed to collect check-component-version JSON report\n' >&2
    return 1
  fi
}

ensure_provider_report() {
  if [[ -n "${PROVIDER_REPORT_FILE}" ]]; then
    return 0
  fi

  PROVIDER_REPORT_FILE="$(mktemp "${TMPDIR:-/tmp}/update-versions-providers.XXXXXX")"
  if ! run_shell_command "$(provider_report_cmd)" >"${PROVIDER_REPORT_FILE}"; then
    printf 'ERROR providers: failed to collect check-provider-version JSON report\n' >&2
    return 1
  fi
}

print_section() {
  printf '\n== %s ==\n' "$1"
}

GITHUB_API_TOKEN_RESOLVED=0
GITHUB_API_TOKEN_VALUE=""

github_api_token() {
  if [[ "${GITHUB_API_TOKEN_RESOLVED}" -eq 0 ]]; then
    GITHUB_API_TOKEN_VALUE="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
    if [[ -z "${GITHUB_API_TOKEN_VALUE}" ]] && command -v gh >/dev/null 2>&1; then
      GITHUB_API_TOKEN_VALUE="$(gh auth token 2>/dev/null || true)"
    fi
    GITHUB_API_TOKEN_RESOLVED=1
  fi
  printf '%s' "${GITHUB_API_TOKEN_VALUE}"
}

http_get() {
  local url="$1"
  local token
  local -a auth_args=()
  # Only ever send the GitHub token to the GitHub API host, not MCR or
  # other registries this function may be pointed at.
  if [[ "${url}" == "${UPDATE_VERSIONS_GITHUB_API_BASE%/}"/* ]]; then
    token="$(github_api_token)"
    if [[ -n "${token}" ]]; then
      auth_args=(-H "Authorization: Bearer ${token}")
    fi
  fi
  curl -fsSL \
    -H "Accept: application/vnd.github+json" \
    -H "User-Agent: platform-check-version" \
    ${auth_args[@]+"${auth_args[@]}"} \
    "${url}" </dev/null
}

epoch_from_iso() {
  local value="$1"
  # Normalise both "2026-07-29T18:24:33.123Z" and "2026-07-29T18:24:33Z" to a
  # single trailing Z. Dropping the existing Z first matters: GitHub timestamps
  # carry no fractional part, so "${value%%.*}Z" alone appended a second Z and
  # produced "...:33ZZ", which no date implementation parses. That silently
  # turned every cooldown evaluation into cooldown_unknown, permanently
  # blocking tool bumps.
  value="${value%Z}"
  value="${value%%.*}Z"
  date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "${value}" '+%s' 2>/dev/null ||
    date -u -d "${value}" '+%s' 2>/dev/null ||
    return 1
}

date_from_epoch() {
  local epoch="$1"
  date -u -r "${epoch}" '+%Y-%m-%d' 2>/dev/null ||
    date -u -d "@${epoch}" '+%Y-%m-%d' 2>/dev/null ||
    return 1
}

github_latest_release() {
  local repo="$1"
  http_get "${UPDATE_VERSIONS_GITHUB_API_BASE%/}/repos/${repo}/releases/latest" |
    jq -r '[.tag_name // "", .published_at // ""] | @tsv'
}

# The newest published release that has already cleared the cooldown window.
# "Latest eligible" has to mean exactly that: picking the newest release and
# then testing its age blocks the whole tool whenever the very newest build is
# days old, even when an older release is past the window and safe to take.
# An optional third argument keeps only versions that start with it.
github_latest_eligible_release() {
  local repo="$1"
  local cutoff_epoch="$2"
  local version_prefix="${3:-}"

  http_get "${UPDATE_VERSIONS_GITHUB_API_BASE%/}/repos/${repo}/releases?per_page=50" |
    jq -r --argjson cutoff "${cutoff_epoch}" --arg prefix "${version_prefix}" '
      [ .[]
        | select((.prerelease // false) == false)
        | select((.draft // false) == false)
        | select((.tag_name // "") | ltrimstr("v") | startswith($prefix))
        | select((.published_at // "") != "")
        | select((.published_at | fromdateiso8601) <= $cutoff)
      ]
      | (first // {})
      | [(.tag_name // ""), (.published_at // "")]
      | @tsv'
}

status_for_latest() {
  local current="$1"
  local latest="$2"
  local published_at="$3"
  local published_epoch eligible_epoch eligible_date now_epoch

  if [[ -z "${latest}" ]]; then
    printf 'unknown\t\n'
    return 0
  fi

  if [[ "${current}" == "${latest}" ]]; then
    printf 'current\t\n'
    return 0
  fi

  if [[ -z "${published_at}" ]]; then
    printf 'cooldown_unknown\tunknown\n'
    return 0
  fi

  published_epoch="$(epoch_from_iso "${published_at}" 2>/dev/null || true)"
  if [[ -z "${published_epoch}" ]]; then
    printf 'cooldown_unknown\tunknown\n'
    return 0
  fi

  eligible_epoch="$((published_epoch + UPDATE_VERSIONS_MIN_RELEASE_AGE_SECONDS))"
  eligible_date="$(date_from_epoch "${eligible_epoch}" 2>/dev/null || printf 'unknown')"
  now_epoch="$(date -u '+%s')"

  if [[ "${eligible_epoch}" -gt "${now_epoch}" ]]; then
    printf 'cooldown_active\t%s\n' "${eligible_date}"
  else
    printf 'update_available\t%s\n' "${eligible_date}"
  fi
}

# Upstream release tags do not always match the pin style consumed by the
# devcontainer scripts (e.g. OpenTofu tags are v-prefixed while the
# OPENTOFU_VERSION pin must stay bare for the official installer). Preserve the
# existing pin's leading-v style when reporting and applying the new version.
normalize_tag_to_pin_style() {
  local current="$1"
  local latest="$2"

  if [[ "${current}" == v[0-9]* && "${latest}" == [0-9]* ]]; then
    printf 'v%s\n' "${latest}"
  elif [[ "${current}" == [0-9]* && "${latest}" == v[0-9]* ]]; then
    printf '%s\n' "${latest#v}"
  else
    printf '%s\n' "${latest}"
  fi
}

tool_resolved_row() {
  local tool="$1"
  local source="$2"
  local pin="$3"
  local current latest published_at status eligible_date repo release_row

  current="$(toolchain_pin_value "${pin}")"
  if [[ -z "${current}" ]]; then
    printf '%s\t%s\t%s\t%s\t%s\n' "${tool}" "unknown" "" "pin_not_found" ""
    return 0
  fi

  case "${source}" in
    github:* | github-same-major:*)
      repo="${source#*:}"
      local newest_tag newest_at cutoff_epoch eligible_row version_prefix=""
      cutoff_epoch="$(( $(date -u '+%s') - UPDATE_VERSIONS_MIN_RELEASE_AGE_SECONDS ))"

      # Node publishes several supported majors side by side, so its newest
      # release is usually from a line this repo is not on.
      if [[ "${source}" == github-same-major:* ]]; then
        version_prefix="${current#v}"
        version_prefix="${version_prefix%%.*}."
      fi

      eligible_row="$(github_latest_eligible_release "${repo}" "${cutoff_epoch}" "${version_prefix}" 2>/dev/null || true)"
      IFS=$'\t' read -r latest published_at <<< "${eligible_row}"
      if [[ -n "${latest}" ]]; then
        latest="$(normalize_tag_to_pin_style "${current}" "${latest}")"
      fi

      if [[ -n "${latest}" && "${latest}" != "${current}" ]]; then
        # Already past the window, so report it as takeable.
        IFS=$'\t' read -r status eligible_date <<< "$(status_for_latest "${current}" "${latest}" "${published_at}")"
        printf '%s\t%s\t%s\t%s\t%s\n' "${tool}" "${current}" "${latest}" "${status}" "${eligible_date}"
        return 0
      fi

      # Nothing eligible beyond the current pin. Fall back to the newest
      # release so a still-cooling version is reported with its eligible date
      # rather than silently looking "current".
      if [[ -n "${version_prefix}" ]]; then
        release_row="$(github_latest_eligible_release "${repo}" "$(date -u '+%s')" "${version_prefix}" 2>/dev/null || true)"
      else
        release_row="$(github_latest_release "${repo}" 2>/dev/null || true)"
      fi
      IFS=$'\t' read -r newest_tag newest_at <<< "${release_row}"
      if [[ -n "${newest_tag}" ]]; then
        newest_tag="$(normalize_tag_to_pin_style "${current}" "${newest_tag}")"
      fi
      IFS=$'\t' read -r status eligible_date <<< "$(status_for_latest "${current}" "${newest_tag}" "${newest_at}")"
      printf '%s\t%s\t%s\t%s\t%s\n' "${tool}" "${current}" "${newest_tag}" "${status}" "${eligible_date}"
      ;;
    audit-only)
      printf '%s\t%s\t%s\t%s\t%s\n' "${tool}" "${current}" "" "audit-only" ""
      ;;
    *)
      printf '%s\t%s\t%s\t%s\t%s\n' "${tool}" "${current}" "" "unknown_source" ""
      ;;
  esac
}

tool_rows() {
  if [[ -n "${UPDATE_VERSIONS_TOOL_REPORT_TSV:-}" ]]; then
    printf '%s\n' "${UPDATE_VERSIONS_TOOL_REPORT_TSV}"
    return 0
  fi

  require curl || return 1
  require jq || return 1
  require awk || return 1

  while IFS=$'\t' read -r tool source pin; do
    [[ -n "${tool}" && "${tool}" != \#* ]] || continue
    tool_resolved_row "${tool}" "${source}" "${pin}"
  done < "${TOOLCHAIN_SOURCES_FILE}"
}

# LC_ALL=C on the perl rewrites below is deliberate. These are byte-level pin
# substitutions where locale carries no meaning, but perl warns loudly on any
# host whose configured locale is not installed (common on a fresh Arch box).
# Those warnings land on stderr mid-report and corrupt machine-readable output.
update_toolchain_pin() {
  local pin="$1"
  local latest="$2"
  local tool_name

  case "${pin}" in
    ARKADE:*)
      tool_name="${pin#ARKADE:}"
      TOOL_NAME="${tool_name}" LATEST_VERSION="${latest}" LC_ALL=C perl -0pi -e \
        's/^(\s*"\Q$ENV{TOOL_NAME}\E=)[^"]+(")/$1$ENV{LATEST_VERSION}$2/m' \
        "${TOOLCHAIN_VERSIONS_FILE}"
      ;;
    IMAGE:*)
      update_image_pin "${pin#IMAGE:}" "$(toolchain_pin_value "${pin}")" "${latest}"
      ;;
    *)
      PIN_NAME="${pin}" LATEST_VERSION="${latest}" LC_ALL=C perl -0pi -e \
        's/^(\Q$ENV{PIN_NAME}\E="\$\{\Q$ENV{PIN_NAME}\E:-)[^"]+(\}")/$1$ENV{LATEST_VERSION}$2/m' \
        "${TOOLCHAIN_VERSIONS_FILE}"
      if [[ "${pin}" == DEVCONTAINER_NODE_VERSION ]]; then
        update_node_feature_version "${latest}"
      fi
      ;;
  esac
}

# The preload lists name the same image, and the images domain refreshes the
# digest locks from them.
update_image_pin() {
  local image="$1"
  local current="$2"
  local latest="$3"
  local -a preload_lists=()

  read -r -a preload_lists <<< "${PRELOAD_IMAGE_LISTS}"
  IMAGE_NAME="${image}" CURRENT_TAG="${current}" LATEST_VERSION="${latest}" LC_ALL=C perl -pi -e \
    's/\Q$ENV{IMAGE_NAME}:$ENV{CURRENT_TAG}\E(?=\s|$)/$ENV{IMAGE_NAME}:$ENV{LATEST_VERSION}/g' \
    "${DEVCONTAINER_DOCKERFILE}" ${preload_lists[@]+"${preload_lists[@]}"}
}

# devcontainer.json is static JSON, so it repeats the Node version that
# toolchain-versions.sh pins.
update_node_feature_version() {
  LATEST_VERSION="$1" LC_ALL=C perl -0pi -e \
    's{("ghcr\.io/devcontainers/features/node:[^"]*"\s*:\s*\{[^{}]*?"version"\s*:\s*")[^"]*}{$1$ENV{LATEST_VERSION}}' \
    "${DEVCONTAINER_CONFIG}"
}

# Prints the version mise.toml's [tools] table pins for a tool, or fails when
# it pins none. Tool names in toolchain-sources.tsv match mise.toml keys.
mise_toml_pin() {
  local tool="$1"

  [[ -f "${MISE_CONFIG_FILE}" ]] || return 1
  awk -v want="${tool}" '
    /^[[:space:]]*\[/ { in_tools = ($0 ~ /^[[:space:]]*\[tools\][[:space:]]*$/); next }
    !in_tools || /^[[:space:]]*#/ || $0 !~ /=/ { next }
    {
      name = $0; sub(/=.*/, "", name); gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
      if (name != want) { next }
      value = $0; sub(/^[^=]*=/, "", value); gsub(/^[[:space:]]*"|"[[:space:]]*$/, "", value)
      print value; found = 1; exit
    }
    END { exit found ? 0 : 1 }
  ' "${MISE_CONFIG_FILE}"
}

update_mise_toml_pin() {
  local tool="$1"
  local version="$2"

  TOOL_NAME="${tool}" LATEST_VERSION="${version}" LC_ALL=C perl -0pi -e \
    's/(\[tools\][^\[]*?^\s*\Q$ENV{TOOL_NAME}\E\s*=\s*")[^"]*(")/$1$ENV{LATEST_VERSION}$2/ms' \
    "${MISE_CONFIG_FILE}"
}

# Installs tool@version with mise into throwaway directories so the download,
# checksum and signature checks run for real instead of hitting a cached
# install. Prints mise's last error line on failure.
verify_mise_install() {
  local tool="$1"
  local version="$2"
  local work_dir rc=0

  command -v "${UPDATE_VERSIONS_MISE_CMD}" >/dev/null 2>&1 || {
    printf '%s is not installed, so the install check cannot run\n' "${UPDATE_VERSIONS_MISE_CMD}"
    return 1
  }
  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/update-versions-mise.XXXXXX")"
  (
    cd "${work_dir}" &&
      MISE_DATA_DIR="${work_dir}/data" MISE_CACHE_DIR="${work_dir}/cache" MISE_STATE_DIR="${work_dir}/state" \
        "${UPDATE_VERSIONS_MISE_CMD}" install -y "${tool}@${version}" >"${work_dir}/install.log" 2>&1
  ) || rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    grep -m 1 -E 'ERROR|failed' "${work_dir}/install.log" || tail -n 1 "${work_dir}/install.log"
  fi
  rm -rf "${work_dir}"
  return "${rc}"
}

# Applies one tool bump. Tools that mise.toml also pins are installed with mise
# first; a failed install skips the bump and leaves both files untouched.
apply_tool_update() {
  local tool="$1"
  local pin="$2"
  local current="$3"
  local latest="$4"
  local note="$5"
  local mise_current mise_version reason

  if mise_current="$(mise_toml_pin "${tool}")"; then
    mise_version="${latest#v}"
    if [[ "${UPDATE_VERSIONS_VERIFY_MISE_INSTALL}" != "0" ]]; then
      if ! reason="$(verify_mise_install "${tool}" "${mise_version}")"; then
        printf 'Skipped tools: %s %s failed mise install verification: %s\n' "${tool}" "${latest}" "${reason:-unknown error}"
        return 1
      fi
    fi
    update_mise_toml_pin "${tool}" "${mise_version}"
    printf 'Updated mise.toml: %s %s -> %s\n' "${tool}" "${mise_current}" "${mise_version}"
  fi

  update_toolchain_pin "${pin}" "${latest}"
  printf 'Updated tools: %s %s -> %s%s\n' "${tool}" "${current}" "${latest}" "${note}"
}

apply_tools() {
  local tool source pin current latest status eligible_date applied=0 skipped=0 failed=0

  # Checked up front rather than at first use: update_toolchain_pin rewrites the
  # pin file in place, one pin per iteration, so discovering a missing perl
  # midway would leave the toolchain file partially rewritten.
  require perl || return 1

  while IFS=$'\t' read -r tool source pin; do
    [[ -n "${tool}" && "${tool}" != \#* ]] || continue
    current="$(toolchain_pin_value "${pin}")"
    [[ -n "${current}" ]] || continue
    IFS=$'\t' read -r _ _ latest status eligible_date <<< "$(tool_resolved_row "${tool}" "${source}" "${pin}")"
    case "${status}" in
      update_available)
        if apply_tool_update "${tool}" "${pin}" "${current}" "${latest}" ""; then
          applied=$((applied + 1))
        else
          failed=$((failed + 1))
        fi
        ;;
      cooldown_unknown)
        if [[ "${UPDATE_VERSIONS_ALLOW_UNKNOWN_COOLDOWN}" == "1" ]]; then
          if apply_tool_update "${tool}" "${pin}" "${current}" "${latest}" " (cooldown unknown allowed)"; then
            applied=$((applied + 1))
          else
            failed=$((failed + 1))
          fi
        else
          printf 'Skipped tools: %s latest %s has unknown cooldown; set UPDATE_VERSIONS_ALLOW_UNKNOWN_COOLDOWN=1 to apply\n' "${tool}" "${latest:-unknown}"
          skipped=$((skipped + 1))
        fi
        ;;
      cooldown_active)
        printf 'Skipped tools: %s latest %s is blocked by cooldown until %s\n' "${tool}" "${latest:-unknown}" "${eligible_date:-unknown}"
        skipped=$((skipped + 1))
        ;;
    esac
  done < "${TOOLCHAIN_SOURCES_FILE}"

  if [[ "${applied}" -eq 0 ]]; then
    printf 'No eligible toolchain pin updates applied.\n'
  fi
  if [[ "${skipped}" -gt 0 ]]; then
    printf 'Skipped %s toolchain update(s) because of cooldown policy.\n' "${skipped}"
  fi
  if [[ "${failed}" -gt 0 ]]; then
    printf 'Skipped %s toolchain update(s) that failed mise install verification.\n' "${failed}"
  fi
  # A moved pin has no recorded checksum yet, and the installers refuse it.
  if [[ "${applied}" -gt 0 ]]; then
    run_applier "toolchain checksums" "${UPDATE_VERSIONS_CHECKSUMS_CMD}" || return 1
  fi
}

report_tools() {
  print_section "tools"
  printf 'source: .devcontainer/toolchain-versions.sh; sources: .devcontainer/toolchain-sources.tsv\n'
  tool_rows | render_update_rows
  if [[ "${MODE}" == "apply" ]]; then
    if [[ -n "${UPDATE_VERSIONS_TOOLS_APPLY_CMD:-}" ]]; then
      run_applier "tools" "${UPDATE_VERSIONS_TOOLS_APPLY_CMD}"
    else
      apply_tools
    fi
  else
    printf 'Apply action: update eligible pins in .devcontainer/toolchain-versions.sh.\n'
  fi
}

parse_devcontainer_base_image() {
  sed -nE 's/^FROM[[:space:]]+([^[:space:]]+).*/\1/p' "${DEVCONTAINER_DOCKERFILE}" | head -n 1
}

latest_mcr_devcontainer_base_tag() {
  local current_tag="$1"
  local family_prefix="${current_tag%%[0-9]*}"

  http_get "${UPDATE_VERSIONS_MCR_API_BASE%/}/v2/devcontainers/base/tags/list" |
    jq -r --arg prefix "${family_prefix}" '
      .tags
      | map(select(startswith($prefix)))
      | map((capture("^(?<prefix>.*?)(?<major>[0-9]+)\\.(?<minor>[0-9]+)$")?) as $m | select($m != null) | {tag: ., major: ($m.major | tonumber), minor: ($m.minor | tonumber)})
      | sort_by(.major, .minor)
      | last.tag // ""
    '
}

devcontainer_digest_rows() {
  if [[ ! -f "${DEVCONTAINER_CONFIG}" ]]; then
    return 0
  fi

  jq -r '
    (.features // {})
    | keys[]
    | select(contains("@sha256:"))
    | [., "pinned digest", "", "audit-only", ""] | @tsv
  ' "${DEVCONTAINER_CONFIG}" 2>/dev/null || true
}

devcontainer_rows() {
  if [[ -n "${UPDATE_VERSIONS_DEVCONTAINER_REPORT_TSV:-}" ]]; then
    printf '%s\n' "${UPDATE_VERSIONS_DEVCONTAINER_REPORT_TSV}"
    return 0
  fi

  require curl || return 1
  require jq || return 1

  local image repo tag latest status
  image="$(parse_devcontainer_base_image)"
  repo="${image%:*}"
  tag="${image##*:}"
  latest="$(latest_mcr_devcontainer_base_tag "${tag}" 2>/dev/null || true)"

  if [[ -z "${image}" ]]; then
    printf 'devcontainer base\tunknown\t\tpin_not_found\t\n'
  elif [[ -z "${latest}" ]]; then
    printf 'devcontainer base\t%s\t\tunknown\t\n' "${image}"
  elif [[ "${tag}" == "${latest}" ]]; then
    printf 'devcontainer base\t%s\t%s:%s\tcurrent\t\n' "${image}" "${repo}" "${latest}"
  else
    printf 'devcontainer base\t%s\t%s:%s\tupdate_available\t\n' "${image}" "${repo}" "${latest}"
  fi

  devcontainer_digest_rows
}

apply_devcontainer() {
  local image repo tag latest

  require perl || return 1

  image="$(parse_devcontainer_base_image)"
  repo="${image%:*}"
  tag="${image##*:}"
  latest="$(latest_mcr_devcontainer_base_tag "${tag}" 2>/dev/null || true)"

  if [[ -z "${image}" || -z "${latest}" || "${tag}" == "${latest}" ]]; then
    printf 'No eligible devcontainer base image update applied.\n'
    return 0
  fi

  CURRENT_IMAGE="${image}" LATEST_IMAGE="${repo}:${latest}" LC_ALL=C perl -0pi -e \
    's/^FROM\s+\Q$ENV{CURRENT_IMAGE}\E(\s*)$/FROM $ENV{LATEST_IMAGE}$1/m' \
    "${DEVCONTAINER_DOCKERFILE}"
  printf 'Updated devcontainer base image: %s -> %s:%s\n' "${image}" "${repo}" "${latest}"
}

report_devcontainer() {
  print_section "devcontainer"
  printf 'source: .devcontainer/Dockerfile FROM and devcontainer.json digest pins\n'
  devcontainer_rows | render_update_rows
  if [[ "${MODE}" == "apply" ]]; then
    if [[ -n "${UPDATE_VERSIONS_DEVCONTAINER_APPLY_CMD:-}" ]]; then
      run_applier "devcontainer" "${UPDATE_VERSIONS_DEVCONTAINER_APPLY_CMD}"
    else
      apply_devcontainer
    fi
  else
    printf 'Apply action: update the .devcontainer/Dockerfile base image tag when MCR reports a newer same-family tag.\n'
  fi
}

report_charts() {
  print_section "charts"
  printf 'source: terraform/kubernetes/scripts/check-component-version.sh JSON components\n'
  ensure_component_report || return 1
  jq -r '
    ((.chart_cooldowns // []) | map({key: .component, value: .}) | from_entries) as $cooldown_by_component
    | .components[]
    | select((.component | test("chart|otel-collector|policy-reporter|cert-manager|oauth2-proxy|victoria-logs")) or (.update_available == true))
    | ($cooldown_by_component[.component] // null) as $cooldown
    | if $cooldown != null and .codebase == $cooldown.latest_eligible then
        [.component, .codebase, $cooldown.latest_overall, "cooldown_active", ($cooldown.eligible_date // "unknown")]
      else
        [.component, .codebase, .latest, .status_code, ""]
      end
    | @tsv
  ' "${COMPONENT_REPORT_FILE}" | render_update_rows
  if [[ "${MODE}" == "apply" ]]; then
    run_applier "charts" "${UPDATE_VERSIONS_CHARTS_APPLY_CMD:-}"
  else
    printf 'Apply action: update eligible Terraform chart pins, then refresh vendored charts through terraform/kubernetes/scripts/sync-gitea-policies.sh.\n'
  fi
}

package_cooldown_eligible_date() {
  local app="$1"
  local dep="$2"
  local version="$3"
  local helper="${REPO_ROOT}/terraform/kubernetes/scripts/check-component-version.sh"

  [[ -n "${version}" ]] || return 0
  # shellcheck source=terraform/kubernetes/scripts/check-component-version.sh disable=SC1091
  CHECK_VERSION_LIB_ONLY=1 REPO_ROOT="${REPO_ROOT}" source "${helper}" >/dev/null 2>&1 || return 0
  local cooldown published
  cooldown="$(js_dependency_cooldown_seconds "${REPO_ROOT}/${app}" 2>/dev/null || true)"
  [[ "${cooldown}" =~ ^[0-9]+$ ]] || return 0
  published="$(
    npm_registry_payload "${dep}" 2>/dev/null | jq -r --arg version "${version}" '.time[$version] // empty' 2>/dev/null || true
  )"
  [[ -n "${published}" ]] || return 0
  local published_epoch
  published_epoch="$(epoch_from_iso "${published}" 2>/dev/null || true)"
  [[ "${published_epoch}" =~ ^[0-9]+$ ]] || return 0
  date_from_epoch "$((published_epoch + cooldown))" 2>/dev/null || true
}

report_packages() {
  print_section "packages"
  printf 'source: terraform/kubernetes/scripts/check-component-version.sh JSON app_dependencies; cooldown from js_dependency_cooldown_seconds\n'
  if [[ -n "${UPDATE_VERSIONS_PACKAGE_REPORT_TSV:-}" ]]; then
    printf '%s\n' "${UPDATE_VERSIONS_PACKAGE_REPORT_TSV}" | render_update_rows
  else
    ensure_component_report || return 1
    # A cooldown-held row names the blocked release (latest_overall) and the
    # date it clears, matching the charts domain. Using latest_eligible here
    # printed the version already in use and a date that had already passed.
    jq -r '
      .app_dependencies[]
      | (if .status_code == "cooldown_active" then (.latest_overall // .latest_eligible) else .latest_eligible end) as $shown
      | [.app + ":" + .dependency, .current, ($shown // ""), .status_code, (.eligible_date // "")] | @tsv
    ' "${COMPONENT_REPORT_FILE}" | while IFS=$'\t' read -r name current latest status eligible_date; do
      if [[ "${status}" == "cooldown_active" && -z "${eligible_date}" ]]; then
        app="${name%%:*}"
        dep="${name#*:}"
        eligible_date="$(package_cooldown_eligible_date "${app}" "${dep}" "${latest}")"
      fi
      printf '%s\t%s\t%s\t%s\t%s\n' "${name}" "${current}" "${latest}" "${status}" "${eligible_date}"
    done | render_update_rows
  fi
  if [[ "${MODE}" == "apply" ]]; then
    local default_packages_apply_cmd
    default_packages_apply_cmd="make -C '${REPO_ROOT}/apps' update"
    run_applier "packages" "${UPDATE_VERSIONS_PACKAGES_APPLY_CMD:-${default_packages_apply_cmd}}"
  else
    printf 'Apply action: run native Bun/npm update flows for eligible package roots.\n'
  fi
}

report_providers() {
  print_section "providers"
  printf 'source: terraform/kubernetes/scripts/check-provider-version.sh JSON providers\n'
  ensure_provider_report || return 1
  jq -r '.providers[] | [.provider, .locked, .latest, (.status | gsub(" "; "_")), ""] | @tsv' "${PROVIDER_REPORT_FILE}" | render_update_rows
  if [[ "${MODE}" == "apply" ]]; then
    local default_providers_apply_cmd
    default_providers_apply_cmd="tofu -chdir='${REPO_ROOT}/terraform/kubernetes' init -upgrade"
    run_applier "providers" "${UPDATE_VERSIONS_PROVIDERS_APPLY_CMD:-${default_providers_apply_cmd}}"
  else
    printf 'Apply action: run OpenTofu provider upgrade for eligible locked providers.\n'
  fi
}

report_images() {
  print_section "images"
  printf 'source: terraform/kubernetes/scripts/preload-images.sh --refresh-lock\n'
  if [[ -n "${UPDATE_VERSIONS_IMAGE_REPORT_TSV:-}" ]]; then
    printf '%s\n' "${UPDATE_VERSIONS_IMAGE_REPORT_TSV}" | render_update_rows
  else
    printf 'Image digest locks\tcurrent lock files\tregistry digests\tmanaged_by_preload_images\t\n' | render_update_rows
  fi
  if [[ "${MODE}" == "apply" ]]; then
    local default_images_apply_cmd
    default_images_apply_cmd="'${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.sh' --execute --pull-only --refresh-lock"
    run_applier "images" "${UPDATE_VERSIONS_IMAGES_APPLY_CMD:-${default_images_apply_cmd}}"
  else
    printf 'Apply action: refresh digest lock files via terraform/kubernetes/scripts/preload-images.sh --refresh-lock.\n'
  fi
}

render_update_rows() {
  local name current latest status eligible_date
  printf 'Name\tCurrent\tLatest eligible\tStatus\tEligible date\n'
  while IFS=$'\t' read -r name current latest status eligible_date; do
    [[ -n "${name}" ]] || continue
    case "${status}" in
      cooldown_unknown)
        printf '%s\t%s\t%s\tBLOCKED by unknown cooldown\t%s\n' "${name}" "${current:-unknown}" "${latest:-unknown}" "${eligible_date:-unknown}"
        ;;
      cooldown_active|cooldown*)
        printf '%s\t%s\t%s\tBLOCKED by cooldown\t%s\n' "${name}" "${current:-unknown}" "${latest:-unknown}" "${eligible_date:-unknown}"
        ;;
      update_available)
        printf '%s\t%s\t%s\tupdate available\t%s\n' "${name}" "${current:-unknown}" "${latest:-unknown}" "${eligible_date:-}"
        ;;
      current|up_to_date)
        printf '%s\t%s\t%s\tcurrent\t%s\n' "${name}" "${current:-unknown}" "${latest:-unknown}" "${eligible_date:-}"
        ;;
      *)
        printf '%s\t%s\t%s\t%s\t%s\n' "${name}" "${current:-unknown}" "${latest:-unknown}" "${status:-unknown}" "${eligible_date:-}"
        ;;
    esac
  done
  return 0
}

run_applier() {
  local domain="$1"
  local command_text="$2"

  if [[ -z "${command_text}" ]]; then
    printf 'No automatic applier configured for %s; audit/report only.\n' "${domain}"
    return 0
  fi

  printf 'Applying %s: %s\n' "${domain}" "${command_text}"
  run_shell_command "${command_text}"
}

run_domain() {
  local domain="$1"
  if ! "report_${domain}"; then
    printf 'ERROR %s: domain failed; continuing\n' "${domain}" >&2
    ERRORS=$((ERRORS + 1))
  fi
}

run_audits() {
  print_section "audit verdicts"
  local audit_errors=0
  local command_text
  local audit_commands="${UPDATE_VERSIONS_AUDIT_COMMANDS:-}"

  if [[ -z "${audit_commands}" ]]; then
    audit_commands=$(
      printf '%s\n' \
        "'${REPO_ROOT}/scripts/check-repo-version.sh' --execute" \
        "'${REPO_ROOT}/.devcontainer/check-devcontainer-version.sh' --execute" \
        "CHECK_VERSION_FORMAT=json '${REPO_ROOT}/terraform/kubernetes/scripts/check-provider-version.sh' --execute >/dev/null" \
        "CHECK_VERSION_FORMAT=json CHECK_VERSION_CI_MODE=1 '${REPO_ROOT}/terraform/kubernetes/scripts/check-component-version.sh' --execute --ci >/dev/null"
    )
  fi

  while IFS= read -r command_text; do
    [[ -n "${command_text}" ]] || continue
    printf 'Running: %s\n' "${command_text}"
    if run_shell_command "${command_text}"; then
      printf 'PASS\n'
    else
      printf 'FAIL\n'
      audit_errors=$((audit_errors + 1))
    fi
  done <<< "${audit_commands}"
  return "${audit_errors}"
}

cleanup() {
  [[ -n "${COMPONENT_REPORT_FILE}" ]] && rm -f "${COMPONENT_REPORT_FILE}"
  [[ -n "${PROVIDER_REPORT_FILE}" ]] && rm -f "${PROVIDER_REPORT_FILE}"
  return 0
}
trap cleanup EXIT

validate_domains
printf 'update-versions mode: %s\n' "${MODE}"
printf 'domains: %s\n' "${ONLY}"
printf 'cooldown semantics: packages reuse js_dependency_cooldown_seconds; release resolvers use %s seconds\n' "${UPDATE_VERSIONS_MIN_RELEASE_AGE_SECONDS}"

for domain in tools devcontainer charts packages providers images; do
  if contains_domain "${domain}"; then
    run_domain "${domain}"
  fi
done

if [[ "${MODE}" == "apply" ]]; then
  if ! run_audits; then
    ERRORS=$((ERRORS + 1))
  fi
fi

if [[ "${ERRORS}" -gt 0 ]]; then
  exit 1
fi

exit 0
