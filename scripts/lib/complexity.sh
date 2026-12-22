#!/usr/bin/env bash
# shellcheck shell=bash
#
# Cyclomatic complexity for bash functions.
#
# McCabe's measure counts the linearly independent paths through a function:
# one for the straight line, plus one for every point the flow can branch. The
# number is a review prompt, not a verdict -- a function scoring 14 is telling
# you it holds fourteen paths a reader has to keep straight, and that a name is
# probably hiding in there.
#
# The counting lives in shell-functions.awk, which mutation.sh reads its
# function ranges from too, so the two tools cannot disagree about where a
# function ends. tests/shell-functions.bats checks that file against bash.

_COMPLEXITY_LEXER="${BASH_SOURCE[0]%/*}/shell-functions.awk"

# Print `name<TAB>score<TAB>start<TAB>end` for every outermost function in a
# file, in source order.
complexity_report_file() {
  awk -v mode=functions -f "${_COMPLEXITY_LEXER}" "$1"
}
