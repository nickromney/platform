#!/usr/bin/env bash
set -euo pipefail

# Mutation testing runner for one bash script against its mapped bats suites.
#
# For every generated mutant: swap it over the working-tree file, run the
# suite, restore immediately. INT and TERM restore and then exit; a plain EXIT
# trap restores as the shell leaves.
#
# This comment used to promise that "a killed run cannot leave a mutated script
# behind". It cannot promise that, and it no longer tries. SIGKILL runs no trap
# at all, by design and in any program, so a hard kill mid-mutant leaves the
# mutant on disk. What the traps buy is that INT and TERM stop the run instead
# of restoring one file and mutating the next -- which is what they used to do.
# If a run is killed hard, diff the target before trusting it.
#
# A mutant is killed when the suite fails or times out. Survivors are listed
# with their diff so weak assertions can be strengthened where they are weak.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Overridable so a run can be pointed at another checkout and keep its
# bookkeeping there. Left unset this resolves to the runner's own repo, which is
# what put a cross-repo run's killed.tsv and survived.tsv under this one.
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/mutation.sh"

GUARDED_TOOLS="docker podman nerdctl kind k3d kubectl helm terraform tofu terragrunt limactl colima"

usage() {
  cat <<'EOF' | sed -e "s|@SCRIPT_NAME@|${0##*/}|g" -e "s|@GUARDED_TOOLS@|${GUARDED_TOOLS}|g"
Usage: @SCRIPT_NAME@ --script PATH [--bats PATH]... [--timeout SECONDS]
                    [--max-mutants N] [--report-dir DIR] [--no-fail]

Generate bash mutants for exactly one script and run its mapped bats suites
against each mutant. Mutations are applied to the working-tree file one at a
time and restored after every run.

Mutation operators:
  LOGICAL_AND_OR    && <-> ||
  NUMERIC_COMPARE   -eq <-> -ne
  BOUNDARY_CHECK    -lt <-> -le, -gt <-> -ge
  STRING_COMPARE    == <-> !=
  BOOLEAN_LITERAL   true <-> false
  RETURN_CODE       return 0 <-> return 1
  NEGATION_DROP     standalone ! removed
  ARITH_STEP        ++ <-> --

Options:
  --script PATH     Script to mutate (required, exactly one)
  --bats PATH       Bats suite to run as the oracle; repeatable. Defaults to
                    tests/<script-stem>*.bats under the repo root
  --timeout SECONDS Per-suite timeout, a timeout counts as killed (default 60)
  --max-mutants N   Safety cap on generated mutants (default 400)
  --report-dir DIR  Work and report directory (default .run/mutation/<stem>)
  --no-fail         Exit 0 even when mutants survive
  --allow-tool NAME Let the suite reach the real NAME instead of the refusing
                    stub; repeatable. See "Sandbox" below

Sandbox:
  A mutant is the script with one guard flipped, so a suite that reaches real
  tools hands every flipped guard the operator's machine. Two rules apply:
  * The suite runs with refusing stubs first on PATH for:
      @GUARDED_TOOLS@
    A call that reaches one is refused and recorded. If the unmutated baseline
    reaches one, the run stops: stub the tool in the suite, or pass
    --allow-tool for a read-only use.
  * A script that deletes recursively or names one of those tools is mutated
    only when every oracle suite carries a "# mutation-sandbox:" comment saying
    how it keeps HOME, the workspace and external commands inside its temp dir.
  --dry-run         Generate and summarize mutants without running suites
  --execute         Run the mutation cycle
  -h, --help        Show this message
EOF
}

SCRIPT_ARG=""
REPORT_DIR_ARG=""
TIMEOUT_SECS=60
MAX_MUTANTS=400
NO_FAIL=0
declare -a BATS_ARGS=()
declare -a ALLOWED_TOOLS=()
GUARD_DIR=""
GUARD_LOG=""

