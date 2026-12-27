#!/usr/bin/env bats
# shellcheck shell=bash disable=SC2038

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

run_make_in_tty() {
  local status_stub="$1"

  if script --version >/dev/null 2>&1; then
    run script -q -e -c "env PLATFORM_STATUS_SCRIPT='${status_stub}' make -C '${REPO_ROOT}'" /dev/null
  else
    run script -q /dev/null env PLATFORM_STATUS_SCRIPT="${status_stub}" make -C "${REPO_ROOT}"
  fi
}

@test "root make help is informational and points to focused Makefiles" {
  run make -C "${REPO_ROOT}" help

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"This root Makefile is primarily informational."* ]]
  [[ "${output}" == *"make lint"* ]]
  [[ "${output}" == *"make lint-bash32"* ]]
  [[ "${output}" == *"make lint-shell"* ]]
  [[ "${output}" == *"make fmt"* ]]
  [[ "${output}" == *"make hooks"* ]]
  [[ "${output}" == *"make check-advisories"* ]]
  [[ "${output}" == *"make check-version"* ]]
  [[ "${output}" == *"make release"* ]]
  [[ "${output}" == *"make release-dry-run"* ]]
  [[ "${output}" == *"make release-tag VERSION=0.3.0"* ]]
  [[ "${output}" == *"make lint-cilium-live"* ]]
  [[ "${output}" == *"make lint-kyverno-live"* ]]
  [[ "${output}" == *"make prereqs"* ]]
  [[ "${output}" == *"make status [STATUS_FORMAT=text|json]"* ]]
  [[ "${output}" == *"make test"* ]]
  [[ "${output}" == *"make test-ci"* ]]
  [[ "${output}" == *"make tui"* ]]
  [[ "${output}" == *"make build-tui"* ]]
  [[ "${output}" == *"make workflow-ui [WORKFLOW_UI_HTTP=h2|http1]"* ]]
  [[ "${output}" == *"make kubernetes"* ]]
  [[ "${output}" == *"make docker"* ]]
  [[ "${output}" == *"make docker-safe-clean [AUTO_APPROVE=1]"* ]]
  [[ "${output}" == *"make apps"* ]]
  [[ "${output}" == *"make clean-local-state [DRY_RUN=1] [INCLUDE_HOST_CACHES=1] [INCLUDE_KUBECONFIGS=1] [INCLUDE_DOCKER=1] [AUTO_APPROVE=1]"* ]]
  [[ "${output}" != *"make kubernetes-old-network-lab"* ]]
}

@test "root make help prints aligned alphabetised shortcuts" {
  run make -C "${REPO_ROOT}" help

  [ "${status}" -eq 0 ]

  printf '%s\n' "${output}" | grep -Eq '^  make apps[[:space:]]+Show the app/frontend Makefiles$'
  printf '%s\n' "${output}" | grep -Eq '^  make status \[STATUS_FORMAT=text\|json\][[:space:]]+Show root local-runtime status across kind/Lima$'

  apps_line="$(printf '%s\n' "${output}" | grep -n '^  make apps' | cut -d: -f1)"
  check_version_line="$(printf '%s\n' "${output}" | grep -n '^  make check-version' | cut -d: -f1)"
  build_tui_line="$(printf '%s\n' "${output}" | grep -n '^  make build-tui' | cut -d: -f1)"
  docker_line="$(printf '%s\n' "${output}" | grep -n '^  make docker[[:space:]]' | cut -d: -f1)"
  docker_safe_clean_line="$(printf '%s\n' "${output}" | grep -n '^  make docker-safe-clean' | cut -d: -f1)"
  fmt_line="$(printf '%s\n' "${output}" | grep -n '^  make fmt' | cut -d: -f1)"
  hooks_line="$(printf '%s\n' "${output}" | grep -n '^  make hooks' | cut -d: -f1)"
  kubernetes_line="$(printf '%s\n' "${output}" | grep -n '^  make kubernetes' | cut -d: -f1)"
  lint_line="$(printf '%s\n' "${output}" | grep -n '^  make lint[[:space:]]' | cut -d: -f1)"
  status_line="$(printf '%s\n' "${output}" | grep -n '^  make status ' | cut -d: -f1)"
  test_line="$(printf '%s\n' "${output}" | grep -n '^  make test[[:space:]]' | cut -d: -f1)"
  test_ci_line="$(printf '%s\n' "${output}" | grep -n '^  make test-ci' | cut -d: -f1)"
  tui_line="$(printf '%s\n' "${output}" | grep -n '^  make tui' | cut -d: -f1)"
  workflow_ui_line="$(printf '%s\n' "${output}" | grep -n '^  make workflow-ui' | cut -d: -f1)"

  [ "${apps_line}" -lt "${build_tui_line}" ]
  [ "${build_tui_line}" -lt "${check_version_line}" ]
  [ "${check_version_line}" -lt "${docker_line}" ]
  [ "${docker_line}" -lt "${docker_safe_clean_line}" ]
  [ "${docker_safe_clean_line}" -lt "${fmt_line}" ]
  [ "${fmt_line}" -lt "${hooks_line}" ]
  [ "${hooks_line}" -lt "${kubernetes_line}" ]
  [ "${kubernetes_line}" -lt "${lint_line}" ]
  [ "${lint_line}" -lt "${status_line}" ]
  [ "${status_line}" -lt "${test_line}" ]
  [ "${test_line}" -lt "${test_ci_line}" ]
  [ "${test_ci_line}" -lt "${tui_line}" ]
  [ "${tui_line}" -lt "${workflow_ui_line}" ]
}

