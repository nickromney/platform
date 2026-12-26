#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/ensure-local-image-cache.sh"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  mkdir -p "${TEST_BIN}"
  unset CACHE_BIND_ADDRESS CACHE_PUSH_HOST

  cat >"${TEST_BIN}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${DOCKER_LOG}"
if [[ "$1" == "info" ]]; then
  printf '%s\n' "${FAKE_DOCKER_OS}"
fi
STUB
  # The registry answers only once `docker run` has been called.
  cat >"${TEST_BIN}/curl" <<'STUB'
#!/usr/bin/env bash
grep -q '^run ' "${DOCKER_LOG}"
STUB
  cat >"${TEST_BIN}/lsof" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
  chmod +x "${TEST_BIN}/docker" "${TEST_BIN}/curl" "${TEST_BIN}/lsof"
  export PATH="${TEST_BIN}:${PATH}"
}

@test "the image cache publishes on loopback only under Docker Desktop" {
  FAKE_DOCKER_OS="Docker Desktop" run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  grep -Fq -- '-p 127.0.0.1:5002:5000' "${DOCKER_LOG}"
  run grep -F '0.0.0.0' "${DOCKER_LOG}"
  [ "${status}" -ne 0 ]
}

@test "the image cache stays reachable from kind nodes under Docker Engine" {
  # Without Docker Desktop, nodes reach the host through the kind network's
  # gateway address, which a loopback-only publish does not answer on.
  FAKE_DOCKER_OS="Ubuntu 24.04.3 LTS" run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  grep -Fq -- '-p 0.0.0.0:5002:5000' "${DOCKER_LOG}"
}

@test "CACHE_BIND_ADDRESS overrides the image cache publish address" {
  FAKE_DOCKER_OS="Ubuntu 24.04.3 LTS" CACHE_BIND_ADDRESS="172.18.0.1" run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  grep -Fq -- '-p 172.18.0.1:5002:5000' "${DOCKER_LOG}"
}