TARGET=""
TARGET_REL=""
STEM=""
WORKDIR=""
BACKUP=""
SOURCE=""
SUITE_PID=""
declare -a SUITES=()

die() {
  printf '%s: %s\n' "$(shell_cli_script_name)" "$1" >&2
  exit 2
}

resolve_path() {
  local p="$1"
  if [ -f "${p}" ]; then
    printf '%s\n' "${p}"
    return 0
  fi
  if [ -f "${REPO_ROOT}/${p}" ]; then
    printf '%s\n' "${REPO_ROOT}/${p}"
    return 0
  fi
  return 1
}

discover_suites() {
  local candidate
  declare -a discovered=()
  for candidate in "${REPO_ROOT}"/tests/"${STEM}"*.bats; do
    [ -f "${candidate}" ] || continue
    discovered+=("${candidate}")
  done
  if [ "${#discovered[@]}" -eq 0 ]; then
    return 1
  fi
  SUITES=("${discovered[@]}")
}

resolve_inputs() {
  [ -n "${SCRIPT_ARG}" ] || die "--script is required (exactly one)"
  TARGET="$(resolve_path "${SCRIPT_ARG}")" || die "no such script: ${SCRIPT_ARG}"
  TARGET_REL="${TARGET#"${REPO_ROOT}/"}"
  STEM="$(basename "${TARGET}")"
  STEM="${STEM%.sh}"

  if [ "${#BATS_ARGS[@]}" -eq 0 ]; then
    discover_suites || die "no tests/${STEM}*.bats match; pass --bats explicitly"
  else
    local suite
    declare -a resolved=()
    for suite in "${BATS_ARGS[@]}"; do
      resolve_path "${suite}" >/dev/null || die "no such bats file: ${suite}"
      resolved+=("$(resolve_path "${suite}")")
    done
    SUITES=("${resolved[@]}")
  fi

  WORKDIR="${REPORT_DIR_ARG:-${REPO_ROOT}/.run/mutation/${STEM}}"
  BACKUP="${WORKDIR}/orig.sh"
  SOURCE="${WORKDIR}/source.sh"
}

# A script that can delete trees or drive a container runtime, a cluster or
# Terraform is only mutated against suites that declare their sandbox. The
# marker is a claim a reviewer can check, not a mechanism; the stubs below are
# the mechanism for the tools, and nothing here can fence a bare `rm -rf`.
target_is_destructive() {
  local tools="${GUARDED_TOOLS// /|}"
  # Command position only: `kind` and `helm` are also ordinary variable names.
  local lead='(^|[;|&(]|(^|[^[:alnum:]_])(then|do|else|if|while|until|exec|sudo|command)[[:space:]])[[:space:]]*'
  grep -Eq "${lead}(rm[[:space:]]+-[[:alpha:]]*[rR]|(${tools})[[:space:]]+[^=[:space:]])" "${TARGET}"
}

require_sandbox_markers() {
  local suite missing=""
  target_is_destructive || return 0
  for suite in "${SUITES[@]}"; do
    grep -q '^# mutation-sandbox:' "${suite}" || missing="${missing} ${suite#"${REPO_ROOT}/"}"
  done
  [ -z "${missing}" ] || die "${TARGET_REL} deletes recursively or calls a container, cluster or Terraform tool, and these suites do not declare a sandbox:${missing}. Make each one keep HOME, the workspace and every external command inside BATS_TEST_TMPDIR, then say how in a '# mutation-sandbox:' comment."
}

tool_is_allowed() {
  local tool="$1" allowed
  for allowed in ${ALLOWED_TOOLS[@]+"${ALLOWED_TOOLS[@]}"}; do
    [ "${allowed}" != "${tool}" ] || return 0
  done
  return 1
}

