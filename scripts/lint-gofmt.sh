#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/shell-cli.sh"

GOFMT_BIN="${GOFMT_BIN:-gofmt}"

usage() {
  cat <<USAGE
Usage: ${0##*/} [--dry-run] [--execute]

Fail when any tracked Go file is not gofmt-clean. AGENTS.md used to ask for
this in prose; a gofmt-dirty file sat on main while it did.

$(shell_cli_standard_options)
USAGE
}

shell_cli_handle_standard_no_args usage "would run ${GOFMT_BIN} -l on tracked Go files under ${REPO_ROOT}" "$@"

if ! command -v "${GOFMT_BIN}" >/dev/null 2>&1; then
  echo "FAIL ${GOFMT_BIN} not found in PATH (it ships with Go)" >&2
  exit 1
fi

go_files=()
while IFS= read -r -d '' file; do
  [[ -e "${REPO_ROOT}/${file}" ]] || continue
  go_files+=("${file}")
done < <(git -C "${REPO_ROOT}" ls-files --cached --others --exclude-standard -z -- '*.go')

if [[ "${#go_files[@]}" -eq 0 ]]; then
  echo "FAIL no tracked Go files found; refusing to report a clean run that checked nothing" >&2
  exit 1
fi

unformatted="$(cd "${REPO_ROOT}" && "${GOFMT_BIN}" -l "${go_files[@]}")"
if [[ -n "${unformatted}" ]]; then
  echo "FAIL gofmt: run gofmt -w on:" >&2
  printf '%s\n' "${unformatted}" | sed 's/^/  /' >&2
  exit 1
fi
echo "OK   gofmt (${#go_files[@]} tracked Go files)"
