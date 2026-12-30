#!/usr/bin/env bats
#
# mutation-sandbox: setup exports HOME and the workspace roots under
# BATS_TEST_TMPDIR before any test body runs and fails the test if they are not
# there; docker, podman, kind, kubectl, limactl, npm and pip are recording
# stubs first on PATH. The script under test deletes what it finds under those
# roots and prunes Docker, so nothing here may resolve to the operator's own.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/scripts/reset-local-state.sh"

  # Every test runs with a recording docker first on PATH. This script prunes
  # Docker when a single integer guard says so, and a suite that inherits the
  # operator's PATH hands a broken guard the real daemon: mutation testing did
  # exactly that and ran `docker system prune -af` on the host. The default
  # stub reports an unreachable daemon and records every call it receives.
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker-calls.log"
  export DOCKER_STUB_DIR="${BATS_TEST_TMPDIR}/docker-stub"
  : >"${DOCKER_LOG}"
  install_docker_stub unreachable

  # Tools this script asks (npm, pip) or could be changed to call. Each records
  # and fails, so the real one is never asked where its cache lives.
  export TOOL_LOG="${BATS_TEST_TMPDIR}/tool-calls.log"
  : >"${TOOL_LOG}"
  local tool
  for tool in podman kind kubectl limactl npm pip; do
    printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >>"%s"\nexit 1\n' "${tool}" "${TOOL_LOG}" >"${DOCKER_STUB_DIR}/${tool}"
    chmod +x "${DOCKER_STUB_DIR}/${tool}"
  done
  export PATH="${DOCKER_STUB_DIR}:${PATH}"

  # Defaults for a test that forgets to pass them: every root the script
  # deletes under is inside the test's temp dir before the body runs.
  export HOME="${BATS_TEST_TMPDIR}/home"
  export RESET_LOCAL_STATE_WORKSPACE_ROOT="${BATS_TEST_TMPDIR}/workspace"
  export RESET_LOCAL_STATE_GIT_ROOT="${BATS_TEST_TMPDIR}/workspace"
  mkdir -p "${HOME}" "${RESET_LOCAL_STATE_WORKSPACE_ROOT}"
  assert_sandboxed
}

assert_sandboxed() {
  local name
  for name in HOME RESET_LOCAL_STATE_WORKSPACE_ROOT RESET_LOCAL_STATE_GIT_ROOT; do
    if [[ "${!name}" != "${BATS_TEST_TMPDIR}/"* ]]; then
      printf 'refusing to run: %s=%s is outside BATS_TEST_TMPDIR\n' "${name}" "${!name}" >&2
      return 1
    fi
  done
  [[ "$(command -v docker)" == "${DOCKER_STUB_DIR}/docker" ]] || {
    printf 'refusing to run: docker resolves to %s, not the stub\n' "$(command -v docker)" >&2
    return 1
  }
}

# install_docker_stub <reachable|unreachable|hangs>
install_docker_stub() {
  mkdir -p "${DOCKER_STUB_DIR}"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'mode=%q\n' "${1}"
    printf 'log=%q\n' "${DOCKER_LOG}"
    cat <<'STUB'
if [[ "${1:-}" == "info" ]]; then
  case "${mode}" in
    reachable) exit 0 ;;
    hangs) exec sleep 30 ;;
    *) exit 1 ;;
  esac
fi
printf '%s\n' "$*" >>"${log}"
# The cache container is usually absent, so removing it fails.
[[ "${1:-}" == "rm" ]] && exit 1
exit 0
STUB
  } >"${DOCKER_STUB_DIR}/docker"
  chmod +x "${DOCKER_STUB_DIR}/docker"
}

reset_local_state() {
  assert_sandboxed
  run env \
    HOME="${TEST_HOME}" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    DOCKER_PRUNE_ESTIMATE_SCRIPT="${BATS_TEST_TMPDIR}/no-estimate.sh" \
    "$@"
}

make_fake_workspace() {
  export TEST_WORKSPACE="${BATS_TEST_TMPDIR}/workspace"
  mkdir -p "${TEST_WORKSPACE}"
  (
    cd "${TEST_WORKSPACE}"
    git init -q
    # See the note in release-script.bats: the fixture inherits global config,
    # so a host with commit signing on routes the seed commit to that signer.
    git config user.email "test@example.com"
    git config user.name "Test User"
    git config commit.gpgsign false
    mkdir -p .run/demo apps/example/node_modules/pkg infra/.terraform providers/dist
    printf 'cache\n' > .run/demo/file.txt
    printf 'deps\n' > apps/example/node_modules/pkg/index.js
    printf 'tf\n' > infra/.terraform/state
    mkdir -p dist
    printf 'tracked\n' > dist/keep.txt
    git add dist/keep.txt
    git commit -qm "seed"
  )
}

