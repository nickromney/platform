#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/host-gateway-proxy.sh"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${TEST_BIN}"
  export PATH="${TEST_BIN}:${PATH}"
}

@test "shared host gateway proxy reports configured running proxy" {
  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  info)
    exit 0
    ;;
  ps)
    printf 'shared-proxy\n'
    ;;
  *)
    exit 1
    ;;
esac
EOF
  chmod +x "${TEST_BIN}/docker"

  run env CONTAINER_NAME=shared-proxy \
    LISTEN_PORT=9443 \
    UPSTREAM_HOST=host.docker.internal \
    UPSTREAM_PORT=8443 \
    "${SCRIPT}" --action status --execute

  [ "${status}" -eq 0 ]
  [[ "${output}" == "RUNNING shared-proxy :9443 -> host.docker.internal:8443" ]]
}

@test "the proxy listens on loopback, and a container opened to the network is replaced" {
  export STATE="${BATS_TEST_TMPDIR}/state" LOG="${BATS_TEST_TMPDIR}/log"
  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${LOG}"
case "$1" in
  ps) echo shared-proxy ;;
  container) cat "${STATE}" ;;
esac
EOF
  printf '#!/usr/bin/env bash\nexit 0\n' >"${TEST_BIN}/sleep"
  chmod +x "${TEST_BIN}/docker" "${TEST_BIN}/sleep"
  export CONTAINER_NAME=shared-proxy

  # Docker records a publish without an address as an empty one.
  printf ' ' >"${STATE}"
  run "${SCRIPT}" --action ensure --execute
  [ "${status}" -eq 0 ]
  grep -Fq -- '-p 127.0.0.1:443:443' "${LOG}"

  : >"${LOG}"
  printf '127.0.0.1 ' >"${STATE}"
  run "${SCRIPT}" --action ensure --execute
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"proxy running"* ]]
  run grep '^run' "${LOG}"
  [ "${status}" -ne 0 ]
}
