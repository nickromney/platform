#!/usr/bin/env bats
#
# scripts/lib/shell-functions.awk decides where functions start and end and what
# counts as a branch, for both the complexity gate and the mutation runner. bash
# is the oracle here: a reported range must parse as exactly one function.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export LEXER="${REPO_ROOT}/scripts/lib/shell-functions.awk"
  export FIXTURE="${REPO_ROOT}/tests/fixtures/shell-functions/awkward.sh"
}

fail() { echo "$*" >&2; return 1; }

functions_in() { awk -v mode=functions -f "${LEXER}" "$1"; }

# Print a line for every reported range that bash does not read as that function,
# or that still parses with its last line missing.
bad_ranges() {
  local file="$1" name score start end body
  while IFS=$'\t' read -r name score start end; do
    body="$(sed -n "${start},${end}p" "${file}")"
    bash --norc -c 'eval "$1" && declare -F -- "$2"' _ "${body}" "${name}" >/dev/null 2>&1 ||
      echo "${file}:${start}-${end} is not ${name}"
    if [ "${end}" -gt "${start}" ] && bash -n <<<"$(sed -n "${start},$((end - 1))p" "${file}")" 2>/dev/null; then
      echo "${file}:${start}-${end} runs past ${name}"
    fi
  done < <(functions_in "${file}")
}

@test "awkward syntax gets the right name, score and range" {
  bash -n "${FIXTURE}"
  run functions_in "${FIXTURE}"

  [ "${status}" -eq 0 ]
  # The number in each function's name is its score, counted by hand.
  while IFS=$'\t' read -r name score _ _; do
    [ "${name##*_}" = "${score}" ] || fail "${name} scored ${score}"
  done <<<"${output}"
  [ "${#lines[@]}" -eq "$(grep -cE '^(function )?[a-z_]+_[0-9]+' "${FIXTURE}")" ]
}

@test "every way to declare a function scores the same body the same" {
  local declaration body probe="${BATS_TEST_TMPDIR}/probe.sh"
  body='  if true; then :; fi
  for i in 1 2; do [ "$i" = 1 ] && echo x || echo y; done'
  for declaration in 'f()' 'f ()' 'f( )' 'function f' 'function f()' 'function f ()' 'function  f  (  )' $'function\tf()'; do
    printf '%s {\n%s\n}\n' "${declaration}" "${body}" >"${probe}"
    bash -n "${probe}"
    run functions_in "${probe}"
    [ "${output}" = $'f\t5\t1\t4' ] || fail "'${declaration} {' gave ${output}"

    printf '%s # why\n{\n%s\n}\n' "${declaration}" "${body}" >"${probe}"
    run functions_in "${probe}"
    [ "${output}" = $'f\t5\t1\t5' ] || fail "'${declaration}' with the brace below gave ${output}"

    printf '%s (\n%s\n)\n' "${declaration}" "${body}" >"${probe}"
    run functions_in "${probe}"
    [ "${output}" = $'f\t5\t1\t4' ] || fail "'${declaration} (' gave ${output}"
  done
}

@test "a function whose body is a bare compound command does not swallow the next one" {
  local first probe="${BATS_TEST_TMPDIR}/probe.sh"
  for first in 'f() if a; then b; fi' 'function f() for i in 1; do a; done' 'f() [[ a && b ]]' 'f() (( 1 && 2 ))'; do
    printf '%s\ng() {\n  a && b\n}\n' "${first}" >"${probe}"
    bash -n "${probe}"
    run functions_in "${probe}"
    [ "${output}" = $'g\t2\t2\t4' ] || fail "after '${first}': ${output}"
  done
}

@test "bash agrees with every range in the fixture and in scripts/lib" {
  local file
  for file in "${FIXTURE}" "${REPO_ROOT}"/scripts/lib/*.sh "${REPO_ROOT}/scripts/mutation-test.sh"; do
    run bad_ranges "${file}"
    [ -z "${output}" ] || fail "${output}"
  done
}

@test "code lines leave out comments and heredoc bodies" {
  printf '%s\n' 'f() {' '  a # don'\''t' '  cat <<X' 'b && c' 'X' '  d "# e"' '}' >"${BATS_TEST_TMPDIR}/x.sh"
  run awk -v mode=lines -f "${LEXER}" "${BATS_TEST_TMPDIR}/x.sh"

  [ "${status}" -eq 0 ]
  [ "$(tr '\037' '|' <<<"${output}")" = "$(printf '%s\n' '1|f|f() {' '2|f|  a ' '3|f|  cat <<X' '6|f|  d "# e"' '7|f|}')" ]
}

@test "no function is more complex than the worst one left, and no more exceed the limit" {
  # A ratchet: lower these as functions are split, never raise them.
  local worst=57 over_limit=95
  run bash -c 'cd "${REPO_ROOT}" && git ls-files "*.sh" | while IFS= read -r f; do awk -v mode=functions -f "${LEXER}" "$f"; done |
    awk -F"\t" "\$2 > 10 { n++ } \$2 > w { w = \$2 } END { print n + 0, w + 0 }"'

  [ "${status}" -eq 0 ]
  read -r count highest <<<"${output}"
  echo "functions above 10: ${count} (limit ${over_limit}); highest: ${highest} (limit ${worst})"
  [ "${count}" -le "${over_limit}" ]
  [ "${highest}" -le "${worst}" ]
}
