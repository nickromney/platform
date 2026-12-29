#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export DOCS_CONTENT="${REPO_ROOT}/sites/docs/content"
}

@test "docs site covers current platform app surfaces" {
  [ -f "${DOCS_CONTENT}/apps/apim-simulator.mdx" ]
  [ -f "${DOCS_CONTENT}/apps/platform-mcp.mdx" ]
  [ -f "${DOCS_CONTENT}/apps/idp.mdx" ]

  run grep -R "apps/platform-mcp\\|apps/idp-core\\|apps/idp-mcp\\|apps/idp-sdk" "${DOCS_CONTENT}/apps"
  [ "${status}" -eq 0 ]
}

@test "docs site describes current stage 800/900 observability defaults" {
  run grep -R "VictoriaLogs" "${DOCS_CONTENT}"
  [ "${status}" -eq 0 ]

  [ "${status}" -eq 0 ]
}

@test "docs site describes app-of-apps as each runtime sets it" {
  run grep -E '^enable_app_of_apps[[:space:]]*=[[:space:]]*true' "${REPO_ROOT}/kubernetes/kind/stages/900-sso.tfvars"
  [ "${status}" -eq 0 ]
  run grep -E '^enable_app_of_apps[[:space:]]*=[[:space:]]*false' "${REPO_ROOT}/kubernetes/lima/stages/900-sso.tfvars"
  [ "${status}" -eq 0 ]

  # Pages that explain the switch must name both runtimes.
  local page
  for page in journeys/argocd-gitops.mdx reference/contracts.mdx; do
    run grep -q "On Kind\|on Kind" "${DOCS_CONTENT}/${page}"
    [ "${status}" -eq 0 ]
    run grep -q "On Lima\|on Lima" "${DOCS_CONTENT}/${page}"
    [ "${status}" -eq 0 ]
  done

  run grep -R "enable_app_of_apps = false" "${DOCS_CONTENT}"
  [ "${status}" -ne 0 ]
}

@test "docs site names only repo paths, targets, links, and pins that exist" {
  run node "${REPO_ROOT}/sites/docs/scripts/check-repo-references.mjs"
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  # A run that checked nothing is silent.
  [[ "${output}" == *"repo references are current in "* ]]
}

