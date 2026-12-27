#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/scripts/check-repo-version.sh"
  export FIXTURE_ROOT="${BATS_TEST_TMPDIR}/repo"
  export GITHUB_FIXTURES="${BATS_TEST_TMPDIR}/github"
  export NPM_FIXTURES="${BATS_TEST_TMPDIR}/npm"
  export FAKE_BIN="${BATS_TEST_TMPDIR}/bin"

  mkdir -p "${FIXTURE_ROOT}/.github/workflows"
  mkdir -p "${FIXTURE_ROOT}/apps/demo"
  mkdir -p "${FIXTURE_ROOT}/apps/sentiment"
  mkdir -p "${FIXTURE_ROOT}/apps/subnetcalc"
  mkdir -p "${FIXTURE_ROOT}/apps/apim-simulator/app"
  mkdir -p "${FIXTURE_ROOT}/apps/demo/frontend-react/dist"
  mkdir -p "${FIXTURE_ROOT}/apps/demo/frontend-typescript-vite/dist"
  mkdir -p "${FIXTURE_ROOT}/apps/demo/frontend-react/dist/assets"
  mkdir -p "${FIXTURE_ROOT}/apps/demo/frontend-typescript-vite/dist/assets"
  mkdir -p "${FIXTURE_ROOT}/apps/demo/frontend-react/node_modules"
  mkdir -p "${FIXTURE_ROOT}/apps/demo/frontend-typescript-vite/node_modules"
  mkdir -p "${FAKE_BIN}"

  cat >"${FAKE_BIN}/bun" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "pm" && "${2:-}" == "ls" ]]; then
  if [[ ! -f .package-count ]]; then
    echo "missing .package-count in ${PWD}" >&2
    exit 1
  fi

  count="$(tr -d '[:space:]' < .package-count)"
  printf '%s node_modules (%s)\n' "${PWD}" "${count}"
  exit 0
fi

echo "unsupported fake bun command: $*" >&2
exit 1
EOF
  chmod +x "${FAKE_BIN}/bun"
  export PATH="${FAKE_BIN}:${PATH}"

  cat >"${FIXTURE_ROOT}/.github/workflows/release.yml" <<'EOF'
name: Release
jobs:
  semantic-release:
    steps:
      - uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2
      - uses: actions/setup-node@48b55a011bda9f5d6aeb4c2d9c7362e8dae4041e # v6.4.0
EOF

  cat >"${FIXTURE_ROOT}/apps/demo/.npmrc" <<'EOF'
min-release-age=7
EOF

  cat >"${FIXTURE_ROOT}/apps/demo/bunfig.toml" <<'EOF'
[install]
minimumReleaseAge = 604800
EOF

  cat >"${FIXTURE_ROOT}/apps/demo/pyproject.toml" <<'EOF'
[project]
name = "demo"
version = "0.1.0"

[tool.uv]
exclude-newer = "7 days"
EOF

  touch "${FIXTURE_ROOT}/apps/apim-simulator/app/Dockerfile"
  cat >"${FIXTURE_ROOT}/apps/apim-simulator/app/go.mod" <<'EOF'
module platform.local/apim-simulator

go 1.26
EOF
  cat >"${FIXTURE_ROOT}/apps/apim-simulator/catalog-info.yaml" <<'EOF'
apiVersion: backstage.io/v1alpha1
kind: Component
metadata:
  name: apim-simulator
spec:
  type: service
  lifecycle: local
  owner: group:default/platform
EOF

  cat >"${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" <<'EOF'
{
  "frontends": [
    {
      "name": "frontend-react",
      "path": "apps/demo/frontend-react",
      "max_installed_packages": 240,
      "max_dist_asset_raw_bytes": 4096,
      "max_dist_asset_gzip_bytes": 1024,
      "max_initial_asset_raw_bytes": 4096,
      "max_initial_asset_gzip_bytes": 1024
    },
    {
      "name": "frontend-typescript-vite",
      "path": "apps/demo/frontend-typescript-vite",
      "max_installed_packages": 124,
      "max_dist_asset_raw_bytes": 4096,
      "max_dist_asset_gzip_bytes": 1024,
      "max_initial_asset_raw_bytes": 4096,
      "max_initial_asset_gzip_bytes": 1024
    }
  ]
}
EOF

  cat >"${FIXTURE_ROOT}/apps/demo/frontend-react/dist/index.html" <<'EOF'
