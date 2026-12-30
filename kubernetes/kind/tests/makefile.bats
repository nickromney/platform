#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${TEST_BIN}"
  export PATH="${TEST_BIN}:${PATH}"
}

write_tfvars() {
  local path="$1"
  shift
  printf '%s\n' "$@" >"${path}"
}

@test "kind 950-local-idp profile keeps IDP essentials and disables heavy optional components" {
  profile="${REPO_ROOT}/kubernetes/kind/profiles/950-local-idp.tfvars"

  run test -f "${profile}"
  [ "${status}" -eq 0 ]

  run grep -E '^(enable_gateway_tls|enable_gitea|enable_argocd|enable_sso)[[:space:]]*=[[:space:]]*true$' "${profile}"
  [ "${status}" -eq 0 ]

  [ "${status}" -eq 0 ]

  run grep -E '^(enable_app_repo_subnetcalc|prefer_external_workload_images|prefer_external_platform_images)[[:space:]]*=[[:space:]]*true$' "${profile}"
  [ "${status}" -eq 0 ]

  run grep -E '"idp-core"|"platform-mcp"|subnetcalc-api|subnetcalc-frontend' "${profile}"
  [ "${status}" -eq 0 ]
}

@test "kind run_step helper preserves shell arguments instead of invoking macOS apply" {
  run grep -Fn '"$${@}"' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind stage without action shows guidance" {
  run make -C "${REPO_ROOT}/kubernetes/kind" 100

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Stage 100 requires an action."* ]]
  [[ "${output}" == *"make 100 apply AUTO_APPROVE=1"* ]]
  [[ "${output}" == *"make 100 check-security"* ]]
}

@test "kind typo suggests the closest workflow action" {
  run make -C "${REPO_ROOT}/kubernetes/kind" 100 aplly

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Did you mean 'apply'?"* ]]
}

@test "kind apply with a missing env file fails cleanly instead of treating it as a make goal" {
  missing_env="${BATS_TEST_TMPDIR}/missing.env"

  run env PLATFORM_ENV_FILE="${missing_env}" make -C "${REPO_ROOT}/kubernetes/kind" 100 apply

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Missing platform env file: ${missing_env}"* ]]
  [[ "${output}" != *"Unknown make goal '${missing_env}'"* ]]
}

@test "kind supports stage-first check-security syntax" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" 900 check-security

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"check-security.sh"* ]]
}

@test "kind keeps the target-prefixed positional workflow syntax" {
  run sed -n '/^kind:/,/^\\.PHONY:/p' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'$(MAKE) $(KIND_DISPATCH_TARGET) STAGE="$(STAGE)" AUTO_APPROVE="$(AUTO_APPROVE)"'* || "${output}" == *'make $(KIND_DISPATCH_TARGET) STAGE="$(STAGE)" AUTO_APPROVE="$(AUTO_APPROVE)"'* ]]
}

@test "kind conflict preflight allows running Lima VMs with no host bindings" {
  cat >"${TEST_BIN}/limactl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "list" ]]; then
  printf 'k3s-node-1 Running 127.0.0.1:60022\n'
fi
EOF
  chmod +x "${TEST_BIN}/limactl"

  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/docker"

  cat >"${TEST_BIN}/ps" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/ps"

  cat >"${TEST_BIN}/lsof" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case " $* " in
  *" -iTCP:443 "*|*" -iTCP:30080 "*)
    printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n'
    exit 0
    ;;
esac
exit 1
EOF
  chmod +x "${TEST_BIN}/lsof"

  # --no-print-directory keeps make's "Entering directory" chatter out of the
  # empty-output assertion; the preflight itself is expected to stay silent.
  run make --no-print-directory -C "${REPO_ROOT}/kubernetes/kind" check-conflicting-clusters-stopped

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "kind check-health forwards PLATFORM_TFVARS to the health script" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" check-health STAGE=900 \
    PLATFORM_TFVARS="${BATS_TEST_TMPDIR}/override.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'build-tfvar-args.sh" --execute --format repeated --flag --var-file '* ]]
  [[ "${output}" == *'--optional-file "${PLATFORM_TFVARS:-}"'* ]]
  [[ "${output}" == *'run-diagnostic-check.sh" --execute '* ]]
  [[ "${output}" == *'--action check-health --stage "900"'* ]]
  [[ "${output}" == *'$vf'* ]]
}

@test "kind check-health forwards explicit read-only mode flags" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" check-health STAGE=900

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'run-diagnostic-check.sh" --execute '* ]]

  run make -n -C "${REPO_ROOT}/kubernetes/kind" check-health STAGE=900 DRY_RUN=1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'run-diagnostic-check.sh" --dry-run '* ]]
}

@test "kind test-idempotence supports dry-run without touching the cluster" {
  run make -C "${REPO_ROOT}/kubernetes/kind" test-idempotence STAGE=100 DRY_RUN=1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"INFO dry-run: would run apply/apply/plan idempotence checks for stack 'kind'"* ]]
  [[ "${output}" == *"stage 100"* ]]
}

@test "kind check-health forwards PLATFORM_BASE_TFVARS before PLATFORM_TFVARS" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" check-health STAGE=900 \
    PLATFORM_BASE_TFVARS="${BATS_TEST_TMPDIR}/base.tfvars" \
    PLATFORM_TFVARS="${BATS_TEST_TMPDIR}/override.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'build-tfvar-args.sh" --execute --format repeated --flag --var-file '* ]]
  [[ "${output}" == *'--optional-file "${PLATFORM_BASE_TFVARS:-}" --optional-file "${PLATFORM_TFVARS:-}"'* ]]
}

@test "kind rejects invalid explicit STAGE values for read-only checks with usage exit code" {
  run make -C "${REPO_ROOT}/kubernetes/kind" check-health STAGE=950

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Unknown STAGE=950. Expected one of: 100 200 300 400 500 600 700 800 900"* ]]
}

@test "check-cluster-health accepts repeated --var-file flags in dry-run mode" {
  override_tfvars="${BATS_TEST_TMPDIR}/override.tfvars"
  missing_env="${BATS_TEST_TMPDIR}/missing.env"
  : >"${override_tfvars}"

  run env PATH="/usr/bin:/bin" PLATFORM_ENV_FILE="${missing_env}" \
    "${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh" \
    --dry-run \
    --show-urls \
    --var-file "${override_tfvars}" \
    --var-file "${REPO_ROOT}/kubernetes/kind/targets/kind.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"INFO dry-run: would run stack-aware cluster health diagnostics"* ]]
}

@test "kind check-security forwards PLATFORM_TFVARS to the security script" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" 900 check-security PLATFORM_TFVARS="${BATS_TEST_TMPDIR}/override.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'build-tfvar-args.sh" --execute --format repeated --flag --var-file '* ]]
  [[ "${output}" == *'--optional-file "${PLATFORM_TFVARS:-}"'* ]]
  [[ "${output}" == *'check-security.sh" --execute '* ]]
  [[ "${output}" == *'check-security.sh" --execute $vf'* ]]
}

@test "kind check-app forwards ordered tfvars through the shared builder" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" check-app STAGE=900 APP=grafana \
    PLATFORM_BASE_TFVARS="${BATS_TEST_TMPDIR}/base.tfvars" \
    PLATFORM_TFVARS="${BATS_TEST_TMPDIR}/override.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'build-tfvar-args.sh" --execute --format repeated --flag --var-file '* ]]
  [[ "${output}" == *'--optional-file "${PLATFORM_BASE_TFVARS:-}" --optional-file "${PLATFORM_TFVARS:-}"'* ]]
  [[ "${output}" == *'operator-overrides.tfvars"'* ]]
  [[ "${output}" == *'KUBECONFIG="'* ]]
  [[ "${output}" == *'check-app.sh" --execute $vf --app "${APP}"'* ]]
}

