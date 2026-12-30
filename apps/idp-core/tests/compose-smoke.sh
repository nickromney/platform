#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${APP_DIR}/../.." && pwd)"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/compose-cli.sh"

usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute]

Run the IDP Core compose smoke test.

$(shell_cli_standard_options)
EOF
}

compose_cmd() {
  compose_cli -f "${APP_DIR}/compose.yml" "$@"
}

wait_for_url() {
  local url="$1"
  local label="$2"

  for _ in $(seq 1 60); do
    if curl -fsS "${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done

  echo "compose-smoke: timed out waiting for ${label} (${url})" >&2
  return 1
}

cleanup() {
  compose_cmd down >/dev/null 2>&1 || true
}

shell_cli_handle_standard_no_args usage "would run the IDP Core compose smoke test" "$@"

# After the line above: a preview or --help must not stop a running stack.
trap cleanup EXIT

(cd "${APP_DIR}/app" && make build-linux)

compose_cmd down >/dev/null 2>&1 || true
compose_cmd up -d --build

wait_for_url "http://localhost:18086/health" "idp-core health"
curl -fsS "http://localhost:18086/health" | grep -q '"service":"idp-core"'
curl -fsS "http://localhost:18086/api/v1/runtime" | grep -q '"name":"kind"'
curl -fsS "http://localhost:18086/api/v1/catalog/apps" | grep -q '"applications"'

echo "compose-smoke: IDP Core stack passed"
