#!/usr/bin/env bats
# shellcheck shell=bash

# ADR 0002 keeps the cumulative 100-900 stage ladder as the main operator
# abstraction. "Cumulative" is the checkable part: a capability an earlier
# stage turned on is still on at every later stage. check-stage-monotonicity.sh
# is the gate every variant runs before plan/apply; these tests drive it with
# fixture ladders so the claim is proved by behaviour rather than by the
# current stage files happening to be in order.

STAGE_FILES=(
  100-cluster 200-cilium 300-hubble 400-argocd 500-gitea
  600-policies 700-app-repos 800-gateway-tls 900-sso
)

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/check-stage-monotonicity.sh"
  export LADDER="${BATS_TEST_TMPDIR}/stages"
  mkdir -p "${LADDER}"
  local name
  for name in "${STAGE_FILES[@]}"; do
    : >"${LADDER}/${name}.tfvars"
  done
}

# set_toggle STAGE KEY VALUE: state KEY at one stage of the fixture ladder.
set_toggle() {
  local name
  for name in "${STAGE_FILES[@]}"; do
    if [[ "${name}" == "$1-"* ]]; then
      printf '%s = %s\n' "$2" "$3" >>"${LADDER}/${name}.tfvars"
      return 0
    fi
  done
  echo "no fixture stage $1" >&2
  return 1
}

# set_from STAGE KEY VALUE: state KEY at STAGE and every later stage.
set_from() {
  local name
  for name in "${STAGE_FILES[@]}"; do
    if [[ "${name%%-*}" -ge "$1" ]]; then
      printf '%s = %s\n' "$2" "$3" >>"${LADDER}/${name}.tfvars"
    fi
  done
}

check_ladder() {
  run "${SCRIPT}" --execute --stack-dir "${REPO_ROOT}/kubernetes/kind" --stages-dir "${LADDER}"
}

@test "a ladder that only ever turns capabilities on passes" {
  # enable_gitea defaults to false, so 100-400 are off and 500-900 are on.
  set_from 500 enable_gitea true
  # enable_hubble defaults to true; holding it off and then releasing it is
  # also forward movement.
  set_toggle 100 enable_hubble false
  set_toggle 200 enable_hubble false

  check_ladder

  [ "${status}" -eq 0 ]
  [ "${output}" = "OK   stage monotonicity" ]
}

@test "a capability turned off at a later stage fails and names the key and the stage" {
  set_from 500 enable_gitea true
  : >"${LADDER}/800-gateway-tls.tfvars"
  set_toggle 800 enable_gitea false

  check_ladder

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Monotonicity violation: enable_gitea regresses true -> false at stage 800 (${LADDER}/800-gateway-tls.tfvars)"* ]]
  [[ "${output}" == *"Stage monotonicity check failed with 1 regression(s)."* ]]
  [[ "${output}" != *"OK   stage monotonicity"* ]]
}

@test "a later stage that stops stating a capability falls back to the default and is caught" {
  # Stage files are complete statements, not deltas: omitting the key at 600
  # means the variables.tf default (false) applies there.
  set_toggle 500 enable_gitea true

  check_ladder

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"enable_gitea regresses true -> false at stage 600"* ]]
}

@test "turning off a default-on capability mid-ladder is a regression from the default" {
  set_from 300 enable_hubble false

  check_ladder

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"enable_hubble regresses true -> false at stage 300"* ]]
  [[ "${output}" == *"failed with 1 regression(s)."* ]]
}

@test "every regression is counted, not just the first" {
  set_toggle 100 enable_gitea true
  set_toggle 100 enable_sso true
  set_toggle 200 enable_gitea true

  check_ladder

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"enable_sso regresses true -> false at stage 200"* ]]
  [[ "${output}" == *"enable_gitea regresses true -> false at stage 300"* ]]
  [[ "${output}" == *"failed with 2 regression(s)."* ]]
}

@test "commented-out assignments and trailing comments do not change what a stage states" {
  set_from 500 enable_gitea true
  printf '# enable_gitea = false\n' >>"${LADDER}/700-app-repos.tfvars"
  : >"${LADDER}/900-sso.tfvars"
  printf 'enable_gitea = true # enable_gitea = false\n' >>"${LADDER}/900-sso.tfvars"

  check_ladder

  [ "${status}" -eq 0 ]
  [ "${output}" = "OK   stage monotonicity" ]
}

@test "a missing stage file fails instead of being skipped" {
  rm "${LADDER}/500-gitea.tfvars"

  check_ladder

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Missing stage tfvars for stage 500"* ]]
  [[ "${output}" != *"OK   stage monotonicity"* ]]
}

@test "the checker refuses to run without a stack directory" {
  run "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Missing --stack-dir"* ]]
  [[ "${output}" != *"OK   stage monotonicity"* ]]
}

