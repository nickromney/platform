#!/usr/bin/env bats

# terraform/kubernetes/component-rules.json says which components and Argo CD
# apps a set of toggles calls for. Terraform and the shell scripts each read it
# with their own evaluator, so both are run here over every combination of the
# twelve toggles the components depend on, and compared with each other and with
# a truth table written out by hand. The truth table is what notices an edit to
# the data itself.

load_paths() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  STACK="${REPO_ROOT}/terraform/kubernetes"
  RULES="${STACK}/component-rules.json"
  FACTS_LIB="${STACK}/scripts/operator-facts.sh"
}

RULE_TOGGLES="enable_cert_manager enable_gateway_tls enable_otel_gateway enable_prometheus enable_grafana enable_victoria_logs enable_observability_agent enable_apim_simulator enable_app_repo_subnetcalc enable_subnetcalc_apim_gateway enable_sso enable_agentgateway_ai_gateway"
COMPONENTS="cert_manager otel_gateway observability apim_simulator mcp"

all_toggles() {
  jq -r '.components as $c | [.argocd_apps[], $c[] | .any_of[][]] | unique[] | select(in($c) | not)' "${RULES}"
}

# One JSON object per line: all 4,096 combinations of the twelve, with every
# other toggle on, then each toggle on its own, then none.
write_cases() {
  jq -nc --arg twelve "${RULE_TOGGLES}" --arg all "$(all_toggles)" '
    ($twelve | split(" ")) as $twelve | ($all | split("\n")) as $all
    | (reduce $all[] as $t ({}; .[$t] = true)) as $on
    | (reduce $all[] as $t ({}; .[$t] = false)) as $off
    | (range(4096) as $i | reduce range(12) as $bit ($on; .[$twelve[$bit]] = ((($i / pow(2; $bit)) | floor) % 2 == 1))),
      ($all[] as $t | $off | .[$t] = true),
      $off'
}

# The rules in plain boolean terms. Kept apart from component-rules.json on
# purpose: change one and this has to be changed too, knowingly.
write_truth() {
  jq -c '{
    cert_manager: (.enable_cert_manager or .enable_gateway_tls),
    otel_gateway: (.enable_otel_gateway or .enable_prometheus or .enable_grafana or .enable_victoria_logs),
    observability: (.enable_otel_gateway or .enable_prometheus or .enable_grafana or .enable_victoria_logs or .enable_observability_agent),
    apim_simulator: (.enable_apim_simulator or (.enable_app_repo_subnetcalc and .enable_subnetcalc_apim_gateway)),
    mcp: (.enable_sso and (.enable_agentgateway_ai_gateway or .enable_apim_simulator or (.enable_app_repo_subnetcalc and .enable_subnetcalc_apim_gateway)))
  }'
}

# Evaluate component-rules.tf itself, once per case, in one run. The file reads
# only its data, the toggles and the repo path, so it can be lifted out of the stack.
evaluate_hcl() {
  local dir="$1" toggle
  mkdir -p "${dir}/rules/repo/terraform/kubernetes"
  cp "${STACK}/component-rules.tf" "${dir}/rules/"
  cp "${STACK}/component-rules.json" "${dir}/rules/repo/terraform/kubernetes/"
  jq -cs 'to_entries | map({key: (.key | tostring), value}) | from_entries' "${BATS_FILE_TMPDIR}/cases.jsonl" >"${dir}/cases.json"
  {
    grep -oE 'var\.[a-z_]+' "${dir}/rules/component-rules.tf" | sort -u | sed -E 's/^var\.(.*)$/variable "\1" { type = bool }/'
    cat <<'HCL'
locals { repo_root = "${path.module}/repo" }
output "answer" {
  value = {
    components = {
      cert_manager   = local.enable_cert_manager_effective
      otel_gateway   = local.enable_otel_gateway_effective
      observability  = local.enable_observability_effective
      apim_simulator = local.enable_apim_simulator_effective
      mcp            = local.enable_mcp_effective
    }
    apps = jsonencode([for app in local.argocd_apps_needed : app.name])
  }
}
HCL
  } >"${dir}/rules/harness.tf"
  {
    printf 'module "case" {\n  source   = "./rules"\n  for_each = jsondecode(file("${path.module}/cases.json"))\n'
    for toggle in $(all_toggles); do printf '  %s = each.value.%s\n' "${toggle}" "${toggle}"; done
    printf '}\noutput "answers" {\n  value = { for key, case in module.case : key => case.answer }\n}\n'
  } >"${dir}/main.tf"
  (
    cd "${dir}" || exit 1
    unset TF_DATA_DIR TF_CLI_ARGS TF_WORKSPACE
    tofu init -backend=false -input=false && tofu apply -auto-approve -input=false
  ) >"${dir}/log" 2>&1 || { tail -40 "${dir}/log" >&2; return 1; }
  tofu -chdir="${dir}" output -json answers | jq -c 'to_entries | sort_by(.key | tonumber)[] | .value' >"${BATS_FILE_TMPDIR}/hcl.jsonl"
}

