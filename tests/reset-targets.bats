#!/usr/bin/env bats
# Runs the kind and Lima reset, apply and check recipes for real, in a copy of the
# tree, with stand-ins for everything that could reach a cluster. Nothing here
# may run against the checkout itself: reset deletes the state it finds.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export TREE="${BATS_TEST_TMPDIR}/tree" TEST_HOME="${BATS_TEST_TMPDIR}/home"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin" CALLS="${BATS_TEST_TMPDIR}/calls"
  mkdir -p "${TREE}" "${TEST_HOME}/.kube" "${TEST_BIN}"
  : >"${CALLS}"
  tar -C "${REPO_ROOT}" --exclude .run --exclude .terraform --exclude .terragrunt-cache \
    -cf - mk scripts kubernetes terraform/kubernetes/scripts | tar -C "${TREE}" -xf -
  mkdir -p "${TREE}/terraform/.run"

  local tool
  for tool in docker kind limactl terragrunt tofu terraform kubectx mkcert ssh sudo; do
    stub "${tool}" 'exit 0'
  done
  stub kind '[[ "$*" != "get clusters" ]] || printf "%s\n" "${KIND_CLUSTERS:-kind-local}"'
  write_kubeconfig "${TEST_HOME}/.kube/config" kind-kind-local limavm-k3s work
}

stub() {
  printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "%s" "$*" >>"${CALLS}"\n%s\n' "$1" "$2" >"${TEST_BIN}/$1"
  chmod +x "${TEST_BIN}/$1"
}

write_kubeconfig() {
  local file="$1" name
  shift
  for name in "$@"; do
    KUBECONFIG="${file}" kubectl config set-cluster "${name}" --server=https://127.0.0.1:1 >/dev/null
    KUBECONFIG="${file}" kubectl config set-credentials "${name}" --token=x >/dev/null
    KUBECONFIG="${file}" kubectl config set-context "${name}" --cluster="${name}" --user="${name}" >/dev/null
  done
}

contexts() {
  KUBECONFIG="${TEST_HOME}/.kube/config" kubectl config get-contexts -o name | tr '\n' ' '
}

# run_make VARIANT ARGS...: only what is named here reaches make.
run_make() {
  local variant="$1"
  shift
  run env -i PATH="${TEST_BIN}:${PATH}" HOME="${TEST_HOME}" TMPDIR="${BATS_TEST_TMPDIR}" CALLS="${CALLS}" \
    KIND_CLUSTERS="${KIND_CLUSTERS:-}" ${EXTRA_ENV:+"${EXTRA_ENV}"} \
    make -C "${TREE}/kubernetes/${variant}" "$@" </dev/null
}

state_of() {
  case "$1" in
    kind) printf '%s\n' "${TREE}/terraform/.run/kubernetes" ;;
    lima) printf '%s\n' "${TREE}/terraform/.run/kubernetes-lima" ;;
  esac
}

seed_state() {
  mkdir -p "$(state_of "$1")/snapshots" "${TREE}/terraform/kubernetes/.run/$1"
  echo '{}' >"$(state_of "$1")/terraform.tfstate"
}

@test "reset removes the variant's own state and context, and leaves the rest" {
  local variant context
  for variant in kind lima; do
    seed_state kind
    seed_state lima
    context=kind-kind-local
    [[ "${variant}" == kind ]] || context=limavm-k3s

    run_make "${variant}" reset AUTO_APPROVE=1

    [ "${status}" -eq 0 ]
    [ ! -e "$(state_of "${variant}")" ]
    [ ! -e "${TREE}/terraform/kubernetes/.run/${variant}" ]
    [[ " $(contexts)" != *" ${context} "* ]]
    [[ " $(contexts)" == *" work "* ]]
  done
  # Each pass seeds both, and the Lima pass must not have touched kind's.
  [ -e "$(state_of kind)/terraform.tfstate" ]
}

@test "reset with a state file kept elsewhere removes that file, not its folder" {
  local variant
  for variant in kind lima; do
    mkdir -p "${TEST_HOME}/documents"
    touch "${TEST_HOME}/documents/thesis" "${TEST_HOME}/documents/terraform.tfstate"

    EXTRA_ENV="STATE_FILE=${TEST_HOME}/documents/terraform.tfstate" run_make "${variant}" reset AUTO_APPROVE=1

    [ "${status}" -eq 0 ]
    [ -e "${TEST_HOME}/documents/thesis" ]
    [ ! -e "${TEST_HOME}/documents/terraform.tfstate" ]
  done
}

