#!/usr/bin/env bash

setup() {
  local root
  root="$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)"
  export LIB="${root}/scripts/lib/mutation.sh"
}

@test "generate_line_mutants flips comparisons logicals and return codes" {
  local out
  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants '[ \"\${a}\" -eq 1 ] && return 0'")"

  printf '%s\n' "${out}" | grep -Fq $'NUMERIC_COMPARE\t[ "${a}" -ne 1 ] && return 0'
  printf '%s\n' "${out}" | grep -Fq $'LOGICAL_AND_OR\t[ "${a}" -eq 1 ] || return 0'
  printf '%s\n' "${out}" | grep -Fq $'RETURN_CODE\t[ "${a}" -eq 1 ] && return 1'

  if printf '%s\n' "${out}" | grep -q -- '-lt'; then
    fail "unexpected BOUNDARY_CHECK mutant on a line without boundary ops"
  fi
}

@test "boolean literal swaps respect word boundaries" {
  local out
  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants 'use_cache=true'")"
  printf '%s\n' "${out}" | grep -Fq $'BOOLEAN_LITERAL\tuse_cache=false'

  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants 'local vtrue=1'")"
  if printf '%s\n' "${out}" | grep -q 'vfalse'; then
    fail "mutated inside an identifier"
  fi
}

@test "negation drop removes only standalone bang tokens" {
  local out
  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants 'if ! grep -q x f; then'")"
  printf '%s\n' "${out}" | grep -Fq $'NEGATION_DROP\tif  grep -q x f; then'

  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants '[ \"\${a}\" != \"\${b}\" ]'")"
  if printf '%s\n' "${out}" | grep -q 'NEGATION_DROP'; then
    fail "treated != as a negation site"
  fi
}

@test "list_functions maps ranges and ignores braces inside heredocs" {
  local fixture="${BATS_TMPDIR}/mutation-fn-fixture.sh"
  cat >"${fixture}" <<'FIX'
top_level=1
first() {
  cat <<'EOF'
} not a close
EOF
  return 0
}

second() {
  [ 1 -eq 1 ]
}
FIX

  run bash -c "source '${LIB}'; mutation_list_functions '${fixture}'"

  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = $'first\t2\t7' ]
  [ "${lines[1]}" = $'second\t9\t11' ]
}

@test "boolean literal swaps fire on a token in the first column" {
  # A token at offset 0 has no character before it. Reading one anyway once
  # returned the whole line, and every such site silently stopped being mutated.
  local out
  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants 'true && ok'")"

  printf '%s\n' "${out}" | grep -Fq $'BOOLEAN_LITERAL\tfalse && ok'
}

@test "boolean literal swaps skip a token glued to a following word character" {
  # The trailing half of the word-boundary
  # check. Without it `trueish` matches `true` at a word start and is rewritten
  # to `falseish`, which is the identifier corruption the boundary rule exists
  # to prevent. The existing boundary test only covers the leading side.
  #
  # The fixture has to actually contain `true`: an earlier version of this test
  # used `truthy`, which is t-r-u-t-h-y and holds no `true` substring at all, so
  # it asserted nothing and the mutant survived it.
  local out
  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants 'trueish=1'")"

  if printf '%s\n' "${out}" | grep -q 'false'; then
    fail "mutated true inside the identifier trueish"
  fi
}

@test "negation drop fires on a bang in the first column" {
  # The same offset-zero case for the standalone rule.
  local out
  out="$(bash -c "source '${LIB}'; mutation_generate_line_mutants '! grep -q x f'")"

  printf '%s\n' "${out}" | grep -Fq $'NEGATION_DROP\t grep -q x f'
}

@test "negation drop skips a bang glued to a preceding word" {
  # `x! y` has whitespace after the bang
  # but a word character before it, so it is not a standalone token; accepting
  # it would mutate history expansions and `$!` into different commands.
  run bash -c "source '${LIB}'; mutation_generate_line_mutants 'x! y'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "" ]
}

@test "mutation_counts_reconcile accepts books that balance" {
  run bash -c "source '${LIB}'; mutation_counts_reconcile 16 6 22"
  [ "${status}" -eq 0 ]

  run bash -c "source '${LIB}'; mutation_counts_reconcile 0 0 0"
  [ "${status}" -eq 0 ]
}

@test "mutation_counts_reconcile rejects a partially recorded run" {
  # The shape a clobbered report directory leaves behind, and the number that
  # went out as a score: 72 valid mutants with only 22 recorded. Status is
  # checked as 1 rather than "not 0", because a missing function exits 127 and
  # would satisfy a not-0 assertion without ever running the code under test.
  run bash -c "source '${LIB}'; mutation_counts_reconcile 16 6 72"
  [ "${status}" -eq 1 ]

  # One lost record is still lost.
  run bash -c "source '${LIB}'; mutation_counts_reconcile 15 6 22"
  [ "${status}" -eq 1 ]
}

@test "a line with several sites gives one mutant per site" {
  run bash -c "source '${LIB}'; mutation_generate_line_mutants 'a && b && ! c'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'LOGICAL_AND_OR\ta || b && ! c\nLOGICAL_AND_OR\ta && b || ! c\nNEGATION_DROP\ta && b &&  c')" ]
}

@test "negation drop skips a bang glued to a following word" {
  run bash -c "source '${LIB}'; mutation_generate_line_mutants 'echo !x'"
  [ "${output}" = "" ]
}