setup_file() {
  load_paths
  # shellcheck source=/dev/null
  source "${FACTS_LIB}"
  local component
  write_cases >"${BATS_FILE_TMPDIR}/cases.jsonl"
  write_truth <"${BATS_FILE_TMPDIR}/cases.jsonl" >"${BATS_FILE_TMPDIR}/truth.jsonl"
  for component in ${COMPONENTS}; do
    component_rules_answer "${component}" <"${BATS_FILE_TMPDIR}/cases.jsonl" >"${BATS_FILE_TMPDIR}/shell.${component}"
  done
  component_rules_answer apps <"${BATS_FILE_TMPDIR}/cases.jsonl" >"${BATS_FILE_TMPDIR}/shell.apps"
  if command -v tofu >/dev/null 2>&1; then
    evaluate_hcl "${BATS_FILE_TMPDIR}/hcl"
  fi
}

setup() {
  load_paths
  # shellcheck source=/dev/null
  source "${FACTS_LIB}"
}

@test "the cases cover every combination of the twelve toggles" {
  [ "$(jq -r '[.components[].any_of[][]] | unique | length' "${RULES}")" -eq 12 ]
  [ "$(jq -r '[.components[].any_of[][]] | unique[]' "${RULES}")" = "$(tr ' ' '\n' <<<"${RULE_TOGGLES}" | LC_ALL=C sort)" ]
  [ "$(head -4096 "${BATS_FILE_TMPDIR}/cases.jsonl" | sort -u | wc -l | tr -d ' ')" -eq 4096 ]
  [ "$(wc -l <"${BATS_FILE_TMPDIR}/truth.jsonl")" -eq "$(wc -l <"${BATS_FILE_TMPDIR}/cases.jsonl")" ]
}

@test "the shell scripts answer every combination as the truth table does" {
  local component
  for component in ${COMPONENTS}; do
    jq -r ".${component}" "${BATS_FILE_TMPDIR}/truth.jsonl" >"${BATS_TEST_TMPDIR}/truth"
    diff "${BATS_TEST_TMPDIR}/truth" "${BATS_FILE_TMPDIR}/shell.${component}" >"${BATS_TEST_TMPDIR}/diff" || {
      echo "${component}: $(grep -c '^<' "${BATS_TEST_TMPDIR}/diff") combinations differ"
      return 1
    }
  done
}

@test "Terraform answers every combination as the truth table does" {
  [ -f "${BATS_FILE_TMPDIR}/hcl.jsonl" ] || skip "tofu not installed; component-rules.tf cannot be vouched for on this host"
  jq -c '.components | {cert_manager, otel_gateway, observability, apim_simulator, mcp}' "${BATS_FILE_TMPDIR}/hcl.jsonl" >"${BATS_TEST_TMPDIR}/hcl"
  diff "${BATS_FILE_TMPDIR}/truth.jsonl" "${BATS_TEST_TMPDIR}/hcl" >"${BATS_TEST_TMPDIR}/diff" || {
    echo "$(grep -c '^<' "${BATS_TEST_TMPDIR}/diff") combinations differ"
    head -5 "${BATS_TEST_TMPDIR}/diff"
    return 1
  }
}

@test "Terraform and the shell scripts name the same Argo CD apps" {
  [ -f "${BATS_FILE_TMPDIR}/hcl.jsonl" ] || skip "tofu not installed; component-rules.tf cannot be vouched for on this host"
  jq -r '.apps' "${BATS_FILE_TMPDIR}/hcl.jsonl" >"${BATS_TEST_TMPDIR}/hcl"
  diff "${BATS_TEST_TMPDIR}/hcl" "${BATS_FILE_TMPDIR}/shell.apps"
}