@test "root bare make defaults to informational help" {
  run make -C "${REPO_ROOT}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Platform workspace Makefile guide"* ]]
  [[ "${output}" == *"This root Makefile is primarily informational."* ]]
}

@test "root bare make in a tty stays informational" {
  command -v script >/dev/null 2>&1 || skip "script not available"

  status_stub="${BATS_TEST_TMPDIR}/platform-status.sh"

  cat >"${status_stub}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'status %s\n' "$*"
EOF
  chmod +x "${status_stub}"

  run_make_in_tty "${status_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Platform workspace Makefile guide"* ]]
  [[ "${output}" != *"status --execute --output text"* ]]
}

@test "root status delegates to the platform status helper in text mode by default" {
  status_stub="${BATS_TEST_TMPDIR}/platform-status.sh"
  log_file="${BATS_TEST_TMPDIR}/platform-status.log"

  cat >"${status_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'status %s\n' "\$*" >>"${log_file}"
printf 'platform status text\n'
EOF
  chmod +x "${status_stub}"

  run make -C "${REPO_ROOT}" status PLATFORM_STATUS_SCRIPT="${status_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"platform status text"* ]]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'status --execute --output text' ]
}

@test "root status supports json output without requiring platform env" {
  status_stub="${BATS_TEST_TMPDIR}/platform-status.sh"
  log_file="${BATS_TEST_TMPDIR}/platform-status-json.log"

  cat >"${status_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'status %s\n' "\$*" >>"${log_file}"
printf '{"overall_state":"idle"}\n'
EOF
  chmod +x "${status_stub}"

  test_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${test_bin}"
  cat >"${test_bin}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'unexpected docker invocation\n' >&2
exit 127
EOF
  chmod +x "${test_bin}/docker"

  cat >"${test_bin}/podman" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'unexpected podman invocation\n' >&2
exit 127
EOF
  chmod +x "${test_bin}/podman"

  # --no-print-directory keeps make's "Entering directory" line out of the exact
  # JSON match below.
  run env PATH="${test_bin}:${PATH}" PLATFORM_ENV_FILE="${BATS_TEST_TMPDIR}/missing.env" make --no-print-directory -C "${REPO_ROOT}" status STATUS_FORMAT=json PLATFORM_STATUS_SCRIPT="${status_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == '{"overall_state":"idle"}' ]]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'status --execute --output json' ]
}

@test "root tui delegates to the Go platform tui command" {
  tui_stub="${BATS_TEST_TMPDIR}/platform-tui"
  log_file="${BATS_TEST_TMPDIR}/platform-tui.log"

  cat >"${tui_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'tui %s\n' "\$*" >>"${log_file}"
printf 'platform tui\n'
EOF
  chmod +x "${tui_stub}"

  run make -C "${REPO_ROOT}" tui PLATFORM_TUI_CMD="${tui_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"platform tui"* ]]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'tui --execute' ]
}

@test "root tui fails cleanly when go is missing" {
  run make -C "${REPO_ROOT}" tui PLATFORM_TUI_GO_BIN="${BATS_TEST_TMPDIR}/missing-go"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Go is required for make tui."* ]]
  [[ "${output}" == *"use make status / focused Makefiles directly if you do not want the TUI."* ]]
}

