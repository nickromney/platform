#!/usr/bin/env bats
#
# Agent-facing text (AGENTS.md and skills/**) is loaded into every agent's
# context, and prose cannot fail a build. Before this file, AGENTS.md said the
# gate runs "the same 156 files" (it runs 186), that the full hook takes "~12
# minutes" (it takes ~200s), and that nothing runs `go test` (tests/go-tests.bats
# had for months). Every one of those was a claim about code, written as prose,
# that rotted silently.
#
# The rules here turn the checkable part of that text into assertions:
#
#   * every `make ...` command quoted in agent text is a goal its Makefile
#     accepts, so a renamed or deleted target fails the gate instead of
#     sending the next agent to a dead command
#   * every repository path quoted in agent text exists
#   * no tracked markdown carries a user-specific home path (the rule
#     skills/use-platform used to state in prose, while a digest broke it)
#   * Terraform under terraform/kubernetes reaches files through
#     local.stack_dir, never path.module, because Terragrunt runs the module
#     from a cache copy (also previously prose in skills/use-platform)

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

agent_text_files() {
  (cd "${REPO_ROOT}" && git ls-files --cached --others --exclude-standard -- AGENTS.md 'skills/*.md' 'skills/**/*.md')
}

# Inline `code` spans and fenced code lines from one markdown file, one per line.
code_spans() {
  awk '
    /^[[:space:]]*```/ { fenced = !fenced; next }
    fenced { print; next }
    {
      line = $0
      while (match(line, /`[^`]+`/)) {
        print substr(line, RSTART + 1, RLENGTH - 2)
        line = substr(line, RSTART + RLENGTH)
      }
    }
  ' "$1"
}

# "dir|goal goal ..." for every make invocation in a file's code spans.
# Variables (X=1), placeholders (<name>) and shell syntax are dropped.
make_invocations() {
  code_spans "$1" |
    grep -oE '(^|[[:space:];&(])make( +-C +[^ `;&|)]+)?( +[A-Za-z0-9_.=/<>-]+)*' |
    awk '
      {
        dir = "."; goals = ""; skip = 0
        n = split($0, tok, /[[:space:]]+/)
        for (i = 1; i <= n; i++) {
          t = tok[i]
          if (t == "" || t == "make") continue
          if (t == "-C") { dir = tok[++i]; continue }
          if (t ~ /[<>]/ || t ~ /\.\.\./) { skip = 1; break }
          if (t ~ /=/ || t ~ /^-/) continue
          goals = goals " " t
        }
        if (!skip && dir !~ /[<>$]/) print dir "|" substr(goals, 2)
      }
    ' | sort -u
}

# Succeeds when DIR's Makefile accepts GOALS. Makefiles that set
# MAKE_KNOWN_GOALS reject unknown goals at parse time (mk/common.mk), so a
# probe target with MAKECMDGOALS overridden checks that without running any
# recipe or the Makefile's $(shell) calls. Others fall back to make -n.
goals_accepted() {
  local dir="$1" goals="$2" probe out known

  probe="${BATS_TEST_TMPDIR}/agent-text-probe.mk"
  printf '__agent_text_probe: ; @:\n__agent_text_known: ; @echo $(MAKE_KNOWN_GOALS)\n' >"${probe}"

  known="$(cd "${REPO_ROOT}" && make -s -C "${dir}" -f Makefile -f "${probe}" __agent_text_known MAKECMDGOALS= 2>/dev/null || true)"
  if [ -n "${known}" ]; then
    out="$(cd "${REPO_ROOT}" && make -s -C "${dir}" -f Makefile -f "${probe}" __agent_text_probe MAKECMDGOALS="${goals}" 2>&1)" && return 0
  else
    # shellcheck disable=SC2086 # goals is a word list on purpose
    out="$(cd "${REPO_ROOT}" && make -n -C "${dir}" ${goals} 2>&1 >/dev/null)" && return 0
    printf '%s\n' "${out}" | grep -qE 'No rule to make target' || return 0
  fi
  printf '%s\n' "${out}" | grep -E 'Unknown make goal|No rule' | head -n 1
  return 1
}

