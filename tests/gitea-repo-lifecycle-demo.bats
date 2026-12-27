#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/gitea-repo-lifecycle-demo.sh"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  cat >"${BATS_TEST_TMPDIR}/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >"${BATS_TEST_TMPDIR}/argv"
cat >"${BATS_TEST_TMPDIR}/stdin"
printf '%s' "${STUB_STATUS}"
STUB
  chmod +x "${BATS_TEST_TMPDIR}/bin/curl"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" PLATFORM_ENV_FILE="${BATS_TEST_TMPDIR}/none.env"
  unset GITEA_ADMIN_USERNAME GITEA_ADMIN_PWD PLATFORM_ADMIN_PASSWORD
}

@test "the lifecycle demo signs in, and keeps the password out of the process list" {
  STUB_STATUS=200 PLATFORM_ADMIN_PASSWORD='pa"ss\word' run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"repo exists: platform/chatgpt-sim"* ]]
  [ "$(cat "${BATS_TEST_TMPDIR}/stdin")" = 'user = "gitea-admin:pa\"ss\\word"' ]
  ! grep -Fq 'word' "${BATS_TEST_TMPDIR}/argv"
}

@test "the lifecycle demo tells a missing repo from a refused sign-in" {
  export PLATFORM_ADMIN_PASSWORD=example
  STUB_STATUS=404 run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"repo not found yet"* ]]
  STUB_STATUS=401 run "${SCRIPT}" --execute
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"unexpected Gitea API status 401"* ]]
}

@test "the lifecycle demo stops without a password" {
  STUB_STATUS=200 run "${SCRIPT}" --execute
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"PLATFORM_ADMIN_PASSWORD must be set"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/argv" ]
}
