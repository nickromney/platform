#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  source "${REPO_ROOT}/scripts/lib/toolchain-pins.sh"
  TOOLCHAIN_VERSIONS_FILE="${BATS_TEST_TMPDIR}/versions.sh"
  DEVCONTAINER_DOCKERFILE="${BATS_TEST_TMPDIR}/Dockerfile"
  cat >"${TOOLCHAIN_VERSIONS_FILE}" <<'VERSIONS'
STEP_VERSION="${STEP_VERSION:-v1.2.0}"
LONG_STEP_VERSION="${LONG_STEP_VERSION:-v9.9.9}"
DEVCONTAINER_ARKADE_TOOLS=(
  "helm-docs=v7.7.7"
  "helm=v3.4.5"
  "helm=v0.0.1"
)
VERSIONS
  cat >"${DEVCONTAINER_DOCKERFILE}" <<'DOCKERFILE'
FROM example/base:1
# COPY --from=example/uv:0.0.1 /uv /uv
RUN install --from=example/uv:0.0.2
COPY --from=other/example/uv:0.0.3 /uv /uv
COPY --from=example/uv-extra:0.0.4 /uv /uv
COPY --from=example/uv:0.10.4 /uv /uv
COPY --from=example/uv:0.0.5 /uvx /uvx
DOCKERFILE
}

@test "a pin selector reads exactly its own value" {
  local pin expected
  while read -r pin expected; do
    run toolchain_pin_value "${pin}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${expected}" ] || { echo "${pin}: got ${output}"; return 1; }
  done <<'CASES'
STEP_VERSION v1.2.0
LONG_STEP_VERSION v9.9.9
MISSING_VERSION
ARKADE:helm v3.4.5
ARKADE:helm-docs v7.7.7
ARKADE:missing
IMAGE:example/uv 0.10.4
IMAGE:example/uv-extra 0.0.4
IMAGE:uv
CASES
}