@test "root build-tui delegates to the tool-local Makefile" {
  build_stub="${BATS_TEST_TMPDIR}/build-tui"
  log_file="${BATS_TEST_TMPDIR}/build-tui.log"

  cat >"${build_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'build %s\n' "\$*" >>"${log_file}"
printf 'built tui\n'
EOF
  chmod +x "${build_stub}"

  run make -C "${REPO_ROOT}" build-tui PLATFORM_TUI_BUILD_CMD="${build_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"built tui"* ]]

  run cat "${log_file}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "build " ]
}

@test "root workflow-ui passes host port and http mode to the wrapper" {
  ui_stub="${BATS_TEST_TMPDIR}/workflow-ui"
  log_file="${BATS_TEST_TMPDIR}/workflow-ui.log"

  cat >"${ui_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >"${log_file}"
printf 'workflow ui\n'
EOF
  chmod +x "${ui_stub}"

  run make -C "${REPO_ROOT}" workflow-ui PLATFORM_WORKFLOW_UI_SCRIPT="${ui_stub}" WORKFLOW_UI_HOST=127.0.0.1 WORKFLOW_UI_PORT=9999 WORKFLOW_UI_HTTP=h2

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"workflow ui"* ]]

  run cat "${log_file}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "--execute --host 127.0.0.1 --port 9999 --http h2" ]
}

@test "root clean-local-state delegates to the reset helper with dry-run and opt-in scopes" {
  reset_stub="${BATS_TEST_TMPDIR}/reset-local-state.sh"
  log_file="${BATS_TEST_TMPDIR}/reset-local-state.log"

  cat >"${reset_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'reset %s\n' "\$*" >>"${log_file}"
printf 'reset local state\n'
EOF
  chmod +x "${reset_stub}"

  run make -C "${REPO_ROOT}" clean-local-state \
    RESET_LOCAL_STATE_SCRIPT="${reset_stub}" \
    DRY_RUN=1 \
    INCLUDE_HOST_CACHES=1 \
    INCLUDE_KUBECONFIGS=1 \
    INCLUDE_DOCKER=1 \
    INCLUDE_DOCKER_VOLUMES=1 \
    AUTO_APPROVE=1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"reset local state"* ]]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'reset --dry-run --include-host-caches --include-kubeconfigs --include-docker --include-docker-volumes --auto-approve' ]
}

@test "root docker-safe-clean delegates to the kind conservative cleanup target" {
  cleanup_stub="${BATS_TEST_TMPDIR}/docker-safe-clean.sh"
  log_file="${BATS_TEST_TMPDIR}/docker-safe-clean.log"

  cat >"${cleanup_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'docker-safe-clean %s\n' "\$*" >>"${log_file}"
printf 'safe clean\n'
EOF
  chmod +x "${cleanup_stub}"

  run make -C "${REPO_ROOT}" docker-safe-clean DOCKER_SAFE_CLEAN="${cleanup_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"safe clean"* ]]

  run cat "${log_file}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "docker-safe-clean --dry-run" ]
}

@test "root prereqs and test are informational entrypoints" {
  run make -C "${REPO_ROOT}" prereqs

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Root prereqs is informational."* ]]
  [[ "${output}" == *"go (only for make tui / make build-tui)"* ]]
  [[ "${output}" == *"make -C .devcontainer prereqs"* ]]
  [[ "${output}" == *"make -C docker/compose prereqs"* ]]
  [[ "${output}" == *"make -C kubernetes/kind prereqs"* ]]

  run make -C "${REPO_ROOT}" test

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Root test is informational."* ]]
  [[ "${output}" == *"make -C docker/compose test"* ]]
}

@test "root prereqs and test list every top-level app Makefile entrypoint" {
  app_entrypoints="$(
    cd "${REPO_ROOT}"
    {
      printf '%s\n' apps
      find apps -mindepth 2 -maxdepth 2 -name Makefile -print | xargs -n 1 dirname
    } | LC_ALL=C sort
  )"

  run make -C "${REPO_ROOT}" prereqs

  [ "${status}" -eq 0 ]
  while IFS= read -r app_entrypoint; do
    [[ "${output}" == *"make -C ${app_entrypoint} prereqs"* ]]
  done <<<"${app_entrypoints}"

  run make -C "${REPO_ROOT}" test

  [ "${status}" -eq 0 ]
  while IFS= read -r app_entrypoint; do
    [[ "${output}" == *"make -C ${app_entrypoint} test"* ]]
  done <<<"${app_entrypoints}"
}