# docs_check_copy: a clone of the repo with the checker as it is here, which may
# not be committed yet. Prints the clone.
docs_check_copy() {
  local site="${BATS_TEST_TMPDIR}/repo"
  git clone --quiet --no-hardlinks --shared "${REPO_ROOT}" "${site}"
  cp "${REPO_ROOT}"/sites/docs/scripts/* "${site}/sites/docs/scripts/"
  cp -R "${REPO_ROOT}/sites/docs/content" "${site}/sites/docs/"
  cp "${REPO_ROOT}/pyproject.toml" "${REPO_ROOT}/uv.lock" "${site}/"
  # The packages are the ones this run already has.
  printf '%s\n' "${site}"
}

# expect_reports TEXT...: the check fails and says each TEXT.
expect_reports() {
  UV_PROJECT_ENVIRONMENT="${REPO_ROOT}/.venv" run node "${site}/sites/docs/scripts/check-repo-references.mjs"
  [ "${status}" -ne 0 ]
  local expected
  for expected in "$@"; do
    [[ "${output}" == *"${expected}"* ]] || { echo "missing: ${expected}"; echo "${output}"; return 1; }
  done
}

@test "the docs reference check reports each kind of mistake" {
  local site
  site="$(docs_check_copy)"
  cat >>"${site}/sites/docs/content/operations/footguns.mdx" <<'PAGE'

See `sd-wan/lima/README.md`, `sd-wan/`, and `gone-script.sh`.
Argo CD 3.6.1 runs here.
Run `scripts/audit-docker-builds.sh --execute --gone-flag`.
Stage `951` listens on port `4999`, at https://gone.admin.127.0.0.1.sslip.io.
See https://argocd.admin.127.0.0.1.sslip.io:9443 and gone-svc.argocd.svc.cluster.local:80.

```bash
scripts/audit-docker-builds.sh
kubectl get cm x -o jsonpath='{.data.config\\.json}'
go run ./tools/platform-tui/cmd/platform-tui
```

<<<<<<< HEAD
PAGE

  expect_reports \
    "path is not in the repo: sd-wan/lima/README.md" \
    "nothing in the repo is named sd-wan" \
    "nothing in the repo is named gone-script.sh" \
    "argocd is not pinned to 3.6.1" \
    "scripts/audit-docker-builds.sh has no --gone-flag" \
    "there is no stage 951" \
    "nothing this page describes uses port 4999" \
    "the platform has no host gone.admin" \
    "argocd.admin does not answer on port 9443" \
    "nothing in the repo uses gone-svc.argocd.svc.cluster.local:80" \
    "scripts/audit-docker-builds.sh only previews without --execute" \
    "a doubled backslash in a jsonpath matches nothing" \
    "go run needs a go.mod" \
    "conflict marker"
}

@test "the docs reference check finds a wrong command however the page writes it" {
  local site
  site="$(docs_check_copy)"
  cat >>"${site}/sites/docs/content/tutorials/lima-walkthrough.mdx" <<'PAGE'

```console
$ make -C kubernetes/lima gone-prompt
```

~~~bash
sudo make -C kubernetes/lima gone-tilde-sudo
time make -C kubernetes/lima gone-time
if true; then make -C kubernetes/lima gone-then; fi
bash -c 'make -C kubernetes/lima gone-inner'
result="$(make -C kubernetes/lima gone-substitution)"
make -C kubernetes/lima \
  gone-continued
(cd kubernetes/lima && make gone-subshell)
pushd kubernetes/lima && make gone-pushd; popd
make -C kubernetes/lima gone-popd
find . -name x -exec make -C kubernetes/lima gone-exec \;
export KIND_PRELOAD_IMAGES_MODE=on
f() { make --directory=kubernetes/lima gone-function; }
eval "make --directory=kubernetes/lima gone-eval"
make -C kubernetes/lima status # or make -C kubernetes/lima gone-comment
$REPO_ROOT/scripts/gone-variable.sh
make -C kubernetes/lima apply STAGE=950
TG_GONE=1 make -C kubernetes/lima 900 plan
make -C kubernetes/lima 900 apply KIND_WORKER_COUNT=1
~~~

```
make -C kubernetes/lima gone-untagged
```

Indented:

    make -C kubernetes/lima gone-indented

- In a list:

  ```bash
  make -C kubernetes/lima gone-list
  ```

Set `KIND_WORKER_COUNT=1`, or run `make -C kubernetes/lima gone-inline`.
Without code marks, make -C kubernetes/lima gone-prose is still a command.
<Command run="make -C kubernetes/lima gone-attribute" />
Stages from 100 to 960 use port number 4777.
PAGE

  local goal
  local -a expected=()
  for goal in prompt tilde-sudo time then inner substitution continued subshell pushd popd exec function eval comment attribute prose untagged indented list inline; do
    expected+=("no target \"gone-${goal}\" in kubernetes/lima/Makefile")
  done
  expect_reports "${expected[@]}" \
    'path is not in the repo: $REPO_ROOT/scripts/gone-variable.sh' \
    "there is no stage 950" \
    "kubernetes/lima/Makefile does not read TG_GONE" \
    "kubernetes/lima/Makefile does not read KIND_WORKER_COUNT" \
    "there is no stage 960" \
    "nothing this page describes uses port 4777" \
    "KIND_PRELOAD_IMAGES_MODE is read by" \
    "KIND_WORKER_COUNT is read by"
}

# Nothing here has the make -C form, which is found in any line of a page. Each
# mistake is seen only if the page is parsed the way the reader sees it.
@test "the docs reference check reads every kind of code, link and menu entry" {
  local site
  site="$(docs_check_copy)"
  local script="scripts/audit-docker-builds.sh --execute"
  cat >>"${site}/sites/docs/content/operations/footguns.mdx" <<PAGE

Indented:

    ${script} --gone-indented

<pre>${script} --gone-pre</pre>

Read <code>${script} --gone-code</code> here.

<Callout type="warning">
Never run \`${script} --gone-callout\`.
</Callout>

\`\`\`bash
GONE_VARIABLE=1 ${script}
source "\${REPO_ROOT}/scripts/lib/gone-library.sh"
\`\`\`

See [a page](./gone-page), [a heading](#gone-heading), and
[a heading elsewhere](../concepts/minimal#gone-elsewhere).
PAGE
  cp "${site}/sites/docs/content/index.mdx" "${site}/sites/docs/content/operations/gone-from-menu.mdx"
  rm "${site}/sites/docs/content/operations/daily-loop.mdx"

  expect_reports \
    "scripts/audit-docker-builds.sh has no --gone-indented" \
    "scripts/audit-docker-builds.sh has no --gone-pre" \
    "scripts/audit-docker-builds.sh has no --gone-code" \
    "scripts/audit-docker-builds.sh has no --gone-callout" \
    "scripts/audit-docker-builds.sh does not read GONE_VARIABLE" \
    'path is not in the repo: ${REPO_ROOT}/scripts/lib/gone-library.sh' \
    "no page at ./gone-page" \
    "no heading for #gone-heading" \
    "no heading for ../concepts/minimal#gone-elsewhere" \
    "/operations/gone-from-menu is not in the navigation" \
    "/operations/daily-loop has no page"
}

@test "docs site passes its reference rule tests and TypeScript version guard" {
  cd "${REPO_ROOT}/sites/docs"
  run node --test tests/repo-references.test.mjs tests/toolchain.test.mjs
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
}

@test "docs site passes its diagram and navigation integrity check" {
  cd "${REPO_ROOT}/sites/docs"
  run node scripts/check-docs-integrity.mjs
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
}

@test "docs site has no references to removed generated media" {
  run grep -R "generated-media\\|ThemeVideo\\|media:render\\|media:still\\|media:studio" "${REPO_ROOT}/sites/docs"
  [ "${status}" -ne 0 ]
}

@test "source docs describe the canonical Go app layout" {
  run rg -n "app-go|apps/apim-simulator/ui|Python/FastAPI simulator|Python backend" \
    "${REPO_ROOT}/docs" \
    "${REPO_ROOT}/apps/README.md"

  [ "${status}" -ne 0 ]
}

@test "apps README covers the canonical Go apps and shared modules" {
  run python3 - <<'PY'
import os
from pathlib import Path

from tests.app_contracts import (
    apps_readme_go_app_coverage_contract_violations,
    canonical_shared_app_module_names,
)

repo = Path(os.environ["REPO_ROOT"])
violations = apps_readme_go_app_coverage_contract_violations(repo)
assert not violations, violations
print("validated apps README canonical Go app coverage")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated apps README canonical Go app coverage"* ]]
}

@test "docs content tests share apps README coverage helpers" {
  run python3 - <<'PY'
from pathlib import Path

from tests.app_contracts import (
    apps_readme_go_app_coverage_contract_violations,
    canonical_shared_app_module_names,
)

test_file = Path("tests/docs-content-current.bats")
content = test_file.read_text(encoding="utf-8")
test_body = content[
    content.index('\n@test "apps README covers the canonical Go apps and shared modules"'):
    content.index('\n@test "source docs use canonical APIM simulator console asset names"')
]
contract_lines = [
    line
    for line in test_body.splitlines()
    if "apps README coverage policy should move" not in line
]

assert callable(apps_readme_go_app_coverage_contract_violations)
assert callable(canonical_shared_app_module_names)
assert "apps_readme_go_app_coverage_contract_violations" in test_body
assert "canonical_shared_app_module_names" in test_body
assert not any("chatgpt-sim" in line for line in contract_lines), "apps README coverage policy should move to tests/app_contracts.py"
assert not any("shared/apphttp" in line for line in contract_lines), "apps README coverage policy should move to tests/app_contracts.py"

print("validated shared apps README coverage helper usage")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated shared apps README coverage helper usage"* ]]
}

@test "source docs use canonical APIM simulator console asset names" {
  run python3 - <<'PY'
import os
from pathlib import Path

from tests.app_contracts import docs_app_no_npm_apim_asset_contract_violations

repo = Path(os.environ["REPO_ROOT"])
violations = docs_app_no_npm_apim_asset_contract_violations(repo)
assert not violations, violations
PY

  [ "${status}" -eq 0 ]
}

@test "docs content tests share APIM asset contract helpers" {
  run python3 - <<PY
from pathlib import Path

from tests.app_contracts import docs_app_no_npm_apim_asset_contract_violations

repo = Path("${REPO_ROOT}")
content = (repo / "tests" / "docs-content-current.bats").read_text(encoding="utf-8")
contract_lines = [
    line
    for line in content.splitlines()
    if "APIM asset docs policy should move" not in line
]

assert callable(docs_app_no_npm_apim_asset_contract_violations)
assert "docs_app_no_npm_apim_asset_contract_violations" in content
assert not any("apps-no-npm.md" in line for line in contract_lines), "APIM asset docs policy should move to tests/app_contracts.py"
assert not any("styles.css" in line for line in contract_lines), "APIM asset docs policy should move to tests/app_contracts.py"
assert not any("style.css" in line and "APIM" in line for line in contract_lines), "APIM asset docs policy should move to tests/app_contracts.py"

print("validated shared APIM asset docs helper usage")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated shared APIM asset docs helper usage"* ]]
}

@test "ubiquitous language describes sentiment classifier without legacy SST default" {
  run python3 - <<'PY'
import os
from pathlib import Path

text = (Path(os.environ["REPO_ROOT"]) / "docs/ddd/ubiquitous-language.md").read_text()
assert "| classifier | the classification engine | Deterministic lexicon classifier in the default Go runtime; legacy model-backed variants are historical experiments. |" in text
assert "| classifier | the classification model | SST-based analysis engine. |" not in text
PY

  [ "${status}" -eq 0 ]
}

@test "ubiquitous language describes sentiment readiness without legacy warmup default" {
  run python3 - <<'PY'
import os
from pathlib import Path

text = (Path(os.environ["REPO_ROOT"]) / "docs/ddd/ubiquitous-language.md").read_text()
assert "| classifier readiness | whether the classifier can accept requests | The default Go lexicon classifier is available at process start; legacy model-backed warmup is not part of the shipped path. |" in text
assert "| warm on start | preloading the classifier | Readiness state. |" not in text
PY

  [ "${status}" -eq 0 ]
}

@test "ubiquitous language describes subnetcalc lookup without legacy React default" {
  run python3 - <<'PY'
import os
from pathlib import Path

text = (Path(os.environ["REPO_ROOT"]) / "docs/ddd/ubiquitous-language.md").read_text()
expected = (
    "- `lookup` is a **frontend orchestration term**, not a domain term. It is\n"
    "  the browser frontend's name for the composed call over validation,\n"
    "  private-range classification, Cloudflare membership, and subnet info. The\n"
    "  backend does not need a `lookup` endpoint to ship."
)
stale = "the React client's name for the composed call"
assert expected in text
assert stale not in text
PY

  [ "${status}" -eq 0 ]
}

@test "ubiquitous language lists the current service catalog surfaces" {
  run python3 - <<'PY'
import os
from pathlib import Path

from tests.app_contracts import ddd_current_service_catalog_surface_contract_violations

repo = Path(os.environ["REPO_ROOT"])
violations = ddd_current_service_catalog_surface_contract_violations(repo)
assert not violations, violations
PY

  [ "${status}" -eq 0 ]
}

@test "docs content tests share service catalog surface helpers" {
  run python3 - <<PY
from pathlib import Path

from tests.app_contracts import ddd_current_service_catalog_surface_contract_violations

repo = Path("${REPO_ROOT}")
content = (repo / "tests" / "docs-content-current.bats").read_text(encoding="utf-8")
contract_lines = [
    line
    for line in content.splitlines()
    if "service catalog docs policy should move" not in line
]

assert callable(ddd_current_service_catalog_surface_contract_violations)
assert "ddd_current_service_catalog_surface_contract_violations" in content
assert not any("catalog/platform-apps.json" in line for line in contract_lines), "service catalog docs policy should move to tests/app_contracts.py"
assert not any("for app in catalog" in line for line in contract_lines), "service catalog docs policy should move to tests/app_contracts.py"
assert not any("Current app/environment surfaces include" in line for line in contract_lines), "service catalog docs policy should move to tests/app_contracts.py"

print("validated shared service catalog docs helper usage")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated shared service catalog docs helper usage"* ]]
}

@test "DDD contracts describe vanilla browser app shared types" {
  run python3 - <<'PY'
import os
from pathlib import Path

from tests.app_contracts import ddd_shared_browser_types_contract_violations

repo = Path(os.environ["REPO_ROOT"])
violations = ddd_shared_browser_types_contract_violations(repo)
assert not violations, violations
PY

  [ "${status}" -eq 0 ]
}

@test "docs content tests share browser type contract helpers" {
  run python3 - <<PY
from pathlib import Path

from tests.app_contracts import ddd_shared_browser_types_contract_violations

repo = Path("${REPO_ROOT}")
content = (repo / "tests" / "docs-content-current.bats").read_text(encoding="utf-8")
contract_lines = [
    line
    for line in content.splitlines()
    if "browser type docs policy should move" not in line
]

assert callable(ddd_shared_browser_types_contract_violations)
assert "ddd_shared_browser_types_contract_violations" in content
assert not any("Shared browser types:" in line for line in contract_lines), "browser type docs policy should move to tests/app_contracts.py"
assert not any("@subnetcalc/shared-frontend" in line for line in contract_lines), "browser type docs policy should move to tests/app_contracts.py"
assert not any("React and TypeScript-Vite" in line for line in contract_lines), "browser type docs policy should move to tests/app_contracts.py"

print("validated shared browser type docs helper usage")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated shared browser type docs helper usage"* ]]
}

@test "Kubernetes app C4 docs describe shipped Go runtimes" {
  run python3 - <<'PY'
import os
from pathlib import Path

from tests.app_contracts import kubernetes_app_c4_go_runtime_docs_contract_violations

repo = Path(os.environ["REPO_ROOT"])
violations = kubernetes_app_c4_go_runtime_docs_contract_violations(repo)
assert not violations, violations
PY

  [ "${status}" -eq 0 ]
}

@test "docs content tests share Kubernetes app C4 runtime helpers" {
  run python3 - <<PY
from pathlib import Path

from tests.app_contracts import kubernetes_app_c4_go_runtime_docs_contract_violations

repo = Path("${REPO_ROOT}")
content = (repo / "tests" / "docs-content-current.bats").read_text(encoding="utf-8")
contract_lines = [
    line
    for line in content.splitlines()
    if "Kubernetes app C4 docs policy should move" not in line
]

assert callable(kubernetes_app_c4_go_runtime_docs_contract_violations)
assert "kubernetes_app_c4_go_runtime_docs_contract_violations" in content
assert not any("apps-c4.md" in line for line in contract_lines), "Kubernetes app C4 docs policy should move to tests/app_contracts.py"
assert not any("SST classifier" in line for line in contract_lines), "Kubernetes app C4 docs policy should move to tests/app_contracts.py"
assert not any("in-process Go lexicon classifier" in line for line in contract_lines), "Kubernetes app C4 docs policy should move to tests/app_contracts.py"

print("validated shared Kubernetes app C4 docs helper usage")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated shared Kubernetes app C4 docs helper usage"* ]]
}

@test "docs site has reader paths, contracts, and footguns pages in navigation" {
  [ -f "${DOCS_CONTENT}/concepts/reader-paths.mdx" ]
  [ -f "${DOCS_CONTENT}/reference/contracts.mdx" ]
  [ -f "${DOCS_CONTENT}/operations/footguns.mdx" ]

  run grep -E "reader-paths|contracts|footguns" "${REPO_ROOT}/sites/docs/app/_meta.global.tsx"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"reader-paths"* ]]
  [[ "${output}" == *"contracts"* ]]
  [[ "${output}" == *"footguns"* ]]
}

@test "contracts page defines the platform's operational boundaries" {
  run grep -E "Operator entrypoints|Stage shape|GitOps source|Route surface|Identity|Policy|Docs media" "${DOCS_CONTENT}/reference/contracts.mdx"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Operator entrypoints"* ]]
  [[ "${output}" == *"Stage shape"* ]]
  [[ "${output}" == *"GitOps source"* ]]
  [[ "${output}" == *"Route surface"* ]]
  [[ "${output}" == *"Docs media"* ]]
}

@test "reader paths page serves beginners and experienced engineers" {
  run grep -E "TLDR For Experienced Engineers|New To This Project|New To The Technology|Daily Operators" "${DOCS_CONTENT}/concepts/reader-paths.mdx"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"TLDR For Experienced Engineers"* ]]
  [[ "${output}" == *"New To This Project"* ]]
  [[ "${output}" == *"New To The Technology"* ]]
  [[ "${output}" == *"Daily Operators"* ]]
}

@test "footguns page covers high-risk local platform mistakes" {
  run grep -E "Stage And Runtime Gotchas|Kubeconfig Gotchas|GitOps Gotchas|Image Gotchas|Route And Auth Gotchas|Policy Gotchas|Docs Gotchas" "${DOCS_CONTENT}/operations/footguns.mdx"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Stage And Runtime Gotchas"* ]]
  [[ "${output}" == *"Kubeconfig Gotchas"* ]]
  [[ "${output}" == *"GitOps Gotchas"* ]]
  [[ "${output}" == *"Route And Auth Gotchas"* ]]
  [[ "${output}" == *"Docs Gotchas"* ]]
}

@test "docs pages pass the site's own content lint" {
  # Part of make -C sites/docs test, which no gate runs: it installs packages.
  command -v node >/dev/null || skip "node is not installed"
  cd "${REPO_ROOT}/sites/docs"
  run node scripts/content-lint.mjs
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
}

@test "the diagram check ignores how D2 spells its version, but not a change" {
  command -v node >/dev/null || skip "node is not installed"
  local site="${BATS_TEST_TMPDIR}/site" bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${site}/diagrams/d2" "${site}/public" "${bin}"
  printf '# @light public/a-light.svg\n# @dark public/a-dark.svg\n# @layout elk\n# @pad 64\nx\n' >"${site}/diagrams/d2/a.d2"
  cat >"${bin}/d2" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  version) echo "${FAKE_D2_VERSION}" ;;
  validate) ;;
  *) printf '<svg data-d2-version="%s">%s</svg>\n' "${FAKE_D2_VERSION}" "${FAKE_D2_BODY}" ;;
esac
STUB
  chmod +x "${bin}/d2"
  export PATH="${bin}:${PATH}" FAKE_D2_VERSION=0.7.1 FAKE_D2_BODY=drawing
  local script="${REPO_ROOT}/sites/docs/scripts/generate-d2-diagrams.mjs"
  cd "${site}"
  node "${script}"

  FAKE_D2_VERSION=v0.7.1 run node "${script}" --check
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }

  FAKE_D2_BODY=other run node "${script}" --check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"public/a-light.svg is stale"* ]]

  FAKE_D2_VERSION=0.12.0 FAKE_D2_BODY=other run node "${script}" --check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"D2 0.7.1 is required and 0.12.0 was found"* ]]
}
