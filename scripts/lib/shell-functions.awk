# One pass over a bash file that knows where code is: outside quotes, comments
# and heredoc bodies, but inside "$(...)". complexity.sh and mutation.sh both
# read their function ranges from here, so they cannot disagree.
#
#   mode=functions  name<TAB>score<TAB>start<TAB>end per outermost function
#   mode=lines      line, function and text of each line of code, comment cut off,
#                   separated by \037 because text may hold tabs
#
# The lexer is a stack of contexts, `kind[top]`:
#   (  subshell, $(...), <(...)    {  brace group     F  function body in braces
#   a  array literal               K  case ... esac   A  arithmetic
#   "  '  $'  quotes               $  ${...}          `  backquotes
# The bottom of the stack is the file itself, kind ".". Inside [[ ... ]], where
# parentheses group and words are never keywords, `test[top]` is set.
#
# Score is McCabe's: 1, plus one per if, elif, while, until, for, select, case
# arm, && and ||. Nested functions count towards the function holding them.
# "name()", "function name" and "function name()" all start a function whose body
# is a brace group or a subshell. A bare compound body ("f() if a; then b; fi"),
# which nothing here uses, is not reported.

function push(k) { kind[++top] = k; parens[top] = 0; arm[top] = 0; literal[top] = 0; fn[top] = 0; test[top] = 0 }

function pop() {
  if (fn[top]) close_function()
  if (top > 0) top--
  after_word()
}

function after_word() { command = 0; fresh = 0 }
function expect_command() { command = 1; fresh = 1; word = "" }
function branch() { if (depth > 0) score++ }

function open_function(k) {
  push(k)
  fn[top] = 1
  if (depth++ == 0) { name = pending; start = pending_line; score = 1 }
  pending = ""
}

function close_function() {
  if (--depth == 0 && mode == "functions") print name "\t" score "\t" start "\t" NR
}

function is_code(k) { return index(".({FK`", k) > 0 }

# Consume an expansion or quote that means the same in every context that
# allows it. Returns the characters consumed, 0 when there is none.
function expansion(rest,   two) {
  two = substr(rest, 1, 2)
  if (substr(rest, 1, 3) == "$((") { push("A"); return 3 }
  if (two == "$(") { push("("); expect_command(); return 2 }
  if (two == "${") { open_parameter(rest); return 2 }
  if (substr(rest, 1, 1) == "`") { return backquote() }
  if (substr(rest, 1, 1) == "\\") { after_word(); return 2 }
  return 0
}