@test "reset removes its own context, whatever KUBECONFIG_CONTEXT the shell exports" {
  local variant
  for variant in kind lima; do
    EXTRA_ENV="KUBECONFIG_CONTEXT=work" run_make "${variant}" reset AUTO_APPROVE=1

    [ "${status}" -eq 0 ]
    [[ " $(contexts)" == *" work "* ]]
  done
  [ "$(contexts)" = "work " ]
}

@test "reset changes nothing when it cannot tell what exists" {
  local variant before
  stub kind 'exit 1'
  stub limactl 'exit 1'
  before="$(contexts)"
  for variant in kind lima; do
    seed_state "${variant}"

    run_make "${variant}" reset AUTO_APPROVE=1

    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Nothing was changed"* ]]
    [ -e "$(state_of "${variant}")/terraform.tfstate" ]
    [ "$(contexts)" = "${before}" ]
  done
}

@test "reset fails when the kubeconfig cannot be cleaned" {
  local variant
  for variant in kind lima; do
    printf '#!/usr/bin/env bash\nexit 1\n' >"${BATS_TEST_TMPDIR}/broken-helper"
    chmod +x "${BATS_TEST_TMPDIR}/broken-helper"

    run_make "${variant}" reset AUTO_APPROVE=1 KUBECONFIG_HELPER="${BATS_TEST_TMPDIR}/broken-helper"

    [ "${status}" -ne 0 ]
    [[ "${output}" != *"OK   done"* && "${output}" != *"OK   Done"* ]]
  done
}

@test "reset deletes only its own cluster or VMs" {
  KIND_CLUSTERS=$'kind-local\nother' run_make kind reset AUTO_APPROVE=1
  [ "${status}" -eq 0 ]
  run grep '^kind delete' "${CALLS}"
  [ "${output}" = "kind delete cluster --name kind-local" ]

  stub limactl '[[ "$*" != "list -q" ]] || printf "k3s-node-1\nk3s-node-1-copy\nwork\n"'
  run_make lima reset AUTO_APPROVE=1
  [ "${status}" -eq 0 ]
  run grep '^limactl delete' "${CALLS}"
  [ "${output}" = "limactl delete --yes --force k3s-node-1" ]
}

# The sub-makes check the host and build images. MAKE names a stand-in for
# them, so what runs is the apply recipe itself.
run_apply() {
  printf '#!/usr/bin/env bash\nprintf "submake %%s\\n" "$*" >>"${CALLS}"\n' >"${TEST_BIN}/submake"
  chmod +x "${TEST_BIN}/submake"
  run_make "$1" MAKE="${TEST_BIN}/submake" apply STAGE="$2" AUTO_APPROVE=1
}

@test "an approved apply of a lower stage stops before Terraform runs" {
  local variant
  stub docker '[[ "$1" != ps ]] || echo kind-local-control-plane'
  stub kubectl 'exit 0'
  for variant in kind lima; do
    mkdir -p "${TREE}/terraform/kubernetes/.run/${variant}"
    echo 900 >"${TREE}/terraform/kubernetes/.run/${variant}/applied-stage"

    run_apply "${variant}" 200

    [ "${status}" -ne 0 ]
    [[ "${output}" == *"last apply recorded here was stage 900, and stage 200 is lower"* ]]
    run grep -E '^(terragrunt|tofu|terraform) ' "${CALLS}"
    [ -z "${output}" ]
  done
}

@test "an approved apply stops when nothing says which stage a cluster has" {
  local variant
  stub docker '[[ "$1" != ps ]] || echo kind-local-control-plane'
  for variant in kind lima; do
    seed_state "${variant}"
    echo '{"resources":[{"type":"helm_release"}]}' >"$(state_of "${variant}")/terraform.tfstate"

    run_apply "${variant}" 500

    [ "${status}" -ne 0 ]
    [[ "${output}" == *"stage of this cluster is not known"* ]]
    run grep -E '^(terragrunt|tofu|terraform) ' "${CALLS}"
    [ -z "${output}" ]
  done
}

