#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export TEST_REPO="${BATS_TEST_TMPDIR}/hook-repo"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${TEST_REPO}/scripts/lib" "${TEST_BIN}"
  cp -R "${REPO_ROOT}/scripts/hooks" "${TEST_REPO}/scripts/hooks"
  cp "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${TEST_REPO}/scripts/lib/shell-cli.sh"
  cp "${REPO_ROOT}/.yamllint" "${TEST_REPO}/.yamllint"
}

write_repo_file() {
  local rel_path="$1"
  mkdir -p "$(dirname "${TEST_REPO}/${rel_path}")"
  cat >"${TEST_REPO}/${rel_path}"
}

@test "staged shell checker passes on a clean explicit shell file" {
  cat >"${TEST_BIN}/shellcheck" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/shellcheck"

  local file=".run/git-hook-tests/good.sh"
  write_repo_file "${file}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'ok\n'
EOF

  run env PATH="${TEST_BIN}:/usr/bin:/bin" "${TEST_REPO}/scripts/hooks/check-staged-shell.sh" --execute "${file}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"OK   shellcheck: 1 staged shell file(s)"* ]]
}

@test "staged shell checker fails on an explicit shell file with a shellcheck error" {
  cat >"${TEST_BIN}/shellcheck" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' 'SC2086: Double quote to prevent globbing and word splitting.'
exit 1
EOF
  chmod +x "${TEST_BIN}/shellcheck"

  local file=".run/git-hook-tests/bad.sh"
  write_repo_file "${file}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo $name
EOF

  run env PATH="${TEST_BIN}:/usr/bin:/bin" "${TEST_REPO}/scripts/hooks/check-staged-shell.sh" --execute "${file}"

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"SC2086"* ]]
  [[ "${output}" == *"FAIL ${file}: fix shellcheck findings before committing"* ]]
}

@test "staged kind tfvars checker fails on an explicit file with a duplicate attribute" {
  local file="kubernetes/kind/stages/999-hook-test.tfvars"
  write_repo_file "${file}" <<'EOF'
enable_sso = true
enable_sso = false
EOF

  run "${TEST_REPO}/scripts/hooks/check-staged-tfvars.sh" --execute "${file}"

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"duplicate attribute enable_sso"* ]]
  [[ "${output}" == *"FAIL ${file}: remove duplicate tfvars attributes so each key is assigned once"* ]]
}

@test "PLATFORM_SKIP_HOOKS=1 bypasses check scripts with a WARN" {
  run env PLATFORM_SKIP_HOOKS=1 "${TEST_REPO}/scripts/hooks/check-staged-shell.sh" --execute "scripts/bad.sh"

  [ "${status}" -eq 0 ]
  [ "${output}" = "WARN PLATFORM_SKIP_HOOKS=1; skipping check-staged-shell.sh" ]
}

@test "lefthook.yml wires staged checks and local CI scripts" {
  command -v yq >/dev/null 2>&1 || skip "yq not available"

  run yq eval '.pre-commit.parallel' "${REPO_ROOT}/lefthook.yml"
  [ "${status}" -eq 0 ]
  [ "${output}" = "true" ]

  run yq eval '.pre-commit.commands.shellcheck.run' "${REPO_ROOT}/lefthook.yml"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"scripts/hooks/check-staged-shell.sh --execute"* ]]
  [[ "${output}" == *"{staged_files}"* ]]

  run yq eval '.pre-commit.commands.yamllint.run' "${REPO_ROOT}/lefthook.yml"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"scripts/hooks/check-staged-yaml.sh --execute"* ]]
  [[ "${output}" == *"{staged_files}"* ]]

  run yq eval '.pre-commit.commands.kind-tfvars-duplicates.run' "${REPO_ROOT}/lefthook.yml"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"scripts/hooks/check-staged-tfvars.sh --execute"* ]]
  [[ "${output}" == *"{staged_files}"* ]]

  run yq eval '.pre-push.commands.local-ci.run' "${REPO_ROOT}/lefthook.yml"
  [ "${status}" -eq 0 ]
  [ "${output}" = "uv run --locked scripts/hooks/run-local-ci.sh --execute" ]
}