@test "kind plan rejects invalid explicit STAGE values with usage exit code" {
  run make -C "${REPO_ROOT}/kubernetes/kind" plan STAGE=950

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Unknown STAGE=950. Expected one of: 100 200 300 400 500 600 700 800 900"* ]]
}

@test "kind apply refreshes kubeconfig after a successful apply" {
  run grep -Fn '"$(REFRESH_KIND_KUBECONFIG)" --execute; \' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind stage 900 apply waits for cluster health before browser SSO E2E verification" {
  tfvars="${BATS_TEST_TMPDIR}/stage900-sso.tfvars"
  write_tfvars "${tfvars}" \
    'enable_gateway_tls = true' \
    'enable_headlamp = true' \
    'enable_sso = true'

  run "${REPO_ROOT}/kubernetes/scripts/plan-post-apply-verification.sh" --execute \
    --variant-json "${REPO_ROOT}/kubernetes/variants/kind/variant.json" \
    --stage 900 \
    --var-file "${tfvars}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'check-health\ncheck-gateway-urls\ncheck-sso-e2e' ]
}

@test "kind gateway stages verify HTTPS entrypoints after cluster health" {
  tfvars="${BATS_TEST_TMPDIR}/stage800-gateway.tfvars"
  write_tfvars "${tfvars}" \
    'enable_gateway_tls = true' \
    'enable_headlamp = false' \
    'enable_sso = false'

  run "${REPO_ROOT}/kubernetes/scripts/plan-post-apply-verification.sh" --execute \
    --variant-json "${REPO_ROOT}/kubernetes/variants/kind/variant.json" \
    --stage 800 \
    --var-file "${tfvars}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'check-health\ncheck-gateway-urls' ]
}

@test "kind check-gateway-urls uses the split kind kubeconfig" {
  run grep -Fn 'KUBECONFIG="$(KUBECONFIG_PATH)" "$(STACK_DIR)/scripts/check-gateway-urls.sh" $(READONLY_MODE_FLAG) $$vf' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind check-app uses the split kind kubeconfig" {
  run grep -Fn 'KUBECONFIG="$(KUBECONFIG_PATH)" "$(STACK_DIR)/scripts/check-app.sh" $(READONLY_MODE_FLAG) $$vf --app "$${APP}"' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind stage 900 apply runs browser SSO E2E verification after a successful apply" {
  run sed -n '/if \[ \$\$rc -eq 0 \]; then/,/exit \$\$rc/p' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'post_apply_plan="$$( "$(PLAN_POST_APPLY_VERIFICATION)" --execute --variant-json "$(VARIANT_JSON)" --stage "$(STAGE)" "$${post_apply_args[@]}" )"'* ]] || return 1
  [[ "${output}" == *'run_step "post-apply-verification" "$(RUN_POST_APPLY_VERIFICATION)" --execute --variant-json "$(VARIANT_JSON)" --stage "$(STAGE)" --make-dir "$(abspath $(MAKEFILE_DIR))" <<< "$$post_apply_plan"'* ]] || return 1
}

@test "kind check-sso-e2e delegates SSO env projection and forwards it to Playwright" {
  run grep -Fn 'BUILD_SSO_E2E_ENV := $(K8S_SCRIPTS_DIR)/build-sso-e2e-env.sh' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '"$(BUILD_SSO_E2E_ENV)" --execute' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn 'KUBECONFIG_CONTEXT="$(KUBECONFIG_CONTEXT)" STAGE_TFVARS="$${STAGE_TFVARS}" STAGE_TFVARS_FILES="$${STAGE_TFVARS_FILES}"' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "platform service template includes Gateway API ingress starter manifests" {
  template_root="${REPO_ROOT}/templates/platform-service/content"

  run grep -Fxn '  - routing/httproutes.yaml' "${template_root}/kubernetes/kustomization.yaml"
  [ "${status}" -eq 0 ]

  run grep -Fn 'kind: HTTPRoute' "${template_root}/kubernetes/routing/httproutes.yaml"
  [ "${status}" -eq 0 ]

  run grep -Fn 'namespace: gateway-routes' "${template_root}/kubernetes/routing/httproutes.yaml"
  [ "${status}" -eq 0 ]

  run grep -Fn '${{ values.name }}.${{ environment }}.127.0.0.1.sslip.io' "${template_root}/kubernetes/routing/httproutes.yaml"
  [ "${status}" -eq 0 ]

  run grep -Fn 'kind: ReferenceGrant' "${template_root}/kubernetes/routing/httproutes.yaml"
  [ "${status}" -eq 0 ]
}

@test "platform service template permits platform gateway ingress to the frontend" {
  policy="${REPO_ROOT}/templates/platform-service/content/kubernetes/policies/cilium-frontend-backend.yaml"

  run grep -Fn 'k8s:io.kubernetes.pod.namespace: platform-gateway' "${policy}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'k8s:app.kubernetes.io/name: platform-gateway-nginx' "${policy}"
  [ "${status}" -eq 0 ]
}

@test "version checks cover the service template workflows and generated platform API pins" {
  root_check="${REPO_ROOT}/scripts/check-repo-version.sh"
  stack_check="${REPO_ROOT}/terraform/kubernetes/scripts/check-component-version.sh"

  run grep -Fn 'find "${REPO_ROOT}/templates" -path' "${root_check}"
  [ "${status}" -eq 0 ]

  run grep -Fn '${REPO_ROOT}/templates/platform-service/content/kubernetes/routing/httproutes.yaml' "${stack_check}"
  [ "${status}" -eq 0 ]

  run grep -Fn "uses floating ref" "${root_check}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'check_platform_manifest_api_version_pins' "${stack_check}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'gateway.networking.k8s.io/v1' "${stack_check}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'cilium.io/v2' "${stack_check}"
  [ "${status}" -eq 0 ]
}

@test "platform service template SHA-pins checkout action" {
  workflow="${REPO_ROOT}/templates/platform-service/content/.gitea/workflows/build.yaml"

  run grep -Fn 'actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd  # v6.0.2' "${workflow}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'persist-credentials: false' "${workflow}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'contents: read' "${workflow}"
  [ "${status}" -eq 0 ]
}

@test "kind scaffold-service target seeds a Gitea repo from the service template" {
  makefile="${REPO_ROOT}/kubernetes/kind/Makefile"

  run grep -Fn '"$(STACK_DIR)/scripts/scaffold-platform-service.sh" $(READONLY_MODE_FLAG) --name "$(NAME)"' "${makefile}"
  [ "${status}" -eq 0 ]

  run make -s -C "${REPO_ROOT}/kubernetes/kind" scaffold-service
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"NAME is required"* ]]

  run make -s -C "${REPO_ROOT}/kubernetes/kind" scaffold-service NAME=orders DRY_RUN=1
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"would create Gitea repository platform/orders from templates/platform-service"* ]]
}

@test "kind stage 900 apply runs browser SSO E2E inside the devcontainer" {
  tfvars="${BATS_TEST_TMPDIR}/devcontainer-stage900-sso.tfvars"
  write_tfvars "${tfvars}" \
    'enable_gateway_tls = true' \
    'enable_headlamp = true' \
    'enable_sso = true'

  run env PLATFORM_DEVCONTAINER=1 \
    "${REPO_ROOT}/kubernetes/scripts/plan-post-apply-verification.sh" --execute \
      --variant-json "${REPO_ROOT}/kubernetes/variants/kind/variant.json" \
      --stage 900 \
      --var-file "${tfvars}"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'check-health\ncheck-gateway-urls\ncheck-sso-e2e' ]
}

@test "kind check-sso-e2e no longer has a devcontainer carveout" {
  run grep -Fn 'ALLOW_DEVCONTAINER_BROWSER_E2E' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -ne 0 ]
}