install_guard() {
  local tool
  GUARD_DIR="${WORKDIR}/guard-bin"
  GUARD_LOG="${WORKDIR}/guard-calls.log"
  mkdir -p "${GUARD_DIR}"
  : >"${GUARD_LOG}"
  for tool in ${GUARDED_TOOLS}; do
    tool_is_allowed "${tool}" && continue
    {
      printf '#!/bin/sh\n'
      printf 'printf "%%s\\n" "%s $*" >>"%s"\n' "${tool}" "${GUARD_LOG}"
      printf 'echo "mutation-test: refused real %s $*" >&2\n' "${tool}"
      printf 'exit 97\n'
    } >"${GUARD_DIR}/${tool}"
    chmod +x "${GUARD_DIR}/${tool}"
  done
}

suite_label() {
  local suite
  local out=""
  for suite in "${SUITES[@]}"; do
    out="${out}${out:+ }${suite#"${REPO_ROOT}/"}"
  done
  printf '%s\n' "${out}"
}

count_rows() {
  wc -l <"$1" | tr -d ' '
}

write_mutant() {
  local mutant_id="$1" func="$2" lineno="$3" op="$4"

  printf '%s\n' "${mutated}" >"${WORKDIR}/mutants/${mutant_id}.line"
  awk -v ln="${lineno}" -v replacement="${WORKDIR}/mutants/${mutant_id}.line" \
    'NR == ln { getline < replacement } { print }' \
    "${SOURCE}" >"${WORKDIR}/mutants/${mutant_id}.sh" ||
    die "failed to write mutant ${mutant_id}"
  printf '%s\t%s\t%s\t%s\n' "${mutant_id}" "${func}" "${lineno}" "${op}" >>"${WORKDIR}/manifest.tsv"
}

generate_mutants() {
  mkdir -p "${WORKDIR}/mutants"
  cp "${TARGET}" "${BACKUP}"
  cp "${BACKUP}" "${SOURCE}"

  : >"${WORKDIR}/seen.tsv"
  : >"${WORKDIR}/manifest.tsv"
  mutation_list_functions "${SOURCE}" >"${WORKDIR}/functions.tsv"

  local id=0 lineno="" func="" line="" op="" mutated=""
  while IFS=$'\037' read -r lineno func line; do
    while IFS=$'\t' read -r op mutated; do
      if grep -Fqx -- "${func}"$'\t'"${mutated}" "${WORKDIR}/seen.tsv"; then
        continue
      fi
      if [ "${id}" -ge "${MAX_MUTANTS}" ]; then
        printf '%s: mutant cap %s reached; raise --max-mutants to cover the rest\n' \
          "$(shell_cli_script_name)" "${MAX_MUTANTS}" >&2
        break 2
      fi
      id=$((id + 1))
      write_mutant "$(printf '%04d' "${id}")" "${func}" "${lineno}" "${op}"
      printf '%s\t%s\n' "${func}" "${mutated}" >>"${WORKDIR}/seen.tsv"
    done < <(mutation_generate_line_mutants "${line}")
  done < <(mutation_code_lines "${SOURCE}")

  printf '%s\n' "${id}"
}

filter_invalid_mutants() {
  : >"${WORKDIR}/valid_ids.txt"
  : >"${WORKDIR}/invalid.tsv"
  local id func lineno op
  while IFS=$'\t' read -r id func lineno op; do
    [ -n "${id}" ] || continue
    if bash -n "${WORKDIR}/mutants/${id}.sh" 2>/dev/null; then
      printf '%s\n' "${id}" >>"${WORKDIR}/valid_ids.txt"
    else
      printf '%s\t%s\n' "${func}" "${id}" >>"${WORKDIR}/invalid.tsv"
    fi
  done <"${WORKDIR}/manifest.tsv"
}

count_for() {
  local func="$1"
  local file="$2"
  awk -F'\t' -v f="${func}" '$1 == f' "${file}" 2>/dev/null | wc -l | tr -d ' '
}

restore_target() {
  if [ -f "${BACKUP:-}" ] && [ -f "${TARGET:-}" ] && ! cmp -s "${TARGET}" "${BACKUP}"; then
    cp "${BACKUP}" "${TARGET}"
    printf '%s: restored %s\n' "$(shell_cli_script_name)" "${TARGET_REL}" >&2
  fi
}

