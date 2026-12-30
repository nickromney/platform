#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/guard-lower-stage.sh"
  export RECORD="${BATS_TEST_TMPDIR}/run/applied-stage"
  export FACTS="${BATS_TEST_TMPDIR}/run/operator-facts.json" STATE="${BATS_TEST_TMPDIR}/terraform.tfstate"
  mkdir -p "${BATS_TEST_TMPDIR}/run"
  # Something is applied, unless a test says otherwise.
  echo '{"resources":[{"type":"helm_release"}]}' >"${STATE}"
}

guard() {
  local action="$1" stage="$2"
  shift 2
  run env "$@" "${SCRIPT}" --execute --action "${action}" --record-file "${RECORD}" --facts-file "${FACTS}" \
    --state-file "${STATE}" --stage "${stage}" --auto-approve 1 </dev/null
}

# stage_facts VARIANT STAGE: what operator-facts.json says after that stage.
stage_facts() {
  local key tfvars=("${REPO_ROOT}/kubernetes/$1/stages/$2"-*.tfvars)
  local TFVARS_FILES=("${tfvars[0]}") STACK_DIR="${REPO_ROOT}/terraform/kubernetes"
  source "${STACK_DIR}/scripts/tf-defaults.sh"
  source "${STACK_DIR}/scripts/operator-facts.sh"
  operator_facts_load
  for key in enable_hubble enable_argocd enable_gitea enable_policies enable_app_repo_subnetcalc \
    enable_app_repo_sentiment enable_gateway_tls enable_sso; do
    printf '{"%s":%s}\n' "${key}" "$(operator_facts_get "${key}")"
  done | jq -s --arg cni "$(operator_facts_get cni_provider)" 'add + {enable_cilium: ($cni == "cilium")}'
}

@test "a new cluster, the same stage and a higher one pass and are remembered" {
  local stage
  guard record 100
  for stage in 100 100 500 900; do
    guard check "${stage}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
    [ "$(cat "${RECORD}")" = "${stage}" ]
  done
}

@test "a lower stage stops without a terminal, and the higher one stays remembered" {
  guard record 900
  guard check 800
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"last apply recorded here was stage 900, and stage 800 is lower"* ]]
  [ "$(cat "${RECORD}")" = 900 ]
}

@test "ALLOW_LOWER_STAGE=1 goes down with the warning, and success is then recorded" {
  guard record 900
  guard check 300 ALLOW_LOWER_STAGE=1
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"WARN"* ]]
  [ "$(cat "${RECORD}")" = 900 ]
  guard record 300
  [ "$(cat "${RECORD}")" = 300 ]
}

@test "without auto-approve it only warns, because Terraform asks" {
  local record
  for record in 900 ""; do
    printf '%s' "${record}" >"${RECORD}"
    run "${SCRIPT}" --execute --action check --record-file "${RECORD}" --facts-file "${FACTS}" --state-file "${STATE}" --stage 100 --auto-approve 0 </dev/null
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"WARN"* ]]
  done
}

@test "a missing or wrong stage is refused" {
  guard check ""
  [ "${status}" -eq 64 ]
  guard check latest
  [ "${status}" -eq 64 ]
}

# guard_answer: the same check on a terminal, with ANSWER typed at the question.
guard_answer() {
  run uv run --locked --project "${REPO_ROOT}" python - "$1" "${SCRIPT}" --execute --action check --record-file "${RECORD}" --facts-file "${FACTS}" --state-file "${STATE}" --stage 500 --auto-approve 1 <<'PY'
import os, pty, sys

pid, fd = pty.fork()
if pid == 0:
    os.execv(sys.argv[2], sys.argv[2:])
seen, sent = b"", False
while True:
    try:
        chunk = os.read(fd, 1024)
    except OSError:
        break
    if not chunk:
        break
    seen += chunk
    if not sent and b"[y/N]" in seen:
        os.write(fd, sys.argv[1].encode() + b"\n")
        sent = True
print(seen.decode())
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
}

@test "on a terminal it asks, and only a yes goes down" {
  local answer
  guard record 900
  for answer in y Y; do
    guard_answer "${answer}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Apply stage 500?"* ]]
  done
  for answer in n "" yes; do
    guard_answer "${answer}"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"cancelled. Nothing was removed."* ]]
  done
}

@test "without a usable record it asks what the operator facts show, at every stage" {
  local variant stage record
  for variant in kind lima; do
    for stage in 100 200 300 400 500 600 700 800 900; do
      for record in missing "" garbage; do
        rm -f "${RECORD}"
        [[ "${record}" == missing ]] || printf '%s\n' "${record}" >"${RECORD}"
        stage_facts "${variant}" "${stage}" >"${FACTS}"

        if ((stage > 100)); then
          guard check "$((stage - 100))"
          [ "${status}" -eq 2 ]
          [[ "${output}" == *"shows stage ${stage}, and stage $((stage - 100)) is lower"* ]]
        fi
        guard check "${stage}"
        [ "${status}" -eq 0 ]
        [ -z "${output}" ]
        [ "$(cat "${RECORD}")" = "${stage}" ]
      done
    done
  done
}

@test "an unknown stage is said, asked about, and stops an approved apply" {
  local facts
  for facts in missing "" '{' '[]' '{"schema_version":"0.1"}'; do
    rm -f "${RECORD}" "${FACTS}"
    [[ "${facts}" == missing ]] || printf '%s' "${facts}" >"${FACTS}"

    guard check 500
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"stage of this cluster is not known"* ]]
    [[ "${output}" == *"ALLOW_LOWER_STAGE=1"* ]]
    [ ! -e "${RECORD}" ]

    guard check 500 ALLOW_LOWER_STAGE=1
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"WARN"* ]]
    [ ! -e "${RECORD}" ]
  done

  guard_answer n
  [ "${status}" -eq 2 ]
  guard_answer y
  [ "${status}" -eq 0 ]
}

@test "with nothing in the Terraform state there is nothing to remove or to ask" {
  local state
  for state in missing '{"resources":[]}'; do
    rm -f "${RECORD}" "${STATE}"
    [[ "${state}" == missing ]] || printf '%s' "${state}" >"${STATE}"
    guard check 200
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
  done

  rm -f "${RECORD}"
  echo '{"resources":' >"${STATE}"
  guard check 200
  [ "${status}" -eq 2 ]
}