@test "kind check-kubeconfig refreshes the split kind kubeconfig first" {
  run grep -Fn '$(MAKE) ensure-kind-kubeconfig >/dev/null; \' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind cluster-dependent read-only targets gate on assert-kind-active" {
  for target in check-health check-security check-gateway-stack check-cluster check-gateway-urls check-app check-sso check-sso-e2e check-sso-working show-urls; do
    run sed -n "/^${target}:/,/^\\.PHONY:/p" "${REPO_ROOT}/kubernetes/kind/Makefile"

    [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
    [[ "${output}" == *'$(MAKE) assert-kind-active >/dev/null'* ]]
  done

  grep -Fq 'GITEA_SYNC_ASSERT_TARGET = assert-kind-active' "${REPO_ROOT}/kubernetes/kind/Makefile"
  grep -Fq '$(MAKE) $(GITEA_SYNC_ASSERT_TARGET) >/dev/null' "${REPO_ROOT}/mk/k8s-variant-lifecycle.mk"
}

@test "gitea-sync names its own cluster, whatever the environment holds" {
  # Runs the shared recipe with its cluster checks stood in, and a sync script
  # that prints what it was given.
  local dir="${BATS_TEST_TMPDIR}/sync-recipe" variant
  mkdir -p "${dir}/stack/scripts"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "args=$* context=${KUBECONFIG_CONTEXT} images=${GITEA_SYNC_TARGET_TFVARS_FILE}."' \
    >"${dir}/stack/scripts/sync-gitea.sh"
  chmod +x "${dir}/stack/scripts/sync-gitea.sh"
  cat >"${dir}/Makefile" <<EOF
STACK_DIR := ${dir}/stack
STACK_RUNTIME_SCOPE := \$(SCOPE)
KUBECONFIG_CONTEXT := \$(SCOPE)-context
GITEA_SYNC_ASSERT_TARGET = stand-in
include ${REPO_ROOT}/mk/k8s-variant-lifecycle.mk
workflow-validate-stage check-platform-env check-kubeconfig stand-in:
	@:
EOF

  for variant in kind lima; do
    grep -Fxq "STACK_RUNTIME_SCOPE := ${variant}" "${REPO_ROOT}/kubernetes/${variant}/Makefile"
    run env STACK_RUNTIME_SCOPE=other GITEA_SYNC_TARGET_TFVARS_FILE=/other GITEA_SYNC_IMAGE_TFVARS=/other \
      make --no-print-directory -C "${dir}" gitea-sync SCOPE="${variant}"
    [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
    [ "${output}" = "args=--target ${variant} --execute context=${variant}-context images=." ] || { echo "${variant}: ${output}"; return 1; }
  done
  grep -Fxq 'GITEA_SYNC_IMAGE_TFVARS = $(KIND_OPERATOR_OVERRIDES_FILE)' "${REPO_ROOT}/kubernetes/kind/Makefile"
}

@test "each cluster's checks read the facts of its own last apply" {
  local variant print_facts="${BATS_TEST_TMPDIR}/print-facts.mk"
  printf 'print-facts:\n\t@echo "$(OPERATOR_FACTS_FILE)"\n' >"${print_facts}"
  for variant in kind lima; do
    # An exported value from another session must lose to the Makefile's.
    run env OPERATOR_FACTS_FILE=/another/cluster.json make -s -C "${REPO_ROOT}/kubernetes/${variant}" \
      -f Makefile -f "${print_facts}" MAKE_INTERNAL_GOALS=print-facts print-facts
    [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
    [ "${output}" = "${REPO_ROOT}/terraform/kubernetes/.run/${variant}/operator-facts.json" ] || { echo "${variant}: ${output}"; return 1; }
  done
}

@test "no shared script falls back to one cluster's runtime files" {
  # Scripts for kind alone may name kind; anything both clusters run may not.
  run git -C "${REPO_ROOT}" grep -nE ':-[^}]*(\.run/(kind|lima)|:-kind\}/)' -- 'terraform/kubernetes/scripts/*.sh' 'kubernetes/scripts/*.sh' 'scripts/*.sh' 'tests/kubernetes/**.sh' 'mk/*.mk'
  # The plugin build cache is shared by every target and only named after kind.
  [ -z "$(grep -v 'PLUGIN_BUILD_CONTEXT_ROOT=' <<<"${output}")" ] || { echo "${output}"; return 1; }
}

@test "kind check-version runs the active-variant assertion directly so it can report readiness" {
  run sed -n '/^check-version:/,/^\.PHONY:/p' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'"$(ASSERT_VARIANT_ACTIVE)" $(READONLY_MODE_FLAG)'* ]]
  [[ "${output}" != *'$(MAKE) assert-kind-active >/dev/null'* ]]
}

@test "kind exercise-oidc-recovery runs the explicit harness with format and force knobs" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" exercise-oidc-recovery \
    OIDC_RECOVERY_FORMAT=json \
    OIDC_RECOVERY_FORCE_MODE=kyverno-rollout

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'ensure-kind-kubeconfig >/dev/null'* ]]
  [[ "${output}" == *'assert-kind-active >/dev/null'* ]]
  [[ "${output}" == *'OIDC_RECOVERY_FORMAT="json"'* ]]
  [[ "${output}" == *'OIDC_RECOVERY_FORCE_MODE="kyverno-rollout"'* ]]
  [[ "${output}" == *'exercise-kind-oidc-recovery.sh" --execute'* ]]
}