# Restoring is not aborting, and the mutation loop needs both.
#
# restore_target returns, so a trap that only calls it hands control straight
# back to the `while read id` loop, which copies the next mutant over the target
# and carries on. Signalling a run therefore did nothing at all: measured on this
# repo, SIGTERM after four mutants was followed by seven more and the run went to
# completion. Whatever kills it for real then lands with a mutant on disk --
# TERM followed by KILL three seconds later, which is what a supervisor or a tool
# timeout does, left `[[ -n "${raw}" ]] || return 1` flipped to `&& return 1` in
# scripts/lib/host-port-listeners.sh.
#
# So INT and TERM restore and then exit; EXIT stays a plain restore hook, since
# by then the shell is already leaving. 130 is the conventional SIGINT status.
on_interrupt() {
  trap '' INT TERM
  if [ -n "${SUITE_PID}" ]; then
    kill -KILL "-${SUITE_PID}" 2>/dev/null || kill -KILL "${SUITE_PID}" 2>/dev/null || true
    wait "${SUITE_PID}" 2>/dev/null || true
    SUITE_PID=""
  fi
  restore_target
  exit 130
}

# Wait for the supervisor to write a file. Fails if it exits first.
await_suite_file() {
  while [ ! -f "$1" ]; do
    kill -0 "${SUITE_PID}" 2>/dev/null || return 1
    sleep 0.05
  done
}

# Reap the supervisor and return its status, after killing the process group
# when one is given. Signals stay deferred, through run_suite's `interrupted`,
# until SUITE_PID is cleared: on_interrupt must never signal a reaped PID.
reap_suite() {
  local status=0
  trap 'interrupted=1' INT TERM
  [ -z "${1:-}" ] || kill -KILL "$1" 2>/dev/null || true
  wait "${SUITE_PID}" 2>/dev/null || status=$?
  SUITE_PID=""
  trap on_interrupt INT TERM
  if [ "${interrupted}" -ne 0 ]; then on_interrupt; fi
  return "${status}"
}

run_suite() {
  local ready="${WORKDIR}/suite-ready" result="${WORKDIR}/suite-result" rc=0 interrupted=0
  rm -f "${ready}" "${result}" "${result}.tmp"
  # Defer interruption until the just-launched supervisor PID is recorded.
  trap 'interrupted=1' INT TERM
  # Do not launch the suite until the new session is visible to the parent.
  # A signal before that handshake can only kill the supervisor, not an orphan.
  PATH="${GUARD_DIR}:${PATH}" perl -MPOSIX=setsid,WNOHANG -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC,sleep -e '
    setsid() or die "setsid: $!";
    my ($ready_path, $result_path, $timeout) = splice @ARGV, 0, 3;
    my $go = 0;
    $SIG{USR1} = sub { $go = 1 };
    open my $ready, ">", $ready_path or die "ready: $!";
    close $ready or die "ready: $!";
    while (!$go) { select undef, undef, undef, 0.05 }
    my $child = fork(); defined($child) or die "fork: $!";
    if (!$child) { $SIG{USR1} = "DEFAULT"; exec @ARGV or die "exec: $!" }
    my $deadline = clock_gettime(CLOCK_MONOTONIC) + $timeout;
    my $code;
    while (1) {
      my $done = waitpid($child, WNOHANG);
      if ($done == $child) {
        my $status = $?;
        $code = ($status & 127) ? 128 + ($status & 127) : $status >> 8;
        last;
      }
      die "waitpid: $!" if $done < 0;
      if (clock_gettime(CLOCK_MONOTONIC) >= $deadline) { $code = 124; last }
      sleep 0.05;
    }
    open my $result, ">", "$result_path.tmp" or die "result: $!";
    print $result "$code\n"; close $result or die "result: $!";
    rename "$result_path.tmp", $result_path or die "result: $!";
    while (1) { sleep 60 }
  ' "${ready}" "${result}" "${TIMEOUT_SECS}" bats ${SUITES[@]+"${SUITES[@]}"} \
    >"${WORKDIR}/run.log" 2>&1 &
  SUITE_PID=$!
  trap on_interrupt INT TERM
  if [ "${interrupted}" -ne 0 ]; then on_interrupt; fi
  if await_suite_file "${ready}" && kill -USR1 "${SUITE_PID}" && await_suite_file "${result}"; then
    IFS= read -r rc <"${result}"
    reap_suite "-${SUITE_PID}" || true
  else
    # The supervisor died before it could report, which is never a pass.
    reap_suite || rc=$?
    [ "${rc}" -ne 0 ] || rc=1
  fi
  return "${rc}"
}