make_fake_home() {
  export TEST_HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p \
    "${TEST_HOME}/.npm" \
    "${TEST_HOME}/.bun/install/cache" \
    "${TEST_HOME}/.cache/uv" \
    "${TEST_HOME}/.kube" \
    "${TEST_HOME}/Library/Caches/ms-playwright" \
    "${TEST_HOME}/Library/Caches/pip"
  printf 'npm\n' > "${TEST_HOME}/.npm/cache.txt"
  printf 'bun\n' > "${TEST_HOME}/.bun/install/cache/cache.txt"
  printf 'uv\n' > "${TEST_HOME}/.cache/uv/cache.txt"
  printf 'kind\n' > "${TEST_HOME}/.kube/kind-kind-local.yaml"
  printf 'playwright\n' > "${TEST_HOME}/Library/Caches/ms-playwright/cache.txt"
  printf 'pip\n' > "${TEST_HOME}/Library/Caches/pip/cache.txt"
}

@test "reset-local-state dry-run reports repo-owned and host cache targets without deleting them" {
  make_fake_workspace
  make_fake_home

  run env \
    HOME="${TEST_HOME}" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    "${SCRIPT}" \
    --dry-run \
    --include-host-caches \
    --include-kubeconfigs

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${TEST_WORKSPACE}/.run"* ]]
  [[ "${output}" == *"${TEST_WORKSPACE}/apps/example/node_modules"* ]]
  [[ "${output}" == *"${TEST_HOME}/.npm"* ]]
  [[ "${output}" == *"${TEST_HOME}/.bun/install/cache"* ]]
  [[ "${output}" == *"${TEST_HOME}/.cache/uv"* ]]
  [[ "${output}" == *"${TEST_HOME}/Library/Caches/ms-playwright"* ]]
  [[ "${output}" == *"${TEST_HOME}/Library/Caches/pip"* ]]
  [[ "${output}" == *"${TEST_HOME}/.kube/kind-kind-local.yaml"* ]]
  [[ "${output}" == *"Skipping tracked path"* ]]

  [ -d "${TEST_WORKSPACE}/.run" ]
  [ -d "${TEST_WORKSPACE}/apps/example/node_modules" ]
  [ -d "${TEST_HOME}/.npm" ]
  [ -d "${TEST_HOME}/Library/Caches/ms-playwright" ]
  [ -f "${TEST_WORKSPACE}/dist/keep.txt" ]
}

@test "reset-local-state execute removes untracked repo state and host caches but keeps tracked paths" {
  make_fake_workspace
  make_fake_home

  run env \
    HOME="${TEST_HOME}" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    "${SCRIPT}" \
    --execute --auto-approve \
    --include-host-caches \
    --include-kubeconfigs

  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_WORKSPACE}/.run" ]
  [ ! -e "${TEST_WORKSPACE}/apps/example/node_modules" ]
  [ ! -e "${TEST_WORKSPACE}/infra/.terraform" ]
  [ ! -e "${TEST_HOME}/.npm" ]
  [ ! -e "${TEST_HOME}/.bun/install/cache" ]
  [ ! -e "${TEST_HOME}/.cache/uv" ]
  [ ! -e "${TEST_HOME}/Library/Caches/ms-playwright" ]
  [ ! -e "${TEST_HOME}/Library/Caches/pip" ]
  [ ! -e "${TEST_HOME}/.kube/kind-kind-local.yaml" ]
  [ -f "${TEST_WORKSPACE}/dist/keep.txt" ]
}

@test "reset-local-state collects known cache locations even when the tool reports one" {
  make_fake_workspace
  make_fake_home

  # This suite passed on Arch and failed on ubuntu-latest, because the tool
  # lookup and the well-known locations were alternatives rather than additive.
  # `pip cache dir` returns ~/.cache/pip, so on a host with pip the macOS-style
  # ~/Library/Caches/pip was never looked at; on a host without pip it was. The
  # stub pins that condition so the result no longer depends on the host.
  stub_bin="${BATS_TEST_TMPDIR}/stub-bin"
  mkdir -p "${stub_bin}"
  cat >"${stub_bin}/pip" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "cache" && "${2:-}" == "dir" ]] && { printf '%s\n' "${HOME}/.cache/pip"; exit 0; }