<!doctype html>
<html>
  <head>
    <script type="module" src="/assets/index.js"></script>
  </head>
</html>
EOF

  cat >"${FIXTURE_ROOT}/apps/demo/frontend-typescript-vite/dist/index.html" <<'EOF'
<!doctype html>
<html>
  <head>
    <script type="module" src="/assets/index.js"></script>
  </head>
</html>
EOF

  printf '240\n' >"${FIXTURE_ROOT}/apps/demo/frontend-react/.package-count"
  printf '124\n' >"${FIXTURE_ROOT}/apps/demo/frontend-typescript-vite/.package-count"

  uv run --locked --project "${REPO_ROOT}" python - <<'PY' "${FIXTURE_ROOT}"
from pathlib import Path
import sys

root = Path(sys.argv[1])
payload = bytes(range(256)) * 4

for rel in (
    "apps/demo/frontend-react/dist/assets/index.js",
    "apps/demo/frontend-typescript-vite/dist/assets/index.js",
):
    (root / rel).write_bytes(payload)
PY

  mkdir -p "${GITHUB_FIXTURES}/repos/actions/checkout/commits"
  mkdir -p "${GITHUB_FIXTURES}/repos/actions/setup-node/commits"
  printf '{"sha":"de0fac2e4500dabe0009e67214ff5f5447ce83dd"}\n' >"${GITHUB_FIXTURES}/repos/actions/checkout/commits/v6.0.2"
  printf '{"sha":"48b55a011bda9f5d6aeb4c2d9c7362e8dae4041e"}\n' >"${GITHUB_FIXTURES}/repos/actions/setup-node/commits/v6.4.0"
}

@test "check-version passes with matching workflow pins and dependency age gates" {
  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"actions/checkout v6.0.2 resolves to the pinned SHA"* ]]
  [[ "${output}" == *"apim-simulator is integrated under apps/apim-simulator as a go app"* ]]
  [[ "${output}" == *"All .npmrc files set min-release-age=7"* ]]
  [[ "${output}" == *"All bunfig.toml files set minimumReleaseAge=604800"* ]]
  [[ "${output}" == *"All uv-managed pyproject.toml files set exclude-newer='7 days'"* ]]
  [[ "${output}" == *"All version checks passed."* ]]
  [[ "${output}" != *"has no effect when used outside of a project"* ]]
}

@test "check-version fails when a dependency age gate drifts" {
  cat >"${FIXTURE_ROOT}/apps/demo/.npmrc" <<'EOF'
min-release-age=3
EOF

  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *".npmrc min-release-age gates are not synchronized"* ]]
  [[ "${output}" == *"version check(s) failed."* ]]
}

@test "check-version reports frontend package and bundle budgets" {
  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"frontend-react: installed packages 240 <= 240"* ]]
  [[ "${output}" == *"frontend-typescript-vite: installed packages 124 <= 124"* ]]
  [[ "${output}" == *"frontend-react: initial asset raw bytes"* ]]
  [[ "${output}" == *"All frontend package and bundle budgets passed."* ]]
}

