#!/usr/bin/env bash
# Never run: syntax that has fooled, or could fool, shell-functions.awk. Each
# name ends in the function's cyclomatic complexity, counted by hand.
# shellcheck disable=all
one_2() { a && b; }
arr_1() {
  local x=()
  x+=(if for while)
  y=(
    if
    case
  )
}
heredocs_2() {
  cat <<A <<-'B'
don't } if
A
	it's "
	B
  if a; then :; fi
}
arith_4() {
  (( x << 2 && y )) || return $((1<<3))
  for ((i = 0; i < 3; i++)); do :; done
}
cases_7() {
  case "$1" in
    (a|b) if x; then y; fi ;;
    \") echo "}" ;;
    '#'*) : ;; # don't
    *) z="$(case q in q) echo hi ;; esac)" ;;
  esac
}
subst_5() {
  v="$(
    if a && b; then echo "$(c || d)"; fi
  )"
  w=`if a; then b; fi`
}
params_2() {
  echo "${x:-it's}" "${y#'a}'}" ${#z} $# "${q:-"}"}"
  if a; then b; fi
}
subshell_2() (
  a || b
)
nested_3() {
  inner() {
    a && b
  }
  c && d
}
function kw_3 {
  { a || b; } | { c; }
  echo if for { }
  [[ $a == x* && ! $b =~ ^(if|fi)$ ]]
}
function kw_parens_3() {
  { a || b; } | { c && (d); }
}
function kw_subshell_2 () (
  a || b
)
brace_next_3()
{
  while read -r l; do :; done < <(a && b)
}
dash_2() { until a; do b; done; }
cont_2() {
  echo a \
    if for \
    && b
  echo "a
if b && c
"
}