@test "a new cluster replaces the record of the one before, without a question" {
  local record
  record="${TREE}/terraform/kubernetes/.run/kind/applied-stage"
  mkdir -p "$(dirname "${record}")"
  echo 900 >"${record}"
  run_apply kind 100
  [ "$(cat "${record}")" = 100 ]
  [[ "${output}" != *"WARN"*"stage"* ]]

  record="${TREE}/terraform/kubernetes/.run/lima/applied-stage"
  mkdir -p "$(dirname "${record}")"
  echo 900 >"${record}"
  run_apply lima 100
  [ "${status}" -eq 0 ]
  [ "$(cat "${record}")" = 100 ]

  # The same command once the VMs exist changes nothing about them.
  echo 900 >"${record}"
  stub limactl '[[ "$*" != "list -q" ]] || echo k3s-node-1'
  run_apply lima 100
  [ "${status}" -eq 0 ]
  [ "$(cat "${record}")" = 900 ]
}

@test "kind apply stops when Docker does not say whether the cluster exists" {
  stub docker '[[ "$1" != ps ]] || exit 1'

  run_apply kind 200

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"'docker ps' does not work"* ]]
  run grep -E '^(terragrunt|tofu|terraform) |check-kind-host-ports' "${CALLS}"
  [ -z "${output}" ]
}

@test "kind apply does not bootstrap over a cluster it cannot list" {
  stub kind 'exit 1'
  stub docker '[[ "$1" != ps ]] || echo kind-local-control-plane'

  run_apply kind 900

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"'kind get clusters' does not work"* ]]
  run grep 'STAGE=100' "${CALLS}"
  [ -z "${output}" ]
}

# write_facts STAGE: the two toggles that bring the Cilium policies, as that
# stage's tfvars and the defaults set them.
write_facts() {
  local tfvars=("${REPO_ROOT}/kubernetes/kind/stages/$1"-*.tfvars)
  local TFVARS_FILES=("${tfvars[0]}") STACK_DIR="${REPO_ROOT}/terraform/kubernetes"
  source "${STACK_DIR}/scripts/tf-defaults.sh"
  source "${STACK_DIR}/scripts/operator-facts.sh"
  operator_facts_load
  mkdir -p "${TREE}/terraform/kubernetes/.run/kind"
  printf '{"enable_policies":%s,"enable_cilium_policies":%s}\n' \
    "$(operator_facts_get enable_policies)" "$(operator_facts_get enable_cilium_policies)" \
    >"${TREE}/terraform/kubernetes/.run/kind/operator-facts.json"
}

run_check_health() {
  : >"${CALLS}"
  stub submake 'exit 0'
  stub diagnostic 'exit 0'
  run_make kind MAKE="${TEST_BIN}/submake" RUN_DIAGNOSTIC_CHECK="${TEST_BIN}/diagnostic" check-health STAGE="$1"
  [ "${status}" -eq 0 ]
  grep -q '^diagnostic ' "${CALLS}"
}

@test "check-health compares the Cilium policies exactly from stage 600 on" {
  local stage
  for stage in 100 200 300 400 500 600 700 800 900; do
    write_facts "${stage}"
    run_check_health "${stage}"
    if ((stage < 600)); then
      [[ "${output}" == *"Cilium policies are not enabled"* ]]
      run grep 'check-policy-drift' "${CALLS}"
      [ -z "${output}" ]
    else
      grep -q 'check-policy-drift' "${CALLS}"
    fi
  done
}

@test "check-health compares the policies when the facts do not say" {
  local facts="${TREE}/terraform/kubernetes/.run/kind/operator-facts.json" content
  mkdir -p "$(dirname "${facts}")"
  for content in '' '{' '{}' '{"enable_policies":false}'; do
    printf '%s' "${content}" >"${facts}"
    run_check_health 900
    grep -q 'check-policy-drift' "${CALLS}"
  done
}

@test "check-version fails when either audit fails, in both formats" {
  local scripts="${TREE}/terraform/kubernetes/scripts" failing format audit
  stub submake 'exit 0'
  stub active 'exit 0'
  for failing in none component provider; do
    for audit in component provider; do
      printf '#!/bin/sh\necho "{}"\nexit %s\n' "$([[ "${audit}" == "${failing}" ]] && echo 1 || echo 0)" \
        >"${scripts}/check-${audit}-version.sh"
    done
    for format in text json; do
      run_make kind MAKE="${TEST_BIN}/submake" ASSERT_VARIANT_ACTIVE="${TEST_BIN}/active" \
        CHECK_VERSION_FORMAT="${format}" check-version
      if [[ "${failing}" == none ]]; then
        [ "${status}" -eq 0 ]
      else
        [ "${status}" -ne 0 ]
      fi
    done
  done
}