@test "component_needed agrees with the truth table through a reader" {
  # The batch above skips the reader; this goes through the function the scripts
  # call, over every combination of the toggles each rule names.
  local component toggles names case_json got want
  case_reader() { [[ " ${toggles_on} " != *" $1 "* ]] || printf 'true\n'; }
  for component in ${COMPONENTS}; do
    names="$(component_rules_toggles "${component}")"
    # One line per combination: the toggles that are on, then the wanted answer.
    jq -nc --arg names "${names}" --arg all "${RULE_TOGGLES}" '
      ($names | split("\n")) as $names | (reduce ($all | split(" "))[] as $t ({}; .[$t] = false)) as $off
      | range(pow(2; $names | length)) as $i
      | reduce range($names | length) as $bit ($off; .[$names[$bit]] = ((($i / pow(2; $bit)) | floor) % 2 == 1))
    ' >"${BATS_TEST_TMPDIR}/combinations"
    write_truth <"${BATS_TEST_TMPDIR}/combinations" | jq -r ".${component}" >"${BATS_TEST_TMPDIR}/want"
    while IFS='|' read -r want toggles_on; do
      got="$(component_needed "${component}" case_reader)"
      [ "${got}" = "${want}" ] || { echo "${component} with ${toggles_on:-nothing} on: wanted ${want}, got ${got}"; return 1; }
    done < <(paste -d '|' "${BATS_TEST_TMPDIR}/want" <(jq -r 'to_entries | map(select(.value).key) | join(" ")' "${BATS_TEST_TMPDIR}/combinations"))
  done
}

@test "every spelling of on counts, and nothing else does" {
  local spelling
  reader() { printf '%s\n' "${spelling}"; }
  for spelling in true TRUE 1 yes YES y Y; do
    [ "$(component_needed cert_manager reader)" = "true" ] || { echo "${spelling}"; return 1; }
  done
  for spelling in false FALSE 0 no "" "not reported" null '"x' 'tru\e'; do
    [ "$(component_needed cert_manager reader)" = "false" ] || { echo "${spelling}"; return 1; }
  done
}

@test "a rule that cannot be answered is an error, not off" {
  reader() { printf 'true\n'; }
  run component_needed no_such_component reader
  [ "${status}" -ne 0 ]
  broken_reader() { return 1; }
  run component_needed cert_manager broken_reader
  [ "${status}" -ne 0 ]
  run component_rules_answer cert_manager <<<'{"enable_cert_manager":true}'
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"no value for enable_gateway_tls"* ]]
  COMPONENT_RULES_FILE="${BATS_TEST_TMPDIR}/missing.json" run argocd_apps_needed reader
  [ "${status}" -ne 0 ]
}

# Give every variable a value only it has; a reader that mixes two up shows it.
@test "the renderer's reader takes each toggle from its own variable" {
  eval "$(sed -n '/^render_toggle() {/,/^}/p' "${STACK}/scripts/sync-gitea-policies.sh")"
  local toggle toggles upper
  toggles="$(all_toggles)"
  for toggle in ${toggles}; do
    upper="$(tr '[:lower:]' '[:upper:]' <<<"${toggle}")"
    printf -v "${upper}" 'value of %s' "${toggle}"
  done
  for toggle in ${toggles}; do
    case "${toggle}" in
      # A render only happens for an app-of-apps cluster that has Gitea.
      enable_gitea|enable_app_of_apps) [ "$(render_toggle "${toggle}")" = "true" ] ;;
      *) [ "$(render_toggle "${toggle}")" = "value of ${toggle}" ] ;;
    esac || { echo "${toggle}: $(render_toggle "${toggle}")"; return 1; }
  done
  # An input nobody set stops the render rather than reading as off.
  (render_toggle enable_never_set) 2>/dev/null && return 1
  true
}

@test "the health check's reader takes each toggle from its own variable" {
  local script="${STACK}/scripts/check-cluster-health.sh" toggle toggles variable
  eval "$(sed -n '/^expected_toggle() {/,/^}/p' "${script}")"
  toggles="$(all_toggles)"
  for toggle in ${toggles}; do
    # The name the script itself gives the variable it reads this toggle into.
    variable="$(sed -nE "s/^ *(EXPECT_[A-Z_]+)=\\$\\((expected_from_tfvars|tfvar_or_default) ${toggle}( true)?\\)$/\\1/p" "${script}")"
    [ -n "${variable}" ] || { echo "the health check never reads ${toggle}"; return 1; }
    printf -v "${variable}" 'value of %s' "${toggle}"
  done
  for toggle in ${toggles}; do
    [ "${toggle}" != enable_uat_apps ] || continue
    [ "$(expected_toggle "${toggle}")" = "value of ${toggle}" ] || { echo "${toggle}: $(expected_toggle "${toggle}")"; return 1; }
  done
  # On unless an operator turned it off, as in variables.tf.
  EXPECT_UAT_APPS="not reported"
  [ "$(expected_toggle enable_uat_apps)" = "true" ]
  EXPECT_UAT_APPS=false
  [ "$(expected_toggle enable_uat_apps)" = "false" ]
}

