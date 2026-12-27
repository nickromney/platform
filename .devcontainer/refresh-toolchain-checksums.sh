#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
TOOLCHAIN_VERSIONS_FILE="${TOOLCHAIN_VERSIONS_FILE:-${SCRIPT_DIR}/toolchain-versions.sh}"
DEVCONTAINER_DOCKERFILE="${DEVCONTAINER_DOCKERFILE:-${SCRIPT_DIR}/Dockerfile}"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/toolchain-pins.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/toolchain-downloads.sh"

usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute]

Records the SHA-256 of every pinned tool download in toolchain-checksums.tsv.
Run it after changing a version; make update-versions APPLY=1 does so itself.

A recorded download is left alone, so a file that changed under the same
version still fails to install. New ones are downloaded, hashed without being
kept, and compared with the checksums the project publishes, if it does. If
any fails, the file is left as it was.

$(shell_cli_standard_options)
EOF
}

shell_cli_handle_standard_no_args usage \
  "would record checksums of new pinned downloads in ${TOOLCHAIN_CHECKSUMS_FILE}" "$@"

# shellcheck source=/dev/null
source "${TOOLCHAIN_VERSIONS_FILE}"
# shellcheck disable=SC2034 # read by toolchain_download
UV_VERSION="$(toolchain_pin_value IMAGE:ghcr.io/astral-sh/uv)"

fail() {
  echo "FAIL $*" >&2
  exit 1
}

# Prints the digest of a new download, once the project's own list has it.
new_sha256() {
  local url="$1" published="$2" digest

  digest="$(curl -fsSL "${url}" | toolchain_sha256)" || fail "could not download ${url}"
  if [[ -z "${published}" ]]; then
    echo "NOTE ${url##*/}: the project publishes no checksum; recorded what was downloaded" >&2
  else
    # Lists differ in layout, and yq's has a column per algorithm. The digest
    # itself is what has to be there.
    curl -fsSL "${published}" | grep -Fi -- "${digest}" >/dev/null ||
      fail "${url} has SHA-256 ${digest}, which is not in ${published}"
    echo "OK   ${url##*/}: matches the published checksum" >&2
  fi
  echo "${digest}"
}

new_file="$(mktemp "${TOOLCHAIN_CHECKSUMS_FILE}.XXXXXX")"
trap 'rm -f "${new_file}"' EXIT

rows=""
while read -r tool os arch; do
  download="$(toolchain_download "${tool}" "${os}" "${arch}")"
  url="${download%%$'\t'*}"
  [[ "${rows}" != *$'\t'"${url}"$'\n'* ]] || continue
  digest=""
  [[ ! -f "${TOOLCHAIN_CHECKSUMS_FILE}" ]] || digest="$(toolchain_recorded_sha256 "${url}")"
  [[ -n "${digest}" ]] || digest="$(new_sha256 "${url}" "${download#*$'\t'}")"
  rows+="${digest}"$'\t'"${url}"$'\n'
done < <(toolchain_downloads)

{
  echo "# Written by refresh-toolchain-checksums.sh; read by toolchain-downloads.sh."
  printf '%s' "${rows}" | LC_ALL=C sort -t "$(printf '\t')" -k 2
} >"${new_file}"
chmod 644 "${new_file}"
mv "${new_file}" "${TOOLCHAIN_CHECKSUMS_FILE}"
echo "OK   $(printf '%s' "${rows}" | wc -l | tr -d ' ') checksums in ${TOOLCHAIN_CHECKSUMS_FILE}"
