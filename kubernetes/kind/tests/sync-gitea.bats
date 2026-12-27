#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/sync-gitea.sh"
  export DEFAULT_STAGE_TFVARS="${REPO_ROOT}/kubernetes/kind/stages/900-sso.tfvars"
}

@test "sync-gitea.sh defaults to the kind stage tfvars file" {
  run bash -lc "source '${SCRIPT}'; printf '%s\n' \"\$GITEA_SYNC_TFVARS_FILE\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "${DEFAULT_STAGE_TFVARS}" ]
}

@test "sync-gitea.sh uses Terraform variable defaults when stage tfvars omit a chart version" {
  expected="$(bash -lc "source '${REPO_ROOT}/terraform/kubernetes/scripts/tf-defaults.sh'; tf_default_from_variables agentgateway_chart_version")"

  run bash -lc "source '${SCRIPT}'; resolve_string AGENTGATEWAY_CHART_VERSION agentgateway_chart_version \"\$(tf_default_from_variables agentgateway_chart_version)\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "${expected}" ]
}

@test "sync-gitea.sh falls back to Terraform variable defaults when tfvars are absent" {
  missing_tfvars="${BATS_TEST_TMPDIR}/missing.tfvars"
  expected="$(bash -lc "source '${REPO_ROOT}/terraform/kubernetes/scripts/tf-defaults.sh'; tf_default_from_variables agentgateway_chart_version")"

  run bash -lc "export GITEA_SYNC_TFVARS_FILE='${missing_tfvars}'; source '${SCRIPT}'; resolve_string AGENTGATEWAY_CHART_VERSION agentgateway_chart_version \"\$(tf_default_from_variables agentgateway_chart_version)\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "${expected}" ]
}

@test "sync-gitea.sh exports every platform image override consumed by the policies renderer" {
  run grep -Fn 'export_external_platform_image EXTERNAL_PLATFORM_IMAGE_CHATGPT_SIM chatgpt-sim' "${SCRIPT}"

  [ "${status}" -eq 0 ]
}

@test "sync-gitea.sh reads map string values from target tfvars" {
  target_tfvars="${BATS_TEST_TMPDIR}/target.tfvars"
  cat >"${target_tfvars}" <<'EOF'
external_platform_image_refs = {
  "idp-core" = "host.docker.internal:5002/platform/idp-core:target"
}
EOF

  run bash -lc "source '${SCRIPT}'; tfvar_map_string_or_default '${target_tfvars}' external_platform_image_refs idp-core missing"

  [ "${status}" -eq 0 ]
  [ "${output}" = "host.docker.internal:5002/platform/idp-core:target" ]
}

@test "sync-gitea.sh lets target tfvars override stage booleans for local kind toggles" {
  stage_tfvars="${BATS_TEST_TMPDIR}/stage.tfvars"
  target_tfvars="${BATS_TEST_TMPDIR}/target.tfvars"
  cat >"${stage_tfvars}" <<'EOF'
enable_actions_runner = true
enable_headlamp = true
EOF
  cat >"${target_tfvars}" <<'EOF'
enable_actions_runner = false
enable_headlamp = false
EOF

  run bash -lc "export GITEA_SYNC_TFVARS_FILE='${stage_tfvars}' GITEA_SYNC_TARGET_TFVARS_FILE='${target_tfvars}'; source '${SCRIPT}'; printf '%s\n' \"\$(resolve_bool_target_or_stage ENABLE_ACTIONS_RUNNER enable_actions_runner true)\" \"\$(resolve_bool_target_or_stage ENABLE_HEADLAMP enable_headlamp true)\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'false\nfalse')" ]
}

@test "sync-gitea.sh exports local kind toggles from target-or-stage inputs" {
  run bash -lc "grep -F 'export_resolved_bool_target_or_stage ENABLE_ACTIONS_RUNNER enable_actions_runner true' '${SCRIPT}'"

  [ "${status}" -eq 0 ]
}

