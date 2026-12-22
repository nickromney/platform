#!/usr/bin/env bats
#
# scripts/lib/complexity.sh and the gate built on it. What counts as a branch is
# covered by tests/shell-functions.bats.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export LIB="${REPO_ROOT}/scripts/lib/complexity.sh"
  SCRIPT="${BATS_TEST_TMPDIR}/s.sh"
}

score() {
  run bash -c "source '${LIB}'; complexity_report_file '${SCRIPT}'"
  [ "${status}" -eq 0 ]
}

@test "report_file emits name score and range for every function in order" {
  printf '%s\n' 'first() {' "  printf 'a'" '}' '' 'second() {' '  if true && false; then' '    :' '  fi' '}' >"${SCRIPT}"
  score
  [ "${output}" = $'first\t1\t1\t3\nsecond\t3\t5\t9' ]
}

@test "an apostrophe in a comment does not hide the code below it" {
  # It used to open a quote, so everything down to the next one scored nothing.
  printf '%s\n' 'f() {' "  # don't stop here" '  if a && b; then c || d; fi' '}' >"${SCRIPT}"
  score
  [ "${output}" = $'f\t4\t1\t4' ]
}

@test "a brace group does not end the function early" {
  printf '%s\n' 'f() {' '  a || {' '    b' '  }' '  c && d' '}' >"${SCRIPT}"
  score
  [ "${output}" = $'f\t3\t1\t6' ]
}

@test "a shift operator does not swallow the rest of the file as a heredoc" {
  printf '%s\n' 'f() {' '  echo $((1 << 2))' '}' 'g() {' '  a && b' '}' >"${SCRIPT}"
  score
  [ "${output}" = $'f\t1\t1\t3\ng\t2\t4\t6' ]
}

@test "an embedded awk program contributes nothing" {
  printf '%s\n' 'f() {' "  awk '" '    { for (i = 1; i < 6; i++) if (i > 2 || i < 0) print i }' "  '" '}' >"${SCRIPT}"
  score
  [ "${output}" = $'f\t1\t1\t5' ]
}

@test "the gate fails above the limit and passes at it" {
  printf '%s\n' 'f() {' '  a && b && c' '}' >"${SCRIPT}"
  run "${REPO_ROOT}/scripts/check-bash-complexity.sh" --execute --max 3 --path "${SCRIPT}"
  [ "${status}" -eq 0 ]
  run "${REPO_ROOT}/scripts/check-bash-complexity.sh" --execute --max 2 --path "${SCRIPT}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL 1 function(s) above complexity 2"* ]]
}