@test "check-version batches workflow action parsing when upstream resolution is skipped" {
  mkdir -p "${FIXTURE_ROOT}/templates/platform-service/content/.gitea/workflows"

  cat >"${FIXTURE_ROOT}/.github/workflows/build.yml" <<'EOF'
name: Build
jobs:
  build:
    steps:
      - uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2
EOF

  cat >"${FIXTURE_ROOT}/templates/platform-service/content/.gitea/workflows/review-environment.yaml" <<'EOF'
name: Review environment
jobs:
  review:
    steps:
      - uses: actions/setup-node@48b55a011bda9f5d6aeb4c2d9c7362e8dae4041e # v6.4.0
EOF

  real_uv_path="$(command -v uv)"
  export REAL_UV_PATH="${real_uv_path}"
  export UV_CALL_LOG="${BATS_TEST_TMPDIR}/uv-calls.log"
  cat >"${FAKE_BIN}/uv" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

{
  first=1
  for arg in "$@"; do
    if [[ "${first}" == "1" ]]; then
      first=0
    else
      printf '\t'
    fi
    printf '%s' "${arg}"
  done
  printf '\n'
} >>"${UV_CALL_LOG}"

exec "${REAL_UV_PATH}" "$@"
EOF
  chmod +x "${FAKE_BIN}/uv"

  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_SKIP_UPSTREAM=1 \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  workflow_scan_count="$(
    awk -F '\t' -v root="${FIXTURE_ROOT}" '
      $1 == "run" && $2 == "--locked" && $3 == "--project" && $5 == "python" && $6 == "-" && index($7, root "/") == 1 && $7 ~ /\.(yml|yaml)$/ {
        count += 1
      }
      END { print count + 0 }
    ' "${UV_CALL_LOG}"
  )"
  [ "${workflow_scan_count}" -eq 1 ]
}

@test "check-version fails when a frontend package budget regresses" {
  cat >"${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" <<'EOF'
{
  "frontends": [
    {
      "name": "frontend-react",
      "path": "apps/demo/frontend-react",
      "max_installed_packages": 200,
      "max_dist_asset_raw_bytes": 4096,
      "max_dist_asset_gzip_bytes": 1024,
      "max_initial_asset_raw_bytes": 4096,
      "max_initial_asset_gzip_bytes": 1024
    }
  ]
}
EOF

  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"frontend-react: installed packages 240 exceed budget 200"* ]]
  [[ "${output}" == *"version check(s) failed."* ]]
}

write_shell_ui_pin() {
  local target="$1"
  local version="$2"

  mkdir -p "$(dirname "${target}")"
  cat >"${target}" <<EOF
<link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/@social-5h3ll/5h3ll-ui@${version}/dist/5h3ll_ui.cdn.min.css">
<script src="https://cdn.jsdelivr.net/npm/@social-5h3ll/5h3ll-ui@${version}/dist/js/all.min.js" defer></script>
EOF
}

write_shell_ui_packument() {
  local recent
  recent="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

  mkdir -p "${NPM_FIXTURES}/@social-5h3ll"
  cat >"${NPM_FIXTURES}/@social-5h3ll/5h3ll-ui" <<EOF
{
  "dist-tags": {"latest": "0.2.0"},
  "time": {
    "created": "2026-06-06T00:00:00Z",
    "modified": "${recent}",
    "0.1.3": "2026-06-08T17:55:04Z",
    "0.1.4": "2026-06-08T21:59:37Z",
    "0.2.0": "${recent}"
  }
}
EOF
}

@test "check-version passes when the 5h3ll-ui pin matches the newest mature release" {
  write_shell_ui_pin "${FIXTURE_ROOT}/apps/demo/web/index.html" "0.1.4"
  write_shell_ui_packument

  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    CHECK_VERSION_NPM_REGISTRY_BASE="file://${NPM_FIXTURES}" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"@social-5h3ll/5h3ll-ui@0.1.4 is pinned consistently across 1 file(s)"* ]]
  [[ "${output}" == *"@social-5h3ll/5h3ll-ui@0.1.4 matches the newest release past the 7-day age gate"* ]]
  [[ "${output}" == *"All version checks passed."* ]]
}

@test "check-version fails when the 5h3ll-ui pin is behind a mature release" {
  write_shell_ui_pin "${FIXTURE_ROOT}/apps/demo/web/index.html" "0.1.3"
  write_shell_ui_packument

  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    CHECK_VERSION_NPM_REGISTRY_BASE="file://${NPM_FIXTURES}" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"@social-5h3ll/5h3ll-ui@0.1.3 is behind 0.1.4, the newest release past the 7-day age gate"* ]]
  [[ "${output}" == *"version check(s) failed."* ]]
}

