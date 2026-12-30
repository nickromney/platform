#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/reconcile-kubeconfig.sh"
}

@test "kind lima and lima delegate default kubeconfig reconciliation to the shared helper" {
  run grep -F 'kubernetes/scripts/reconcile-kubeconfig.sh' \
    "${REPO_ROOT}/kubernetes/kind/scripts/ensure-kind-kubeconfig.sh" \
    "${REPO_ROOT}/kubernetes/lima/scripts/bootstrap-k3s-lima.sh" \
    "${REPO_ROOT}/kubernetes/lima/scripts/bootstrap-k3s-lima.sh"

  [ "${status}" -eq 0 ]
}

@test "shared kubeconfig reconciler merges through manage-kubeconfig helper" {
  helper="${BATS_TEST_TMPDIR}/manage-kubeconfig.sh"
  log="${BATS_TEST_TMPDIR}/helper.log"
  cat >"${helper}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${HELPER_LOG}"
EOF
  chmod +x "${helper}"

  run env HELPER_LOG="${log}" "${SCRIPT}" \
    --execute \
    --source-kubeconfig "${BATS_TEST_TMPDIR}/source.yaml" \
    --target-kubeconfig "${BATS_TEST_TMPDIR}/target.yaml" \
    --context "limavm-k3s" \
    --merge "1" \
    --helper "${helper}"

  [ "${status}" -eq 0 ]
  run grep -F -- "--execute --action merge --source-kubeconfig ${BATS_TEST_TMPDIR}/source.yaml --target-kubeconfig ${BATS_TEST_TMPDIR}/target.yaml --context limavm-k3s" "${log}"
  [ "${status}" -eq 0 ]
}

@test "shared kubeconfig reconciler deletes repo context only when split mode sees a target kubeconfig" {
  helper="${BATS_TEST_TMPDIR}/manage-kubeconfig.sh"
  log="${BATS_TEST_TMPDIR}/helper.log"
  target="${BATS_TEST_TMPDIR}/config"
  touch "${target}"
  cat >"${helper}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${HELPER_LOG}"
EOF
  chmod +x "${helper}"

  run env HELPER_LOG="${log}" "${SCRIPT}" \
    --execute \
    --source-kubeconfig "${BATS_TEST_TMPDIR}/source.yaml" \
    --target-kubeconfig "${target}" \
    --context "lima-k3s" \
    --merge "0" \
    --helper "${helper}"

  [ "${status}" -eq 0 ]
  run grep -F -- "--execute --action ensure-valid --kubeconfig ${target}" "${log}"
  [ "${status}" -eq 0 ]
  run grep -F -- "--execute --action delete-context --kubeconfig ${target} --context lima-k3s --cluster lima-k3s --user lima-k3s" "${log}"
  [ "${status}" -eq 0 ]
}

@test "the fallback merge leaves no copy of the credentials when it is stopped" {
  mkdir -p "${BATS_TEST_TMPDIR}/tmp" "${BATS_TEST_TMPDIR}/bin"
  touch "${BATS_TEST_TMPDIR}/source" "${BATS_TEST_TMPDIR}/target"
  printf '#!/usr/bin/env bash\necho "token: x"\nls -l "%s"/tmp/* >"%s/seen"\nkill -TERM "$PPID"\nsleep 1\n' \
    "${BATS_TEST_TMPDIR}" "${BATS_TEST_TMPDIR}" >"${BATS_TEST_TMPDIR}/bin/kubectl"
  chmod +x "${BATS_TEST_TMPDIR}/bin/kubectl"

  run env TMPDIR="${BATS_TEST_TMPDIR}/tmp" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" "${SCRIPT}" \
    --execute --source-kubeconfig "${BATS_TEST_TMPDIR}/source" --target-kubeconfig "${BATS_TEST_TMPDIR}/target" \
    --context kind-kind-local --merge 1 --helper "${BATS_TEST_TMPDIR}/none" --fallback-merge

  [ "${status}" -ne 0 ]
  [[ "$(cat "${BATS_TEST_TMPDIR}/seen")" == "-rw-------"* ]]
  run ls -A "${BATS_TEST_TMPDIR}/tmp"
  [ -z "${output}" ]
}
