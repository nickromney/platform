#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  source "${REPO_ROOT}/kubernetes/scripts/ssh-tunnel-lib.sh"
  export PID_FILE="${BATS_TEST_TMPDIR}/tunnel.pid"
}

teardown() {
  [[ -z "${started:-}" ]] || kill "${started}" 2>/dev/null || true
}

@test "a stale pid file does not stop the program that has the number now" {
  sleep 60 3>&- &
  started=$!
  echo "${started}" >"${PID_FILE}"

  ssh_tunnel_clear_pid_file "${PID_FILE}"

  [ ! -e "${PID_FILE}" ]
  kill -0 "${started}"
}

@test "the tunnel this library started is stopped" {
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/bash\nwhile :; do read -r -t 1 <> <(:) || true; done\n' >"${BATS_TEST_TMPDIR}/bin/ssh"
  chmod +x "${BATS_TEST_TMPDIR}/bin/ssh"
  PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" ssh_tunnel_start "${PID_FILE}" config host -L 1:2:3 3>&-
  started="$(cat "${PID_FILE}")"
  sleep 1

  ssh_tunnel_clear_pid_file "${PID_FILE}"

  run kill -0 "${started}"
  [ "${status}" -ne 0 ]
}

@test "a missing or empty pid file is fine" {
  ssh_tunnel_clear_pid_file "${PID_FILE}"
  : >"${PID_FILE}"
  ssh_tunnel_clear_pid_file "${PID_FILE}"
  [ ! -e "${PID_FILE}" ]
}