@test "make hooks invokes lefthook install" {
  local test_repo="${BATS_TEST_TMPDIR}/repo"
  local log_file="${BATS_TEST_TMPDIR}/lefthook.log"
  mkdir -p "${test_repo}/mk" "${test_repo}/scripts/lib" "${test_repo}/scripts/hooks"
  cp "${REPO_ROOT}/Makefile" "${test_repo}/Makefile"
  cp "${REPO_ROOT}/mk/common.mk" "${test_repo}/mk/common.mk"
  # The root Makefile includes the verification skill's verify.mk.
  mkdir -p "${test_repo}/skills/verify-platform"
  cp "${REPO_ROOT}/skills/verify-platform/verify.mk" "${test_repo}/skills/verify-platform/verify.mk"
  cp "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${test_repo}/scripts/lib/shell-cli.sh"
  cp "${REPO_ROOT}/scripts/hooks/install-lefthook-hooks.sh" "${test_repo}/scripts/hooks/install-lefthook-hooks.sh"
  cp "${REPO_ROOT}/scripts/hooks/lefthook-git-hook.sh" "${test_repo}/scripts/hooks/lefthook-git-hook.sh"

  git -C "${test_repo}" init >/dev/null
  git -C "${test_repo}" config user.name "Hook Test"
  git -C "${test_repo}" config user.email "hook@example.test"

  cat >"${TEST_BIN}/lefthook" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >"${log_file}"
EOF
  chmod +x "${TEST_BIN}/lefthook"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" make -C "${test_repo}" hooks

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Installed lefthook hooks from lefthook.yml"* ]]
  [[ "${output}" == *"LEFTHOOK=0 git <command>"* ]]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [ "${output}" = "install" ]
  [ -x "${test_repo}/.git/hooks/pre-push" ]
  [ -x "${test_repo}/.git/hooks/pre-commit" ]
  run grep -F "lefthook failed while resolving Git worktree metadata" "${test_repo}/.git/hooks/pre-push"
  [ "${status}" -eq 0 ]
}

@test "make hooks refuses linked worktree installs without mutating shared core.bare" {
  local main_repo="${BATS_TEST_TMPDIR}/main-repo"
  local linked_repo="${BATS_TEST_TMPDIR}/linked-repo"
  local log_file="${BATS_TEST_TMPDIR}/lefthook.log"
  mkdir -p "${main_repo}/mk" "${main_repo}/scripts/lib" "${main_repo}/scripts/hooks"
  cp "${REPO_ROOT}/Makefile" "${main_repo}/Makefile"
  cp "${REPO_ROOT}/mk/common.mk" "${main_repo}/mk/common.mk"
  # The root Makefile includes the verification skill's verify.mk.
  mkdir -p "${main_repo}/skills/verify-platform"
  cp "${REPO_ROOT}/skills/verify-platform/verify.mk" "${main_repo}/skills/verify-platform/verify.mk"
  cp "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${main_repo}/scripts/lib/shell-cli.sh"
  cp "${REPO_ROOT}/scripts/hooks/install-lefthook-hooks.sh" "${main_repo}/scripts/hooks/install-lefthook-hooks.sh"
  cp "${REPO_ROOT}/scripts/hooks/lefthook-git-hook.sh" "${main_repo}/scripts/hooks/lefthook-git-hook.sh"

  git -C "${main_repo}" init >/dev/null
  git -C "${main_repo}" config user.name "Hook Test"
  git -C "${main_repo}" config user.email "hook@example.test"
  git -C "${main_repo}" config commit.gpgsign false
  touch "${main_repo}/README.md"
  git -C "${main_repo}" add .
  git -C "${main_repo}" commit -m initial >/dev/null
  git -C "${main_repo}" worktree add "${linked_repo}" >/dev/null

  cat >"${TEST_BIN}/lefthook" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >"${log_file}"
EOF
  chmod +x "${TEST_BIN}/lefthook"

  local before_config
  before_config="$(git -C "${main_repo}" config --local --list | LC_ALL=C sort)"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" make -C "${linked_repo}" hooks

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Refusing to run lefthook install from a linked Git worktree"* ]]
  [[ "${output}" == *"Run make hooks from the main checkout instead"* ]]
  [ ! -e "${log_file}" ]
  [ "$(git -C "${main_repo}" config --local --get core.bare)" = "false" ]
  [ "$(git -C "${main_repo}" config --local --list | LC_ALL=C sort)" = "${before_config}" ]
}

