#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/http-fetch.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/toolchain-pins.sh"

TOOLCHAIN_VERSIONS_FILE="${TOOLCHAIN_VERSIONS_FILE:-${REPO_ROOT}/.devcontainer/toolchain-versions.sh}"
DEVCONTAINER_DOCKERFILE="${DEVCONTAINER_DOCKERFILE:-${REPO_ROOT}/.devcontainer/Dockerfile}"
ADVISORY_SOURCES_FILE="${ADVISORY_SOURCES_FILE:-${REPO_ROOT}/.devcontainer/advisory-sources.tsv}"
ADVISORY_ACCEPTED_FILE="${ADVISORY_ACCEPTED_FILE:-${REPO_ROOT}/.devcontainer/advisory-accepted.tsv}"
CHECK_ADVISORIES_API_BASE="${CHECK_ADVISORIES_API_BASE:-https://api.osv.dev}"

usage() {
  cat <<EOF
$(shell_cli_usage_line " [--dry-run] [--execute]")

Looks up every pinned tool version in the OSV vulnerability database.

Exits non-zero when a pinned version has a known advisory that is not accepted,
and when a lookup fails, so an outage never reads as a clean result. OSV only
knows published advisories, and some appear only on the project's own GitHub
page: no finding does not mean no vulnerability.

Files:
  .devcontainer/advisory-sources.tsv   the OSV package for each pin
  .devcontainer/advisory-accepted.tsv  advisories reviewed as not applicable

$(shell_cli_standard_options)
EOF
}

shell_cli_handle_standard_no_args usage "would look up every pinned tool version in OSV" "$@"

fail() {
  printf 'ERROR %s\n' "$*" >&2
  exit 1
}

tsv_rows() {
  grep -Ev '^[[:space:]]*(#|$)' "$1" || true
}

# OSV wants bare versions, except for GIT, where the version is the tag.
osv_version() {
  local ecosystem="$1"
  local version="$2"

  case "${ecosystem}:${version}" in
    GIT:[0-9]*) version="v${version}" ;;
    GIT:*) ;;
    *)
      version="${version#bun-}"
      version="${version#v}"
      ;;
  esac
  printf '%s\n' "${version}"
}

# One JSON object per lookup: {tool, pinned, query}.
write_lookups() {
  local tool ecosystem package pin pinned version

  while IFS=$'\t' read -r tool ecosystem package pin; do
    pinned="$(toolchain_pin_value "${pin}")"
    [[ -n "${pinned}" ]] || fail "${tool}: pin ${pin} not found"
    if [[ "${ecosystem}" == none ]]; then
      printf 'INFO %s: not looked up (%s)\n' "${tool}" "${package}" >&2
      continue
    fi
    version="$(osv_version "${ecosystem}" "${pinned}")"
    jq -cn --arg tool "${tool}" --arg pinned "${pinned}" --arg version "${version}" \
      --arg ecosystem "${ecosystem}" --arg name "${package}" \
      '{tool: $tool, pinned: $pinned, query: {version: $version, package: {ecosystem: $ecosystem, name: $name}}}'
  done < <(tsv_rows "${ADVISORY_SOURCES_FILE}")
}

query_osv() {
  jq -s '{queries: map(.query)}' "${WORK_DIR}/lookups" >"${WORK_DIR}/request"
  http_fetch -fsS -H 'Content-Type: application/json' --data "@${WORK_DIR}/request" \
    "${CHECK_ADVISORIES_API_BASE%/}/v1/querybatch" >"${WORK_DIR}/response" ||
    fail "OSV query failed"

  # Results are matched to queries by position, so a short or paged answer
  # would hide findings.
  jq -e --slurpfile lookups "${WORK_DIR}/lookups" \
    '(.results | length) == ($lookups | length) and all(.results[]; has("next_page_token") | not)' \
    "${WORK_DIR}/response" >/dev/null 2>&1 || fail "OSV returned an incomplete answer"
}

