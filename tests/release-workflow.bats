#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export RELEASE_VERSION
  RELEASE_VERSION="$(tr -d '[:space:]' <"${REPO_ROOT}/VERSION")"
  export TAG_TEST_VERSION="9.9.9"
  export TAG_TEST_NAME="v${TAG_TEST_VERSION}"
  export TAG_TEST_VERSION_FILE="${BATS_TEST_TMPDIR}/VERSION"
  printf '%s\n' "${TAG_TEST_VERSION}" >"${TAG_TEST_VERSION_FILE}"
}

teardown() {
  git -C "${REPO_ROOT}" tag -d "${TAG_TEST_NAME}" >/dev/null 2>&1 || true
}

@test "release workflow pins GitHub Actions by SHA" {
  run uv run --locked --project "${REPO_ROOT}" python - "${REPO_ROOT}/.github/workflows/release.yml" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
expected = {
    "actions/checkout": ("3d3c42e5aac5ba805825da76410c181273ba90b1", "v7.0.1"),
    "actions/setup-node": ("8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce", "v7.2.0"),
}

for repo, (sha, selector) in expected.items():
    match = re.search(
        rf"uses:\s*{re.escape(repo)}@([0-9a-f]{{40}})(?:\s*#\s*(v[^\s]+))?",
        text,
    )
    assert match, repo
    assert match.group(1) == sha, (repo, match.group(1), sha)
    assert match.group(2) == selector, (repo, match.group(2), selector)
PY

  [ "${status}" -eq 0 ]
}

@test "the hardening table names the release workflow's pinned actions" {
  run uv run --locked --project "${REPO_ROOT}" python - "${REPO_ROOT}" <<'PY'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
workflow = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
table = (root / "sites/docs/content/security/hardening-choices.mdx").read_text(encoding="utf-8")
pins = set(re.findall(r"uses:\s*(\S+)@([0-9a-f]{40})\s*#\s*(\S+)", workflow))
assert pins, "no pinned actions found"
rows = set(re.findall(r"\| `release\.yml` \| `([^`]+)` \| `([^`]+)` \| `([^`]+)` \|", table))
assert rows == pins, (rows, pins)
PY

  [ "${status}" -eq 0 ]
}

@test "the release job installs exact versions from a lockfile, before it is given a token" {
  run uv run --locked --project "${REPO_ROOT}" python - "${REPO_ROOT}" <<'PY'
import json
import re
import sys
from pathlib import Path

import yaml

root = Path(sys.argv[1])
tools = root / "scripts/ci/release"
package = json.loads((tools / "package.json").read_text(encoding="utf-8"))
lock = json.loads((tools / "package-lock.json").read_text(encoding="utf-8"))["packages"]
stub = package["dependencies"].pop("@semantic-release/npm")
assert stub == "file:./unused-npm-plugin", stub
for name, version in package["dependencies"].items():
    assert re.fullmatch(r"\d+\.\d+\.\d+", version), f"{name} is not pinned: {version}"
    assert lock[f"node_modules/{name}"]["version"] == version, name
for path, entry in lock.items():
    if path.startswith("node_modules/") and not entry.get("link"):
        assert entry.get("integrity"), f"{path} has no integrity hash"

config = json.loads((root / ".releaserc.json").read_text(encoding="utf-8"))
used = {plugin[0] for plugin in config["plugins"]}
assert used <= set(package["dependencies"]), used
assert lock["node_modules/@semantic-release/npm"].get("link"), "the unused npm plugin is no longer the local stub"

steps = yaml.safe_load((root / ".github/workflows/release.yml").read_text(encoding="utf-8"))["jobs"]["semantic-release"]["steps"]
runs = [step for step in steps if "run" in step]
assert not [step["run"] for step in runs if re.search(r"\b(npx|npm (install|i|exec)|bunx|yarn|pnpm)\b", step["run"])]
install = next(step for step in runs if "npm ci" in step["run"])
assert "--ignore-scripts" in install["run"] and "--prefix scripts/ci/release" in install["run"]
assert "env" not in install

node = next(step["with"]["node-version"] for step in steps if "setup-node" in step.get("uses", ""))
assert f"^{node}." in lock["node_modules/semantic-release"]["engines"]["node"], "the workflow's Node cannot run semantic-release"
PY

  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
}

@test "the Node floor compares versions, not each number on its own" {
  local version
  for version in 22.23.4 22.23.5 22.24.0 23.0.0 26.1.0; do
    run node "${REPO_ROOT}/scripts/ci/check-node-floor.cjs" "${version}"
    [ "${status}" -eq 0 ] || { echo "${version} was refused"; false; }
  done
  for version in 22.23.3 22.22.9 21.99.99; do
    run node "${REPO_ROOT}/scripts/ci/check-node-floor.cjs" "${version}"
    [ "${status}" -eq 1 ] || { echo "${version} was accepted"; false; }
  done
}

@test "release workflow rejects Node below the fixed security floor" {
  run node "${REPO_ROOT}/scripts/ci/check-node-floor.cjs" 22.23.3
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"below the required 22.23.4 floor"* ]]

  run env GITHUB_SHA=deadbeef GITHUB_JOB=semantic-release \
    node "${REPO_ROOT}/scripts/ci/check-node-floor.cjs" 22.23.4
  [ "${status}" -eq 0 ]
  [[ "${output}" == *'"commit":"deadbeef"'* ]]
  [[ "${output}" == *'"job":"semantic-release"'* ]]
  [[ "${output}" == *'"node":"22.23.4"'* ]]

  grep -Fq 'node-version: 22' "${REPO_ROOT}/.github/workflows/release.yml"
  grep -Fq 'node scripts/ci/check-node-floor.cjs' "${REPO_ROOT}/.github/workflows/release.yml"
}

@test "make release is idempotent when the version is already prepared" {
  run make -C "${REPO_ROOT}" release VERSION="${RELEASE_VERSION}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"release ${RELEASE_VERSION} is already prepared"* || "${output}" == *"release ${RELEASE_VERSION} is already complete"* ]]
}

@test "make release-tag is idempotent when the tag already exists" {
  git -C "${REPO_ROOT}" \
    -c tag.gpgSign=false \
    -c user.name="Platform CI" \
    -c user.email="platform-ci@example.invalid" \
    tag -a "${TAG_TEST_NAME}" -m "Release ${TAG_TEST_NAME}"

  run make -C "${REPO_ROOT}" release-tag VERSION="${TAG_TEST_VERSION}" VERSION_FILE="${TAG_TEST_VERSION_FILE}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"tag ${TAG_TEST_NAME} already exists; release is already complete"* ]]
}
