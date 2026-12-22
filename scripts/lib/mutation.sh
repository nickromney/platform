#!/usr/bin/env bash
# shellcheck shell=bash
#
# Mutation testing engine for bash functions: pure generation and parsing
# helpers. Applying mutants to the working tree and running test suites lives
# in scripts/mutation-test.sh.
#
# Where code starts and stops -- quotes, comments, heredocs, function ranges --
# is decided by shell-functions.awk, not here.
#
# Bash 3.2 compatible on purpose (macOS stock bash): no associative arrays,
# no mapfile, no namerefs, no case-modification expansions.

_MUTATION_LEXER="${BASH_SOURCE[0]%/*}/shell-functions.awk"

# Print "name<TAB>start<TAB>end" for every outermost function in file.
mutation_list_functions() {
  awk -v mode=functions -f "${_MUTATION_LEXER}" "$1" | awk -F'\t' '{ print $1 "\t" $3 "\t" $4 }'
}

# Print "line<US>function<US>text" for every line of file that holds code, with
# any comment cut off. Heredoc bodies are skipped. US is \037: text may hold tabs.
mutation_code_lines() {
  awk -v mode=lines -f "${_MUTATION_LEXER}" "$1"
}

# Site rules: may the token between head and tail be mutated?
_mutation_site_plain() { :; }

_mutation_site_word() {
  local before='[A-Za-z0-9_-]$' after='^[A-Za-z0-9_]'
  ! [[ "$1" =~ ${before} || "$2" =~ ${after} ]]
}

_mutation_site_standalone() {
  local before='(^|[[:space:]])$' after='^([[:space:]]|$)'
  [[ "$1" =~ ${before} && "$2" =~ ${after} ]]
}

# Print "op<TAB>mutated_line" for every occurrence of `from` the site rule
# allows, replaced one at a time by `to`. `from` must not be empty.
mutation_emit_swaps() {
  local head="" tail="$1"
  local op="$2" rule="$3" from="$4" to="$5"

  while [[ "${tail}" == *"${from}"* ]]; do
    head="${head}${tail%%"${from}"*}"
    tail="${tail#*"${from}"}"
    if "_mutation_site_${rule}" "${head}" "${tail}"; then
      printf '%s\t%s%s%s\n' "${op}" "${head}" "${to}" "${tail}"
    fi
    head="${head}${from}"
  done
}

# Print "op<TAB>mutated_line" for every mutation site on one line of code, as
# printed by mutation_code_lines. Every record is distinct: two sites on a line
# never produce the same text, because each changes a different span.
mutation_generate_line_mutants() {
  local op rule from to
  while IFS=, read -r op rule from to; do
    mutation_emit_swaps "$1" "${op}" "${rule}" "${from}" "${to}"
  done <<'EOF'
LOGICAL_AND_OR,plain,&&,||
LOGICAL_AND_OR,plain,||,&&
NUMERIC_COMPARE,word,-eq,-ne
NUMERIC_COMPARE,word,-ne,-eq
BOUNDARY_CHECK,word,-lt,-le
BOUNDARY_CHECK,word,-le,-lt
BOUNDARY_CHECK,word,-gt,-ge
BOUNDARY_CHECK,word,-ge,-gt
STRING_COMPARE,plain,==,!=
STRING_COMPARE,plain,!=,==
BOOLEAN_LITERAL,word,true,false
BOOLEAN_LITERAL,word,false,true
RETURN_CODE,word,return 0,return 1
RETURN_CODE,word,return 1,return 0
ARITH_STEP,plain,++),--)
ARITH_STEP,plain,--),++)
NEGATION_DROP,standalone,!,
EOF
}

# Every valid mutant must be recorded exactly once, as killed or as survived.
# Returns non-zero when the books do not balance, so the caller can refuse to
# report a score rather than compute one from whatever the files happen to hold.
#
# A real run reported "72 valid mutants, 16 killed, 6 survived": 22 accounted
# for, 50 silently dropped, and a percentage derived from the 22 as though it
# were the whole run. A wrong score is worse than no score here, because the
# question being asked is whether the assertions bite.
mutation_counts_reconcile() {
  local killed="$1"
  local survived="$2"
  local valid="$3"

  [ "$((killed + survived))" -eq "${valid}" ]
}