preview_plan() {
  if [ -z "${SCRIPT_ARG}" ]; then
    shell_cli_print_dry_run_summary \
      "would plan bash mutants for one script against its mapped bats suites; pass --script PATH"
    return 0
  fi
  resolve_inputs
  rm -rf "${WORKDIR}"
  local total
  total="$(generate_mutants)"
  filter_invalid_mutants
  local valid
  valid="$(wc -l <"${WORKDIR}/valid_ids.txt" | tr -d ' ')"
  local invalid
  invalid="$(wc -l <"${WORKDIR}/invalid.tsv" | tr -d ' ')"

  printf 'Mutation plan for %s\n' "${TARGET_REL}"
  printf '  suites:   %s\n' "$(suite_label)"
  printf '  workdir:  %s\n' "${WORKDIR#"${REPO_ROOT}/"}"
  printf 'INFO dry-run: %s mutants total, %s valid, %s invalid (syntax); re-run with --execute to kill them\n' \
    "${total}" "${valid}" "${invalid}"
}

report_survivors() {
  local id func before after
  local rline="" rop=""
  while IFS=$'\t' read -r func id; do
    [ -n "${id}" ] || continue
    IFS=$'\t' read -r _ _ rline rop \
      < <(awk -F'\t' -v i="${id}" '$1 == i' "${WORKDIR}/manifest.tsv")
    before="$(sed -n "${rline}p" "${BACKUP}")"
    after="$(cat "${WORKDIR}/mutants/${id}.line")"
    printf '  SURVIVED %-16s %s:%s\n' "${rop}" "${TARGET_REL}" "${rline}"
    printf '    - %s\n' "${before}"
    printf '    + %s\n' "${after}"
  done <"${WORKDIR}/survived.tsv"
}

write_report() {
  local out="$1"
  local total_killed total_survived total_invalid
  total_killed="$(wc -l <"${WORKDIR}/killed.tsv" | tr -d ' ')"
  total_survived="$(wc -l <"${WORKDIR}/survived.tsv" | tr -d ' ')"
  total_invalid="$(wc -l <"${WORKDIR}/invalid.tsv" | tr -d ' ')"

  {
    printf '# Mutation report: %s\n\n' "${TARGET_REL}"
    printf 'Suites: %s\n\n' "$(suite_label)"
    printf '| Function | Killed | Survived | Invalid | Score |\n'
    printf '|---|---|---|---|---|\n'

    local func k s i score
    while IFS=$'\t' read -r func _start _end; do
      [ -n "${func}" ] || continue
      k="$(count_for "${func}" "${WORKDIR}/killed.tsv")"
      s="$(count_for "${func}" "${WORKDIR}/survived.tsv")"
      i="$(count_for "${func}" "${WORKDIR}/invalid.tsv")"
      if [ "$((k + s))" -eq 0 ]; then
        score="n/a"
      else
        score="$(awk -v k="${k}" -v s="${s}" 'BEGIN{printf "%d%%", (k * 100) / (k + s)}')"
      fi
      printf '| %s | %s | %s | %s | %s |\n' "${func}" "${k}" "${s}" "${i}" "${score}"
    done <"${WORKDIR}/functions.tsv"

    k="$(count_for "(top-level)" "${WORKDIR}/killed.tsv")"
    s="$(count_for "(top-level)" "${WORKDIR}/survived.tsv")"
    i="$(count_for "(top-level)" "${WORKDIR}/invalid.tsv")"
    if [ "$((k + s))" -gt 0 ]; then
      score="$(awk -v k="${k}" -v s="${s}" 'BEGIN{printf "%d%%", (k * 100) / (k + s)}')"
      printf '| (top-level) | %s | %s | %s | %s |\n' "${k}" "${s}" "${i}" "${score}"
    fi

    if [ "$((total_killed + total_survived))" -eq 0 ]; then
      score="n/a"
    else
      score="$(awk -v k="${total_killed}" -v s="${total_survived}" \
        'BEGIN{printf "%d%%", (k * 100) / (k + s)}')"
    fi
    printf '\nOverall: %s killed, %s survived, %s invalid; mutation score %s.\n' \
      "${total_killed}" "${total_survived}" "${total_invalid}" "${score}"
    printf 'Timeouts count as killed. Syntax-invalid mutants are excluded from the score.\n'
  } >"${out}"
}