@test "make hooks refuses non-bare checkout when shared core.bare is true" {
  local test_repo="${BATS_TEST_TMPDIR}/bare-flag-repo"
  local log_file="${BATS_TEST_TMPDIR}/lefthook.log"
  mkdir -p "${test_repo}/mk" "${test_repo}/scripts/lib" "${test_repo}/scripts/hooks"
  cp "${REPO_ROOT}/Makefile" "${test_repo}/Makefile"
  cp "${REPO_ROOT}/mk/common.mk" "${test_repo}/mk/common.mk"
  # The root Makefile includes the verification skill's verify.mk.
  mkdir -p "${test_repo}/skills/verify-platform"
  cp "${REPO_ROOT}/skills/verify-platform/verify.mk" "${test_repo}/skills/verify-platform/verify.mk"
  cp "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${test_repo}/scripts/lib/shell-cli.sh"
  cp "${REPO_ROOT}/scripts/hooks/install-lefthook-hooks.sh" "${test_repo}/scripts/hooks/install-lefthook-hooks.sh"
  cp "${REPO_ROOT}/scripts/hooks/lefthook-git-hook.sh" "${test_repo}/scripts/hooks/lefthook-git-hook.sh"

  git -C "${test_repo}" init >/dev/null
  git -C "${test_repo}" config user.name "Hook Test"
  git -C "${test_repo}" config user.email "hook@example.test"
  git -C "${test_repo}" config core.bare true

  cat >"${TEST_BIN}/lefthook" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >"${log_file}"
EOF
  chmod +x "${TEST_BIN}/lefthook"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" make -C "${test_repo}" hooks

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Refusing to install hooks because core.bare=true"* ]]
  [[ "${output}" == *"git config --local core.bare false"* ]]
  [ ! -e "${log_file}" ]
  [ "$(git --git-dir="${test_repo}/.git" config --local --get core.bare)" = "true" ]
}

@test "installed pre-push hook refuses a metadata crash without publishing or changing Git config" {
  local remote_repo="${BATS_TEST_TMPDIR}/remote.git"
  local main_repo="${BATS_TEST_TMPDIR}/main-repo"
  local linked_repo="${BATS_TEST_TMPDIR}/linked-repo"
  local log_file="${BATS_TEST_TMPDIR}/lefthook.log"
  git init --bare "${remote_repo}" >/dev/null
  mkdir -p "${main_repo}/mk" "${main_repo}/scripts/lib" "${main_repo}/scripts/hooks"
  cp "${REPO_ROOT}/Makefile" "${main_repo}/Makefile"
  cp "${REPO_ROOT}/mk/common.mk" "${main_repo}/mk/common.mk"
  # The root Makefile includes the verification skill's verify.mk.
  mkdir -p "${main_repo}/skills/verify-platform"
  cp "${REPO_ROOT}/skills/verify-platform/verify.mk" "${main_repo}/skills/verify-platform/verify.mk"
  cp "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${main_repo}/scripts/lib/shell-cli.sh"
  cp "${REPO_ROOT}/scripts/hooks/install-lefthook-hooks.sh" "${main_repo}/scripts/hooks/install-lefthook-hooks.sh"
  cp "${REPO_ROOT}/scripts/hooks/lefthook-git-hook.sh" "${main_repo}/scripts/hooks/lefthook-git-hook.sh"

  git -C "${main_repo}" init >/dev/null
  git -C "${main_repo}" config user.name "Hook Test"
  git -C "${main_repo}" config user.email "hook@example.test"
  git -C "${main_repo}" config commit.gpgsign false
  git -C "${main_repo}" remote add origin "${remote_repo}"
  touch "${main_repo}/README.md"
  git -C "${main_repo}" add README.md
  git -C "${main_repo}" commit -m initial >/dev/null
  git -C "${main_repo}" push -u origin HEAD >/dev/null

  cat >"${TEST_BIN}/lefthook" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >>"${log_file}"
if [ "\${1:-}" = "run" ]; then
  printf '%s\n' "fatal: this operation must be run in a work tree" >&2
  exit 128
fi
EOF
  chmod +x "${TEST_BIN}/lefthook"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" make -C "${main_repo}" hooks
  [ "${status}" -eq 0 ]

  git -C "${main_repo}" worktree add "${linked_repo}" >/dev/null
  git -C "${linked_repo}" config user.name "Hook Test"
  git -C "${linked_repo}" config user.email "hook@example.test"
  git -C "${linked_repo}" config commit.gpgsign false
  printf '%s\n' "linked" >"${linked_repo}/linked.txt"
  git -C "${linked_repo}" add linked.txt
  git -C "${linked_repo}" commit -m linked >/dev/null

  local before_config
  before_config="$(git -C "${main_repo}" config --local --list | LC_ALL=C sort)"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" git -C "${linked_repo}" push origin HEAD

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"FAIL lefthook pre-push: lefthook failed while resolving Git worktree metadata"* ]]
  [[ "${output}" != *"HEAD ->"* ]]
  [ "$(git --git-dir="${remote_repo}" rev-parse HEAD)" = "$(git -C "${main_repo}" rev-parse HEAD)" ]
  [ "$(git --git-dir="${remote_repo}" for-each-ref --format='%(refname)' refs/heads | wc -l | tr -d ' ')" = "1" ]
  [ "$(git -C "${main_repo}" config --local --get core.bare)" = "false" ]
  [ "$(git -C "${main_repo}" config --local --list | LC_ALL=C sort)" = "${before_config}" ]
}