exit 1
EOF
  chmod +x "${stub_bin}/pip"
  mkdir -p "${TEST_HOME}/.cache/pip"
  printf 'pip-xdg\n' >"${TEST_HOME}/.cache/pip/cache.txt"

  run env \
    PATH="${stub_bin}:${PATH}" \
    HOME="${TEST_HOME}" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    "${SCRIPT}" \
    --dry-run \
    --include-host-caches

  [ "${status}" -eq 0 ]
  # Both, not either: the path pip reported and the macOS location it does not.
  [[ "${output}" == *"${TEST_HOME}/.cache/pip"* ]]
  [[ "${output}" == *"${TEST_HOME}/Library/Caches/pip"* ]]
}

@test "reset-local-state refuses a host cache resolved outside HOME" {
  make_fake_workspace
  make_fake_home

  # Not hypothetical. `uv cache dir` ignores a reassigned HOME and returns the
  # invoking user's real cache, so this suite deleted the operator's actual
  # ~/.cache/uv rather than its fixture. The override stands in for any tool
  # that reports a path outside the HOME it was handed.
  outside="${BATS_TEST_TMPDIR}/outside-cache"
  mkdir -p "${outside}"
  printf 'keep\n' >"${outside}/file.txt"

  run env \
    HOME="${TEST_HOME}" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_UV_CACHE_DIR="${outside}" \
    "${SCRIPT}" \
    --execute --auto-approve \
    --include-host-caches

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ignoring host cache outside HOME"* ]]
  [ -f "${outside}/file.txt" ]
}

@test "reset-local-state dry-run includes docker cleanup estimate when requested" {
  make_fake_workspace
  make_fake_home

  fake_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${fake_bin}"
  estimate_stub="${BATS_TEST_TMPDIR}/docker-prune-estimate.sh"

  cat >"${fake_bin}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "info" ]]; then
  exit 0
fi
printf 'unexpected docker args: %s\n' "$*" >&2
exit 1
EOF
  chmod +x "${fake_bin}/docker"

  cat >"${estimate_stub}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'Docker prune estimate\n'
printf '  combined sequence        : 1.23 GB plus any unused networks\n'
EOF
  chmod +x "${estimate_stub}"

  run env \
    HOME="${TEST_HOME}" \
    PATH="${fake_bin}:${PATH}" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    DOCKER_PRUNE_ESTIMATE_SCRIPT="${estimate_stub}" \
    "${SCRIPT}" \
    --dry-run \
    --include-docker

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Docker prune estimate"* ]]
  [[ "${output}" == *"platform-local-image-cache"* ]]
  [[ "${output}" == *"docker system prune -af"* ]]
}

@test "reset-local-state execute without --include-docker never calls docker" {
  make_fake_workspace
  make_fake_home
  install_docker_stub reachable

  reset_local_state "${SCRIPT}" --execute --auto-approve --include-host-caches --include-kubeconfigs

  [ "${status}" -eq 0 ]
  [ ! -s "${DOCKER_LOG}" ]
  [[ "${output}" != *"Docker actions"* ]]
  [[ "${output}" != *"docker cleanup"* ]]
}