@test "kind exports the absolute stack and config paths into Terraform" {
  run grep -Fn 'export TF_VAR_kind_stack_dir := $(abspath $(STACK_DIR))' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn 'export TF_VAR_kind_config_path := $(abspath $(STACK_DIR))/kind-config.yaml' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind uses the shared terragrunt make helpers for init plan and apply" {
  run grep -Fn 'include ../../mk/k8s-terragrunt.mk' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '@$(call tg_stack_init)' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '$(call tg_stack_plan,$$plan_args)' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '$(call tg_stack_apply,$$apply_args)' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "terragrunt reads the kind stack and config paths from the exported env vars" {
  run grep -Fn 'kind_stack_dir        = get_env("TF_VAR_kind_stack_dir", get_original_terragrunt_dir())' \
    "${REPO_ROOT}/terraform/kubernetes/terragrunt.hcl"

  [ "${status}" -eq 0 ]

  run grep -Fn 'kind_config_path      = get_env("TF_VAR_kind_config_path", "${get_original_terragrunt_dir()}/kind-config.yaml")' \
    "${REPO_ROOT}/terraform/kubernetes/terragrunt.hcl"

  [ "${status}" -eq 0 ]
}

@test "kind stage tfvars no longer hardcode a cache-relative kind config path" {
  run grep -REn 'kind_config_path[[:space:]]*=[[:space:]]*"./kind-config.yaml"' \
    "${REPO_ROOT}/kubernetes/kind/stages"

  [ "${status}" -ne 0 ]
}

@test "kind prereqs hard-blocks missing Docker Hardened Images credentials" {
  run grep -Fn 'echo "Memory preflight:"; \' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '"$(CHECK_MEMORY_PREFLIGHT)" $(READONLY_MODE_FLAG); \' "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ]

  run grep -Fn 'echo "Docker registry auth:"; \' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn 'if ! "$(CHECK_DOCKER_REGISTRY_AUTH)" --execute dhi.io "Docker Hardened Images (dhi.io)"; then \' "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ]

  run grep -Fn 'FAIL Docker Hardened Images (dhi.io) credentials are required (run: docker login dhi.io)' "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ]

  [ "${status}" -eq 0 ]
}

@test "kind prereqs only enforces dhi.io auth from the first hardened-image stage" {
  # The first stage whose own image list holds a dhi.io image.
  local tfvars stage images first=""
  for tfvars in "${REPO_ROOT}"/kubernetes/kind/stages/*.tfvars; do
    images="$("${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.sh" --execute --print-images \
      --image-list "${REPO_ROOT}/kubernetes/kind/preload-images.txt" \
      --tfvars "${tfvars}" --tfvars "${REPO_ROOT}/kubernetes/kind/targets/kind.tfvars" 2>/dev/null)"
    stage="$(basename "${tfvars}")"
    if grep -q '^dhi\.io/' <<<"${images}"; then first="${stage%%-*}"; break; fi
  done
  [ -n "${first}" ]
  run grep -Fxn "KIND_DHI_REQUIRED_FROM_STAGE ?= ${first}" "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ] || { echo "the first stage with a dhi.io image is ${first}"; return 1; }

  # Stages below the threshold must warn rather than exit non-zero.
  run grep -Fn 'WARN Docker Hardened Images (dhi.io) credentials are missing, but stage $$dhi_stage does not pull hardened images' "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ]

  # A bare `make prereqs` with no STAGE stays strict.
  run grep -Fn "''|*[!0-9]*) dhi_required=1 ;; \\" "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ]
}

@test "kind prereqs runs memory preflight before registry auth" {
  run bash -c 'prereqs=$(sed -n "/^prereqs:/,/^preload-images:/p" "$1"); memory_line=$(printf "%s\n" "$prereqs" | grep -n "Memory preflight" | head -n1 | cut -d: -f1); registry_line=$(printf "%s\n" "$prereqs" | grep -n "Docker registry auth" | head -n1 | cut -d: -f1); test -n "$memory_line" && test -n "$registry_line" && test "$memory_line" -lt "$registry_line"' _ \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind prereqs checks Playwright cache status after registry auth without hard install" {
  run bash -c 'prereqs=$(sed -n "/^prereqs:/,/^preload-images:/p" "$1"); registry_line=$(printf "%s\n" "$prereqs" | grep -n "Docker registry auth" | head -n1 | cut -d: -f1); docker_line=$(printf "%s\n" "$prereqs" | grep -n "Playwright Docker image cache" | head -n1 | cut -d: -f1); native_line=$(printf "%s\n" "$prereqs" | grep -n "ENSURE_PLAYWRIGHT_BROWSERS.*--check --execute" | head -n1 | cut -d: -f1); inspect_line=$(printf "%s\n" "$prereqs" | grep -n "docker image inspect" | head -n1 | cut -d: -f1); test -n "$registry_line" && test -n "$docker_line" && test -n "$native_line" && test -n "$inspect_line" && test "$registry_line" -lt "$docker_line" && test "$registry_line" -lt "$native_line" && test "$docker_line" -lt "$inspect_line"' _ \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind exposes a playwright-install target and help text" {
  run grep -Fn 'make playwright-install' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '.PHONY: playwright-install' "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ]

  run grep -Fn '"$(ENSURE_PLAYWRIGHT_BROWSERS)" --execute' "${REPO_ROOT}/kubernetes/kind/Makefile"
  [ "${status}" -eq 0 ]
}

@test "kind prereqs groups tool checks and does not run shell audit" {
  run env PATH="/usr/bin:/bin" make -C "${REPO_ROOT}/kubernetes/kind" prereqs STAGE=100

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Tool installation verification:"* ]]
  [[ "${output}" == *"Install hints:"* ]]
  [[ "${output}" != *"Shell audit:"* ]]
}

@test "kind and Lima prereqs need Go from the stage that builds the sample apps" {
  # Stand-ins for every tool but Go, and a container runtime that is not there, so
  # the run ends soon after the tool check.
  local bin="${BATS_TEST_TMPDIR}/no-go" tool variant
  mkdir -p "${bin}"
  for tool in $(sed -nE 's/^\t\t--(required|optional) ([a-z0-9-]+) .*/\2/p' "${REPO_ROOT}"/kubernetes/{kind,lima}/Makefile | sort -u); do
    printf '#!/bin/sh\nexit 1\n' >"${bin}/${tool}"
    chmod +x "${bin}/${tool}"
  done
  rm -f "${bin}/git" "${bin}/jq"
  ln -s "$(command -v git)" "${bin}/git"
  ln -s "$(command -v jq)" "${bin}/jq"
  if PATH="${bin}:/usr/bin:/bin" command -v go >/dev/null; then skip "Go is in /usr/bin"; fi

  for variant in kind lima; do
    run env PATH="${bin}:/usr/bin:/bin" "${MAKE_BIN:-make}" -C "${REPO_ROOT}/kubernetes/${variant}" prereqs STAGE=600
    [[ "${output}" == *"WARN go (missing, optional)"* ]] || { echo "${variant} 600: ${output}"; return 1; }
    run env PATH="${bin}:/usr/bin:/bin" "${MAKE_BIN:-make}" -C "${REPO_ROOT}/kubernetes/${variant}" prereqs STAGE=700
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Missing required tools: go"* ]] || { echo "${variant} 700: ${output}"; return 1; }
  done
}

@test "kind prereqs keeps kyverno in the optional host tool inventory" {
  run grep -Fn -- '--optional kyverno \' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind stack prereqs accepts stage 920 and warns when the host oMLX server is absent" {
  cat >"${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${*}" == *"/v1/models"* ]]; then
  exit 7
fi
exit 99
EOF
  chmod +x "${TEST_BIN}/curl"

  run env PATH="${TEST_BIN}:/usr/bin:/bin" LOCAL_OPENAI_BASE_URL=http://127.0.0.1:9/v1 \
    "${REPO_ROOT}/kubernetes/scripts/check-stack-prereqs.sh" --execute --stage 920 --required curl

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Local OpenAI-compatible model endpoint:"* ]]
  [[ "${output}" == *"http://127.0.0.1:9/v1"* ]]
  [[ "${output}" == *"host.docker.internal:8000"* ]]
  [[ "${output}" == *"start the oMLX OpenAI-compatible server"* ]]
}

@test "kind apply passes the selected stage into prereqs" {
  run bash -c 'sed -n "/^apply:/,/^\\.PHONY: readiness/p" "$1" | grep -F '"'"'$(MAKE) prereqs STAGE="$(STAGE)"'"'"'' _ \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind check-version can emit a combined machine-readable JSON report" {
  stub_stack="${BATS_TEST_TMPDIR}/stack"
  stub_scripts="${stub_stack}/scripts"
  kubeconfig_path="${BATS_TEST_TMPDIR}/kind-kind-local.yaml"
  status_stub="${BATS_TEST_TMPDIR}/platform-status.sh"
  mkdir -p "${stub_scripts}"
  : >"${kubeconfig_path}"

  cat >"${stub_scripts}/check-component-version.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"report":"components"}'
EOF
  chmod +x "${stub_scripts}/check-component-version.sh"

  cat >"${stub_scripts}/check-provider-version.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"report":"providers"}'
EOF
  chmod +x "${stub_scripts}/check-provider-version.sh"

  cat >"${TEST_BIN}/ensure-kind-kubeconfig.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/ensure-kind-kubeconfig.sh"

  cat >"${status_stub}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"overall_state":"running","active_variant_path":"kubernetes/kind","variants":{"kind":{"path":"kubernetes/kind","state":"running"},"lima":{"path":"kubernetes/lima","state":"absent"}}}'
EOF
  chmod +x "${status_stub}"

  cat >"${TEST_BIN}/kubectl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/kubectl"

  # --no-print-directory is required here: the JSON report is piped straight into
  # jq below, and make's "Entering directory" line would make it unparseable.
  run make --no-print-directory -C "${REPO_ROOT}/kubernetes/kind" check-version \
    STACK_DIR="${stub_stack}" \
    ENSURE_KIND_KUBECONFIG="${TEST_BIN}/ensure-kind-kubeconfig.sh" \
    PLATFORM_STATUS_SCRIPT="${status_stub}" \
    KUBECONFIG_PATH="${kubeconfig_path}" \
    CHECK_VERSION_FORMAT=json

  [ "${status}" -eq 0 ]

  run jq -r '.component_report.report + "|" + .provider_report.report' <<<"${output}"

  [ "${status}" -eq 0 ]
  [ "${output}" = "components|providers" ]
}