@test "root test-ci delegates to the explicit hermetic Bats subset" {
  bats_stub="${BATS_TEST_TMPDIR}/bats"
  log_file="${BATS_TEST_TMPDIR}/test-ci.log"

  cat >"${bats_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
# Appends: test-ci delegates to run-bats-suite.sh, which may invoke bats more
# than once (parallel batch, then shared-state files serially).
printf '%s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${bats_stub}"

  # This run passes on a stub, so it stamps. It must stamp a receipt of its
  # own: writing .run/ci-receipt.json here would hand the pre-push hook a valid
  # receipt for a tree whose suite never ran, or had just failed.
  live_receipt="${REPO_ROOT}/.run/ci-receipt.json"
  live_before="$(cat "${live_receipt}" 2>/dev/null || printf 'absent')"

  export CI_RECEIPT_FILE="${BATS_TEST_TMPDIR}/receipt.json"
  run make -C "${REPO_ROOT}" test-ci BATS_BIN="${bats_stub}"

  [ "${status}" -eq 0 ]
  [ -f "${CI_RECEIPT_FILE}" ]
  [ "$(cat "${live_receipt}" 2>/dev/null || printf 'absent')" = "${live_before}" ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"tests/ci-workflow.bats"* ]]
  [[ "${output}" == *"tests/git-hooks.bats"* ]]
  [[ "${output}" == *"tests/makefile.bats"* ]]
  [[ "${output}" == *"tests/version-audit-workflow.bats"* ]]
  # Absence assertions name only files still in the ci-test-gate backlog. They
  # exist to prove test-ci runs an explicit list rather than a glob -- not to
  # keep files out of CI. app-healthcheck-commands and release-workflow were
  # asserted absent here until 2026-08-14, which meant this test required the
  # very gap that let release-workflow go red unnoticed. Remove a name from
  # this list when its file joins CI_BATS_TESTS; do not keep the file out to
  # satisfy the test.
  [[ "${output}" != *"tests/platform-workflow-ui.bats"* ]]
  [[ "${output}" != *"tests/smoke-sentiment-api-image.bats"* ]]

  # CI_BATS_TESTS is kept alphabetically sorted and must be passed in that order.
  # Checked per bats invocation rather than across the whole log: run-bats-suite.sh
  # splits the run into a parallel batch and a serial batch for the files that
  # mutate shared repo state, so the concatenation of two sorted lists is not
  # itself sorted. Non-.bats tokens are dropped because the parallel call also
  # carries `--jobs N`.
  run bash -c '
    while IFS= read -r line; do
      [ -n "${line}" ] || continue
      printf "%s\n" "${line}" | tr " " "\n" | grep "\.bats$" | LC_ALL=C sort -c || exit 1
    done <"$1"
  ' bash "${log_file}"

  [ "${status}" -eq 0 ]
}

@test "docker compose test resolves the backend helper in execute mode" {
  compose_backend_stub="${BATS_TEST_TMPDIR}/compose-backend.sh"
  compose_cmd_stub="${BATS_TEST_TMPDIR}/compose-cmd.sh"
  bats_stub_dir="${BATS_TEST_TMPDIR}/bin"
  log_file="${BATS_TEST_TMPDIR}/compose.log"
  env_file="${BATS_TEST_TMPDIR}/platform.env"
  mkdir -p "${bats_stub_dir}"

  cat >"${env_file}" <<'EOF'
OAUTH2_PROXY_COOKIE_SECRET=test-cookie-secret
EOF

  cat >"${compose_backend_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'backend %s\n' "\$*" >>"${log_file}"
if [ "\${1:-}" = "--print" ] && [ "\${2:-}" = "--execute" ]; then
  printf '%s\n' "${compose_cmd_stub}"
  exit 0
fi
printf 'unexpected backend args: %s\n' "\$*" >&2
exit 1
EOF
  chmod +x "${compose_backend_stub}"

  cat >"${compose_cmd_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'compose %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${compose_cmd_stub}"

  cat >"${bats_stub_dir}/bats" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'bats %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${bats_stub_dir}/bats"

  run env PATH="${bats_stub_dir}:${PATH}" make -C "${REPO_ROOT}/docker/compose" test \
    COMPOSE_BACKEND_SCRIPT="${compose_backend_stub}" \
    PLATFORM_ENV_FILE="${env_file}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'backend --print --execute\nbackend --print --execute\nbats ../../tests/compose-binaries.bats\ncompose -f compose.yml --profile dev --profile uat config -q' ]
}