@test "sync-gitea.sh exports agentgateway GitOps inputs consumed by the policies renderer" {
  run bash -lc "grep -F 'export_resolved_bool ENABLE_AGENTGATEWAY_AI_GATEWAY enable_agentgateway_ai_gateway false' '${SCRIPT}' && grep -F 'export_resolved_string AGENTGATEWAY_CHART_VERSION agentgateway_chart_version' '${SCRIPT}' && grep -F 'export_resolved_string AGENTGATEWAY_AI_GATEWAY_MODEL agentgateway_ai_gateway_model' '${SCRIPT}'"

  [ "${status}" -eq 0 ]
}

@test "sync-gitea.sh exports SSO so stage 900 keeps SSO gateway routes" {
  run grep -Fn 'export_resolved_bool ENABLE_SSO enable_sso false' "${SCRIPT}"

  [ "${status}" -eq 0 ]
}

@test "sync-gitea.sh exports Headlamp OIDC inputs consumed by the policies renderer" {
  run bash -lc "grep -F 'export_resolved_string SSO_PUBLIC_URL sso_public_url' '${SCRIPT}' && grep -F 'export_resolved_string HEADLAMP_PUBLIC_HOST headlamp_public_host' '${SCRIPT}' && grep -F 'export_resolved_string HEADLAMP_OIDC_CLIENT_SECRET headlamp_oidc_client_secret' '${SCRIPT}' && grep -F 'export_resolved_bool HEADLAMP_OIDC_SKIP_TLS_VERIFY headlamp_oidc_skip_tls_verify true' '${SCRIPT}'"

  [ "${status}" -eq 0 ]
}

