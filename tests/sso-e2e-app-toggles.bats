#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

@test "SSO E2E runner derives app toggles from layered tfvars" {
  python3 - <<'PY' "${REPO_ROOT}"
import pathlib
import sys

repo = pathlib.Path(sys.argv[1])
run_sh = (repo / "tests/kubernetes/sso/run.sh").read_text()
kind_makefile = (repo / "kubernetes/kind/Makefile").read_text()

assert "STAGE_TFVARS_FILES" in run_sh
assert "SSO_E2E_ENABLE_SENTIMENT" in run_sh
assert "SSO_E2E_ENABLE_SUBNETCALC" in run_sh
assert 'enable_app_repo_sentiment' in run_sh
assert 'enable_app_repo_subnetcalc' in run_sh

# #126 moved the tfvars layering out of the recipe and into
# build-sso-e2e-env.sh, which the Makefile evals before passing the result on.
# The local `tfvar_files_joined` this used to assert on has not existed since,
# so the contract checked here is the pass-through, not the variable name.
assert "BUILD_SSO_E2E_ENV" in kind_makefile
assert 'STAGE_TFVARS_FILES="$${STAGE_TFVARS_FILES}"' in kind_makefile
PY
}

@test "SSO working suite requires a data contract for every smoke target" {
  python3 - <<'PY' "${REPO_ROOT}"
import pathlib
import re
import sys

repo = pathlib.Path(sys.argv[1])
harness = (repo / "tests/kubernetes/sso/lib/harness.ts").read_text()
working = (repo / "tests/kubernetes/sso/lib/working.ts").read_text()
run_sh = (repo / "tests/kubernetes/sso/run.sh").read_text()
kind_makefile = (repo / "kubernetes/kind/Makefile").read_text()
lima_makefile = (repo / "kubernetes/lima/Makefile").read_text()

assert "SSO_E2E_PROJECT" in run_sh
assert "--project" in run_sh
assert "check-sso-working" in kind_makefile
assert "check-sso-working" in lima_makefile
assert "SSO_E2E_PROJECT=working" in kind_makefile
assert "SSO_E2E_PROJECT=working" in lima_makefile
assert "hubbleUatServiceMapWorks" in working
assert "HUBBLE_EMPTY_SERVICE_MAP" in working
assert "loginArgocdConsoleIfNeeded" in harness
assert "WORKING_BY_NAME" in working

names = set(re.findall(r"name:\s*'([^']+)'", harness))
for required in (
    "hubble-admin",
    "gitea-admin",
    "argocd-admin",
    "kyverno-admin",
    "apim-admin",
    "sentiment-uat",
    "grafana-launchpad",
):
    assert required in names, required
    assert f"'{required}'" in working, f"working contract missing for {required}"
PY
}

@test "SSO E2E spec filters sentiment and subnetcalc targets by feature toggles" {
  python3 - <<'PY' "${REPO_ROOT}"
import pathlib
import sys

repo = pathlib.Path(sys.argv[1])
spec = (repo / "tests/kubernetes/sso/lib/harness.ts").read_text()

assert "INCLUDE_SENTIMENT" in spec
assert "INCLUDE_SUBNETCALC" in spec
assert "filterTargetByEnabledApps" in spec
assert "sentiment-" in spec
assert "subnetcalc-" in spec
PY
}

@test "every base E2E target is gated on its toggle or is a named stage-900 core surface" {
  # ADR 0014: "Every E2E target must be gated on the toggle that decides
  # whether its backend exists." The test above only checks that the names
  # appear in the harness; this one checks the mapping itself, and that a new
  # target cannot be added without either a gate or a deliberate entry in the
  # core list below.
  run python3 - "${REPO_ROOT}" <<'PY'
import pathlib
import re
import sys

harness = (pathlib.Path(sys.argv[1]) / "tests/kubernetes/sso/lib/harness.ts").read_text(encoding="utf-8")

GATES = {
    "grafana-": "INCLUDE_GRAFANA",
    "hubble-": "INCLUDE_HUBBLE",
    "apim-": "INCLUDE_APIM",
    "sentiment-": "INCLUDE_SENTIMENT",
    "subnetcalc-": "INCLUDE_SUBNETCALC",
}
# Surfaces stage 900 always deploys: identity, Git, GitOps, policy reporting
# and the IDP API. They have no toggle a shipped profile turns off.
CORE = {"keycloak", "gitea-admin", "argocd-admin", "kyverno-admin", "developer-portal-api"}

body = re.search(r"export function filterTargetByEnabledApps\(target: Target\) \{\n(.*?)\n\}", harness, re.S)
assert body, "filterTargetByEnabledApps not found"
rules = dict(re.findall(r"if \(target\.name\.startsWith\('([^']+)'\)\) return (\w+)$", body.group(1), re.M))
assert rules == GATES, f"target gates are {rules}, expected {GATES}"
assert "if (target.segment === 'uat' && !INCLUDE_UAT_APPS) return false" in body.group(1), "uat targets are not gated"
assert body.group(1).rstrip().endswith("return true"), "the filter no longer defaults to keeping core targets"

base = re.search(r"export const BASE_TARGETS: Target\[\] = \[\n(.*?)\n\]\n", harness, re.S)
assert base, "BASE_TARGETS not found"
names = re.findall(r"name: '([^']+)'", base.group(1))
assert len(names) >= 12, f"parsed only {len(names)} base targets"
ungated = {name for name in names if not any(name.startswith(prefix) for prefix in GATES)}
assert ungated == CORE, f"ungated targets {sorted(ungated)} differ from the core list {sorted(CORE)}"

assert "export const TARGETS: Target[] = BASE_TARGETS.filter(filterTargetByEnabledApps)" in harness, "TARGETS no longer applies the filter"
print(f"{len(names)} base targets: {len(names) - len(ungated)} gated, {len(ungated)} core")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"gated, 5 core"* ]]
}
