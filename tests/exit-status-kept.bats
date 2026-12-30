#!/usr/bin/env bats
# `if cmd; then return; fi; rc=$?` reads the status of the `if`, which is 0.
# A retry or a wrapper written that way reports a failed command as done.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

@test "no script reads an exit status after the end of an if" {
  run bash -c 'cd "$1" && git ls-files --cached --others --exclude-standard "*.sh" "*.bash" "*Makefile" "*.mk" |
    while IFS= read -r file; do
      [[ -f "${file}" ]] || continue
      awk -v file="${file}" '"'"'
        /^[[:space:]]*$/ { next }
        after_fi && /^[[:space:]]*(local )?[A-Za-z_]+="?\$?\$\?"?;?[[:space:]]*\\?$/ { print file ":" FNR }
        negated && /^[[:space:]]*(local )?[A-Za-z_]+="?\$?\$\?"?;?[[:space:]]*\\?$/ { print file ":" FNR }
        /^[[:space:]]*if / { has_else = 0 }
        /^[[:space:]]*else/ { has_else = 1 }
        { after_fi = !has_else && /^[[:space:]]*fi;?[[:space:]]*\\?$/; negated = /^[[:space:]]*if ! .*then[[:space:]]*\\?$/ }
      '"'"' "${file}"
    done' _ "${REPO_ROOT}"

  [ "${status}" -eq 0 ]
  [ -z "${output}" ] || { echo "${output}" >&2; return 1; }
}

@test "the kind node kubectl wrapper fails when kubectl does" {
  printf '#!/bin/sh\necho "$1" >&2\nexit 7\n' >"${BATS_TEST_TMPDIR}/kubectl"
  chmod +x "${BATS_TEST_TMPDIR}/kubectl"
  local message
  for message in forbidden 'connect: connection refused'; do
    run env KIND_REAL_KUBECTL="${BATS_TEST_TMPDIR}/kubectl" KIND_KUBECTL_RETRY_ATTEMPTS=2 KIND_KUBECTL_RETRY_DELAY_SECONDS=0 \
      sh "${REPO_ROOT}/terraform/kubernetes/scripts/kind-node-kubectl-wrapper.sh" --execute -- "${message}" </dev/null
    [ "${status}" -eq 7 ]
  done
}