@test "check-version fails when 5h3ll-ui pins drift across files" {
  write_shell_ui_pin "${FIXTURE_ROOT}/apps/demo/web/index.html" "0.1.4"
  write_shell_ui_pin "${FIXTURE_ROOT}/apps/sentiment/web/index.html" "0.1.3"

  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    CHECK_VERSION_NPM_REGISTRY_BASE="file://${NPM_FIXTURES}" \
    "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"@social-5h3ll/5h3ll-ui CDN pins are not synchronized across the repo"* ]]
  [[ "${output}" == *"version check(s) failed."* ]]
}

write_vendored_asset_fixture() {
  local version="$1"
  local manifest_version="$2"
  local sha_override="${3:-}"
  local asset_dir="${FIXTURE_ROOT}/tools/vendor-demo"
  local asset_file="${asset_dir}/static/demo.min.js"
  local sha

  mkdir -p "${asset_dir}/static"
  printf 'var demo=function(){"use strict";const Q={config:{version:"%s"}};return Q}();\n' "${version}" >"${asset_file}"

  if [[ -n "${sha_override}" ]]; then
    sha="${sha_override}"
  else
    sha="$(shasum -a 256 "${asset_file}" | awk '{print $1}')"
  fi

  cat >"${asset_dir}/vendored-assets.json" <<EOF
{
  "assets": [
    {
      "package": "demo-lib",
      "registry": "npm",
      "version": "${manifest_version}",
      "path": "static/demo.min.js",
      "sha256": "${sha}",
      "tarball": "https://registry.example.invalid/demo-lib/-/demo-lib-${manifest_version}.tgz",
      "tarball_sha256": "0000000000000000000000000000000000000000000000000000000000000000",
      "tarball_member": "package/dist/demo.min.js"
    }
  ]
}
EOF
}

write_vendored_packument() {
  local latest="$1"
  local recent
  recent="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

  mkdir -p "${NPM_FIXTURES}"
  cat >"${NPM_FIXTURES}/demo-lib" <<EOF
{
  "dist-tags": {"latest": "${latest}", "next": "4.0.0"},
  "time": {
    "created": "2026-01-01T00:00:00Z",
    "modified": "${recent}",
    "1.2.2": "2026-02-01T00:00:00Z",
    "1.2.3": "2026-03-01T00:00:00Z",
    "4.0.0": "2026-04-01T00:00:00Z",
    "4.1.0": "${recent}"
  }
}
EOF
}

run_vendored_asset_check() {
  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    CHECK_VERSION_NPM_REGISTRY_BASE="file://${NPM_FIXTURES}" \
    CHECK_VERSION_VENDORED_ASSETS_MANIFEST="${FIXTURE_ROOT}/tools/vendor-demo/vendored-assets.json" \
    "${SCRIPT}" --execute
}

@test "check-version passes when a vendored asset matches its manifest and the stable line" {
  write_vendored_asset_fixture "1.2.3" "1.2.3"
  write_vendored_packument "1.2.3"

  run_vendored_asset_check

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"demo-lib@1.2.3: tools/vendor-demo/static/demo.min.js matches the manifest sha256 pin"* ]]
  [[ "${output}" == *"embedded version marker in tools/vendor-demo/static/demo.min.js agrees with the manifest"* ]]
  [[ "${output}" == *"demo-lib@1.2.3 matches the newest demo-lib release past the 7-day age gate"* ]]
  [[ "${output}" == *"All version checks passed."* ]]
}

@test "check-version fails when a vendored asset does not match its recorded sha256" {
  write_vendored_asset_fixture "1.2.3" "1.2.3" "0000000000000000000000000000000000000000000000000000000000000000"
  write_vendored_packument "1.2.3"

  run_vendored_asset_check

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"does not match the manifest pin"* ]]
  [[ "${output}" == *"version check(s) failed."* ]]
}

@test "check-version fails when a vendored bundle reports a different version than the manifest" {
  write_vendored_asset_fixture "1.2.2" "1.2.3"
  write_vendored_packument "1.2.3"

  run_vendored_asset_check

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"reports version 1.2.2, but the manifest pins 1.2.3"* ]]
  [[ "${output}" == *"version check(s) failed."* ]]
}