@test "docker compose help does not resolve the backend helper" {
  compose_backend_stub="${BATS_TEST_TMPDIR}/compose-backend.sh"
  log_file="${BATS_TEST_TMPDIR}/compose-backend.log"

  cat >"${compose_backend_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'backend %s\n' "\$*" >>"${log_file}"
printf '/bin/false\n'
EOF
  chmod +x "${compose_backend_stub}"

  run make -C "${REPO_ROOT}/docker/compose" help COMPOSE_BACKEND_SCRIPT="${compose_backend_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Prerequisites:"* ]]
  [[ "${output}" == *"Compose:"* ]]
  [ ! -e "${log_file}" ]
}

@test "docker compose prereqs fails cleanly when the repo env file is missing" {
  missing_env="${BATS_TEST_TMPDIR}/missing.env"

  run env PLATFORM_ENV_FILE="${missing_env}" make -C "${REPO_ROOT}/docker/compose" prereqs

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Missing platform env file:"*"/missing.env"* ]]
  [[ "${output}" != *"Unknown make goal '${missing_env}'"* ]]
}

# The test above passed on Arch and failed on the Ubuntu runner for months.
# mk/common.mk said `SHELL ?= /bin/bash`, which never fires because GNU make
# always has a SHELL defined, so recipes ran under /bin/sh: Bash on Arch, dash
# on Ubuntu. dash aborts on `set -o pipefail`, so check-platform-env died before
# printing anything and only the exit status survived. Assert the shell rather
# than the symptom, because the symptom is invisible on the machine that writes
# the code.
@test "mk/common.mk pins a Bash recipe shell for the Makefiles that include it" {
  probe_makefile="${BATS_TEST_TMPDIR}/shell-probe.mk"

  cat >"${probe_makefile}" <<EOF
include ${REPO_ROOT}/mk/common.mk

.PHONY: shell-probe
shell-probe:
	@set -euo pipefail; \\
	names=(pipefail); \\
	printf 'recipe-shell=%s accepts=%s\\n' "\$(SHELL)" "\$\${names[0]}"
EOF

  run make -f "${probe_makefile}" shell-probe

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"recipe-shell="*"bash"* ]]
  [[ "${output}" == *"accepts=pipefail"* ]]
}

@test "every makefile using Bash-only syntax resolves SHELL to Bash" {
  # The SHELL ?= guard below catches an assignment that never fires. It does not
  # catch pinning no SHELL at all, which fails identically: make falls back to
  # /bin/sh, which is Bash on Arch and dash on ubuntu-latest, so the recipe
  # passes locally and dies on the runner with "Illegal option -o pipefail".
  # mk/go-app-core.mk had exactly this, affecting all eight app Makefiles that
  # include it, and it surfaced only when langfuse-demos entered the CI gate.
  #
  # Checked per top-level Makefile, because SHELL is global to a make run and an
  # included .mk inherits whatever the including Makefile set. Bash syntax is
  # looked for in the Makefile and its direct includes.
  local script="${BATS_TEST_TMPDIR}/check-shell.sh"
  cat >"${script}" <<'SH'
set -euo pipefail
cd "$1"
offenders=""
while IFS= read -r mk; do
  dir="$(dirname "${mk}")"
  chain="${mk}"
  while IFS= read -r inc; do
    cand="${dir}/${inc}"
    [ -f "${cand}" ] && chain="${chain} ${cand}"
  done < <(sed -nE 's/^include[[:space:]]+//p' "${mk}")

  needs_bash=0
  pins_bash=0
  for f in ${chain}; do
    grep -qE 'pipefail|\[\[|<\(' "${f}" && needs_bash=1
    grep -qE '^SHELL[[:space:]]*:=' "${f}" && pins_bash=1
  done

  if [ "${needs_bash}" = 1 ] && [ "${pins_bash}" = 0 ]; then
    offenders="${offenders} ${mk}"
  fi
done < <(git ls-files '*Makefile')

if [ -n "${offenders}" ]; then
  echo "Bash syntax but no SHELL := /bin/bash in the include chain:${offenders}"
  exit 1
fi
SH
  chmod +x "${script}"

  run bash "${script}" "${REPO_ROOT}"

  [ "${status}" -eq 0 ]
}

