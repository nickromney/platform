#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export PARALLEL_LIB="${REPO_ROOT}/scripts/lib/parallel.sh"
}

@test "parallel_map_lines preserves input order" {
  run bash -lc "source '${PARALLEL_LIB}'; callback() { sleep 1; printf 'processed:%s\n' \"\$1\"; }; input='${BATS_TEST_TMPDIR}/items.txt'; out='${BATS_TEST_TMPDIR}/out'; printf 'a\nb\nc\n' >\"\${input}\"; parallel_map_lines 2 callback \"\${input}\" \"\${out}\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'processed:a\nprocessed:b\nprocessed:c')" ]
}

@test "parallel_map_lines uses bounded concurrency" {
  # 2s per item, so the landmarks are 2s apart rather than 1s: 3 items at
  # concurrency 2 means unbounded finishes near 2s, bounded near 4s and serial
  # near 6s. See tests/check-provider-version.bats for the same reasoning.
  run bash -lc "source '${PARALLEL_LIB}'; callback() { sleep 2; printf 'done:%s\n' \"\$1\"; }; input='${BATS_TEST_TMPDIR}/items.txt'; out='${BATS_TEST_TMPDIR}/out'; printf '1\n2\n3\n' >\"\${input}\"; start=\$(date +%s); parallel_map_lines 2 callback \"\${input}\" \"\${out}\" >/dev/null; elapsed=\$(( \$(date +%s) - start )); printf 'elapsed=%s\n' \"\${elapsed}\""

  [ "${status}" -eq 0 ]
  # Integer comparison: the old `elapsed=1|elapsed=2` regex was unanchored and
  # matched elapsed=10 as well.
  elapsed="$(printf '%s\n' "${output}" | sed -n 's/^elapsed=//p')"
  [ -n "${elapsed}" ]
  [ "${elapsed}" -ge 4 ]
  [ "${elapsed}" -lt 6 ]
}

@test "parallel_map_lines processes a final line with no trailing newline" {
  # Kills LOGICAL_AND_OR at parallel.sh:51: ANDing read's EOF status with the
  # residue check drops an unterminated last line instead of processing it.
  run bash -lc "source '${PARALLEL_LIB}'; callback() { printf 'processed:%s\n' \"\$1\"; }; input='${BATS_TEST_TMPDIR}/items.txt'; out='${BATS_TEST_TMPDIR}/out'; printf 'a\nb' >\"\${input}\"; parallel_map_lines 2 callback \"\${input}\" \"\${out}\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'processed:a\nprocessed:b')" ]
}

@test "parallel_map_lines prints nothing for empty input, whatever output_dir holds" {
  # BSD seq counts down, so `seq 1 0` gave 1 and 0 and an old output_dir/1 was
  # printed as though this run had produced it.
  mkdir -p "${BATS_TEST_TMPDIR}/out"
  echo STALE >"${BATS_TEST_TMPDIR}/out/1"
  : >"${BATS_TEST_TMPDIR}/empty"
  run bash -c "source '${PARALLEL_LIB}'; parallel_map_lines 2 echo '${BATS_TEST_TMPDIR}/empty' '${BATS_TEST_TMPDIR}/out'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "" ]
}

@test "parallel_map_lines callbacks cannot swallow each other's input" {
  printf 'a\nb\nc\n' >"${BATS_TEST_TMPDIR}/items"
  run bash -c "source '${PARALLEL_LIB}'; cb() { printf '[%s]' \"\$1\"; cat; }; parallel_map_lines 1 cb '${BATS_TEST_TMPDIR}/items' '${BATS_TEST_TMPDIR}/out'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "[a][b][c]" ]
}

@test "parallel_map_lines rejects a job limit that is not a positive integer" {
  printf 'a\n' >"${BATS_TEST_TMPDIR}/items"
  local jobs
  for jobs in 0 -1 x ''; do
    run bash -c "source '${PARALLEL_LIB}'; parallel_map_lines \"\$1\" echo '${BATS_TEST_TMPDIR}/items' '${BATS_TEST_TMPDIR}/out'" _ "${jobs}"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"must be a positive integer"* ]]
  done
}

@test "parallel_map_lines fails when any callback fails, early or late" {
  printf 'a\nb\nc\n' >"${BATS_TEST_TMPDIR}/items"
  local bad
  for bad in a b c; do
    run bash -c "source '${PARALLEL_LIB}'; cb() { echo \"\$1\"; [ \"\$1\" != ${bad} ]; }; parallel_map_lines 2 cb '${BATS_TEST_TMPDIR}/items' '${BATS_TEST_TMPDIR}/out'"
    [ "${status}" -eq 1 ]
    [ "${output}" = $'a\nb\nc' ]
  done
}