@test "every Argo CD app manifest is named after its app and has a rule" {
  local manifest name app
  for manifest in "${STACK}"/apps/argocd-apps/*.application.yaml; do
    name="$(basename "${manifest}" .application.yaml)"
    app="$(awk '/^  name:/ { print $2; exit }' "${manifest}")"
    [ "${name#*-}" = "${app}" ] || { echo "${manifest} holds ${app}"; return 1; }
    argocd_apps_known | grep -Fxq "${app}" || { echo "no rule for ${app}"; return 1; }
  done
  [ -z "$(argocd_apps_known | sort | uniq -d)" ]
}

@test "the renderer keeps exactly the app manifests the rules call for" {
  local toggle name kept want toggles upper_toggles line=0
  toggles="$(all_toggles)"
  upper_toggles="$(tr '[:lower:]' '[:upper:]' <<<"${toggles}")"
  eval "$(sed -n -e '/^render_toggle() {/,/^}/p' -e '/^remove_if_present() {/,/^}/p' -e '/^prune_unneeded_argocd_apps() {/,/^}/p' "${STACK}/scripts/sync-gitea-policies.sh")"
  fail() { echo "$*" >&2; return 1; }
  # The wanted apps for every case in one go: one line of names per toggle.
  jq -nc --arg toggles "none"$'\n'"${toggles}" '
    ($toggles | split("\n")) as $names | $names[] as $on
    | reduce $names[] as $t ({}; .[$t] = ($t == $on)) | .enable_gitea = true | .enable_app_of_apps = true
  ' | component_rules_answer apps >"${BATS_TEST_TMPDIR}/wanted"
  (cd "${STACK}/apps/argocd-apps" && ls | sed -nE 's/^[0-9]+-(.*)\.application\.yaml$/\1/p' | sort) >"${BATS_TEST_TMPDIR}/shipped"
    for toggle in none ${toggles}; do
    for name in ${upper_toggles}; do printf -v "${name}" false; done
    [ "${toggle}" = none ] || printf -v "$(tr '[:lower:]' '[:upper:]' <<<"${toggle}")" true
    rm -rf "${BATS_TEST_TMPDIR}/apps"
    mkdir "${BATS_TEST_TMPDIR}/apps"
    cp "${STACK}"/apps/argocd-apps/*.application.yaml "${BATS_TEST_TMPDIR}/apps/"
    touch "${BATS_TEST_TMPDIR}/apps/99-not-mcp.application.yaml"
    prune_unneeded_argocd_apps "${BATS_TEST_TMPDIR}/apps"
    kept="$(cd "${BATS_TEST_TMPDIR}/apps" && ls | sed -E 's/^[0-9]+-(.*)\.application\.yaml$/\1/' | sort)"
    line=$((line + 1))
    want="$({
      comm -12 <(sed -n "${line}p" "${BATS_TEST_TMPDIR}/wanted" | jq -r '.[]' | sort) "${BATS_TEST_TMPDIR}/shipped"
      echo not-mcp
    } | sort)"
    [ "${kept}" = "${want}" ] || { echo "only ${toggle} on: kept ${kept}; wanted ${want}"; return 1; }
  done
}

@test "Terraform gives each toggle in the rules its own variable" {
  local toggle
  for toggle in $(all_toggles); do
    grep -Eq "^    ${toggle} += var\.${toggle}$" "${STACK}/component-rules.tf" || { echo "${toggle}"; return 1; }
  done
}

@test "nothing else keeps its own copy of the rules" {
  # Each rule names a component and what needs it on one line; written out
  # again, it drifts.
  run git -C "${REPO_ROOT}" grep -niE 'CERT_MANAGER.*(\|\||any).*GATEWAY_TLS|(OTEL_GATEWAY|PROMETHEUS).*\|\|.*VICTORIA_LOGS|SUBNET_?CALC.*&&.*APIM_GATEWAY|enable_sso.*&&.*(apim_simulator|agentgateway).*\|\|' \
    -- '*.sh' '*.tf' '*.mk' '*Makefile'
  echo "${output}"
  [ "${status}" -eq 1 ]
  # Terraform takes the five answers from component_needed and nowhere else.
  local component
  for component in ${COMPONENTS}; do
    grep -Eq "^  enable_${component}_effective += local\.component_needed\[\"${component}\"\]$" "${STACK}/component-rules.tf" || { echo "${component}"; return 1; }
  done
}