# The batch answer holds only IDs; each advisory is a second request.
fetch_advisories() {
  local id

  mkdir -p "${WORK_DIR}/advisories"
  jq -r '[.results[].vulns[]?.id] | unique[]' "${WORK_DIR}/response" >"${WORK_DIR}/ids"
  [[ -s "${WORK_DIR}/ids" ]] || return 0

  while IFS= read -r id; do
    printf 'url = "%s/v1/vulns/%s"\noutput = "%s/advisories/%s"\n' \
      "${CHECK_ADVISORIES_API_BASE%/}" "${id}" "${WORK_DIR}" "${id}"
  done <"${WORK_DIR}/ids" >"${WORK_DIR}/curl-config"
  http_fetch -fsS --parallel --parallel-max 8 --config "${WORK_DIR}/curl-config" ||
    fail "OSV advisory lookup failed"

  while IFS= read -r id; do
    jq -e --arg id "${id}" '.id == $id' "${WORK_DIR}/advisories/${id}" >/dev/null 2>&1 ||
      fail "OSV advisory ${id} could not be read"
  done <"${WORK_DIR}/ids"
}

# Databases publish the same flaw under their own IDs, so findings are grouped
# by CVE, or by GHSA when there is no CVE.
render_findings() {
  find "${WORK_DIR}/advisories" -type f -exec cat {} + >"${WORK_DIR}/advisories.json"
  tsv_rows "${ADVISORY_ACCEPTED_FILE}" |
    jq -R 'split("\t") | {id: .[0], tool: .[1], reason: .[2]}' >"${WORK_DIR}/accepted"

  # shellcheck disable=SC2016 # jq variables, not shell ones
  jq -rn --slurpfile lookups "${WORK_DIR}/lookups" --slurpfile response "${WORK_DIR}/response" \
    --slurpfile advisories "${WORK_DIR}/advisories.json" --slurpfile accepted "${WORK_DIR}/accepted" '
    def names: [.id] + (.aliases // []);
    def key: names as $n
      | first(($n[] | select(startswith("CVE-"))), ($n[] | select(startswith("GHSA-"))), $n[0]);
    def fixed($package): [.affected[]? | select((.package.name // $package) == $package) | .ranges[]?
      | select(.type != "GIT") | .events[]?.fixed // empty] | unique | join(", ");
    def text: (.summary // .details // "no summary") | gsub("\\s+"; " ") | .[0:120];

    ($advisories | map({key: .id, value: .}) | from_entries) as $by_id
    | [range($lookups | length) as $i | $lookups[$i] as $l
        | $response[0].results[$i].vulns[]? | $by_id[.id] | select(.withdrawn | not)
        | {tool: $l.tool, key: key, names: names, fixed: fixed($l.query.package.name), text: text}]
    | group_by([.tool, .key])
    | map(.[0] + {names: (map(.names[]) | unique), fixed: ([.[].fixed | select(. != "")][0] // "see advisory")})
    | map(. as $f | . + {accepted: ([$accepted[] | select(.tool == $f.tool and (.id | IN($f.names[])))][0])})
    | . as $found
    | ($lookups | map({tool, pinned}) | unique_by(.tool)[]
        | . as $l | [$found[] | select(.tool == $l.tool)] as $mine
        | [$mine[] | select(.accepted | not)] as $open
        | (if $open == [] then "OK   \($l.tool) \($l.pinned)"
           else "FAIL \($l.tool) \($l.pinned): \($open | length) known" end),
          ($open[] | "       \(.key) (fixed: \(.fixed)) \(.text)"),
          ($mine[] | select(.accepted) | "       accepted \(.key): \(.accepted.reason)")),
      ($accepted[] | . as $a
        | select(any($found[]; . as $f | $f.tool == $a.tool and ($a.id | IN($f.names[]))) | not)
        | "WARN \($a.id) is accepted for \($a.tool) but no longer matches; remove it")
  '
}

for command_name in awk curl jq; do
  command -v "${command_name}" >/dev/null 2>&1 || fail "${command_name} not found in PATH"
done

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/check-advisories.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT

write_lookups >"${WORK_DIR}/lookups"
[[ -s "${WORK_DIR}/lookups" ]] || fail "no pins to look up in ${ADVISORY_SOURCES_FILE}"
query_osv
fetch_advisories
render_findings | tee "${WORK_DIR}/report"

if grep -q '^FAIL ' "${WORK_DIR}/report"; then
  printf '\nMove the pin to a fixed version, or accept the advisory with a reason in %s.\n' \
    "${ADVISORY_ACCEPTED_FILE#"${REPO_ROOT}/"}"
  exit 1
fi