fail_baseline() {
  restore_target
  sed 's/^/  refused: /' "${GUARD_LOG}" >&2
  die "$1"
}

check_baseline() {
  printf 'Baseline suite run...\n'
  if ! run_suite; then
    sed -n '1,40p' "${WORKDIR}/run.log" >&2
    fail_baseline "baseline suite fails on unmutated ${TARGET_REL}; fix tests before mutating"
  fi
  [ ! -s "${GUARD_LOG}" ] ||
    fail_baseline "the suite reaches real tools on unmutated ${TARGET_REL}, so every mutant would too. Stub them in the suite, or pass --allow-tool NAME for a read-only use."
}

run_mutant() {
  local id="$1" rc=0 func="" outcome="killed" note=""

  cp "${WORKDIR}/mutants/${id}.sh" "${TARGET}"
  run_suite || rc=$?
  cp "${BACKUP}" "${TARGET}"

  case "${rc}" in
    0) outcome="survived" ;;
    124) note=" (timeout)" ;;
  esac
  func="$(awk -F'\t' -v i="${id}" '$1 == i {print $2}' "${WORKDIR}/manifest.tsv")"
  printf '%s\t%s\n' "${func}" "${id}" >>"${WORKDIR}/${outcome}.tsv"
  printf '  %s %s%s\n' "${id}" "${outcome/survived/SURVIVED}" "${note}"
}

# Every valid mutant must have been recorded exactly once, as killed or as
# survived. Without this the score is computed from whatever the two files
# happen to hold and is printed with no indication that anything is missing:
# a real run reported "72 valid mutants, 16 killed, 6 survived" -- 22
# accounted for, 50 silently dropped -- and a score derived from the 22 as
# though it were the whole run. A wrong score is worse than no score here,
# because the entire question being asked is whether the assertions bite.
#
# Concurrent runs sharing a report directory are one way to get here:
# killed.tsv and survived.tsv are truncated at the start of the loop, so a
# second run resets the first one's bookkeeping underneath it. That needs the
# same --report-dir, which for the default means the same script stem, since
# the default is .run/mutation/<stem>. Cross-repo runs collide most easily,
# because REPO_ROOT decides whose .run/ is used.
require_reconciled_counts() {
  local killed="$1" survived="$2" valid="$3"
  mutation_counts_reconcile "${killed}" "${survived}" "${valid}" ||
    die "bookkeeping does not reconcile: ${valid} valid mutant(s) but $((killed + survived)) recorded (${killed} killed, ${survived} survived) in ${WORKDIR}. Refusing to report a score from partial results; a concurrent run sharing this report directory is the usual cause."
}