# sync_with FACTS [CONTRACT] [TFVARS]: runs the real sync-gitea.sh against the
# real sync-gitea-policies.sh, and prints the toggles it settled on, then the
# app manifests left after pruning. Only the push to Gitea is left out.
sync_with() {
  local dir="${BATS_TEST_TMPDIR}/sync" facts="$1" contract="${2:-}" tfvars="${3:-}"
  local scripts="${REPO_ROOT}/terraform/kubernetes/scripts"

  rm -rf "${dir}"
  mkdir -p "${dir}/scripts" "${dir}/apps" "${dir}/stack/.run/here"
  cp "${scripts}/sync-gitea.sh" "${scripts}/tf-defaults.sh" "${scripts}/operator-facts.sh" "${dir}/scripts/"
  cp "${REPO_ROOT}/terraform/kubernetes/variables.tf" "${dir}/stack/"
  cp "${REPO_ROOT}"/terraform/kubernetes/apps/argocd-apps/*.yaml "${dir}/apps/"
  touch "${dir}/key"
  : >"${dir}/platform.env"
  printf '%s\n' "${tfvars}" >"${dir}/stage.tfvars"
  [ -z "${facts}" ] || printf '%s\n' "${facts}" >"${dir}/stack/.run/here/operator-facts.json"
  [ -z "${contract}" ] || printf '%s\n' "${contract}" >"${dir}/stack/.run/here/gitops-render-contract.json"
  cat >"${dir}/scripts/sync-gitea-policies.sh" <<STUB
#!/usr/bin/env bash
set -euo pipefail
source "${scripts}/sync-gitea-policies.sh"
prune_argocd_app_manifests "${dir}/apps"
for name in ENABLE_CERT_MANAGER ENABLE_OTEL_GATEWAY ENABLE_OBSERVABILITY_AGENT ENABLE_APIM_SIMULATOR HEADLAMP_PUBLIC_HOST; do
  printf '%s=%s\n' "\${name}" "\${!name}"
done
ls "${dir}/apps"
STUB
  chmod +x "${dir}/scripts/sync-gitea-policies.sh"

  env -i PATH="${PATH}" HOME="${HOME}" REPO_ROOT="${REPO_ROOT}" STACK_DIR="${dir}/stack" \
    PLATFORM_ENV_FILE="${dir}/platform.env" PLATFORM_ADMIN_PASSWORD=unused \
    SSH_PRIVATE_KEY_PATH="${dir}/key" DEPLOY_PUBLIC_KEY=unused \
    OPERATOR_FACTS_FILE="${dir}/stack/.run/here/operator-facts.json" \
    GITEA_SYNC_TFVARS_FILE="${dir}/stage.tfvars" \
    bash "${dir}/scripts/sync-gitea.sh" --execute
}

@test "a manual sync keeps cert-manager while gateway TLS needs it, whichever source says so" {
  local off='"enable_gateway_tls": true, "enable_cert_manager": false'

  for sources in facts contract tfvars facts-over-contract; do
    case "${sources}" in
      facts) run sync_with "{${off}}" ;;
      contract) run sync_with "" "{${off}}" ;;
      tfvars) run sync_with "" "" $'enable_gateway_tls = true\nenable_cert_manager = false' ;;
      facts-over-contract) run sync_with "{${off}}" '{"enable_gateway_tls": true, "enable_cert_manager": true}' ;;
    esac
    [ "${status}" -eq 0 ] || { echo "${sources}: ${output}"; return 1; }
    [[ "${output}" == *"ENABLE_CERT_MANAGER=true"* && "${output}" == *"001-cert-manager.application.yaml"* ]] ||
      { echo "${sources} pruned cert-manager: ${output}"; return 1; }
  done
}

@test "a manual sync still removes cert-manager when nothing needs it" {
  run sync_with '{"enable_gateway_tls": false, "enable_cert_manager": false}'

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ENABLE_CERT_MANAGER=false"* ]]
  [[ "${output}" != *"001-cert-manager.application.yaml"* ]]
}

@test "a manual sync keeps an app the last apply turned on outside the stage file" {
  # Profiles and operator overrides reach the facts, never the stage file.
  run sync_with '{"enable_observability_agent": true, "enable_otel_gateway": true, "enable_metrics_server": true, "enable_external_secrets": true, "enable_progressive_delivery": true, "enable_apim_simulator": true}'

  [ "${status}" -eq 0 ]
  for app in 72-apim 86-external-secrets 87-eso-demo 87-argo-rollouts 88-metrics-server 96-otel-collector-prometheus 100-otel-collector-agent; do
    [[ "${output}" == *"${app}.application.yaml"* ]] || { echo "pruned ${app}: ${output}"; return 1; }
  done
}

@test "a manual sync drops the uat app when the last apply turned it off" {
  run sync_with '{"enable_uat_apps": false, "enable_app_repo_sentiment": true}'

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"74-dev.application.yaml"* ]]
  [[ "${output}" != *"76-uat.application.yaml"* ]]
}

@test "a manual sync takes its hosts from the contract beside the facts file" {
  run sync_with '{}' '{"headlamp_public_host": "headlamp.ops.example.test"}'

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"HEADLAMP_PUBLIC_HOST=headlamp.ops.example.test"* ]]
}

@test "a manual sync stops on facts or a contract it cannot read" {
  run sync_with '{"enable_gateway_tls": tr'
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"cannot read operator facts"* ]]
  [[ "${output}" != *"ENABLE_CERT_MANAGER"* ]]

  run sync_with '{}' '[]'
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"not a JSON object"* ]]
  [[ "${output}" != *"ENABLE_CERT_MANAGER"* ]]
}

@test "terraform publishes every toggle a manual sync reads" {
  local facts_tf="${REPO_ROOT}/terraform/kubernetes/operator-facts.tf" key

  while IFS= read -r key; do
    grep -Eq "^ +${key} += " "${facts_tf}" || { echo "not in operator-facts.tf: ${key}"; return 1; }
  done < <(sed -nE 's/^ *export_resolved_bool[a-z_]* [A-Z0-9_]+ ([a-z0-9_]+).*/\1/p' "${SCRIPT}")
  [ "$(grep -cE '^ *export_resolved_bool[a-z_]* ' "${SCRIPT}")" -ge 25 ]
}

@test "a manual sync resolves every toggle the policies renderer reads" {
  local policies="${REPO_ROOT}/terraform/kubernetes/scripts/sync-gitea-policies.sh" name

  while IFS= read -r name; do
    # Owner and org come from their own resolver above the toggles.
    [ "${name}" != "GITEA_REPO_OWNER_IS_ORG" ] || continue
    grep -Eq "^ *export_resolved_bool[a-z_]* ${name} " "${SCRIPT}" || { echo "not resolved: ${name}"; return 1; }
  done < <(sed -nE 's/^bool\|([A-Z0-9_]+)\|.*/\1/p' "${policies}")
}
