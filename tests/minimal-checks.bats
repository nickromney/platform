#!/usr/bin/env bats
# minimal's check, smoke and cache-down in a copy, with stand-ins for
# everything that reaches a cluster, a registry or Docker.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export TREE="${BATS_TEST_TMPDIR}/minimal" TEST_BIN="${BATS_TEST_TMPDIR}/bin" CALLS="${BATS_TEST_TMPDIR}/calls"
  mkdir -p "${TEST_BIN}" "${TREE}"
  tar -C "${REPO_ROOT}/minimal" --exclude .state --exclude node_modules -cf - . | tar -C "${TREE}" -xf -
  : >"${CALLS}"
  stub yamllint 'exit 0'
  stub kubectl 'exit 0'
  stub curl 'exit 0'
  stub helm 'grep -v "^#" "${TREE}/images/hardened.txt"'
  stub kyverno 'echo "Test Summary: 1 passed"'
  stub docker 'exit 0'
  export PATH="${TEST_BIN}:${PATH}" HOME="${BATS_TEST_TMPDIR}"
}

stub() {
  printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "%s" "$*" >>"${CALLS}"\n%s\n' "$1" "$2" >"${TEST_BIN}/$1"
  chmod +x "${TEST_BIN}/$1"
}

@test "minimal check passes on the shipped files" {
  run make -C "${TREE}" check
  [ "${status}" -eq 0 ]
}

@test "minimal check fails when a policy test fails" {
  stub kyverno 'echo "Test Summary: 1 failed"; exit 1'
  run make -C "${TREE}" check
  [ "${status}" -ne 0 ]
}

@test "minimal check fails on a manifest without a kind" {
  printf 'apiVersion: v1\nmetadata: {name: x}\n' >"${TREE}/manifests/dns/broken.yaml"
  run make -C "${TREE}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"broken.yaml"* ]]
}

@test "minimal check fails when the chart list cannot be read" {
  printf '#!/usr/bin/env bash\necho "cannot read" >&2\nexit 1\n' >"${TREE}/charts.sh"
  run make -C "${TREE}" check
  [ "${status}" -ne 0 ]
}

@test "minimal smoke does not call an unreachable cluster settled or isolated" {
  stub kubectl 'exit 1'
  run bash "${TREE}/smoke.sh"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL  every Argo CD application is Synced and Healthy"* ]]
  [[ "${output}" == *"FAIL  the stray pod runs"* ]]
}

@test "minimal cache-down leaves another project's kind-registry alone" {
  stub docker '[[ "$*" != "inspect --format"* ]] || echo 0a1b2c-anonymous'
  run make -C "${TREE}" cache-down
  [ "${status}" -eq 0 ]
  run grep '^docker rm' "${CALLS}"
  [ -z "${output}" ]
}

@test "minimal cache-down removes its own registry and caches" {
  stub docker '[[ "$*" != "inspect --format"* ]] || echo "${@: -1}"'
  run make -C "${TREE}" cache-down
  [ "${status}" -eq 0 ]
  grep -Fxq 'docker rm --force --volumes kind-registry' "${CALLS}"
  grep -Fxq 'docker volume rm kind-cache-docker.io' "${CALLS}"
}

@test "minimal cache-down fails when Docker does not answer" {
  stub docker 'exit 1'
  run make -C "${TREE}" cache-down
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Docker does not answer; nothing was removed"* ]]
}