@test "option flags that lose their value are rejected" {
  for flag in --stack-dir --label --stages-dir; do
    run "${SCRIPT}" --execute "${flag}"

    [ "${status}" -eq 1 ]
    [[ "${output}" != *"OK   stage monotonicity"* ]]
  done
}

@test "each option still takes its value when it is the last argument" {
  set_from 500 enable_gitea true

  run "${SCRIPT}" --execute --stages-dir "${LADDER}" --label kind --stack-dir "${REPO_ROOT}/kubernetes/kind"
  [ "${status}" -eq 0 ]
  [ "${output}" = "OK   stage monotonicity" ]

  run "${SCRIPT}" --execute --stack-dir "${REPO_ROOT}/kubernetes/kind" --label kind --stages-dir "${LADDER}"
  [ "${status}" -eq 0 ]

  run "${SCRIPT}" --execute --stack-dir "${REPO_ROOT}/kubernetes/kind" --stages-dir "${LADDER}" --label kind
  [ "${status}" -eq 0 ]
}

@test "without --stages-dir the ladder comes from the stack directory, given as a relative path" {
  cd "${REPO_ROOT}" || return 1

  run "${SCRIPT}" --execute --stack-dir kubernetes/kind

  [ "${status}" -eq 0 ]
  [ "${output}" = "OK   stage monotonicity" ]
}

@test "an unknown flag is rejected" {
  run "${SCRIPT}" --execute --stack-dir "${REPO_ROOT}/kubernetes/kind" --no-such-flag

  [ "${status}" -eq 1 ]
  [[ "${output}" != *"OK   stage monotonicity"* ]]
}

@test "without --execute the checker previews and validates nothing" {
  set_from 300 enable_hubble false

  run "${SCRIPT}" --dry-run --stack-dir "${REPO_ROOT}/kubernetes/kind" --stages-dir "${LADDER}" --label kind

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"would validate kind stage monotonicity"* ]]
  [[ "${output}" != *"Monotonicity violation"* ]]
}

@test "in every shipped ladder, regressing any enabled capability at any later stage is caught" {
  # The universal form of the claim, over the real stage files: for each
  # variant, each adjacent pair of stages, and each capability both stages
  # state as on, turning it off at the later stage must be reported with that
  # key and that stage.
  #
  # Flipping every such capability at alternate stages keeps each flipped stage
  # next to an untouched predecessor, so two copies of a ladder cover every
  # pair and the regression count says nothing was missed or invented.
  local variant stage_dir copy parity index previous name key expected cases=0
  for variant in kind lima; do
    stage_dir="${REPO_ROOT}/kubernetes/${variant}/stages"

    run "${SCRIPT}" --execute --stack-dir "${REPO_ROOT}/kubernetes/${variant}" --stages-dir "${stage_dir}"
    [ "${status}" -eq 0 ]

    for parity in 0 1; do
      copy="${BATS_TEST_TMPDIR}/flip-${variant}-${parity}"
      cp -R "${stage_dir}" "${copy}"
      expected=()
      previous=""
      index=0
      for name in "${STAGE_FILES[@]}"; do
        if [[ -n "${previous}" && $((index % 2)) -eq "${parity}" ]]; then
          while IFS= read -r key; do
            [[ -n "${key}" ]] || continue
            grep -Eq "^${key}[[:space:]]*=[[:space:]]*true" "${stage_dir}/${name}.tfvars" || continue
            sed -E "s/^(${key}[[:space:]]*=[[:space:]]*)true/\1false/" "${copy}/${name}.tfvars" >"${copy}/${name}.tfvars.new"
            mv "${copy}/${name}.tfvars.new" "${copy}/${name}.tfvars"
            expected+=("${key} regresses true -> false at stage ${name%%-*} ")
          done < <(sed -nE 's/^(enable_[a-z0-9_]+)[[:space:]]*=[[:space:]]*true.*/\1/p' "${stage_dir}/${previous}.tfvars")
        fi
        previous="${name}"
        index=$((index + 1))
      done

      run "${SCRIPT}" --execute --stack-dir "${REPO_ROOT}/kubernetes/${variant}" --stages-dir "${copy}"
      [ "${status}" -eq 1 ]
      for key in "${expected[@]}"; do
        [[ "${output}" == *"${key}"* ]] || {
          echo "${variant}: not reported: ${key}" >&2
          false
        }
      done
      [[ "${output}" == *"failed with ${#expected[@]} regression(s)."* ]]
      cases=$((cases + ${#expected[@]}))
    done
  done

  # Both ladders enable capabilities stage by stage, so a short walk means the
  # enumeration broke, not that there was nothing to check.
  [ "${cases}" -ge 40 ]
}