@test "no repo Makefile sets SHELL with the conditional assignment that never fires" {
  run bash -c "cd '${REPO_ROOT}' && git ls-files -z '*Makefile' '*.mk' | xargs -0 grep -n '^[[:space:]]*SHELL[[:space:]]*?=' || true"

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "root lint delegates to the repo validation scripts" {
  lint_yaml_stub="${BATS_TEST_TMPDIR}/lint-yaml.sh"
  lint_markdown_stub="${BATS_TEST_TMPDIR}/lint-markdown.sh"
  lint_bash32_stub="${BATS_TEST_TMPDIR}/lint-bash32.sh"
  lint_shell_stub="${BATS_TEST_TMPDIR}/lint-shell.sh"
  lint_cilium_stub="${BATS_TEST_TMPDIR}/lint-cilium.sh"
  lint_kyverno_stub="${BATS_TEST_TMPDIR}/lint-kyverno.sh"
  lint_python_stub="${BATS_TEST_TMPDIR}/lint-python.sh"
  lint_shellcheck_stub="${BATS_TEST_TMPDIR}/lint-shellcheck.sh"
  lint_complexity_stub="${BATS_TEST_TMPDIR}/lint-complexity.sh"
  log_file="${BATS_TEST_TMPDIR}/lint.log"

  cat >"${lint_yaml_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'yaml %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_yaml_stub}"

  cat >"${lint_cilium_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'cilium %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_cilium_stub}"

  cat >"${lint_markdown_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'markdown %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_markdown_stub}"

  cat >"${lint_bash32_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'bash32 %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_bash32_stub}"

  cat >"${lint_shell_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'shell-audit %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_shell_stub}"

  cat >"${lint_kyverno_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'kyverno %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_kyverno_stub}"

  cat >"${lint_python_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'python %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_python_stub}"

  cat >"${lint_shellcheck_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'shellcheck %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_shellcheck_stub}"

  cat >"${lint_complexity_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'complexity %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_complexity_stub}"

  run make -C "${REPO_ROOT}" lint \
    LINT_YAML_SCRIPT="${lint_yaml_stub}" \
    LINT_MARKDOWN_SCRIPT="${lint_markdown_stub}" \
    LINT_PYTHON_SCRIPT="${lint_python_stub}" \
    LINT_SHELLCHECK_SCRIPT="${lint_shellcheck_stub}" \
    LINT_COMPLEXITY_SCRIPT="${lint_complexity_stub}" \
    LINT_BASH32_SCRIPT="${lint_bash32_stub}" \
    AUDIT_SHELL_SCRIPTS_SCRIPT="${lint_shell_stub}" \
    VALIDATE_CILIUM_POLICIES_SCRIPT="${lint_cilium_stub}" \
    VALIDATE_KYVERNO_POLICIES_SCRIPT="${lint_kyverno_stub}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'yaml --execute\nmarkdown --execute\npython --execute\nbash32 --execute\nshell-audit --execute\nshellcheck --execute\ncomplexity --execute\ncilium --mode static --execute\nkyverno --mode static --execute' ]
}

@test "root lint-bash32 delegates directly to the Bash 3.2 audit script" {
  lint_bash32_stub="${BATS_TEST_TMPDIR}/lint-bash32.sh"
  log_file="${BATS_TEST_TMPDIR}/lint-bash32.log"

  cat >"${lint_bash32_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'bash32 %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_bash32_stub}"

  run make -C "${REPO_ROOT}" lint-bash32 \
    LINT_BASH32_SCRIPT="${lint_bash32_stub}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'bash32 --execute' ]
}

@test "root lint-shell delegates directly to the shell audit script" {
  lint_shell_stub="${BATS_TEST_TMPDIR}/lint-shell.sh"
  log_file="${BATS_TEST_TMPDIR}/lint-shell.log"

  cat >"${lint_shell_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'shell-audit %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_shell_stub}"

  run make -C "${REPO_ROOT}" lint-shell \
    AUDIT_SHELL_SCRIPTS_SCRIPT="${lint_shell_stub}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'shell-audit --execute' ]
}

@test "root fmt delegates to the repo formatter scripts" {
  fmt_markdown_stub="${BATS_TEST_TMPDIR}/fmt-markdown.sh"
  lint_yaml_stub="${BATS_TEST_TMPDIR}/lint-yaml.sh"
  fmt_hcl_stub="${BATS_TEST_TMPDIR}/fmt-hcl.sh"
  log_file="${BATS_TEST_TMPDIR}/fmt.log"

  cat >"${fmt_markdown_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'fmt-markdown %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${fmt_markdown_stub}"

  cat >"${lint_yaml_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'yaml %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${lint_yaml_stub}"

  cat >"${fmt_hcl_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'fmt-hcl %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${fmt_hcl_stub}"

  run make -C "${REPO_ROOT}" fmt \
    FMT_MARKDOWN_SCRIPT="${fmt_markdown_stub}" \
    LINT_YAML_SCRIPT="${lint_yaml_stub}" \
    FMT_HCL_SCRIPT="${fmt_hcl_stub}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'fmt-markdown --execute\nyaml --execute\nfmt-hcl --execute' ]
}

@test "root check-version delegates to the repo version checker" {
  check_version_stub="${BATS_TEST_TMPDIR}/check-repo-version.sh"
  log_file="${BATS_TEST_TMPDIR}/check-version.log"

  cat >"${check_version_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'check-version %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${check_version_stub}"

  run make -C "${REPO_ROOT}" check-version \
    CHECK_VERSION_SCRIPT="${check_version_stub}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'check-version --execute' ]
}

@test "root release helpers delegate to the release and tag scripts" {
  release_stub="${BATS_TEST_TMPDIR}/release.sh"
  release_tag_stub="${BATS_TEST_TMPDIR}/release-tag.sh"
  log_file="${BATS_TEST_TMPDIR}/release.log"

  cat >"${release_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'release %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${release_stub}"

  cat >"${release_tag_stub}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'tag %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${release_tag_stub}"

  run make -C "${REPO_ROOT}" release-dry-run VERSION=0.3.0 \
    RELEASE_SCRIPT="${release_stub}"

  [ "${status}" -eq 0 ]

  run make -C "${REPO_ROOT}" release-preview VERSION=0.3.0 \
    RELEASE_SCRIPT="${release_stub}"

  [ "${status}" -eq 0 ]

  run make -C "${REPO_ROOT}" release-tag-dry-run VERSION=0.3.0 \
    RELEASE_TAG_SCRIPT="${release_tag_stub}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'release --dry-run 0.3.0\nrelease --dry-run 0.3.0\ntag --dry-run 0.3.0' ]
}

@test "stack Makefiles suppress make's directory banner" {
  # `-C` implies `-w` in GNU make, so `make -C <stack> help` prints
  # "Entering directory '<abspath>'". Both stack help tests assert their output
  # names no $HOME, and every GitHub runner checks out under /home/runner -- so
  # the banner fails those tests on CI while passing locally, because Apple ships
  # make 3.81 (no banner) and Ubuntu ships 4.x (banner).
  #
  # kind gained this flag when the test broke there; lima was missed and broke
  # the same way months later. Asserting it for both is cheaper than rediscovering
  # it a third time. To reproduce locally: brew install make, then run with
  # /opt/homebrew/opt/make/libexec/gnubin first on PATH.
  local makefile
  for makefile in kubernetes/kind/Makefile kubernetes/lima/Makefile; do
    run grep -cE '^MAKEFLAGS \+= --no-print-directory$' "${REPO_ROOT}/${makefile}"
    [ "${status}" -eq 0 ] || {
      echo "${makefile} does not set MAKEFLAGS += --no-print-directory" >&2
      return 1
    }
    [ "${output}" -ge 1 ]
  done
}

@test "AUTO_APPLY is refused everywhere common.mk is included, pointing at AUTO_APPROVE" {
  local dir

  for dir in . kubernetes/kind kubernetes/lima docker/compose apps; do
    run make -C "${REPO_ROOT}/${dir}" help AUTO_APPLY=1
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Use AUTO_APPROVE=1"* ]]

    run env AUTO_APPLY=1 make -C "${REPO_ROOT}/${dir}" help
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Use AUTO_APPROVE=1"* ]]
  done

  run make -C "${REPO_ROOT}" help AUTO_APPROVE=1
  [ "${status}" -eq 0 ]
}
