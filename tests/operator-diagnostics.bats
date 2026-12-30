#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

@test "gateway URL diagnostics avoid unknown placeholders for missing status fields" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-gateway-urls.sh"

  run rg -n ':-unknown|desired=\$\{desired:-unknown\}|Programmed=\$\{programmed:-unknown\}|Certificate Ready=\$\{cert_ready:-unknown\}|Accepted=\$\{accepted:-unknown\}' "${script}"
  [ "${status}" -ne 0 ]

  run rg -n 'not reported' "${script}"
  [ "${status}" -eq 0 ]
}

@test "operator diagnostic fallbacks avoid unknown placeholders" {
  run rg -n ':-unknown|unknown-context|mode unknown|status unknown|echo "unknown"|printf "unknown\\n"|version: \$\{[^}]+:-unknown\}|MemTotal=\$\{[^}]+:-unknown\}|Skipping \$\$vm \(\$\{status:-unknown\}\)' \
    "${REPO_ROOT}/terraform/kubernetes/scripts/check-sso.sh" \
    "${REPO_ROOT}/terraform/kubernetes/scripts/check-security.sh" \
    "${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh" \
    "${REPO_ROOT}/terraform/kubernetes/scripts/hubble-observe-cilium-policies.sh" \
    "${REPO_ROOT}/kubernetes/kind/scripts/render-operator-overrides.sh" \
    "${REPO_ROOT}/kubernetes/lima/Makefile"

  [ "${status}" -ne 0 ]
}

@test "Hubble flow summaries avoid unknown placeholders for missing flow fields" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/hubble-summarise-flows.sh"

  run rg -n '"unknown"|"UNKNOWN"|else "unknown"|// "UNKNOWN"' "${script}"
  [ "${status}" -ne 0 ]

  run rg -n 'not reported|unclassified' "${script}"
  [ "${status}" -eq 0 ]
}

@test "OIDC recovery drill state defaults avoid unknown placeholders" {
  run rg -n 'PRE_STATE="unknown"|POST_STATE="unknown"' \
    "${REPO_ROOT}/terraform/kubernetes/scripts/exercise-kind-oidc-recovery.sh" \
    "${REPO_ROOT}/kubernetes/lima/scripts/exercise-k3s-oidc-recovery.sh"

  [ "${status}" -ne 0 ]

  run rg -n 'PRE_STATE="not_checked"|POST_STATE="not_checked"' \
    "${REPO_ROOT}/terraform/kubernetes/scripts/exercise-kind-oidc-recovery.sh" \
    "${REPO_ROOT}/kubernetes/lima/scripts/exercise-k3s-oidc-recovery.sh"

  [ "${status}" -eq 0 ]
}

@test "operator diagnostics avoid residual unknown placeholders in user-facing fallbacks" {
  run rg -n ':-unknown|<unknown>|echo unknown|echo "unknown"|printf "unknown\\n"|// "Unknown"' \
    "${REPO_ROOT}/kubernetes/kind/scripts/audit-bootstrap.sh" \
    "${REPO_ROOT}/tests/observability-log-quality.bats" \
    "${REPO_ROOT}/apps/sentiment/tests/test-tls.sh"

  [ "${status}" -ne 0 ]

  run rg -n 'not reported|no cipher reported' \
    "${REPO_ROOT}/kubernetes/kind/scripts/audit-bootstrap.sh" \
    "${REPO_ROOT}/tests/observability-log-quality.bats" \
    "${REPO_ROOT}/apps/sentiment/tests/test-tls.sh"

  [ "${status}" -eq 0 ]
}

@test "check-cluster does not end on a tick after warnings" {
  mkdir -p "${BATS_TEST_TMPDIR}/cluster-bin"
  cat >"${BATS_TEST_TMPDIR}/cluster-bin/curl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  */repos) echo '[{"name":"policies"},{"name":"sentiment"},{"name":"subnetcalc"}]' ;;
  *) echo '{"tags":["1"]}' ;;
esac
EOF
  cat >"${BATS_TEST_TMPDIR}/cluster-bin/kubectl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *applications*) printf 'web\tSynced\t%s\n' "${STUB_HEALTH}" ;;
  *"get pods"*) printf 'web-1\tRunning\t\n' ;;
esac
EOF
  chmod +x "${BATS_TEST_TMPDIR}/cluster-bin/"*

  local health
  for health in Healthy Degraded; do
    run env STUB_HEALTH="${health}" GITEA_PWD=x PLATFORM_ADMIN_PASSWORD=x PATH="${BATS_TEST_TMPDIR}/cluster-bin:${PATH}" \
      "${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster.sh" --execute
    [ "${status}" -eq 0 ]
    if [ "${health}" = Healthy ]; then
      [[ "${output}" == *"Debug check complete"* ]]
    else
      [[ "${output}" != *"Debug check complete"* ]]
      [[ "${output}" == *"finished with 1 warning(s)"* ]]
    fi
  done
}