@test "pre-push local CI wrapper refuses skip without running make" {
  cat >"${TEST_BIN}/make" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'unexpected make %s\n' "$*" >&2
exit 1
EOF
  chmod +x "${TEST_BIN}/make"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" PLATFORM_SKIP_HOOKS=1 "${TEST_REPO}/scripts/hooks/run-local-ci.sh" --execute

  [ "${status}" -ne 0 ]
  [ "${output}" = "FAIL skip_requested: verification did not execute" ]
}

@test "pre-push local CI wrapper refuses recursion before running make" {
  run env PATH="${TEST_BIN}:/usr/bin:/bin" PLATFORM_LOCAL_CI_IN_PROGRESS=1 "${TEST_REPO}/scripts/hooks/run-local-ci.sh" --execute
  [ "${status}" -ne 0 ]
  [ "${output}" = "FAIL recursive_gate: verification did not execute" ]
}

@test "pre-push local CI audit probe previews without running make" {
  local log_file="${BATS_TEST_TMPDIR}/make.log"
  cat >"${TEST_BIN}/make" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${TEST_BIN}/make"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" "${TEST_REPO}/scripts/hooks/run-local-ci.sh" --dry-run --help

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Usage: run-local-ci.sh"* ]]
  [[ "${output}" == *"--dry-run"* ]]
  [[ "${output}" == *"--execute"* ]]
  [ ! -e "${log_file}" ]
}

@test "installed push shim refuses missing Lefthook and explicit skips" {
  local wrapper="${BATS_TEST_TMPDIR}/pre-push"
  cp "${REPO_ROOT}/scripts/hooks/lefthook-git-hook.sh" "$wrapper"
  chmod +x "$wrapper"
  run env PATH=/usr/bin:/bin "$wrapper"
  [ "$status" -ne 0 ]
  [[ "$output" == *"lefthook not found"* ]]
  run env PATH=/usr/bin:/bin LEFTHOOK=0 "$wrapper"
  [ "$status" -ne 0 ]
  [[ "$output" == *"skip requested"* ]]
}

@test "staged kind tfvars checker passes clean files and says how many it checked" {
  write_repo_file "kubernetes/kind/stages/998-hook-test.tfvars" <<'EOF'
enable_sso   = true
enable_gitea = false
EOF
  write_repo_file "kubernetes/kind/stages/997-hook-test.tfvars" <<'EOF'
enable_sso = false
EOF

  run "${TEST_REPO}/scripts/hooks/check-staged-tfvars.sh" --execute \
    "kubernetes/kind/stages/998-hook-test.tfvars" "kubernetes/kind/stages/997-hook-test.tfvars"

  [ "${status}" -eq 0 ]
  [ "${output}" = "OK   kind tfvars duplicate attributes: 2 staged file(s)" ]
}

@test "staged kind tfvars checker does not report OK when a file has a duplicate" {
  local file="kubernetes/kind/stages/999-hook-test.tfvars"
  write_repo_file "${file}" <<'EOF'
enable_sso = true
enable_sso = false
EOF

  run "${TEST_REPO}/scripts/hooks/check-staged-tfvars.sh" --execute "${file}"

  [ "${status}" -eq 1 ]
  [[ "${output}" != *"OK   kind tfvars duplicate attributes"* ]]
}

# ADR 0011: pre-push runs lint and then verifies the receipt; it runs the suite
# itself only when PLATFORM_LOCAL_CI_FULL=1. These drive the hook end to end in
# a throwaway repository, with `uv run ... make <goal>` stubbed and the real
# receipt script.
receipt_hook_repo() {
  cp "${REPO_ROOT}/scripts/ci-receipt.sh" "${TEST_REPO}/scripts/ci-receipt.sh"
  cat >"${TEST_BIN}/uv" <<'EOF'
#!/usr/bin/env bash
goal="${*: -1}"
printf '%s\n' "${goal}" >>"${UV_GOALS}"
case " ${UV_FAIL_GOALS:-} " in
  *" ${goal} "*) exit 1 ;;