@test "reset-local-state execute with --include-docker removes the cache container and prunes builder and system, not volumes" {
  make_fake_workspace
  make_fake_home
  install_docker_stub reachable

  reset_local_state CACHE_CONTAINER_NAME=demo-cache "${SCRIPT}" --execute --auto-approve --include-docker

  [ "${status}" -eq 0 ]
  [ "$(cat "${DOCKER_LOG}")" = "rm -f demo-cache
builder prune -af
system prune -af" ]
  [[ "${output}" == *"  remove container: demo-cache"* ]]
  [[ "${output}" != *"docker volume prune"* ]]
  [[ "${output}" != *"WARN docker daemon not reachable"* ]]
}

@test "reset-local-state prunes volumes only when --include-docker-volumes is given" {
  make_fake_workspace
  make_fake_home
  install_docker_stub reachable

  reset_local_state "${SCRIPT}" --execute --auto-approve --include-docker-volumes

  [ "${status}" -eq 0 ]
  [ "$(cat "${DOCKER_LOG}")" = "rm -f platform-local-image-cache
builder prune -af
system prune -af
volume prune -f" ]
  [[ "${output}" == *"  docker volume prune -f"* ]]
  [[ "${output}" == *"include docker: 1"* ]]
  [[ "${output}" == *"include docker volumes: 1"* ]]
}

@test "reset-local-state skips docker cleanup and the estimate when the daemon is unreachable" {
  make_fake_workspace
  make_fake_home
  estimate_stub="${BATS_TEST_TMPDIR}/estimate.sh"
  printf '#!/usr/bin/env bash\nprintf "Docker prune estimate\\n"\n' >"${estimate_stub}"
  chmod +x "${estimate_stub}"

  reset_local_state DOCKER_PRUNE_ESTIMATE_SCRIPT="${estimate_stub}" "${SCRIPT}" --execute --auto-approve --include-docker-volumes

  [ "${status}" -eq 0 ]
  [ ! -s "${DOCKER_LOG}" ]
  [[ "${output}" == *"WARN docker daemon not reachable; skipping docker cleanup"* ]]
  [[ "${output}" == *"  note: docker prune estimate unavailable in the current shell"* ]]
  [[ "${output}" != *"Docker prune estimate"* ]]
  [ ! -e "${TEST_WORKSPACE}/.run" ]
}

@test "reset-local-state reports the estimate as unavailable when the daemon answers but the estimate script is missing" {
  make_fake_workspace
  make_fake_home
  install_docker_stub reachable

  reset_local_state DOCKER_PRUNE_ESTIMATE_SCRIPT="${BATS_TEST_TMPDIR}/absent.sh" "${SCRIPT}" --dry-run --include-docker

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"  note: docker prune estimate unavailable in the current shell"* ]]
  [ ! -s "${DOCKER_LOG}" ]
}

@test "reset-local-state gives up on a daemon that does not answer within the timeout" {
  make_fake_workspace
  make_fake_home
  install_docker_stub hangs

  SECONDS=0
  reset_local_state RESET_LOCAL_STATE_DOCKER_READY_TIMEOUT_SECONDS=1 "${SCRIPT}" --execute --auto-approve --include-docker

  [ "${status}" -eq 0 ]
  [ "${SECONDS}" -lt 20 ]
  [[ "${output}" == *"WARN docker daemon not reachable; skipping docker cleanup"* ]]
  [ ! -s "${DOCKER_LOG}" ]
}

@test "reset-local-state sizes read as whole KiB below 1024 and two-decimal MiB above" {
  make_fake_workspace
  make_fake_home
  dd if=/dev/zero of="${TEST_WORKSPACE}/.run/demo/big.bin" bs=1024 count=3072 2>/dev/null

  reset_local_state "${SCRIPT}" --dry-run

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ "${TEST_WORKSPACE}/.run"\ \([0-9]+\.[0-9][0-9]\ MiB\) ]]
  [[ "${output}" =~ "${TEST_WORKSPACE}/infra/.terraform"\ \([0-9]+\ KiB\) ]]
  [[ "${output}" =~ total:\ [0-9]+\.[0-9][0-9]\ MiB ]]
  [[ "${output}" != *"GiB"* && "${output}" != *"PiB"* ]]
}

@test "reset-local-state treats nothing as tracked when the workspace is not a git repository" {
  make_fake_home
  export TEST_WORKSPACE="${BATS_TEST_TMPDIR}/plain"
  mkdir -p "${TEST_WORKSPACE}/.run" "${TEST_WORKSPACE}/dist"

  reset_local_state "${SCRIPT}" --execute --auto-approve

  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_WORKSPACE}/.run" ]
  [ ! -e "${TEST_WORKSPACE}/dist" ]
  [[ "${output}" != *"Skipping tracked"* ]]
  # Nothing skipped means no trailing section, so no run of blank lines.
  [[ "${output}" != *$'\n\n\n'* ]]
}