@test "every make command quoted in agent text is an accepted goal" {
  local file line dir goals out bad=""

  while IFS= read -r file; do
    while IFS= read -r line; do
      [ -n "${line}" ] || continue
      dir="${line%%|*}"
      goals="${line#*|}"
      # A make -C path is relative to the repo root in every agent doc.
      if [ ! -f "${REPO_ROOT}/${dir}/Makefile" ]; then
        bad="${bad}${file}: make -C ${dir}: no Makefile"$'\n'
        continue
      fi
      if ! out="$(goals_accepted "${dir}" "${goals}")"; then
        bad="${bad}${file}: make -C ${dir} ${goals}: ${out}"$'\n'
      fi
    done < <(make_invocations "${REPO_ROOT}/${file}")
  done < <(agent_text_files)

  if [ -n "${bad}" ]; then
    printf 'agent text names make commands that do not exist:\n%s' "${bad}" >&2
  fi
  [ -z "${bad}" ]
}

@test "the make extractor finds the commands it is meant to guard" {
  # Guards the guard: an extractor that matched nothing would pass above.
  run make_invocations "${REPO_ROOT}/AGENTS.md"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *".|lint"* ]]
  [[ "${output}" == *".|test-ci"* ]]
}

# Missing repository paths quoted in one markdown file, one per line.
missing_quoted_paths() {
  local file="$1" span first doc_dir top

  top="$(cd "${REPO_ROOT}" && git ls-files --cached --others --exclude-standard | cut -d/ -f1 | sort -u)"
  doc_dir="$(dirname "${file}")"
  while IFS= read -r span; do
    span="${span%/}"
    first="${span%%/*}"
    # Only spans rooted in something real are path claims; namespace/secret
    # names and in-cluster repo paths share the a/b shape but are not files.
    if ! printf '%s\n' "${top}" | grep -qxF "${first}" && [ ! -e "${doc_dir}/${first}" ]; then
      continue
    fi
    # Build outputs and run state are claims about what a command writes.
    if git -C "${REPO_ROOT}" check-ignore "${span}" "${span}/" >/dev/null 2>&1; then
      continue
    fi
    if [ ! -e "${REPO_ROOT}/${span}" ] && [ ! -e "${doc_dir}/${span}" ]; then
      printf '%s\n' "${span}"
    fi
  done < <(code_spans "${file}" |
    grep -oE '^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+/?$' |
    grep -vE '^\.run/' | sort -u)
}

@test "every repository path quoted in agent text exists" {
  local file missing bad=""

  while IFS= read -r file; do
    missing="$(missing_quoted_paths "${REPO_ROOT}/${file}")"
    if [ -n "${missing}" ]; then
      bad="${bad}$(printf '%s\n' "${missing}" | sed "s#^#${file}: #")"$'\n'
    fi
  done < <(agent_text_files)

  if [ -n "${bad}" ]; then
    printf 'agent text quotes paths that do not exist:\n%s' "${bad}" >&2
  fi
  [ -z "${bad}" ]
}

@test "the path extractor reports a missing path and passes real and non-path spans" {
  # Guards the guard without depending on how much text the docs carry.
  local doc="${BATS_TEST_TMPDIR}/fixture.md"

  printf '%s\n' 'Real: `scripts/lint-gofmt.sh`. Gone: `scripts/no-such-script.sh`.' \
    'Not a path: `review/gitea-registry-creds`. Ignored: `tools/platform-tui/bin/`.' \
    '```' 'tests/also-not-there.bats' '```' >"${doc}"
  run missing_quoted_paths "${doc}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'scripts/no-such-script.sh\ntests/also-not-there.bats' ]
}

@test "tracked markdown carries no user-specific home paths" {
  run bash -c "cd '${REPO_ROOT}' && git grep -nE '/(Users|home)/[A-Za-z][A-Za-z0-9._-]*/' -- '*.md' '*.mdx' ':!tests/artifacts/**' | grep -vE '/home/(vscode|runner|linuxbrew)/'"
  if [ "${status}" -eq 0 ]; then
    printf 'write repo-relative paths or /Users/<name>/ instead:\n%s\n' "${output}" >&2
  fi
  [ "${status}" -ne 0 ]
}

@test "terraform/kubernetes reaches files through local.stack_dir, not path.module" {
  # Terragrunt runs this module from .terragrunt-cache, where path.module is
  # the cache copy. local.stack_dir is the absolute checkout path exported by
  # the kind Makefile; locals.tf is the one place allowed to fall back.
  run bash -c "cd '${REPO_ROOT}' && git grep -n 'path\.module' -- 'terraform/kubernetes/*.tf' 'terraform/kubernetes/**/*.tf' ':!terraform/kubernetes/locals.tf'"
  if [ "${status}" -eq 0 ]; then
    printf 'use local.stack_dir instead of path.module:\n%s\n' "${output}" >&2
  fi
  [ "${status}" -ne 0 ]
}