@test "kind check-version fails before the audit when another tracked variant owns the machine" {
  stub_stack="${BATS_TEST_TMPDIR}/stack"
  stub_scripts="${stub_stack}/scripts"
  status_stub="${BATS_TEST_TMPDIR}/platform-status.sh"
  log_file="${BATS_TEST_TMPDIR}/check-version.log"
  kubectl_log="${BATS_TEST_TMPDIR}/kubectl.log"
  mkdir -p "${stub_scripts}"

  cat >"${stub_scripts}/check-component-version.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'component audit invoked\n' >>"${log_file}"
EOF
  chmod +x "${stub_scripts}/check-component-version.sh"

  cat >"${stub_scripts}/check-provider-version.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'provider audit invoked\n' >>"${log_file}"
EOF
  chmod +x "${stub_scripts}/check-provider-version.sh"

  cat >"${TEST_BIN}/ensure-kind-kubeconfig.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/ensure-kind-kubeconfig.sh"

  cat >"${status_stub}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"overall_state":"running","active_variant_path":"kubernetes/lima","variants":{"kind":{"path":"kubernetes/kind","state":"absent"},"lima":{"path":"kubernetes/lima","state":"running"}}}'
EOF
  chmod +x "${status_stub}"

  cat >"${TEST_BIN}/kubectl" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'kubectl %s\n' "\$*" >>"${kubectl_log}"
exit 0
EOF
  chmod +x "${TEST_BIN}/kubectl"

  run make -C "${REPO_ROOT}/kubernetes/kind" check-version \
    STACK_DIR="${stub_stack}" \
    ENSURE_KIND_KUBECONFIG="${TEST_BIN}/ensure-kind-kubeconfig.sh" \
    PLATFORM_STATUS_SCRIPT="${status_stub}"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"currently owned by kubernetes/lima"* ]]
  [[ "${output}" == *"make -C kubernetes/lima stop-lima"* ]]
  [ ! -e "${log_file}" ]
  [ ! -e "${kubectl_log}" ]
}

@test "kind check-version still audits versions when multiple tracked variants are active" {
  stub_stack="${BATS_TEST_TMPDIR}/stack"
  stub_scripts="${stub_stack}/scripts"
  status_stub="${BATS_TEST_TMPDIR}/platform-status.sh"
  log_file="${BATS_TEST_TMPDIR}/check-version.log"
  kubectl_log="${BATS_TEST_TMPDIR}/kubectl.log"
  mkdir -p "${stub_scripts}"

  cat >"${stub_scripts}/check-component-version.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'component audit invoked\n' >>"${log_file}"
printf 'component audit ok\n'
EOF
  chmod +x "${stub_scripts}/check-component-version.sh"

  cat >"${stub_scripts}/check-provider-version.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'provider audit invoked\n' >>"${log_file}"
printf 'provider audit ok\n'
EOF
  chmod +x "${stub_scripts}/check-provider-version.sh"

  cat >"${TEST_BIN}/ensure-kind-kubeconfig.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/ensure-kind-kubeconfig.sh"

  cat >"${status_stub}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"overall_state":"conflict","active_variant_path":null,"variants":{"kind":{"path":"kubernetes/kind","state":"running"},"lima":{"path":"kubernetes/lima","state":"absent"}}}'
EOF
  chmod +x "${status_stub}"

  cat >"${TEST_BIN}/kubectl" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'kubectl %s\n' "\$*" >>"${kubectl_log}"
exit 0
EOF
  chmod +x "${TEST_BIN}/kubectl"

  run make -C "${REPO_ROOT}/kubernetes/kind" check-version \
    STACK_DIR="${stub_stack}" \
    ENSURE_KIND_KUBECONFIG="${TEST_BIN}/ensure-kind-kubeconfig.sh" \
    PLATFORM_STATUS_SCRIPT="${status_stub}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'WARN Multiple tracked platform surfaces are active on this machine; continuing with version audits.\nRunning component and chart version audit...'* ]]
  [[ "${output}" == *"Running component and chart version audit..."* ]]
  [[ "${output}" == *"component audit ok"* ]]
  [[ "${output}" == *"provider audit ok"* ]]
  run cat "${log_file}"
  [ "${output}" = $'component audit invoked\nprovider audit invoked' ]
  [ ! -e "${kubectl_log}" ]
}

@test "kind check-version positively reports that the expected cluster is active before the audit" {
  stub_stack="${BATS_TEST_TMPDIR}/stack"
  stub_scripts="${stub_stack}/scripts"
  kubeconfig_path="${BATS_TEST_TMPDIR}/kind-kind-local.yaml"
  status_stub="${BATS_TEST_TMPDIR}/platform-status.sh"
  mkdir -p "${stub_scripts}"
  : >"${kubeconfig_path}"

  cat >"${stub_scripts}/check-component-version.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'component audit ok\n'
EOF
  chmod +x "${stub_scripts}/check-component-version.sh"

  cat >"${stub_scripts}/check-provider-version.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'provider audit ok\n'
EOF
  chmod +x "${stub_scripts}/check-provider-version.sh"

  cat >"${TEST_BIN}/ensure-kind-kubeconfig.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/ensure-kind-kubeconfig.sh"

  cat >"${status_stub}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"overall_state":"running","active_variant_path":"kubernetes/kind","variants":{"kind":{"path":"kubernetes/kind","state":"running"},"lima":{"path":"kubernetes/lima","state":"absent"}}}'
EOF
  chmod +x "${status_stub}"

  cat >"${TEST_BIN}/kubectl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/kubectl"

  run make -C "${REPO_ROOT}/kubernetes/kind" check-version \
    STACK_DIR="${stub_stack}" \
    ENSURE_KIND_KUBECONFIG="${TEST_BIN}/ensure-kind-kubeconfig.sh" \
    PLATFORM_STATUS_SCRIPT="${status_stub}" \
    KUBECONFIG_PATH="${kubeconfig_path}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"kubernetes/kind is the active variant on this machine"* ]]
  [[ "${output}" == *"Proceeding with checks."* ]]
  [[ "${output}" == *"Running component and chart version audit..."* ]]
  [[ "${output}" == *"component audit ok"* ]]
}

@test "kind test-shell delegates to repo shell validation and shellcheck" {
  stub_root="${BATS_TEST_TMPDIR}/repo-root"
  log_file="${BATS_TEST_TMPDIR}/kind-test-shell.log"
  mkdir -p "${stub_root}/scripts"

  cat >"${stub_root}/scripts/check-bash32-compat.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'bash32 %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${stub_root}/scripts/check-bash32-compat.sh"

  cat >"${stub_root}/scripts/audit-shell-scripts.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'shell-audit %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${stub_root}/scripts/audit-shell-scripts.sh"

  cat >"${TEST_BIN}/shellcheck" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'shellcheck %s\n' "\$*" >>"${log_file}"
EOF
  chmod +x "${TEST_BIN}/shellcheck"

  run make -C "${REPO_ROOT}/kubernetes/kind" test-shell REPO_ROOT="${stub_root}"

  [ "${status}" -eq 0 ]

  run cat "${log_file}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'bash32 --execute'* ]]
  [[ "${output}" == *$'shell-audit --execute --path scripts/audit-shell-scripts.sh --path scripts/lib --path scripts/suggest-make-goal.sh --path kubernetes/scripts --path kubernetes/kind/scripts --path terraform/kubernetes/scripts'* ]]
  [[ "${output}" == *"shellcheck ${REPO_ROOT}/kubernetes/kind/scripts/"* ]]
  [[ "${output}" == *"../../terraform/kubernetes/scripts/check-cluster-health.sh"* ]]
  [[ "${output}" == *"../../terraform/kubernetes/scripts/check-component-version.sh"* ]]
}