@test "check-version fails when a vendored asset is behind its stable line" {
  write_vendored_asset_fixture "1.2.2" "1.2.2"
  write_vendored_packument "1.2.3"

  run_vendored_asset_check

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"demo-lib@1.2.2 is behind 1.2.3, the newest release past the 7-day age gate"* ]]
  [[ "${output}" == *"version check(s) failed."* ]]
}

@test "check-version ignores a newer major published outside the latest dist-tag" {
  write_vendored_asset_fixture "1.2.3" "1.2.3"
  write_vendored_packument "1.2.3"

  run_vendored_asset_check

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"is behind 4.0.0"* ]]
  [[ "${output}" == *"demo-lib@1.2.3 matches the newest demo-lib release past the 7-day age gate"* ]]
}

@test "check-version warns when the stable dist-tag moves to a newer major line" {
  write_vendored_asset_fixture "1.2.3" "1.2.3"
  write_vendored_packument "4.0.0"

  run_vendored_asset_check

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"demo-lib@1.2.3 is off the demo-lib stable line; dist-tag latest is 4.0.0"* ]]
}

@test "check-version parses with the system Bash heredoc parser" {
  run /bin/bash -n "${SCRIPT}"
  [ "$status" -eq 0 ]
}

check_version_fixture() {
  run env \
    CHECK_VERSION_REPO_ROOT="${FIXTURE_ROOT}" \
    CHECK_VERSION_FRONTEND_BUDGETS_FILE="${FIXTURE_ROOT}/apps/demo/frontend-budgets.json" \
    CHECK_VERSION_GITHUB_API_BASE="file://${GITHUB_FIXTURES}" \
    "$@" \
    "${SCRIPT}" --execute
}

@test "check-version warns and carries on when an action selector cannot be resolved upstream" {
  rm "${GITHUB_FIXTURES}/repos/actions/checkout/commits/v6.0.2"

  check_version_fixture CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"could not resolve actions/checkout v6.0.2"* ]]
  [[ "${output}" == *"actions/setup-node v6.4.0 resolves to the pinned SHA"* ]]
  [[ "${output}" == *"apim-simulator is integrated"* ]]
  [[ "${output}" != *"has no external GitHub Actions"* ]]
}

@test "check-version names each workflow that uses no external action, and only those" {
  printf 'name: Local\njobs:\n  a:\n    steps:\n      - run: make lint\n' >"${FIXTURE_ROOT}/.github/workflows/a-local.yml"
  printf 'name: Last\njobs:\n  z:\n    steps:\n      - run: make test\n' >"${FIXTURE_ROOT}/.github/workflows/z-last.yml"

  check_version_fixture

  [ "${status}" -eq 0 ]
  [[ "${output}" == *".github/workflows/a-local.yml has no external GitHub Actions"* ]]
  [[ "${output}" == *".github/workflows/z-last.yml has no external GitHub Actions"* ]]
  [[ "${output}" != *"release.yml has no external GitHub Actions"* ]]
  [ "$(grep -c 'has no external GitHub Actions' <<<"${output}")" -eq 2 ]
}

@test "check-version fails when any one of the integrated apim-simulator files is missing" {
  local missing
  for missing in app/go.mod app/Dockerfile catalog-info.yaml; do
    cp -R "${FIXTURE_ROOT}/apps/apim-simulator" "${BATS_TEST_TMPDIR}/apim-copy"
    rm "${BATS_TEST_TMPDIR}/apim-copy/${missing}"

    check_version_fixture \
      CHECK_VERSION_WORKFLOW_FILE="${FIXTURE_ROOT}/.github/workflows/release.yml" \
      CHECK_VERSION_APIM_SIMULATOR_VENDOR_DIR="${BATS_TEST_TMPDIR}/apim-copy"

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"expected app/go.mod, app/Dockerfile, and catalog-info.yaml under ${BATS_TEST_TMPDIR}/apim-copy"* ]]
    rm -rf "${BATS_TEST_TMPDIR}/apim-copy"
  done
}

# Accepted equivalent for scripts/check-repo-version.sh: `return 0` -> `return 1`
# in workflow_files when CHECK_VERSION_WORKFLOW_FILE is set. Its only caller
# reads it through process substitution, which discards the status.