esac
exit 0
EOF
  chmod +x "${TEST_BIN}/uv"
  (
    cd "${TEST_REPO}" || exit
    git init -q
    git config user.email test@example.com
    git config user.name Test
    git config commit.gpgsign false
    printf 'one\n' >tracked.txt
    git add -A
    git commit -qm initial
  )
  export UV_GOALS="${BATS_TEST_TMPDIR}/uv-goals"
  : >"${UV_GOALS}"
}

# REPO_ROOT is cleared because the receipt script honours it and this suite
# exports the real repository's. PLATFORM_LOCAL_CI_FULL is cleared because the
# hook runs this suite with it set to 1; a test that wants it passes it in "$@".
pre_push_hook() {
  run env -u REPO_ROOT -u PLATFORM_LOCAL_CI_IN_PROGRESS -u PLATFORM_SKIP_HOOKS -u CI_RECEIPT_FILE \
    -u PLATFORM_LOCAL_CI_FULL -u PLATFORM_GATE_ENVIRONMENTS "PATH=${TEST_BIN}:${PATH}" "$@" \
    "${TEST_REPO}/scripts/hooks/run-local-ci.sh" --execute
}

@test "pre-push runs lint, then passes only while the receipt covers the tree" {
  receipt_hook_repo

  # No receipt yet: refused, and the suite was not run inside the hook.
  pre_push_hook PLATFORM_LOCAL_CI_FULL=0
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"make lint && the make test-ci receipt for this tree"* ]]
  [[ "${output}" == *"no gate receipt at ${TEST_REPO}/.run/ci-receipt.json"* ]]
  [[ "${output}" == *"FAIL pre-push gate failed: the make test-ci receipt"* ]]
  [ "$(cat "${UV_GOALS}")" = "lint" ]

  REPO_ROOT="${TEST_REPO}" run "${TEST_REPO}/scripts/ci-receipt.sh" --execute --action stamp
  [ "${status}" -eq 0 ]

  pre_push_hook
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"OK   pre-push gate passed: make lint && the make test-ci receipt for this tree"* ]]

  printf 'two\n' >"${TEST_REPO}/tracked.txt"
  pre_push_hook
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"gate receipt does not match this tree"* ]]
  [[ "${output}" != *"pre-push gate passed"* ]]

  # The suite never ran inside the hook on this path.
  run grep -c 'test-ci' "${UV_GOALS}"
  [ "${output}" = "0" ]
}

@test "pre-push fails on lint even when the receipt covers the tree" {
  receipt_hook_repo
  REPO_ROOT="${TEST_REPO}" run "${TEST_REPO}/scripts/ci-receipt.sh" --execute --action stamp
  [ "${status}" -eq 0 ]

  pre_push_hook UV_FAIL_GOALS=lint

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL pre-push gate failed: make lint"* ]]
  [[ "${output}" != *"pre-push gate passed"* ]]
  [ "$(cat "${UV_GOALS}")" = "lint" ]
}

@test "PLATFORM_LOCAL_CI_FULL=1 runs the suite in the hook and needs no receipt" {
  receipt_hook_repo

  pre_push_hook PLATFORM_LOCAL_CI_FULL=1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"OK   pre-push gate passed: make lint && make test-ci"* ]]
  [[ "${output}" != *"receipt for this tree"* ]]
  [ "$(tr '\n' ' ' <"${UV_GOALS}")" = "lint test-ci " ]
  [ ! -e "${TEST_REPO}/.run/ci-receipt.json" ]
}

@test "PLATFORM_LOCAL_CI_FULL=1 fails when the suite fails, and skips the suite when lint fails" {
  receipt_hook_repo

  pre_push_hook PLATFORM_LOCAL_CI_FULL=1 UV_FAIL_GOALS=test-ci
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL pre-push gate failed: make test-ci"* ]]
  [[ "${output}" != *"pre-push gate passed"* ]]

  : >"${UV_GOALS}"
  pre_push_hook PLATFORM_LOCAL_CI_FULL=1 UV_FAIL_GOALS=lint
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL pre-push gate failed: make lint"* ]]
  [ "$(cat "${UV_GOALS}")" = "lint" ]
}
