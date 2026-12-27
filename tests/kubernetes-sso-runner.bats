#!/usr/bin/env bats
# shellcheck shell=bash

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/tests/kubernetes/sso/run.sh"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  export BUN_CALLS="${BATS_TEST_TMPDIR}/bun-calls"
  export DOCKER_CALLS="${BATS_TEST_TMPDIR}/docker-calls"
  export ENSURE_CALLS="${BATS_TEST_TMPDIR}/ensure-calls"
  export MKCERT_CAROOT="${BATS_TEST_TMPDIR}/mkcert"
  export PLAYWRIGHT_CORE_PACKAGE_JSON="${BATS_TEST_TMPDIR}/sso/node_modules/playwright-core/package.json"

  mkdir -p "${TEST_BIN}" "${MKCERT_CAROOT}" "$(dirname "${PLAYWRIGHT_CORE_PACKAGE_JSON}")"
  : >"${MKCERT_CAROOT}/rootCA.pem"
  cat >"${PLAYWRIGHT_CORE_PACKAGE_JSON}" <<'EOF'
{"version":"1.58.2-fixture"}
EOF

  cat >"${TEST_BIN}/node" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "-p" ] && [[ "${2:-}" == *"playwright-core/package.json"* ]]; then
  sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "${PLAYWRIGHT_CORE_PACKAGE_JSON}"
fi
exit 0
EOF
  chmod +x "${TEST_BIN}/node"

  cat >"${TEST_BIN}/bun" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf '%s|PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=%s\n' "$*" "${PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD:-}" >>"${BUN_CALLS}"

case "$*" in
  "install --frozen-lockfile")
    exit 0
    ;;
  "run test --")
    [ "${PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD:-}" = "1" ]
    exit 0
    ;;
  *)
    printf 'unexpected bun args: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${TEST_BIN}/bun"

  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "$*" >>"${DOCKER_CALLS}"

case "$*" in
  "image inspect mcr.microsoft.com/playwright:v1.58.2-fixture-noble")
    exit 0
    ;;
  *" sh -lc "*getent*" host.docker.internal"*)
    printf '172.17.0.1\n'
    exit 0
    ;;
  run*)
    exit 0
    ;;
  *)
    printf 'unexpected docker args: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${TEST_BIN}/docker"

  cat >"${TEST_BIN}/mkcert" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "-CAROOT" ]; then
  printf '%s\n' "${MKCERT_CAROOT}"
fi
EOF
  chmod +x "${TEST_BIN}/mkcert"

  export ENSURE_PLAYWRIGHT_BROWSERS="${BATS_TEST_TMPDIR}/ensure-playwright-browsers.sh"
  cat >"${ENSURE_PLAYWRIGHT_BROWSERS}" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${ENSURE_CALLS}"
EOF
  chmod +x "${ENSURE_PLAYWRIGHT_BROWSERS}"

  export PATH="${TEST_BIN}:${PATH}"
  export SSO_E2E_ENABLE_MCP=false
}

@test "SSO E2E runner provisions browsers before tests and disables test-time downloads" {
  export PLATFORM_PLAYWRIGHT_MODE=native

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [ "$(cat "${ENSURE_CALLS}")" = "--execute" ]
  grep -Fq 'install --frozen-lockfile|PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=' "${BUN_CALLS}"
  grep -Fq 'run test --|PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1' "${BUN_CALLS}"
}

@test "SSO E2E runner can skip browser provisioning for focused wrapper tests" {
  export PLATFORM_PLAYWRIGHT_MODE=native
  export SSO_E2E_SKIP_PLAYWRIGHT_INSTALL=1

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [ ! -e "${ENSURE_CALLS}" ]
  grep -Fq 'run test --|PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1' "${BUN_CALLS}"
  [[ "${output}" == *"Skipping Playwright browser install because SSO_E2E_SKIP_PLAYWRIGHT_INSTALL=1"* ]]
}

@test "SSO E2E runner defaults to the matching cached Playwright Docker image" {
  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [ ! -e "${ENSURE_CALLS}" ]
  grep -Fq 'run --rm' "${DOCKER_CALLS}"
  grep -Fq 'mcr.microsoft.com/playwright:v1.58.2-fixture-noble' "${DOCKER_CALLS}"
  grep -Fq 'npx playwright test' "${DOCKER_CALLS}"
}

@test "SSO E2E runner docker mode uses matching Playwright image and container wiring" {
  export PLATFORM_PLAYWRIGHT_MODE=docker

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [ ! -e "${ENSURE_CALLS}" ]
  grep -Fq 'run --rm' "${DOCKER_CALLS}"
  grep -Fq 'mcr.microsoft.com/playwright:v1.58.2-fixture-noble' "${DOCKER_CALLS}"
  grep -Fq -- '-e SSO_E2E_HOST_RESOLVER_RULES=MAP *.127.0.0.1.sslip.io 172.17.0.1,MAP 127.0.0.1.sslip.io 172.17.0.1' "${DOCKER_CALLS}"
  grep -Fq -- '-e NODE_EXTRA_CA_CERTS=/certs/mkcert-rootCA.pem' "${DOCKER_CALLS}"
  grep -Fq 'npx playwright test' "${DOCKER_CALLS}"
}