@test "kind test gives the OpenTofu phase enough time for the full module suite" {
  run make -n -C "${REPO_ROOT}/kubernetes/kind" test

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'run-opentofu-tests.sh" --execute --module-dir "../../terraform/kubernetes" --timeout-seconds "600"'* ]]
}

@test "kind ensure-kind-running revives a stopped cluster before terraform" {
  state_file="${BATS_TEST_TMPDIR}/docker-state"
  printf 'stopped' >"${state_file}"

  cat >"${TEST_BIN}/docker" <<EOF
#!/usr/bin/env bash
set -euo pipefail
state_file="${state_file}"
cmd="\${1:-}"
shift || true
case "\${cmd}" in
  info)
    exit 0
    ;;
  ps)
    include_all=0
    while [[ \$# -gt 0 ]]; do
      case "\$1" in
        -a)
          include_all=1
          shift
          ;;
        --format)
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    if [[ "\${include_all}" == "1" ]]; then
      printf '%s\n' kind-local-control-plane kind-local-worker
      exit 0
    fi
    if [[ "\$(cat "\${state_file}")" == "running" ]]; then
      printf '%s\n' kind-local-control-plane kind-local-worker
    fi
    exit 0
    ;;
  start)
    printf 'running' >"\${state_file}"
    exit 0
    ;;
esac
exit 1
EOF
  chmod +x "${TEST_BIN}/docker"

  cat >"${TEST_BIN}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "get" && "${2:-}" == "clusters" ]]; then
  printf '%s\n' kind-local
  exit 0
fi
if [[ "${1:-}" == "export" && "${2:-}" == "kubeconfig" ]]; then
  kubeconfig=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --kubeconfig)
        kubeconfig="$2"
        shift 2
        ;;
      *)
        shift
        ;;
    esac
  done
  mkdir -p "$(dirname "${kubeconfig}")"
  cat >"${kubeconfig}" <<'YAML'
apiVersion: v1
clusters: []
contexts: []
current-context: ""
kind: Config
preferences: {}
users: []
YAML
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/kind"

  cat >"${TEST_BIN}/kubectl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
args="$*"
if [[ "${args}" == *"config get-contexts"* ]]; then
  exit 0
fi
if [[ "${args}" == *"config use-context"* ]]; then
  exit 0
fi
if [[ "${args}" == *"get --raw=/readyz"* ]]; then
  exit 0
fi
if [[ "${args}" == *"get nodes -o wide"* ]]; then
  printf '%s\n' 'NAME STATUS ROLES AGE VERSION'
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/kubectl"

  cat >"${TEST_BIN}/lsof" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 1
EOF
  chmod +x "${TEST_BIN}/lsof"

  cat >"${TEST_BIN}/ps" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/ps"

  cat >"${TEST_BIN}/limactl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/limactl"

  run env \
    KUBECONFIG_HELPER=/bin/true \
    KUBECONFIG_PATH="${BATS_TEST_TMPDIR}/kind-kind-local.yaml" \
    DEFAULT_KUBECONFIG_PATH="${BATS_TEST_TMPDIR}/config" \
    make -C "${REPO_ROOT}/kubernetes/kind" ensure-kind-running

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"kind-local exists but is stopped; starting node containers..."* ]]
  [[ "${output}" == *"kind-local is running again."* ]]
  [[ "$(cat "${state_file}")" == "running" ]]
}

@test "kind prereqs revives stopped kind before kubeconfig validation" {
  run bash -c 'prereqs=$(sed -n "/^prereqs:/,/^preload-images:/p" "$1"); ensure_line=$(printf "%s\n" "$prereqs" | grep -n "\$(MAKE) ensure-kind-running" | head -n1 | cut -d: -f1); kubeconfig_line=$(printf "%s\n" "$prereqs" | grep -n "\$(MAKE) check-kubeconfig" | head -n1 | cut -d: -f1); test -n "$ensure_line" && test -n "$kubeconfig_line" && test "$ensure_line" -lt "$kubeconfig_line"' _ \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind start does not print misleading node listing failures" {
  run bash -c 'sed -n "/^start-kind:/,/^start:/p" "$1" | grep -F "get nodes -o wide" || true' _ \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "kind start leaves already-running nodes alone instead of failing the port check" {
  docker_log="${BATS_TEST_TMPDIR}/docker.log"

  # Both nodes are already up and publish the cluster's own host ports.
  cat >"${TEST_BIN}/docker" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >>"${docker_log}"
case "\${1:-}" in
  info) exit 0 ;;
  ps) printf '%s\n' kind-local-control-plane kind-local-worker ;;
  start) exit 0 ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "${TEST_BIN}/docker"

  # Every port looks taken, so running the host port check would fail.
  cat >"${TEST_BIN}/lsof" <<'EOF'
#!/usr/bin/env bash
printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n'
printf 'com.docke 1 user 1u IPv4 0x1 0t0 TCP 127.0.0.1:443 (LISTEN)\n'
EOF
  chmod +x "${TEST_BIN}/lsof"

  for stub in limactl ps; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${TEST_BIN}/${stub}"
    chmod +x "${TEST_BIN}/${stub}"
  done

  run make -C "${REPO_ROOT}/kubernetes/kind" start-kind \
    ENSURE_NODE_HOST_ALIAS=true \
    ENSURE_KIND_KUBECONFIG=true

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"kind-local node containers are already running."* ]]
  [[ "${output}" != *"already in use"* ]]
  run grep -c '^start' "${docker_log}"
  [ "${output}" = "0" ]
}

@test "kind check-kind-state refuses to continue when a local terraform lock remains" {
  state_file="${BATS_TEST_TMPDIR}/terraform.tfstate"
  cat >"${state_file}" <<'EOF'
{
  "version": 4,
  "resources": [
    {
      "type": "terraform_data",
      "name": "kind_cluster",
      "instances": [{}]
    }
  ]
}
EOF
  cat >"${state_file%/*}/.terraform.tfstate.lock.info" <<'EOF'
{"ID":"test-lock","Operation":"OperationTypeApply","Who":"tester","Created":"2026-05-02T06:07:31Z"}
EOF

  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "info" ]]; then
  exit 0
fi
exit 0
EOF
  chmod +x "${TEST_BIN}/docker"

  cat >"${TEST_BIN}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "get" && "${2:-}" == "clusters" ]]; then
  printf 'kind-local\n'
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/kind"

  run make -C "${REPO_ROOT}/kubernetes/kind" check-kind-state STATE_FILE="${state_file}"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"terraform state lock remains"* ]]
  [[ "${output}" == *".terraform.tfstate.lock.info"* ]]
  [[ "${output}" == *"Lock: OperationTypeApply; tester; 2026-05-02T06:07:31Z"* ]]
  [[ "${output}" == *"Refusing to continue while the previous Terraform/OpenTofu operation may still be active"* ]]
}

write_live_kind_stubs() {
  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "${TEST_BIN}/docker"

  cat >"${TEST_BIN}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "get" && "${2:-}" == "clusters" ]]; then
  printf 'kind-local\n'
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/kind"
}

@test "kind check-kind-state sends retired tehcyx/kind state to reset" {
  state_file="${BATS_TEST_TMPDIR}/terraform.tfstate"
  printf '%s\n' '{"version":4,"resources":[{"type":"kind_cluster","name":"local","instances":[{}]}]}' >"${state_file}"
  write_live_kind_stubs

  run make -C "${REPO_ROOT}/kubernetes/kind" check-kind-state STATE_FILE="${state_file}"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"retired tehcyx/kind kind_cluster.local[0]"* ]]
  [[ "${output}" == *"make -C kubernetes/kind reset AUTO_APPROVE=1"* ]]
}

