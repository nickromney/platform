#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/scripts/init-env.sh"
  export ENV_FILE="${BATS_TEST_TMPDIR}/.env"
}

value_of() {
  sed -n "s/^$1=//p" "${ENV_FILE}"
}

@test "init-env fills every empty secret and keeps the file private" {
  run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  local key
  for key in PLATFORM_ADMIN_PASSWORD PLATFORM_DEMO_PASSWORD OAUTH2_PROXY_COOKIE_SECRET; do
    [ -n "$(value_of "${key}")" ]
  done
  [ "$(stat -c '%a' "${ENV_FILE}" 2>/dev/null || stat -f '%Lp' "${ENV_FILE}")" = 600 ]
}

@test "init-env fails, and says so, when no secret can be generated" {
  printf '#!/bin/sh\nexit 1\n' >"${BATS_TEST_TMPDIR}/openssl"
  chmod +x "${BATS_TEST_TMPDIR}/openssl"

  run env OPENSSL_BIN="${BATS_TEST_TMPDIR}/openssl" "${SCRIPT}" --execute

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"could not generate a secret"* ]]
  [[ "${output}" != *"ready:"* ]]
}

@test "init-env adds a missing key on a line of its own, and tightens the file" {
  printf 'PLATFORM_ADMIN_PASSWORD=a\nPLATFORM_DEMO_PASSWORD=mine' >"${ENV_FILE}"
  chmod 644 "${ENV_FILE}"

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [ "$(value_of PLATFORM_DEMO_PASSWORD)" = mine ]
  [ -n "$(value_of OAUTH2_PROXY_COOKIE_SECRET)" ]
  [ "$(stat -c '%a' "${ENV_FILE}" 2>/dev/null || stat -f '%Lp' "${ENV_FILE}")" = 600 ]
}