# ADR 0014: every E2E target is gated on the toggle that decides whether its
# backend exists, "derived in run.sh from tfvar_bool, passed into the
# container". The gate only works if the derived value reaches the Playwright
# process on every path the runner can take; a toggle that stops at a shell
# variable leaves the harness on its default of true, and the suite then fails
# on a surface the profile deliberately never deployed.
write_all_toggles_off_tfvars() {
  export STAGE_TFVARS_FILES="${BATS_TEST_TMPDIR}/all-off.tfvars"
  export OPERATOR_FACTS_FILE="${BATS_TEST_TMPDIR}/no-operator-facts.json"
  cat >"${STAGE_TFVARS_FILES}" <<'TFVARS'
enable_headlamp            = false
enable_victoria_logs       = false
enable_app_repo_sentiment  = false
enable_app_repo_subnetcalc = false
enable_uat_apps            = false
enable_apim_simulator      = false
enable_grafana             = false
enable_hubble              = false
TFVARS
}

harness_toggle_names() {
  sed -nE "s/.*isEnabled\('(SSO_E2E_ENABLE_[A-Z_]+)'.*/\1/p" "${REPO_ROOT}/tests/kubernetes/sso/lib/harness.ts" | LC_ALL=C sort -u
}

install_env_recording_bun() {
  export BUN_ENV="${BATS_TEST_TMPDIR}/bun-env"
  cat >"${TEST_BIN}/bun" <<'EOF_BUN'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  "install --frozen-lockfile") exit 0 ;;
  "run test --" | "run test:headed --") env | grep '^SSO_E2E_ENABLE_' | LC_ALL=C sort >"${BUN_ENV}" ;;
  *)
    printf 'unexpected bun args: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF_BUN
  chmod +x "${TEST_BIN}/bun"
}

@test "every toggle the Playwright harness reads reaches the native run with the derived value" {
  export PLATFORM_PLAYWRIGHT_MODE=native
  export SSO_E2E_SKIP_PLAYWRIGHT_INSTALL=1
  write_all_toggles_off_tfvars
  install_env_recording_bun

  names="$(harness_toggle_names)"
  [ "$(printf '%s\n' "${names}" | wc -l)" -ge 9 ]

  for headed in 0 1; do
    rm -f "${BUN_ENV}"
    HEADED="${headed}" run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ]

    while IFS= read -r name; do
      grep -Fxq "${name}=false" "${BUN_ENV}" || {
        echo "HEADED=${headed}: ${name}=false did not reach the Playwright process; it saw:" >&2
        cat "${BUN_ENV}" >&2
        false
      }
    done <<<"${names}"
  done
}

@test "SSO E2E runner expects APIM when subnetcalc brings it" {
  export PLATFORM_PLAYWRIGHT_MODE=docker
  write_all_toggles_off_tfvars
  sed -i.bak 's/^enable_app_repo_subnetcalc .*/enable_app_repo_subnetcalc = true/' "${STAGE_TFVARS_FILES}"

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  grep -Fq -- '-e SSO_E2E_ENABLE_APIM=true' "${DOCKER_CALLS}"

  printf 'enable_subnetcalc_apim_gateway = false\n' >>"${STAGE_TFVARS_FILES}"
  : >"${DOCKER_CALLS}"
  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  grep -Fq -- '-e SSO_E2E_ENABLE_APIM=false' "${DOCKER_CALLS}"
}

@test "every toggle the Playwright harness reads reaches the docker run with the derived value" {
  export PLATFORM_PLAYWRIGHT_MODE=docker
  write_all_toggles_off_tfvars

  run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]

  while IFS= read -r name; do
    grep -Fq -- "-e ${name}=false" "${DOCKER_CALLS}" || {
      echo "${name}=false was not passed into the container" >&2
      false
    }
  done < <(harness_toggle_names)
}

@test "SSO E2E runner expects MCP exactly when the last apply installed it" {
  unset SSO_E2E_ENABLE_MCP
  write_all_toggles_off_tfvars
  export OPERATOR_FACTS_FILE="${BATS_TEST_TMPDIR}/facts.json"

  local gateway wanted
  while read -r gateway wanted; do
    : >"${DOCKER_CALLS}"
    # The MCP apps need sign-in and one of the two gateways, not sign-in alone.
    jq -n --arg gateway "${gateway}" '{enable_sso: true, enable_apim_simulator: false, enable_agentgateway_ai_gateway: false} | .[$gateway] = ($gateway != "none")' >"${OPERATOR_FACTS_FILE}"
    run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
    grep -Fq -- "-e SSO_E2E_ENABLE_MCP=${wanted}" "${DOCKER_CALLS}" || { echo "${gateway}: wanted ${wanted}"; cat "${DOCKER_CALLS}"; return 1; }
  done <<'CASES'
none false
enable_apim_simulator true
enable_agentgateway_ai_gateway true
CASES
}