@test "reset-local-state lists only host caches that exist, and an override stops the tool being asked" {
  make_fake_workspace
  make_fake_home
  mkdir -p "${TEST_HOME}/npm-override" "${TEST_HOME}/npm-reported" "${TEST_HOME}/pip-override" "${TEST_HOME}/pip-reported"
  stub_bin="${BATS_TEST_TMPDIR}/tool-stubs"
  mkdir -p "${stub_bin}"
  # shellcheck disable=SC2016 # the stubs expand HOME when they run
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${HOME}/npm-reported"\n' >"${stub_bin}/npm"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${HOME}/pip-reported"\n' >"${stub_bin}/pip"
  chmod +x "${stub_bin}/npm" "${stub_bin}/pip"

  reset_local_state PATH="${stub_bin}:${PATH}" \
    RESET_LOCAL_STATE_NPM_CACHE_DIR="${TEST_HOME}/npm-override" \
    RESET_LOCAL_STATE_PIP_CACHE_DIR="${TEST_HOME}/pip-override" \
    RESET_LOCAL_STATE_UV_CACHE_DIR="${TEST_HOME}/uv-not-there" \
    "${SCRIPT}" --dry-run --include-host-caches

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${TEST_HOME}/npm-override"* ]]
  [[ "${output}" == *"${TEST_HOME}/pip-override"* ]]
  [[ "${output}" != *"npm-reported"* ]]
  [[ "${output}" != *"pip-reported"* ]]
  [[ "${output}" != *"uv-not-there"* ]]
  [[ "${output}" != *"Library/Caches/uv"* ]]
}

@test "reset-local-state survives a cache tool that fails when asked" {
  make_fake_workspace
  make_fake_home
  stub_bin="${BATS_TEST_TMPDIR}/tool-stubs"
  mkdir -p "${stub_bin}"
  printf '#!/usr/bin/env bash\nexit 3\n' >"${stub_bin}/npm"
  printf '#!/usr/bin/env bash\nexit 3\n' >"${stub_bin}/pip"
  chmod +x "${stub_bin}/npm" "${stub_bin}/pip"

  reset_local_state PATH="${stub_bin}:${PATH}" "${SCRIPT}" --dry-run --include-host-caches

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${TEST_HOME}/.npm"* ]]
  [[ "${output}" == *"${TEST_HOME}/Library/Caches/pip"* ]]
}

@test "reset-local-state finds its repository when REPO_ROOT is not exported" {
  make_fake_workspace
  make_fake_home

  cd "${BATS_TEST_TMPDIR}" || return 1
  run env -u REPO_ROOT \
    HOME="${TEST_HOME}" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    "${SCRIPT}" --dry-run

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Cold-start reset preview"* ]]
}

@test "reset-local-state skips host caches rather than failing when HOME cannot be resolved" {
  make_fake_workspace
  cache="${BATS_TEST_TMPDIR}/some-cache"
  mkdir -p "${cache}"

  run env \
    HOME="${BATS_TEST_TMPDIR}/no-such-home" \
    RESET_LOCAL_STATE_WORKSPACE_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_GIT_ROOT="${TEST_WORKSPACE}" \
    RESET_LOCAL_STATE_UV_CACHE_DIR="${cache}" \
    RESET_LOCAL_STATE_NPM_CACHE_DIR="${cache}" \
    RESET_LOCAL_STATE_PIP_CACHE_DIR="${cache}" \
    "${SCRIPT}" --execute --auto-approve --include-host-caches

  # The npm and pip overrides keep the real tools from being asked: `npm config
  # get cache` creates HOME as a side effect, which would hide this case.
  [ "${status}" -eq 0 ]
  [ ! -e "${BATS_TEST_TMPDIR}/no-such-home" ]
  [ -d "${cache}" ]
  [ ! -e "${TEST_WORKSPACE}/.run" ]
}

# Accepted equivalents for scripts/reset-local-state.sh (mutation survivors
# that change no behaviour a test can observe):
# - path_is_tracked `git ls-files ... || true`, both operators: the status of a
#   command substitution inside [[ -n ]] is discarded either way.
# - append_host_cache_path `|| return 0` on resolving the cache's parent: the
#   caller has already tested the path with -e, so the cd cannot fail.
# - docker_info_with_timeout `-ge` -> `-gt`: gives up one poll later, a timing
#   difference only; and the `|| true` guards on kill and wait, which are
#   builtins and run where errexit is off (docker_ready is only ever called as
#   a condition).
# - run_execute `docker rm -f ... || true` -> `&& true`: bash exempts the left
#   of an && list from errexit. The `|| false` form is killed.

@test "the suite refuses to run a test whose HOME or workspace is outside its temp dir" {
  HOME="/Users/someone" run assert_sandboxed
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"HOME=/Users/someone is outside BATS_TEST_TMPDIR"* ]]

  RESET_LOCAL_STATE_WORKSPACE_ROOT="${REPO_ROOT}" run assert_sandboxed
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"RESET_LOCAL_STATE_WORKSPACE_ROOT="* ]]

  PATH="/usr/bin:/bin" run assert_sandboxed
  [ "${status}" -eq 1 ]

  run assert_sandboxed
  [ "${status}" -eq 0 ]
}