@test "every package root in the repo carries its own cooldown file" {
  local lock root missing="" roots=0
  while IFS= read -r lock; do
    root="$(dirname "${lock}")"
    roots=$((roots + 1))
    grep -Eqx 'minimumReleaseAge = 604800' "${REPO_ROOT}/${root}/bunfig.toml" 2>/dev/null || missing+=" ${root}/bunfig.toml"
  done < <(git -C "${REPO_ROOT}" ls-files '*bun.lock')
  while IFS= read -r lock; do
    root="$(dirname "${lock}")"
    # A Bun root is covered above, and a package without dependencies installs nothing.
    [ ! -e "${REPO_ROOT}/${root}/bun.lock" ] || continue
    jq -e '(.dependencies // {}) + (.devDependencies // {}) | length > 0' "${REPO_ROOT}/${lock}" >/dev/null || continue
    roots=$((roots + 1))
    grep -Eqx 'min-release-age=7' "${REPO_ROOT}/${root}/.npmrc" 2>/dev/null || missing+=" ${root}/.npmrc"
  done < <(git -C "${REPO_ROOT}" ls-files '*package.json')
  [ "${roots}" -ge 4 ]
  [ -z "${missing}" ] || { echo "missing or wrong:${missing}"; return 1; }
}

# image_build_sources: every Dockerfile, and every script one of them copies in.
image_build_sources() {
  local dockerfile context script
  while IFS= read -r dockerfile; do
    printf '%s\n' "${dockerfile}"
    context="$(dirname "${dockerfile}")"
    while IFS= read -r script; do
      for script in "${context}/${script}" "${script}"; do
        [ ! -f "${REPO_ROOT}/${script}" ] || { printf '%s\n' "${script}"; break; }
      done
    done < <(grep -E '^(COPY|ADD|RUN) ' "${REPO_ROOT}/${dockerfile}" | grep -oE '[A-Za-z0-9_./-]+\.sh' || true)
  done < <(git -C "${REPO_ROOT}" ls-files | grep -iE '(^|[/.])(Dockerfile|Containerfile)$') | sort -u
}

# ungated_installs FILE...: npm, Bun, uv and pip installs with no age limit.
ungated_installs() {
  perl -0777 -ne '
    s/\\\n/ /g;
    for (split /\n/) {
      next if /^\s*#/;
      next unless m{(?<![\w/-])(npm (ci|i|install|exec)|npx|pnpm|yarn|bun (install|i|add|x)|bunx|uv (sync|add|run|pip|tool (install|run))|uvx|pip3? install|pipx)\b};
      next if /--exclude-newer/ or /HOME="\$\{cooldown_home\}"/;
      print "$ARGV: $_\n";
    }' "$@"
}

@test "every package an image build installs is held to the cooldown" {
  local -a sources=()
  while IFS= read -r file; do sources+=("${REPO_ROOT}/${file}"); done < <(image_build_sources)

  [[ " ${sources[*]} " == *"/.devcontainer/install-toolchain.sh "* ]]
  run ungated_installs "${sources[@]}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ] || { echo "${output}"; return 1; }
  # The home that the check above accepts has to carry the limit.
  grep -Fq "'[install]\nminimumReleaseAge = 604800\n' >\"\${cooldown_home}/.bunfig.toml\"" \
    "${REPO_ROOT}/.devcontainer/install-toolchain.sh"
}

@test "the image install check sees each installer, split lines included" {
  local file="${BATS_TEST_TMPDIR}/install.sh"

  while IFS= read -r line; do
    printf "%b\n" "${line}" >"${file}"
    [ -n "$(ungated_installs "${file}")" ] || { echo "missed: ${line}"; return 1; }
  done <<'CASES'
npm ci
RUN bun install --frozen-lockfile
HOME=/x bun x playwright@1.66.1 install-deps
UV_TOOL_DIR=/x \\\n  uv tool install yamllint==1
uv sync --locked
pip install yamllint
CASES
  printf 'uv tool install \\\n  --exclude-newer "7 days" yamllint==1\n# npm ci\n' >"${file}"
  [ -z "$(ungated_installs "${file}")" ]
}