@test "kind check-kind-state accepts state tracking the kind CLI cluster" {
  state_file="${BATS_TEST_TMPDIR}/terraform.tfstate"
  printf '%s\n' '{"version":4,"resources":[{"type":"terraform_data","name":"kind_cluster","instances":[{}]}]}' >"${state_file}"
  write_live_kind_stubs

  run make -C "${REPO_ROOT}/kubernetes/kind" check-kind-state STATE_FILE="${state_file}"

  [ "${status}" -eq 0 ]
}

@test "kind state-reset removes only the local terraform lock" {
  state_dir="${BATS_TEST_TMPDIR}/state"
  mkdir -p "${state_dir}"
  lock_file="${state_dir}/.terraform.tfstate.lock.info"
  state_file="${state_dir}/terraform.tfstate"
  printf '{"version":4}\n' >"${state_file}"
  cat >"${lock_file}" <<'EOF'
{"ID":"test-lock","Operation":"OperationTypePlan","Who":"tester","Created":"2026-05-02T10:21:33Z"}
EOF

  run make -C "${REPO_ROOT}/kubernetes/kind" state-reset STATE_LOCK_FILE="${lock_file}" AUTO_APPROVE=1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"This will remove the Terraform/OpenTofu state lock only"* ]]
  [[ "${output}" == *"Lock: OperationTypePlan; tester; 2026-05-02T10:21:33Z"* ]]
  [[ "${output}" == *"OK   Removed Terraform/OpenTofu state lock: ${lock_file}"* ]]
  [ -f "${state_file}" ]
  [ ! -e "${lock_file}" ]
}

@test "kind check-kind-state warns with restore command for zero-byte live state" {
  state_dir="${BATS_TEST_TMPDIR}/state"
  state_file="${state_dir}/terraform.tfstate"
  snapshot_dir="${state_dir}/snapshots"
  mkdir -p "${snapshot_dir}"
  : >"${state_file}"
  printf '{"version":4}\n' >"${snapshot_dir}/terraform.tfstate.20260101T000001Z.1.snapshot"

  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "info" ]]; then
  exit 0
fi
exit 0
EOF
  chmod +x "${TEST_BIN}/docker"

  cat >"${TEST_BIN}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "get" && "${2:-}" == "clusters" ]]; then
  printf 'kind-local\n'
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/kind"

  run make -C "${REPO_ROOT}/kubernetes/kind" check-kind-state STATE_FILE="${state_file}"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"WARN live Terraform/OpenTofu state is zero bytes: ${state_file}"* ]]
  [[ "${output}" == *"WARN restore explicitly with: make -C kubernetes/kind state-restore AUTO_APPROVE=1"* ]]
  [[ "${output}" == *"Refusing to continue against a live cluster with zero-byte state."* ]]
}

@test "kind exposes state snapshot and guarded restore targets" {
  run grep -Fn 'SNAPSHOT_TFSTATE := $(abspath $(K8S_SCRIPTS_DIR)/snapshot-tfstate.sh)' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '.PHONY: state-snapshot' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '"$(SNAPSHOT_TFSTATE)" --execute \' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '.PHONY: state-restore' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]

  run grep -Fn '"$(SNAPSHOT_TFSTATE)" --restore $(STATE_RESTORE_MODE_FLAG) \' "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind apply snapshots local state before terragrunt apply" {
  makefile="${REPO_ROOT}/kubernetes/kind/Makefile"

  run grep -Fn 'run_step "state-snapshot" "$(SNAPSHOT_TFSTATE)" --execute --state-file "$(TG_STATE_PATH)" --keep "$(TFSTATE_SNAPSHOT_KEEP)" --restore-command "$(STATE_RESTORE_COMMAND)"; \' \
    "${makefile}"

  [ "${status}" -eq 0 ]

  run bash -c 'state_line=$(grep -n "run_step \"state-snapshot\"" "$1" | head -n 1 | cut -d: -f1); apply_line=$(grep -n "profile_run_step \"terragrunt-apply\"" "$1" | head -n 1 | cut -d: -f1); test "${state_line}" -lt "${apply_line}"' _ \
    "${makefile}"

  [ "${status}" -eq 0 ]
}

@test "kind apply annotates non-profile terragrunt apply progress without changing wrapped exit status" {
  makefile="${REPO_ROOT}/kubernetes/kind/Makefile"

  run grep -Fn 'tg_apply 2>&1 | "$(ANNOTATE_APPLY_PROGRESS)" --execute; \' \
    "${makefile}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'profile_run_step "terragrunt-apply" tg_apply_with_progress; \' \
    "${makefile}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'tg_apply_with_progress | tee "$$tmp_log"; \' \
    "${makefile}"
  [ "${status}" -eq 0 ]

  run grep -Fn 'rc=$${PIPESTATUS[0]}; \' \
    "${makefile}"
  [ "${status}" -eq 0 ]
}

@test "kind help documents KIND_APPLY_PROGRESS toggle" {
  run make -C "${REPO_ROOT}/kubernetes/kind" help

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"KIND_APPLY_PROGRESS=0"* ]]
}

@test "kind state-reset fails clearly without auto approval in non-interactive mode" {
  state_dir="${BATS_TEST_TMPDIR}/state"
  mkdir -p "${state_dir}"
  lock_file="${state_dir}/.terraform.tfstate.lock.info"
  printf '{"Operation":"OperationTypePlan"}\n' >"${lock_file}"

  run make -C "${REPO_ROOT}/kubernetes/kind" state-reset STATE_LOCK_FILE="${lock_file}"

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"ABORTED: state reset requires AUTO_APPROVE=1 in non-interactive mode"* ]]
  [ -e "${lock_file}" ]
}

@test "kind reset prepares invalid kubeconfigs for cleanup instead of blindly backing them up" {
  run grep -Fn '"$(RESET_KUBECONFIG_CONTEXT)" --execute --kubeconfig "$$KUBECONFIG_PATH"' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind reset executes the cluster delete helper instead of previewing it" {
  run grep -Fn '"$(DELETE_KIND_CLUSTER)" --execute --name "$$CLUSTER_NAME"' \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
}

@test "kind ensure-kind-running fails before docker start when planned host ports are occupied" {
  state_file="${BATS_TEST_TMPDIR}/docker-state"
  printf 'stopped' >"${state_file}"

  cat >"${TEST_BIN}/docker" <<EOF
#!/usr/bin/env bash
set -euo pipefail
state_file="${state_file}"
cmd="\${1:-}"
shift || true
case "\${cmd}" in
  ps)
    include_all=0
    while [[ \$# -gt 0 ]]; do
      case "\$1" in
        -a)
          include_all=1
          shift
          ;;
        --format)
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    if [[ "\${include_all}" == "1" ]]; then
      printf '%s\n' kind-local-control-plane kind-local-worker
      exit 0
    fi
    if [[ "\$(cat "\${state_file}")" == "running" ]]; then
      printf '%s\n' kind-local-control-plane kind-local-worker
    fi
    exit 0
    ;;
  start)
    printf 'running' >"\${state_file}"
    exit 0
    ;;
esac
exit 1
EOF
  chmod +x "${TEST_BIN}/docker"

  cat >"${TEST_BIN}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "get" && "${2:-}" == "clusters" ]]; then
  printf '%s\n' kind-local
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/kind"

  cat >"${TEST_BIN}/kubectl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/kubectl"

  cat >"${TEST_BIN}/lsof" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == *"-iTCP:30080"* ]]; then
  cat <<'OUT'
COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME
limactl 13774 nick   29u  IPv4 0xdeadbeef      0t0  TCP 127.0.0.1:30080 (LISTEN)
OUT
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/lsof"

  cat >"${TEST_BIN}/ps" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/ps"

  cat >"${TEST_BIN}/limactl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/limactl"

  run env \
    KUBECONFIG_HELPER=/bin/true \
    KUBECONFIG_PATH="${BATS_TEST_TMPDIR}/kind-kind-local.yaml" \
    DEFAULT_KUBECONFIG_PATH="${BATS_TEST_TMPDIR}/config" \
    make -C "${REPO_ROOT}/kubernetes/kind" ensure-kind-running

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"FAIL argocd host port 127.0.0.1:30080 is already in use"* ]]
  [[ "${output}" != *"Starting kind-local node containers..."* ]]
  [[ "$(cat "${state_file}")" == "stopped" ]]
}

@test "stage monotonicity check passes for the current stage files" {
  run make -C "${REPO_ROOT}/kubernetes/kind" check-stage-monotonicity

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"OK   stage monotonicity"* ]]
}

@test "kind stages 500 and later default to app-of-apps control" {
  run grep -Eq '^enable_app_of_apps[[:space:]]*=' "${REPO_ROOT}/kubernetes/kind/stages/400-argocd.tfvars"
  [ "${status}" -ne 0 ]

  for stage_file in \
    500-gitea.tfvars \
    600-policies.tfvars \
    700-app-repos.tfvars \
    800-gateway-tls.tfvars \
    900-sso.tfvars
  do
    run grep -Eq '^enable_app_of_apps[[:space:]]*=[[:space:]]*true$' \
      "${REPO_ROOT}/kubernetes/kind/stages/${stage_file}"
    [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  done
}

@test "Headlamp direct Application is disabled in app-of-apps mode" {
  headlamp_tf="${REPO_ROOT}/terraform/kubernetes/headlamp.tf"

  run bash -lc "grep -F 'count = var.enable_headlamp && var.enable_argocd && !var.enable_app_of_apps ? 1 : 0' '${headlamp_tf}'"

  [ "${status}" -eq 0 ]
}

@test "kind host port preflight passes when no listeners are present" {
  cat >"${TEST_BIN}/lsof" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 1
EOF
  chmod +x "${TEST_BIN}/lsof"

  run make -C "${REPO_ROOT}/kubernetes/kind" check-kind-host-ports STAGE=100

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"OK   kind host ports available:"* ]]
}

@test "kind host port preflight reports listener conflicts with overridden tfvars" {
  cat >"${TEST_BIN}/lsof" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == *"-iTCP:4443"* ]]; then
  cat <<'OUT'
COMMAND     PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
com.docke 27719 nick  168u  IPv6 0xdeadbeef      0t0  TCP *:4443 (LISTEN)
OUT
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/lsof"

  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "ps" ]]; then
  printf '%s\n' $'laemp-test-debian\t0.0.0.0:4443->443/tcp, [::]:4443->443/tcp'
  exit 0
fi
exit 1
EOF
  chmod +x "${TEST_BIN}/docker"

  override_file="${BATS_TEST_TMPDIR}/kind-port-overrides.tfvars"
  cat >"${override_file}" <<'EOF'
gateway_https_host_port = 4443
EOF

  run env PLATFORM_TFVARS="${override_file}" make -C "${REPO_ROOT}/kubernetes/kind" check-kind-host-ports STAGE=100

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"FAIL gateway-https host port 127.0.0.1:4443 is already in use"* ]]
  [[ "${output}" == *"Planned mapping: gateway_https_host_port=4443"* ]]
  [[ "${output}" == *"Conflicting Docker publishers:"* ]]
  [[ "${output}" == *"laemp-test-debian: 0.0.0.0:4443->443/tcp, [::]:4443->443/tcp"* ]]
  [[ "${output}" == *"TCP *:4443 (LISTEN)"* ]]
}

@test "kind host port preflight reports overlapping planned host ports" {
  cat >"${TEST_BIN}/lsof" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 1
EOF
  chmod +x "${TEST_BIN}/lsof"

  override_file="${BATS_TEST_TMPDIR}/kind-port-overlap.tfvars"
  cat >"${override_file}" <<'EOF'
gateway_https_host_port = 30080
EOF

  run env PLATFORM_TFVARS="${override_file}" make -C "${REPO_ROOT}/kubernetes/kind" check-kind-host-ports STAGE=100

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"FAIL planned kind host port overlap: gateway-https (127.0.0.1:30080) conflicts with argocd (127.0.0.1:30080)"* ]]
}

@test "kind target profile namespaces shared terraform runtime artifacts" {
  run grep -En 'runtime_artifact_scope += "kind"' \
    "${REPO_ROOT}/kubernetes/kind/targets/kind.tfvars"

  [ "${status}" -eq 0 ]
}

@test "kind reset cleans only the kind runtime artifact scope" {
  run grep -Fn 'rm -rf "$(STACK_RUNTIME_DIR)"' \
    "${REPO_ROOT}/mk/k8s-variant-lifecycle.mk"

  [ "${status}" -eq 0 ]

  run grep -Fn 'rm -rf "$(STACK_DIR)/.run"' \
    "${REPO_ROOT}/mk/k8s-variant-lifecycle.mk" \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -ne 0 ]
}

@test "kind reset does not stop other platform runtimes" {
  run bash -c 'sed -n "/^reset:/,/^env:/p" "$1" | grep -E "STOP_PLATFORM_RUNTIMES|Stopping conflicting platform runtimes|Stop conflicting Lima runtimes" || true' _ \
    "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "kind refuses --just-print for plan and apply at parse time" {
  # Deliberately a static assertion, not a behavioural one. Running
  # `make -n apply` to observe the refusal would perform a real stage apply if
  # the guard ever regressed, because that is precisely the defect being
  # guarded. The guard must also be parse-time: a recipe line would itself be
  # skipped under -n.
  run grep -n "KIND_DRY_RUN_REQUESTED" "${REPO_ROOT}/kubernetes/kind/Makefile"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"findstring n,\$(firstword -\$(MAKEFLAGS))"* ]]

  run bash -lc "grep -A6 'ifneq (\$(KIND_DRY_RUN_REQUESTED),)' '${REPO_ROOT}/kubernetes/kind/Makefile'"

  [ "${status}" -eq 0 ]
  # The goal set is filtered from KIND_DRY_RUN_UNSAFE_GOALS, not spelled inline.
  # This assertion named `plan apply` literally until #199 widened the guard to
  # six targets via that variable, and went red unnoticed because this file sits
  # outside CI_BATS_TESTS. Which goals are covered is asserted by the test below;
  # here we only check the guard is wired to the list and refuses at make level.
  [[ "${output}" == *"filter \$(KIND_DRY_RUN_UNSAFE_GOALS),\$(MAKECMDGOALS)"* ]]
  [[ "${output}" == *"\$(error"* ]]
}

@test "the dry-run refusal covers every target known to mutate under --just-print" {
  # Deliberately an explicit list check, not auto-detection. A first attempt
  # derived the set by grepping recipe bodies for mutating commands; it silently
  # passed when targets were removed from the guard, because the terragrunt call
  # goes through $(call tg_stack_apply,...) and the word never appears. A guard
  # that cannot fail is worse than none, so the list is asserted directly and
  # adding a target is a review step, recorded in section 12.
  run bash -lc "sed -n 's/^KIND_DRY_RUN_UNSAFE_GOALS := //p' '${REPO_ROOT}/kubernetes/kind/Makefile'"

  [ "${status}" -eq 0 ]
  for goal in apply plan prereqs reset start-kind sync-image-cache; do
    [[ " ${output} " == *" ${goal} "* ]] || {
      echo "goal ${goal} missing from KIND_DRY_RUN_UNSAFE_GOALS" >&2
      return 1
    }
  done
}