# Inside "${x:-it's}" the apostrophe is literal; inside "${x#'a'}" it quotes.
function open_parameter(rest,   quoted) {
  quoted = (kind[top] == "\"" || (kind[top] == "$" && literal[top]))
  push("$")
  literal[top] = quoted && rest !~ /^\$\{[#!]?[A-Za-z0-9_@*]+(\[[^]]*\])?[#%\/]/
}

function backquote(   i) {
  for (i = top; i > 0 && kind[i] != "`"; i--) if (kind[i] == "(") break
  if (i > 0 && kind[i] == "`") { top = i; pop() } else { push("`"); expect_command() }
  return 1
}

function quote(rest) {
  if (substr(rest, 1, 2) == "$'") { push("$'"); return 2 }
  if (rest ~ /^["']/) { push(substr(rest, 1, 1)); return 1 }
  return 0
}

function in_single(rest) { if (substr(rest, 1, 1) == "'") pop(); return 1 }

function in_ansi(rest) {
  if (substr(rest, 1, 1) == "\\") return 2
  return in_single(rest)
}

function in_double(rest,   n) {
  if (substr(rest, 1, 1) == "\"") { pop(); return 1 }
  n = expansion(rest)
  return n ? n : 1
}

function in_parameter(rest,   n) {
  if (substr(rest, 1, 1) == "}") { pop(); return 1 }
  n = expansion(rest)
  if (!n && !(literal[top] && rest ~ /^'/)) n = quote(rest)
  return n ? n : 1
}

function in_arithmetic(rest,   n) {
  if (rest ~ /^(&&|\|\|)/) { branch(); return 2 }
  if (rest ~ /^\(/) { parens[top]++; return 1 }
  if (rest ~ /^\)/) {
    if (parens[top]-- > 0) return 1
    pop()
    return 2
  }
  n = expansion(rest)
  if (!n) n = quote(rest)
  return n ? n : 1
}

function in_code(rest,   n) {
  if (match(rest, /^[ \t]+/)) { fresh = 1; return RLENGTH }
  if (fresh && rest ~ /^#/) { cut = 1; return length(rest) }
  n = expansion(rest)
  if (!n) n = quote(rest)
  if (!n) n = redirection(rest)
  if (!n) n = operator(rest)
  if (!n) n = shell_word(rest)
  return n
}

function redirection(rest) {
  if (rest ~ /^<<</) { fresh = 1; return 3 }
  if (rest ~ /^<</) return heredoc(rest)
  if (rest ~ /^[<>]\(/) { push("("); expect_command(); return 2 }
  if (rest ~ /^([<>]&|&>)/) { fresh = 1; return 2 }
  if (rest ~ /^[<>]/) { fresh = 1; return 1 }
  return 0
}

function heredoc(rest,   n, tag) {
  match(rest, /^<<-?[ \t]*/)
  n = RLENGTH
  tag = substr(rest, n + 1)
  match(tag, /^('[^']*'|"[^"]*"|[^ \t;&|()<>]+)/)
  dash[++queued] = (rest ~ /^<<-/)
  tag = substr(tag, 1, RLENGTH)
  n += RLENGTH
  gsub(/["'\\]/, "", tag)
  tags[queued] = tag
  return n
}

function operator(rest) {
  if (rest ~ /^(&&|\|\|)/) { branch(); expect_command(); return 2 }
  if (kind[top] == "K" && rest ~ /^;[;&]/) { arm[top] = 1; expect_command(); return 2 }
  if (rest ~ /^[;&|]/) { expect_command(); return 1 }
  if (rest ~ /^\(/) return open_paren(rest)
  if (rest ~ /^\)/) return close_paren()
  if (command && rest ~ /^\{([ \t]|$)/) {
    if (pending != "") open_function("F"); else push("{")
    expect_command()
    return 1
  }
  if (command && rest ~ /^\}/ && (kind[top] == "{" || kind[top] == "F")) { pop(); return 1 }
  return 0
}

function open_paren(rest) {
  if (arm[top] || test[top]) return 1
  # "function name()": the name is already declared, so an empty pair is its
  # parameter list, not a subshell body.
  if (pending != "" && match(rest, /^\([ \t]*\)/)) { expect_command(); return RLENGTH }
  if (rest ~ /^\(\(/ && (command || word == "for")) { pending = ""; push("A"); return 2 }
  if (word ~ /^[A-Za-z_][A-Za-z0-9_:.-]*$/ && match(rest, /^\([ \t]*\)/)) { declare_function(word); return RLENGTH }
  if (pending != "") open_function("("); else push(assigning ? "a" : "(")
  expect_command()
  return 1
}

function close_paren() {
  if (test[top]) return 1
  if (arm[top]) { arm[top] = 0; branch(); expect_command() }
  else if (kind[top] == "(" || kind[top] == "a") pop()
  return 1
}

function declare_function(n) { pending = n; pending_line = NR; expect_command() }

function shell_word(rest,   w, n, first) {
  if (!match(rest, /^[^ \t;&|()<>"'`$\\]+/)) { after_word(); return 1 }
  w = substr(rest, 1, RLENGTH)
  n = RLENGTH
  assigning = (w ~ /=$/)
  first = command && fresh
  if (fresh && substr(rest, n + 1) !~ /^["'`$\\]/) keyword(w, first)
  else { word = ""; after_word() }
  return n
}

function keyword(w, first) {
  word = ""
  if (w == "[[" && first) { test[top] = 1; pending = "" }
  if (w == "]]") test[top] = 0
  if (test[top]) { after_word(); return }
  if (w == "esac" && kind[top] == "K" && first) { pop(); return }
  if (w == "in" && subject) { subject = 0; push("K"); arm[top] = 1; expect_command(); return }
  if (arm[top] || kind[top] == "a") { after_word(); return }
  if (naming) { naming = 0; declare_function(w); return }
  after_word()
  if (!first) return
  pending = ""
  if (w ~ /^(if|elif|while|until|for|select)$/) branch()
  if (w ~ /^(if|elif|while|until|then|do|else|!|time)$/) { expect_command(); return }
  subject = (w == "case")
  naming = (w == "function")
  word = w
}

function step(rest,   k) {
  k = kind[top]
  if (k == "'") return in_single(rest)
  if (k == "$'") return in_ansi(rest)
  if (k == "\"") return in_double(rest)
  if (k == "$") return in_parameter(rest)
  if (k == "A") return in_arithmetic(rest)
  return in_code(rest)
}

function heredoc_line(line) {
  if (dash[reading]) sub(/^\t+/, "", line)
  if (line == tags[reading] && ++reading > queued) { reading = 0; queued = 0 }
}

BEGIN { kind[0] = "."; expect_command() }

reading { heredoc_line($0); next }

{
  label = depth ? name : ""
  cut = 0
  if (!continued && (is_code(kind[top]) || kind[top] == "a")) expect_command()
  for (at = 1; at <= length($0) && !cut; at += used) {
    used = step(substr($0, at))
    if (label == "") label = depth ? name : pending
  }
  # A comment was cut: `at` has run past the end, so step back over it.
  text = cut ? substr($0, 1, at - used - 1) : $0
  continued = !cut && $0 ~ /(^|[^\\])(\\\\)*\\$/
  if (mode == "lines") print NR "\037" (label == "" ? "(top-level)" : label) "\037" text
  if (queued) reading = 1
}
