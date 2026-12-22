#!/usr/bin/env bash
# shellcheck shell=bash

parallel_default_jobs() {
  printf '%s\n' "${PLATFORM_PARALLEL_JOBS:-4}"
}

# Run callback once per line of input_file, at most max_jobs at a time, and
# print the outputs in input order. Fails when any callback failed.
#
# Callbacks read /dev/null: they would otherwise share input_file with the loop
# and could swallow lines meant for later callbacks.
parallel_map_lines() {
  local max_jobs="$1"
  local callback="$2"
  local input_file="$3"
  local output_dir="$4"
  local line="" count=0 waited=0 overall_status=0
  local -a pids=()

  if ! [[ "${max_jobs}" =~ ^[1-9][0-9]*$ ]]; then
    printf 'parallel_map_lines: max_jobs must be a positive integer, got: %s\n' "${max_jobs}" >&2
    return 2
  fi
  mkdir -p "${output_dir}"

  while IFS= read -r line || [ -n "${line}" ]; do
    if [ "$((count - waited))" -ge "${max_jobs}" ]; then
      wait "${pids[waited]}" || overall_status=1
      waited=$((waited + 1))
    fi
    ("${callback}" "${line}") </dev/null >"${output_dir}/$((count + 1))" &
    pids[count]=$!
    count=$((count + 1))
  done <"${input_file}"

  while [ "${waited}" -lt "${count}" ]; do
    wait "${pids[waited]}" || overall_status=1
    waited=$((waited + 1))
  done

  # Not `seq 1 "${count}"`: BSD seq counts down, so an empty input would print
  # whatever an earlier run left in output_dir/1.
  for ((line = 1; line <= count; line++)); do
    cat "${output_dir}/${line}"
  done

  return "${overall_status}"
}
