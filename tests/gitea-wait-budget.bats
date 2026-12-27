#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export REPO_ROOT
}

@test "the Gitea wait spends real seconds, not one per unreachable probe" {
  # The budget is named in seconds. Counting iterations instead meant each
  # unreachable probe burned its curl timeouts, and a 600 budget waited close
  # to two hours before failing.
  run bash -c "
    set -euo pipefail
    source '${REPO_ROOT}/terraform/kubernetes/scripts/gitea-local-access.sh'
    gitea_wait_http_code() { sleep 1; echo 000; }
    export GITEA_HTTP_BASE=http://gitea.invalid
    start=\$SECONDS
    gitea_wait_until_reachable 3 && echo UNEXPECTED_SUCCESS
    echo \"elapsed=\$((SECONDS - start))\"
  "

  [ "${status}" -eq 0 ]
  elapsed="$(sed -n 's/^elapsed=//p' <<<"${output}")"
  [ "${elapsed}" -ge 3 ]
  [ "${elapsed}" -le 8 ]
  [[ "${output}" != *UNEXPECTED_SUCCESS* ]]
}

@test "the Gitea wait returns as soon as the API answers" {
  run bash -c "
    set -euo pipefail
    source '${REPO_ROOT}/terraform/kubernetes/scripts/gitea-local-access.sh'
    gitea_wait_http_code() { echo 200; }
    export GITEA_HTTP_BASE=http://gitea.invalid
    gitea_wait_until_reachable 30
  "

  [ "${status}" -eq 0 ]
}

# Runs wait_for_gitea on a clock that only probes and sleeps move. Each failed
# probe costs PROBE_SECONDS, and Gitea answers once READY_AT is reached.
run_wait_on_fake_clock() {
  run env READY_AT="$1" PROBE_SECONDS="$2" bash -c '
    set -euo pipefail
    source "${REPO_ROOT}/terraform/kubernetes/scripts/gitea-local-access.sh"
    GITEA_HTTP_BASE=http://gitea.invalid
    now=0
    SECONDS=0
    advance() { now=$((now + $1)); SECONDS="${now}"; }
    sleep() { advance "$1"; }
    gitea_wait_is_reachable() { ((now >= READY_AT)) || { advance "${PROBE_SECONDS}"; return 1; }; }
    fail() { echo "fail at ${now}s: $*"; exit 1; }
    wait_for_gitea
    echo "ready at ${now}s"
  '
}

@test "the Gitea wait gives up after 240 seconds however slow each probe is" {
  local probe_seconds given_up_at
  for probe_seconds in 0 2 10; do
    run_wait_on_fake_clock 99999 "${probe_seconds}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Gitea API not reachable at http://gitea.invalid after 240s"* ]] || return 1
    given_up_at="$(sed -n 's/^fail at \([0-9]*\)s:.*/\1/p' <<<"${output}")"
    # The last probe starts inside the budget, so it can end just outside it.
    [ "${given_up_at}" -ge 240 ]
    [ "${given_up_at}" -le $((240 + probe_seconds + 1)) ]
  done
}

@test "the Gitea wait still succeeds late in the budget, and says once that it is waiting" {
  run_wait_on_fake_clock 235 2
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "Waiting up to 240s for the Gitea API at http://gitea.invalid..." ]
  [[ "${lines[1]}" == "ready at "* ]] || return 1
  [ "${#lines[@]}" -eq 2 ]
}

@test "a script can ask the Gitea wait for a longer budget" {
  GITEA_WAIT_MAX_SECONDS=600 run_wait_on_fake_clock 500 2
  [ "${status}" -eq 0 ]
}

@test "every Gitea script waits through the shared elapsed-time wait" {
  local scripts="${REPO_ROOT}/terraform/kubernetes/scripts"
  local script
  for script in ensure-gitea-org promote-gitea-admin sync-gitea-policies sync-gitea-repo wait-app-image-readiness; do
    grep -qE '^ *wait_for_gitea$' "${scripts}/${script}.sh"
  done

  run grep -lE '^wait_for_gitea\(\)' "${scripts}"/*.sh
  [ "${output}" = "${scripts}/gitea-local-access.sh" ]
}