report_run() {
  local elapsed="$1" valid="$2" killed="$3" survived="$4"
  local report="${WORKDIR}/report.md"

  write_report "${report}"
  printf '\nDone in %ss: %s valid mutants, %s killed, %s survived.\n' \
    "${elapsed}" "${valid}" "${killed}" "${survived}"
  report_survivors
  if [ -s "${GUARD_LOG}" ]; then
    printf 'Refused %s call(s) to real tools made by mutants; see %s\n' \
      "$(count_rows "${GUARD_LOG}")" "${GUARD_LOG#"${REPO_ROOT}/"}"
  fi
  printf 'Report: %s\n' "${report#"${REPO_ROOT}/"}"
}

execute_run() {
  resolve_inputs
  require_sandbox_markers
  rm -rf "${WORKDIR}"
  mkdir -p "${WORKDIR}"
  install_guard

  generate_mutants >/dev/null
  filter_invalid_mutants
  local valid killed survived started id
  valid="$(count_rows "${WORKDIR}/valid_ids.txt")"
  if [ "${valid}" -eq 0 ]; then
    printf 'No valid mutants generated for %s; nothing to test.\n' "${TARGET_REL}"
    return 0
  fi

  trap restore_target EXIT
  trap on_interrupt INT TERM
  check_baseline

  : >"${WORKDIR}/killed.tsv"
  : >"${WORKDIR}/survived.tsv"
  started="$(date +%s)"
  while IFS= read -r id; do
    run_mutant "${id}"
  done <"${WORKDIR}/valid_ids.txt"
  trap - EXIT INT TERM

  if ! cmp -s "${TARGET}" "${BACKUP}"; then
    restore_target
    die "target did not match backup after run; restored original"
  fi

  killed="$(count_rows "${WORKDIR}/killed.tsv")"
  survived="$(count_rows "${WORKDIR}/survived.tsv")"
  require_reconciled_counts "${killed}" "${survived}" "${valid}"
  report_run "$(($(date +%s) - started))" "${valid}" "${killed}" "${survived}"

  [ "${survived}" -eq 0 ] || [ "${NO_FAIL}" -eq 1 ] || exit 1
}

is_positive_int() {
  [[ "${1}" =~ ^[1-9][0-9]*$ ]]
}

set_option() {
  case "$1" in
    --script) SCRIPT_ARG="$2" ;;
    --bats) BATS_ARGS+=("$2") ;;
    --report-dir) REPORT_DIR_ARG="$2" ;;
    --allow-tool) ALLOWED_TOOLS+=("$2") ;;
    --timeout)
      is_positive_int "$2" || die "--timeout wants a positive integer, got: $2"
      TIMEOUT_SECS="$2"
      ;;
    --max-mutants)
      is_positive_int "$2" || die "--max-mutants wants a positive integer, got: $2"
      [ "$2" -le 9999 ] || die "--max-mutants caps at 9999"
      MAX_MUTANTS="$2"
      ;;
  esac
}

parse_args() {
  while [ $# -gt 0 ]; do
    if shell_cli_handle_standard_flag usage "$1"; then
      shift
      continue
    fi
    case "$1" in
      --script|--bats|--timeout|--max-mutants|--report-dir|--allow-tool)
        [ $# -ge 2 ] || { shell_cli_missing_value "$(shell_cli_script_name)" "$1" >&2; exit 1; }
        set_option "$1" "$2"
        shift
        ;;
      --no-fail) NO_FAIL=1 ;;
      --) ;;
      -*)
        shell_cli_unknown_flag "$(shell_cli_script_name)" "$1"
        exit 1
        ;;
      *)
        shell_cli_unexpected_arg "$(shell_cli_script_name)" "$1"
        exit 1
        ;;
    esac
    shift
  done
}

main() {
  shell_cli_init_standard_flags
  parse_args "$@"
  shell_cli_maybe_execute_or_preview usage preview_plan
  execute_run
}

main "$@"