@test "no test in this file ever reaches a cluster or container tool" {
  make_fake_workspace
  make_fake_home
  install_docker_stub reachable

  reset_local_state "${SCRIPT}" --execute --auto-approve --include-host-caches --include-kubeconfigs --include-docker-volumes

  [ "${status}" -eq 0 ]
  ! grep -Eq '^(podman|kind|kubectl|limactl) ' "${TOOL_LOG}"
}

# on_terminal ANSWER COMMAND...: runs COMMAND with a terminal, and types ANSWER.
on_terminal() {
  local answer="$1"
  shift
  # The input stays open: at its end, script types an end-of-file of its own.
  if script --version >/dev/null 2>&1; then
    { printf '%s\n' "${answer}"; sleep 1; } | script -q -e -c "$(printf '%q ' "$@")" /dev/null
  else
    { printf '%s\n' "${answer}"; sleep 1; } | script -q /dev/null "$@"
  fi
}

@test "nothing is removed without a yes: no terminal, no, an empty answer, and a word" {
  local state="${BATS_TEST_TMPDIR}/workspace/.run" answer
  mkdir -p "${state}"

  run "${SCRIPT}" --execute --include-docker-volumes </dev/null
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"needs --auto-approve, or AUTO_APPROVE=1"* ]]
  [[ "${output}" == *"${state}"* ]]
  [ -d "${state}" ]
  [ ! -s "${DOCKER_LOG}" ]

  for answer in n '' yes; do
    run on_terminal "${answer}" "${SCRIPT}" --execute
    [[ "${output}" == *"Remove everything listed above? [y/N]"* ]]
    [[ "${output}" == *"ABORTED: cancelled. Nothing was removed."* ]]
    [ -d "${state}" ]
  done

  run on_terminal y "${SCRIPT}" --execute
  [[ "${output}" == *"removed ${state}"* ]]
  [ ! -e "${state}" ]
}

@test "reset-local-state keeps tracked folders in a linked worktree" {
  make_fake_workspace
  make_fake_home
  git -C "${TEST_WORKSPACE}" worktree add -q "${BATS_TEST_TMPDIR}/linked"
  export TEST_WORKSPACE="${BATS_TEST_TMPDIR}/linked"
  mkdir -p "${TEST_WORKSPACE}/.run"

  reset_local_state "${SCRIPT}" --execute --auto-approve

  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_WORKSPACE}/.run" ]
  [ -f "${TEST_WORKSPACE}/dist/keep.txt" ]
}

@test "reset-local-state finishes under the system bash when one group is empty" {
  make_fake_workspace
  make_fake_home
  install_docker_stub reachable

  reset_local_state /bin/bash "${SCRIPT}" --execute --auto-approve --include-docker

  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_WORKSPACE}/.run" ]
  grep -Fxq 'builder prune -af' "${DOCKER_LOG}"
}

@test "reset-local-state stays out of other checkouts inside the workspace" {
  make_fake_workspace
  make_fake_home
  git -C "${TEST_WORKSPACE}" worktree add -q "${TEST_WORKSPACE}/.claude/worktrees/other"
  git init -q "${TEST_WORKSPACE}/build"
  mkdir -p "${TEST_WORKSPACE}/.claude/worktrees/other/.run" "${TEST_WORKSPACE}/build/.venv"

  reset_local_state "${SCRIPT}" --execute --auto-approve

  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_WORKSPACE}/.run" ]
  [ ! -e "${TEST_WORKSPACE}/apps/example/node_modules" ]
  [ -d "${TEST_WORKSPACE}/.claude/worktrees/other/.run" ]
  [ -d "${TEST_WORKSPACE}/build/.venv" ]
}

@test "reset-local-state removes nothing when git cannot say what is tracked" {
  make_fake_workspace
  make_fake_home
  printf 'not an index' >"${TEST_WORKSPACE}/.git/index"

  reset_local_state "${SCRIPT}" --execute --auto-approve

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"git cannot say whether"* ]]
  [ -f "${TEST_WORKSPACE}/dist/keep.txt" ]
  [ -d "${TEST_WORKSPACE}/.run" ]
}
