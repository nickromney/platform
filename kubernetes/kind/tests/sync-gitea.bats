#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  source "${BATS_TEST_DIRNAME}/render-contract-fixture.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/sync-gitea.sh"
  SYNC_DIR="${BATS_TEST_TMPDIR}/sync"
  prepare_sync_stack
}

# A stand-in stack holding the real sync-gitea.sh. The renderer it delegates to
# is the real one with only the push to Gitea left out: it prints the settings it
# settled on, then the app manifests left after pruning.
prepare_sync_stack() {
  local scripts="${REPO_ROOT}/terraform/kubernetes/scripts"

  mkdir -p "${SYNC_DIR}/stack/scripts"
  cp "${scripts}/sync-gitea.sh" "${scripts}/operator-facts.sh" "${SYNC_DIR}/stack/scripts/"
  cp "${REPO_ROOT}/terraform/kubernetes/variables.tf" "${REPO_ROOT}/terraform/kubernetes/component-rules.json" "${SYNC_DIR}/stack/"
  : >"${SYNC_DIR}/platform.env"
  cat >"${SYNC_DIR}/stack/scripts/sync-gitea-policies.sh" <<STUB
#!/usr/bin/env bash
set -euo pipefail
echo "RENDERER RAN"
rm -rf "${SYNC_DIR}/apps"
mkdir "${SYNC_DIR}/apps"
cp "${REPO_ROOT}"/terraform/kubernetes/apps/argocd-apps/*.yaml "${SYNC_DIR}/apps/"
source "${scripts}/sync-gitea-policies.sh"
prune_argocd_app_manifests "${SYNC_DIR}/apps"
for name in OPERATOR_FACTS_FILE GITOPS_RENDER_CONTRACT_FILE SSH_PRIVATE_KEY_PATH GITEA_HTTP_BASE GITEA_SSH_HOST GITEA_SSH_PORT \
  GITEA_REPO_OWNER GITEA_REPO_OWNER_IS_ORG GITEA_REPO_OWNER_FALLBACK GITEA_ADMIN_USERNAME ENABLE_CERT_MANAGER HEADLAMP_PUBLIC_HOST \
  PROMETHEUS_CHART_VERSION EXTERNAL_IMAGE_SENTIMENT_API KUBECONFIG_CONTEXT; do
  printf '%s=%s\n' "\${name}" "\${!name}"
done
ls "${SYNC_DIR}/apps"
STUB
  chmod +x "${SYNC_DIR}/stack/scripts/sync-gitea-policies.sh"
  write_record kind kind-local
  write_record lima limavm-k3s
}

# write_record TARGET CLUSTER [CONTRACT_CHANGES] [FACTS_CHANGES]: what an apply of
# that target leaves behind. The changes are JSON objects laid over a full record.
write_record() {
  local dir="${SYNC_DIR}/stack/.run/$1" identity
  identity="$(jq -nc --arg target "$1" --arg cluster "$2" '{target: $target, cluster_name: $cluster}')"
  rm -rf "${dir}"
  mkdir -p "${dir}"
  full_render_contract "$(jq -c --argjson identity "${identity}" '$identity + .' <<<"${3:-{\}}")" >"${dir}/gitops-render-contract.json"
  jq -c --argjson identity "${identity}" '{gitea_http_node_port: 30090, gitea_ssh_node_port: 30022, gitea_ssh_username: "git", gitea_admin_username: "gitea-admin"} + $identity + .' \
    <<<"${4:-{\}}" >"${dir}/operator-facts.json"
  ssh-keygen -q -t ed25519 -N "" -C "" -f "${dir}/policies-repo.id_ed25519"
}

# sync_as TARGET CONTEXT [NAME=VALUE...]: run a manual sync.
sync_as() {
  local target="$1" context="$2"
  shift 2
  env -i PATH="${PATH}" HOME="${HOME}" REPO_ROOT="${REPO_ROOT}" STACK_DIR="${SYNC_DIR}/stack" \
    PLATFORM_ENV_FILE="${SYNC_DIR}/platform.env" PLATFORM_ADMIN_PASSWORD=unused \
    KUBECONFIG_CONTEXT="${context}" "$@" \
    bash "${SYNC_DIR}/stack/scripts/sync-gitea.sh" --target "${target}" --execute </dev/null
}

assert_stopped() {
  [ "${status}" -eq "${1}" ] || { echo "status ${status}: ${output}"; return 1; }
  [[ "${output}" != *"RENDERER RAN"* ]] || { echo "the renderer ran: ${output}"; return 1; }
  [[ "${output}" == *"$2"* ]] || { echo "wanted '$2' in: ${output}"; return 1; }
}

@test "a manual sync has no default target" {
  run env -i PATH="${PATH}" HOME="${HOME}" KUBECONFIG_CONTEXT=kind-kind-local bash "${SCRIPT}" --execute
  assert_stopped 2 "--target is required"
  [[ "${output}" == *"Usage:"* ]]

  # Names from another session do not fill in for it.
  run env -i PATH="${PATH}" HOME="${HOME}" KUBECONFIG_CONTEXT=kind-kind-local SYNC_TARGET=kind \
    OPERATOR_FACTS_FILE="${SYNC_DIR}/stack/.run/kind/operator-facts.json" bash "${SCRIPT}" --execute
  assert_stopped 2 "--target is required"

  run env -i PATH="${PATH}" HOME="${HOME}" bash "${SCRIPT}" --target kind --execute
  assert_stopped 2 "KUBECONFIG_CONTEXT is required"

  local bad
  for bad in "" ../kind "kind lima" -x; do
    run env -i PATH="${PATH}" HOME="${HOME}" KUBECONFIG_CONTEXT=kind-kind-local bash "${SCRIPT}" --target "${bad}" --execute
    [ "${status}" -eq 2 ] || { echo "'${bad}': ${status} ${output}"; return 1; }
  done
}

@test "a preview needs no target and changes nothing" {
  run env -i PATH="${PATH}" HOME="${HOME}" bash "${SCRIPT}" --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" == "INFO dry-run: "* ]]
}

@test "a manual sync reads the files of its own target" {
  local target context
  for target in kind lima; do
    context=kind-kind-local
    [ "${target}" = kind ] || context=limavm-k3s
    run sync_as "${target}" "${context}"
    [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
    [[ "${output}" == *"OPERATOR_FACTS_FILE=${SYNC_DIR}/stack/.run/${target}/operator-facts.json"* ]]
    [[ "${output}" == *"GITOPS_RENDER_CONTRACT_FILE=${SYNC_DIR}/stack/.run/${target}/gitops-render-contract.json"* ]]
    [[ "${output}" == *"SSH_PRIVATE_KEY_PATH=${SYNC_DIR}/stack/.run/${target}/policies-repo.id_ed25519"* ]]
    [[ "${output}" == *"KUBECONFIG_CONTEXT=${context}"* ]]
  done
}

@test "files and addresses exported for kind do not reach a Lima sync" {
  local kind_run="${SYNC_DIR}/stack/.run/kind"
  write_record lima limavm-k3s '{"headlamp_public_host": "headlamp.lima.example.test", "repo_owner": "lima-owner"}'

  run sync_as lima limavm-k3s OPERATOR_FACTS_FILE="${kind_run}/operator-facts.json" \
    GITOPS_RENDER_CONTRACT_FILE="${kind_run}/gitops-render-contract.json" SSH_PRIVATE_KEY_PATH="${kind_run}/policies-repo.id_ed25519" \
    GITEA_HTTP_BASE=http://elsewhere.example.test GITEA_SSH_PORT=2222 GITEA_REPO_OWNER=kind-owner

  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"SSH_PRIVATE_KEY_PATH=${SYNC_DIR}/stack/.run/lima/"* ]]
  [[ "${output}" == *"HEADLAMP_PUBLIC_HOST=headlamp.lima.example.test"* ]]
  [[ "${output}" == *"GITEA_HTTP_BASE=http://127.0.0.1:30090"* ]]
  [[ "${output}" == *"GITEA_SSH_PORT=30022"* ]]
  [[ "${output}" == *"GITEA_REPO_OWNER=lima-owner"* ]]
  local name
  for name in OPERATOR_FACTS_FILE GITOPS_RENDER_CONTRACT_FILE SSH_PRIVATE_KEY_PATH GITEA_HTTP_BASE GITEA_SSH_PORT GITEA_REPO_OWNER; do
    [[ "${output}" == *"ignoring ${name}="* ]] || { echo "no warning for ${name}: ${output}"; return 1; }
  done
}

@test "the platform env file cannot swap the target's files" {
  echo "SSH_PRIVATE_KEY_PATH=${SYNC_DIR}/stack/.run/kind/policies-repo.id_ed25519" >"${SYNC_DIR}/platform.env"
  run sync_as lima limavm-k3s
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"SSH_PRIVATE_KEY_PATH=${SYNC_DIR}/stack/.run/lima/"* ]]
}

@test "a manual sync stops when the kubeconfig context is another cluster's" {
  run sync_as lima kind-kind-local
  assert_stopped 1 "is for cluster limavm-k3s, but KUBECONFIG_CONTEXT is kind-kind-local"
  [[ "${output}" == *"nothing was changed"* ]]
  run sync_as kind limavm-k3s
  assert_stopped 1 "is for cluster kind-local, but KUBECONFIG_CONTEXT is limavm-k3s"
}

@test "a manual sync stops when a record belongs to another target or cluster" {
  local file
  for file in operator-facts.json gitops-render-contract.json; do
    write_record lima limavm-k3s
    cp "${SYNC_DIR}/stack/.run/kind/${file}" "${SYNC_DIR}/stack/.run/lima/${file}"
    run sync_as lima limavm-k3s
    assert_stopped 1 "is for target kind, not lima" || { echo "${file}"; return 1; }
  done

  write_record kind kind-other
  run sync_as kind kind-kind-local
  assert_stopped 1 "is for cluster kind-other"
  run sync_as kind kind-kind-other
  [ "${status}" -eq 0 ]
}

@test "a manual sync stops when a record is missing or unreadable" {
  local file content wanted
  while IFS='|' read -r file content wanted; do
    write_record kind kind-local
    if [ "${content}" = remove ]; then
      rm "${SYNC_DIR}/stack/.run/kind/${file}"
    else
      printf '%s\n' "${content}" >"${SYNC_DIR}/stack/.run/kind/${file}"
    fi
    run sync_as kind kind-kind-local
    assert_stopped 1 "${wanted}" || { echo "${file}: ${content}"; return 1; }
    [[ "${file}" == *id_ed25519 || "${output}" == *"make -C kubernetes/kind 900 apply"* ]] || { echo "no next step: ${output}"; return 1; }
  done <<'CASES'
operator-facts.json|remove|no operator facts for target kind
operator-facts.json||cannot read the operator facts
operator-facts.json|{"target": "ki|cannot read the operator facts
operator-facts.json|[]|cannot read the operator facts
operator-facts.json|{"enable_sso": true}|does not say which cluster
operator-facts.json|{"target": "kind", "cluster_name": "kind-local"}|has no gitea_http_node_port
gitops-render-contract.json|remove|no render contract for target kind
gitops-render-contract.json|null|cannot read the render contract
gitops-render-contract.json|{"enable_sso": true}|does not say which cluster
gitops-render-contract.json|{"target": "kind", "cluster_name": "kind-local"}|has no repo_owner
policies-repo.id_ed25519|remove|no deploy key for target kind
policies-repo.id_ed25519|not a key|cannot read the deploy key
CASES
}

@test "a manual sync refuses a contract an older version wrote" {
  local contract="${SYNC_DIR}/stack/.run/kind/gitops-render-contract.json"
  jq 'del(.schema_version)' "${contract}" >"${contract}.new" && mv "${contract}.new" "${contract}"
  run sync_as kind kind-kind-local
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"schema_version none"* ]]
  [[ "${output}" != *"ENABLE_CERT_MANAGER="* ]]
}

@test "a manual sync renders what the last apply rendered" {
  # Profiles and operator overrides reach the contract, never a stage file.
  write_record kind kind-local '{"enable_observability_agent": true, "enable_otel_gateway": true, "enable_metrics_server": true, "enable_external_secrets": true, "enable_progressive_delivery": true, "enable_apim_simulator": true, "prometheus_chart_version": "9.9.9-last-apply"}'
  run sync_as kind kind-kind-local
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"PROMETHEUS_CHART_VERSION=9.9.9-last-apply"* ]]
  local app
  for app in 72-apim 86-external-secrets 87-eso-demo 87-argo-rollouts 88-metrics-server 96-otel-collector-prometheus 100-otel-collector-agent; do
    [[ "${output}" == *"${app}.application.yaml"* ]] || { echo "pruned ${app}: ${output}"; return 1; }
  done
}

@test "a manual sync keeps cert-manager while gateway TLS needs it, and removes it when nothing does" {
  write_record kind kind-local '{"enable_gateway_tls": true, "enable_cert_manager": false}'
  run sync_as kind kind-kind-local
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"ENABLE_CERT_MANAGER=true"* && "${output}" == *"001-cert-manager.application.yaml"* ]]

  write_record kind kind-local '{"enable_gateway_tls": false, "enable_cert_manager": false}'
  run sync_as kind kind-kind-local
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ENABLE_CERT_MANAGER=false"* && "${output}" != *"001-cert-manager.application.yaml"* ]]
}

@test "a manual sync drops the uat app when the last apply turned it off" {
  write_record kind kind-local '{"enable_uat_apps": false, "enable_app_repo_sentiment": true}'
  run sync_as kind kind-kind-local
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"74-dev.application.yaml"* && "${output}" != *"76-uat.application.yaml"* ]]
}

@test "a toggle left in the environment is named when it replaces the last apply's" {
  write_record kind kind-local '{"enable_metrics_server": true}'
  run sync_as kind kind-kind-local ENABLE_METRICS_SERVER=false
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ENABLE_METRICS_SERVER in the environment replaces enable_metrics_server"* ]]
}

@test "an image rebuilt since the last apply replaces the contract's" {
  write_record kind kind-local '{"external_sentiment_api": "registry.example.test/sentiment-api:applied"}'
  run sync_as kind kind-kind-local
  [[ "${output}" == *"EXTERNAL_IMAGE_SENTIMENT_API=registry.example.test/sentiment-api:applied"* ]]

  cat >"${BATS_TEST_TMPDIR}/overrides.tfvars" <<'EOF'
external_workload_image_refs = {
  "sentiment-api" = "registry.example.test/sentiment-api:rebuilt"
}
EOF
  run sync_as kind kind-kind-local GITEA_SYNC_TARGET_TFVARS_FILE="${BATS_TEST_TMPDIR}/overrides.tfvars"
  [[ "${output}" == *"EXTERNAL_IMAGE_SENTIMENT_API=registry.example.test/sentiment-api:rebuilt"* ]]
}

@test "a manual sync offers a newer ref for every external image the renderer takes" {
  local name
  while IFS= read -r name; do
    grep -Eq "^  newer_image_ref ${name} " "${SCRIPT}" || { echo "not offered: ${name}"; return 1; }
  done < <(sed -nE 's/^(workload|platform)\|([A-Z_]+)\|.*/\2/p' "${REPO_ROOT}/terraform/kubernetes/scripts/sync-gitea-policies.sh")
  [ "$(grep -c '^  newer_image_ref ' "${SCRIPT}")" -eq 11 ]
}

@test "a repository owned by an organisation falls back to the admin user" {
  write_record kind kind-local '{"repo_owner": "platform", "repo_is_org": true}'
  run sync_as kind kind-kind-local
  [[ "${output}" == *"GITEA_REPO_OWNER_IS_ORG=true"* && "${output}" == *"GITEA_REPO_OWNER_FALLBACK=gitea-admin"* ]] || { echo "${output}"; return 1; }
}

@test "terraform publishes everything a manual sync reads" {
  local stack="${REPO_ROOT}/terraform/kubernetes" key
  while IFS= read -r key; do
    grep -Eq "^ +${key} += " "${stack}/operator-facts.tf" || { echo "not in operator-facts.tf: ${key}"; return 1; }
  done < <(printf 'target\ncluster_name\n'; sed -nE 's/.*require_value "operator facts" "[^"]+" ([a-z_]+).*/\1/p' "${SCRIPT}")
  [ "$(grep -c 'require_value "operator facts"' "${SCRIPT}")" -eq 4 ]
}
