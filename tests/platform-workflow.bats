#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/scripts/platform-workflow.sh"
}

@test "invalid output cannot overwrite an existing saved profile" {
  profiles_dir="${BATS_TEST_TMPDIR}/profiles"
  options_file="${BATS_TEST_TMPDIR}/options.json"
  mkdir -p "${profiles_dir}"
  profile="${profiles_dir}/review.tfvars"
  printf 'reviewed content\n' > "${profile}"

  run env PLATFORM_WORKFLOW_OPTIONS_FILE="${options_file}" "${SCRIPT}" save-profile --execute \
    --variant kind --stage 700 --app sentiment=off \
    --profile-name review --profiles-dir "${profiles_dir}" --output invalid

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Invalid --output"* ]]
  [ "$(cat "${profile}")" = "reviewed content" ]
  [ ! -e "${options_file}" ]
}

@test "platform workflow options exposes stable json choices" {
  run "${SCRIPT}" options --execute --output json

  [ "${status}" -eq 0 ]
  options_json="${output}"
  run jq -r '.variants | map(.id) | join(",")' <<<"${options_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "kind,lima" ]

  run jq -r '.variants[0].path, .variants[0].class, .contexts[0].id, (.source_precedence | join(">"))' <<<"${options_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'kubernetes/kind\nlocal-created-cluster\nlocal-substrate\nstage_baseline>variant_defaults>resource_profile>image_distribution>network_profile>observability_stack>identity_stack>app_set>custom_overrides' ]

  run jq -r '.status_facets | join(",")' <<<"${options_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "cluster-access,nodes,cni,ingress,gitops,apps,observability,identity,logs" ]

  run "${SCRIPT}" options --execute --output json
  [ "${status}" -eq 0 ]
  [[ "${output}" == *'"id": "700"'* ]]
  [[ "${output}" == *'"id": "900"'* ]]
  [[ "${output}" == *'"sentiment"'* ]]
  [[ "${output}" == *'"subnetcalc"'* ]]
  [[ "${output}" == *'"preset_groups"'* ]]
  [[ "${output}" == *'"local-idp-16gb"'* ]]

  run jq -r '.presets[] | select(.group == "network_profile" and .id == "cilium") | .variants | join(",")' <<<"${options_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "kind,lima" ]
}

@test "platform workflow options avoids preview command setup" {
  test_bin="${BATS_TEST_TMPDIR}/bin"
  jq_log="${BATS_TEST_TMPDIR}/jq-options.log"
  real_jq="$(command -v jq)"
  mkdir -p "${test_bin}"

  cat >"${test_bin}/jq" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >>"${jq_log}"
exec "${real_jq}" "\$@"
EOF
  chmod +x "${test_bin}/jq"

  run env PATH="${test_bin}:${PATH}" "${SCRIPT}" options --execute --output json

  [ "${status}" -eq 0 ]
  registry_lookups="$(grep -c '.variant_contract | .registry.' "${jq_log}" || true)"
  action_metadata_lookups="$(grep -c '.action_metadata' "${jq_log}" || true)"
  [ "${registry_lookups}" -eq 0 ]
  [ "${action_metadata_lookups}" -eq 0 ]
}

@test "platform workflow preview generates app override tfvars and command" {
  tfvars_file="${BATS_TEST_TMPDIR}/operator/kind-stage700-no-sentiment.tfvars"

  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 700 \
    --action apply \
    --app sentiment=off \
    --app subnetcalc=on \
    --tfvars-file "${tfvars_file}" \
    --auto-approve

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Variant: kind (kubernetes/kind)"* ]]
  [[ "${output}" != *"Legacy target:"* ]]
  [[ "${output}" == *"Stage: 700"* ]]
  [[ "${output}" == *"Generated tfvars: ${tfvars_file}"* ]]
  [[ "${output}" == *"# Variant: kind, stage: 700"* ]]
  [[ "${output}" == *"enable_app_repo_sentiment = false"* ]]
  [[ "${output}" == *"enable_app_repo_subnetcalc = true"* ]]
  [[ "${output}" == *"PLATFORM_TFVARS=${tfvars_file}"* ]]
  [[ "${output}" == *"make -C kubernetes/kind 700 apply AUTO_APPROVE=1"* ]]

  run cat "${tfvars_file}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"enable_app_repo_sentiment = false"* ]]
  [[ "${output}" == *"enable_app_repo_subnetcalc = true"* ]]
}

@test "platform workflow accepts subcommand-first invocation under nounset" {
  run bash -u "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 700 \
    --action plan \
    --app sentiment=off \
    --output json

  [ "${status}" -eq 0 ]
  run jq -r '.command' <<<"${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"PLATFORM_TFVARS="* ]]
  [[ "${output}" == *"make -C kubernetes/kind 700 plan"* ]]
}

@test "platform workflow preview omits tfvars when no overrides are selected" {
  run "${SCRIPT}" preview --execute --variant lima --stage 500 --action plan

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Generated tfvars: none"* ]]
  [[ "${output}" == *"make -C kubernetes/lima 500 plan"* ]]
  [[ "${output}" != *"PLATFORM_TFVARS="* ]]
}

@test "platform workflow json preview is machine-readable" {
  tfvars_file="${BATS_TEST_TMPDIR}/operator/lima-stage900.tfvars"

  run "${SCRIPT}" preview --execute \
    --variant lima \
    --stage 900 \
    --action plan \
    --app sentiment=false \
    --tfvars-file "${tfvars_file}" \
    --output json

  [ "${status}" -eq 0 ]

  preview_json="${output}"
  run jq -r '.variant.id, .stage, .action, .app_overrides.sentiment, .tfvars_file' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'lima\n900\nplan\nfalse\n'"${tfvars_file}" ]

  run jq -r '.variant.path, .variant.lifecycle_mode, .stage_metadata.context, (.contract_requirements | map(.id) | join(",")), (.effective_config.source_precedence | join(">"))' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "kubernetes/lima"$'\n'"create"$'\n'"platform-stack"$'\n'"cluster-access,ingress,identity"$'\n'"stage_baseline>variant_defaults>resource_profile>image_distribution>network_profile>observability_stack>identity_stack>app_set>custom_overrides" ]
}

@test "platform workflow json preview owns operator command previews" {
  tfvars_file="${BATS_TEST_TMPDIR}/operator/kind-stage900-no-sentiment.tfvars"

  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action apply \
    --preset image-distribution=local-cache \
    --app sentiment=off \
    --tfvars-file "${tfvars_file}" \
    --auto-approve \
    --output json

  [ "${status}" -eq 0 ]
  preview_json="${output}"

  run jq -r '.command, .command_preview.make, .command_preview.workflow_execute, .command_preview.workflow_dry_run, .command_preview.workflow_preview_json, .command_preview.readiness' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "env KIND_IMAGE_DISTRIBUTION_MODE=registry KIND_LOCAL_IMAGE_CACHE_HOST=host.docker.internal:5002 KIND_LOCAL_IMAGE_CACHE_PUSH_HOST=127.0.0.1:5002 PLATFORM_TFVARS=${tfvars_file} make -C kubernetes/kind 900 apply AUTO_APPROVE=1"$'\n'"env KIND_IMAGE_DISTRIBUTION_MODE=registry KIND_LOCAL_IMAGE_CACHE_HOST=host.docker.internal:5002 KIND_LOCAL_IMAGE_CACHE_PUSH_HOST=127.0.0.1:5002 PLATFORM_TFVARS=${tfvars_file} make -C kubernetes/kind 900 apply AUTO_APPROVE=1"$'\n'"scripts/platform-workflow.sh apply --execute --variant kind --stage 900 --action apply --preset image-distribution=local-cache --app sentiment=false --tfvars-file ${tfvars_file} --auto-approve"$'\n'"scripts/platform-workflow.sh apply --dry-run --variant kind --stage 900 --action apply --preset image-distribution=local-cache --app sentiment=false --tfvars-file ${tfvars_file} --auto-approve"$'\n'"scripts/platform-workflow.sh preview --execute --output json --variant kind --stage 900 --action apply --preset image-distribution=local-cache --app sentiment=false --tfvars-file ${tfvars_file} --auto-approve"$'\n'"make -C kubernetes/kind readiness" ]
}

@test "platform workflow memoizes variant registry contract lookups" {
  tfvars_file="${BATS_TEST_TMPDIR}/operator/kind-stage900-no-sentiment.tfvars"
  test_bin="${BATS_TEST_TMPDIR}/bin"
  jq_log="${BATS_TEST_TMPDIR}/jq.log"
  real_jq="$(command -v jq)"
  mkdir -p "${test_bin}"

  cat >"${test_bin}/jq" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >>"${jq_log}"
exec "${real_jq}" "\$@"
EOF
  chmod +x "${test_bin}/jq"

  run env PATH="${test_bin}:${PATH}" "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action apply \
    --preset image-distribution=local-cache \
    --app sentiment=off \
    --tfvars-file "${tfvars_file}" \
    --auto-approve \
    --output json

  [ "${status}" -eq 0 ]
  runtime_host_lookups="$(grep -c '.variant_contract | .registry.runtime_host' "${jq_log}" || true)"
  push_host_lookups="$(grep -c '.variant_contract | .registry.push_host' "${jq_log}" || true)"
  [ "${runtime_host_lookups}" -le 1 ]
  [ "${push_host_lookups}" -le 1 ]
}

@test "platform workflow renders preset overlays and custom overrides" {
  tfvars_file="${BATS_TEST_TMPDIR}/operator/kind-stage900-local-idp.tfvars"

  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action plan \
    --preset resource-profile=local-idp-16gb \
    --preset image-distribution=local-cache \
    --preset app-set=no-reference-apps \
    --set worker_count=2 \
    --tfvars-file "${tfvars_file}" \
    --output json

  [ "${status}" -eq 0 ]
  preview_json="${output}"

  run jq -r '.presets.resource_profile, .presets.image_distribution, .presets.app_set, .custom_overrides[0].id, .tfvars_file' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'local-idp-16gb\nlocal-cache\nno-reference-apps\nworker_count\n'"${tfvars_file}" ]

  run jq -r '.command, .generated_tfvars, .warnings[0]' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"KIND_IMAGE_DISTRIBUTION_MODE=registry"* ]]
  [[ "${output}" == *"PLATFORM_TFVARS=${tfvars_file}"* ]]
  # app-set is layered after resource-profile, so its value is the only one rendered.
  [[ "${output}" == *"enable_app_repo_subnetcalc = false"* ]]
  [[ "${output}" != *"enable_app_repo_subnetcalc = true"* ]]
  [[ "${output}" == *"enable_subnetcalc_apim_gateway = false"* ]]
  [[ "${output}" == *"worker_count = 2"* ]]
  [[ "${output}" == *"Changing worker_count may recreate"* ]]
}

@test "platform workflow treats Cilium as a portable network preset" {
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 200 \
    --action plan \
    --preset network-profile=cilium \
    --output json

  [ "${status}" -eq 0 ]
  run jq -r '.presets.network_profile, .command' <<<"${output}"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'cilium\nmake -C kubernetes/kind 200 plan' ]

}

@test "platform workflow rejects invalid app toggles" {
  run "${SCRIPT}" preview --execute --app unknown=off

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Invalid --app 'unknown'"* ]]
}

@test "platform workflow rejects invalid preset combinations before command generation" {
  run "${SCRIPT}" preview --execute --variant lima --stage 900 --preset resource-profile=local-idp-16gb

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Preset resource-profile=local-idp-16gb is not available for variant lima"* ]]

  run "${SCRIPT}" preview --execute --variant kind --stage 700 --preset observability-stack=victoria

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Preset observability-stack=victoria requires stage 800 or later"* ]]

  run "${SCRIPT}" preview --execute --variant kind --stage 100 --preset network-profile=default-cni

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Invalid --preset 'network-profile=default-cni'. Unsupported value for network-profile"* ]]

  run "${SCRIPT}" preview --execute \
    --variant lima \
    --stage 700 \
    --preset resource-profile=local-idp-16gb \
    --preset observability-stack=victoria

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Preset resource-profile=local-idp-16gb is not available for variant lima"* ]]
  [[ "${output}" != *"Preset observability-stack=victoria requires stage 800 or later"* ]]
}

@test "platform workflow rejects removed 950-local-idp stage" {
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 950-local-idp \
    --action apply \
    --auto-approve \
    --output json

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Stage '950-local-idp' has been removed; use --stage 900 --preset resource-profile=local-idp-16gb"* ]]
}

@test "platform workflow can save generated app overrides as a named profile" {
  profiles_dir="${BATS_TEST_TMPDIR}/profiles"

  run "${SCRIPT}" save-profile --execute \
    --variant kind \
    --stage 700 \
    --app sentiment=off \
    --app subnetcalc=off \
    --profile-name no-reference-apps \
    --profiles-dir "${profiles_dir}" \
    --output json

  [ "${status}" -eq 0 ]

  profile_file="${profiles_dir}/no-reference-apps.tfvars"
  run jq -r '.saved_profile.path' <<<"${output}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${profile_file}" ]

  run cat "${profile_file}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"enable_app_repo_sentiment = false"* ]]
  [[ "${output}" == *"enable_app_repo_subnetcalc = false"* ]]
}

@test "platform workflow supports read-only helper actions without forcing a stage" {
  run "${SCRIPT}" preview --execute --variant kind --action readiness --output json

  [ "${status}" -eq 0 ]
  run jq -r '.command' <<<"${output}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "make -C kubernetes/kind readiness" ]

  run "${SCRIPT}" preview --execute --variant lima --stage 900 --action check-health --output json
  [ "${status}" -eq 0 ]
  run jq -r '.command' <<<"${output}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "make -C kubernetes/lima 900 check-health" ]
}

@test "platform workflow previews readiness commands for every variant contract" {
  local variant
  local preview_json
  local expected_command

  for variant in kind lima; do
    expected_command="$(jq -r '.readiness.command' "${REPO_ROOT}/kubernetes/variants/${variant}/variant.json")"

    run "${SCRIPT}" preview --execute --variant "${variant}" --action readiness --output json
    [ "${status}" -eq 0 ]
    preview_json="${output}"

    run jq -r '.command, .command_preview.readiness' <<<"${preview_json}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${expected_command}"$'\n'"${expected_command}" ]

    # This used to run `make -n readiness` as a stand-in for "the target is
    # wired". The dry-run refusal from #198/#199 now rejects that, correctly:
    # readiness recurses into prereqs, and -n on that path would run the real
    # operation rather than preview it. The refusal turned this test red on
    # 2026-08-14 and nothing reported it, because the file sits outside the
    # gate. Reading the goal out of the make database proves the same thing
    # without asking make to pretend.
    run bash -c 'make -pn -C "$1" __noop__ 2>/dev/null | awk -F " := " '"'"'/^MAKE_KNOWN_GOALS :=/{ print $2; exit }'"'" \
      bash "${REPO_ROOT}/kubernetes/${variant}"

    [ "${status}" -eq 0 ]
    [[ " ${output} " == *" readiness "* ]]
  done
}

@test "platform workflow ignores auto approve for read-only helpers" {
  for action in readiness status show-urls check-health check-security check-rbac; do
    run "${SCRIPT}" preview --execute --variant kind --stage 900 --action "${action}" --auto-approve --output json
    [ "${status}" -eq 0 ]
    run jq -r '.command' <<<"${output}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"AUTO_APPROVE=1"* ]]
  done
}

@test "platform workflow supports reset without forcing a stage argument" {
  run "${SCRIPT}" preview --execute --variant kind --stage 100 --action reset --auto-approve --output json

  [ "${status}" -eq 0 ]

  run jq -r '.action, .command' <<<"${output}"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'reset\nmake -C kubernetes/kind reset AUTO_APPROVE=1' ]
}

@test "platform workflow supports state-reset without forcing a stage argument" {
  run "${SCRIPT}" preview --execute --variant kind --stage 700 --action state-reset --auto-approve --output json

  [ "${status}" -eq 0 ]

  run jq -r '.action, .command' <<<"${output}"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'state-reset\nmake -C kubernetes/kind state-reset AUTO_APPROVE=1' ]
}

@test "platform workflow refuses to run commands when a variant state lock is present" {
  lock_file="${REPO_ROOT}/terraform/.run/kubernetes/.terraform.tfstate.lock.info"
  mkdir -p "$(dirname "${lock_file}")"
  cat >"${lock_file}" <<'EOF'
{"Operation":"OperationTypePlan","Who":"tester","Created":"2026-05-02T10:21:33Z"}
EOF

  run "${SCRIPT}" apply --execute --variant kind --stage 800 --action plan

  rm -f "${lock_file}"

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Terraform/OpenTofu state lock present: ${lock_file}"* ]]
  [[ "${output}" == *"Lock: OperationTypePlan; tester; 2026-05-02T10:21:33Z"* ]]
  [[ "${output}" == *"Refusing to run plan while the previous Terraform/OpenTofu operation may still be active."* ]]
  [[ "${output}" == *"make -C kubernetes/kind state-reset AUTO_APPROVE=1"* ]]
}

@test "platform workflow allows state-reset when a variant state lock is present" {
  lock_file="${REPO_ROOT}/terraform/.run/kubernetes/.terraform.tfstate.lock.info"
  mkdir -p "$(dirname "${lock_file}")"
  printf '{"Operation":"OperationTypePlan"}\n' >"${lock_file}"

  run "${SCRIPT}" preview --execute --variant kind --stage 800 --action state-reset --auto-approve --output json

  rm -f "${lock_file}"

  [ "${status}" -eq 0 ]
  run jq -r '.command' <<<"${output}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "make -C kubernetes/kind state-reset AUTO_APPROVE=1" ]
}

@test "platform workflow rejects removed 950-local-idp stage for every variant" {
  run "${SCRIPT}" preview --execute --variant lima --stage 950-local-idp

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Stage '950-local-idp' has been removed; use --stage 900 --preset resource-profile=local-idp-16gb"* ]]
}

@test "platform workflow renders the local-8gb resource profile for kind and lima" {
  for variant in kind lima; do
    tfvars_file="${BATS_TEST_TMPDIR}/operator/${variant}-stage900-local-8gb.tfvars"

    run "${SCRIPT}" preview --execute \
      --variant "${variant}" \
      --stage 900 \
      --action plan \
      --preset resource-profile=local-8gb \
      --tfvars-file "${tfvars_file}"

    [ "${status}" -eq 0 ]
    # The uat workspace stays Terraform-owned; only the workload sync stops.
    [[ "${output}" == *"enable_uat_apps = false"* ]]
    # Visibility is the point of the small profile, so metrics, dashboards and
    # logs all stay. They are retained by omission, not by affirming them here:
    # stage 900 enables prometheus, grafana and victoria-logs, and the otel
    # gateway follows from enable_otel_gateway_effective, which ORs in
    # victoria-logs. Affirming any of them would force it on at stage 100 and
    # trip a check block. Alertmanager goes, because it only pages nobody.
    [[ "${output}" == *"enable_alertmanager = false"* ]]
    [[ "${output}" != *"enable_prometheus"* ]]
    [[ "${output}" != *"enable_grafana"* ]]
    [[ "${output}" != *"enable_victoria_logs"* ]]
    [[ "${output}" != *"enable_otel_gateway"* ]]
    # One sample app and no API gateway demos. The manifests are split per app,
    # so the unwanted one is pruned rather than deployed and left crashlooping.
    # The full teaching stack is the default profile, which drops nothing.
    [[ "${output}" == *"enable_app_repo_subnetcalc = false"* ]]
    [[ "${output}" == *"enable_apim_simulator = false"* ]]
    [[ "${output}" == *"enable_agentgateway_ai_gateway = false"* ]]
    # Sentiment is the app it keeps, and it keeps it by omission.
    [[ "${output}" != *"enable_app_repo_sentiment"* ]]
    # Keycloak stays: SSO is the identity lesson, and it is never disabled here.
    [[ "${output}" != *"enable_sso"* ]]
    # Request tunables now default to the measured local-cluster reservations,
    # so local-8gb must not restate them. A profile may only reduce.
    [[ "${output}" != *"oauth2_proxy_memory_request"* ]]
    [[ "${output}" != *"oauth2_proxy_session_store_memory_request"* ]]
    [[ "${output}" != *"metrics_server_memory_request"* ]]
  done
}

@test "memory-constrained resource profiles drop the External Secrets CRD surface" {
  # External Secrets Operator ships 24 CRDs (6 external-secrets.io + 18
  # generators.external-secrets.io) to serve the two-object eso-demo teaching
  # rung. At the measured ~5.9 MiB of kube-apiserver RSS per CRD that is ~142
  # MiB of apiserver memory, so the memory-constrained profiles opt out.
  for preset in minimal local-8gb; do
    tfvars_file="${BATS_TEST_TMPDIR}/operator/kind-stage900-${preset}-eso.tfvars"

    run "${SCRIPT}" preview --execute \
      --variant kind \
      --stage 900 \
      --action plan \
      --preset "resource-profile=${preset}" \
      --tfvars-file "${tfvars_file}"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"enable_external_secrets = false"* ]]
  done
}

@test "resource profiles that are not memory constrained keep External Secrets" {
  # Guards the opposite direction: a mutant that hard-codes
  # enable_external_secrets = false for every preset would break the stage 900
  # secrets-lifecycle rung on roomier profiles.
  for preset in default local-12gb; do
    tfvars_file="${BATS_TEST_TMPDIR}/operator/kind-stage900-${preset}-eso.tfvars"

    run "${SCRIPT}" preview --execute \
      --variant kind \
      --stage 900 \
      --action plan \
      --preset "resource-profile=${preset}" \
      --tfvars-file "${tfvars_file}"

    [ "${status}" -eq 0 ]
    [[ "${output}" != *"enable_external_secrets"* ]]
  done
}

@test "every preset overlay key is a declared terraform variable" {
  run uv run --locked --project "${REPO_ROOT}" python - <<'PYEOF'
from __future__ import annotations

import json
import os
import re
from pathlib import Path

repo_root = Path(os.environ["REPO_ROOT"])
options = json.loads((repo_root / "kubernetes/workflow/options.json").read_text(encoding="utf-8"))
variables_tf = (repo_root / "terraform/kubernetes/variables.tf").read_text(encoding="utf-8")

declared = set(re.findall(r'^variable "([^"]+)" \{', variables_tf, re.M))
assert "enable_external_secrets" in declared, "variables.tf parse produced no usable names"

unknown = sorted(
    {
        key
        for preset in options["presets"]
        for key in preset.get("overlay", {})
        if key not in declared
    }
)
assert not unknown, f"preset overlay keys missing from variables.tf: {unknown}"
PYEOF

  [ "${status}" -eq 0 ]
}

@test "platform workflow keeps app-of-apps in local-8gb unlike the local-idp profiles" {
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action plan \
    --preset resource-profile=local-8gb \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-stage900-local-8gb-appofapps.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"enable_app_of_apps = false"* ]]
}

@test "local-8gb does not change node topology, which stays an explicit opt-in" {
  # Kind stages already default to worker_count = 0 with Cilium Gateway and
  # kube-proxy replacement. local-8gb reduces capabilities, not node count; a
  # second node is an explicit KIND_WORKER_COUNT / --set worker_count override.
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action plan \
    --preset resource-profile=local-8gb \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-900-topology.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"worker_count"* ]]
}

@test "platform workflow leaves node topology alone for profiles that do not set it" {
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action plan \
    --preset resource-profile=local-12gb \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-stage900-local-12gb-nodes.tfvars" \
    --output json

  [ "${status}" -eq 0 ]
  preview_json="${output}"

  run jq -r '.generated_tfvars' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"worker_count"* ]]

  run jq -r '.warnings | join("|")' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"sets worker_count"* ]]
}

@test "the local-8gb profile only reduces, so it cannot force a capability on at an earlier stage" {
  # local-8gb is layered over every stage, not just 900. Affirming `enable_x = true`
  # in the overlay forces x on at stage 100 too, where its dependencies are not yet
  # satisfied, and trips the check blocks in variables.tf (for example
  # enable_victoria_logs_requires_argocd). Reductions and sizings are safe at any
  # stage; affirmations are not. Capabilities this profile keeps come from the stage
  # tfvars, or from an effective-value OR such as enable_otel_gateway_effective.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import json
import os
from pathlib import Path

options = json.loads((Path(os.environ["REPO_ROOT"]) / "kubernetes/workflow/options.json").read_text())
overlay = next(p for p in options["presets"] if p["id"] == "local-8gb")["overlay"]
affirmed = sorted(k for k, v in overlay.items() if k.startswith("enable_") and v is True)
assert not affirmed, f"local-8gb must not enable capabilities: {affirmed}"
print(f"validated {len(overlay)} local-8gb overlay key(s), none affirming")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"none affirming"* ]]
}

@test "memory-constrained resource profiles lower the Docker VM preflight threshold" {
  # The 8GiB default threshold was measured against the full stage-900 stack.
  # A profile that turns capabilities off should not be refused on a Docker VM
  # sized for what it actually runs.
  run env -u KIND_PREFLIGHT_MIN_DOCKER_MEM_GB "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action apply \
    --preset resource-profile=local-8gb \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-900-preflight.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"KIND_PREFLIGHT_MIN_DOCKER_MEM_GB=6"* ]]
}

@test "an operator's own preflight threshold survives the resource profile" {
  run env KIND_PREFLIGHT_MIN_DOCKER_MEM_GB=7 "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action apply \
    --preset resource-profile=local-8gb \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-900-preflight-override.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"KIND_PREFLIGHT_MIN_DOCKER_MEM_GB"* ]]
}

@test "the full stage-900 profile keeps the measured Docker VM threshold" {
  run env -u KIND_PREFLIGHT_MIN_DOCKER_MEM_GB "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action apply \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-900-preflight-default.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"KIND_PREFLIGHT_MIN_DOCKER_MEM_GB"* ]]
}

@test "an apply with no image-distribution preset warns that every image will pull from upstream" {
  # Omitting the preset once produced a 2331s failed stage 900 where the same
  # machine did 632s and healthy with it, and nothing in the code said so.
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action apply \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-stage900-no-cache.tfvars" \
    --output json

  [ "${status}" -eq 0 ]
  preview_json="${output}"

  run jq -r '.warnings | join("|")' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"image-distribution=local-cache"* ]]
}

@test "choosing an image-distribution preset silences the upstream-pull warning" {
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --action apply \
    --preset image-distribution=local-cache \
    --tfvars-file "${BATS_TEST_TMPDIR}/operator/kind-stage900-with-cache.tfvars" \
    --output json

  [ "${status}" -eq 0 ]
  preview_json="${output}"

  run jq -r '.warnings | join("|")' <<<"${preview_json}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"image-distribution=local-cache"* ]]
}

@test "every preset selection the workflow accepts satisfies the stack check blocks" {
  # Presets are layered over every stage and over each other, later group
  # winning, so a reduction that is sound alone can leave a dependent enabled
  # (prometheus off, alertmanager on) or undo another preset. The check blocks
  # in variables.tf only warn, and only on a real plan. This walks the whole
  # space instead: variant x stage x one preset per group, filtered exactly as
  # validate_preset_selection filters it, evaluated against every check block
  # whose condition is plain boolean logic.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import itertools
import json
import os
import re
from pathlib import Path

root = Path(os.environ["REPO_ROOT"])
variables_tf = (root / "terraform/kubernetes/variables.tf").read_text(encoding="utf-8")
options = json.loads((root / "kubernetes/workflow/options.json").read_text(encoding="utf-8"))


def scalar(raw):
    raw = raw.strip()
    if raw in ("true", "false"):
        return raw == "true"
    if raw == "null":
        return None
    if raw.startswith('"'):
        return raw[1 : raw.index('"', 1)]
    try:
        return float(raw.split("#")[0])
    except ValueError:
        return raw


def tfvars(path):
    out, in_map = {}, None
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if in_map is not None:
            if stripped.startswith("}"):
                in_map = None
            elif "=" in stripped:
                key, value = stripped.split("=", 1)
                out[in_map][key.strip().strip('"')] = scalar(value)
            continue
        match = re.match(r"([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$", stripped)
        if not match:
            continue
        key, value = match.groups()
        if value.startswith("{"):
            out[key] = {}
            in_map = None if value.rstrip().endswith("}") else key
        else:
            out[key] = scalar(value)
    return out


defaults = {}
for name, body in re.findall(r'^variable "([^"]+)" \{\n(.*?)^\}', variables_tf, re.M | re.S):
    match = re.search(r"^  default\s*=\s*(.+)$", body, re.M)
    if match and not match.group(1).strip().startswith(("[", "{")):
        defaults[name] = scalar(match.group(1))
    elif match:
        defaults[name] = {}

checks = re.findall(
    r'^check "([^"]+)" \{\s*assert \{\s*condition\s*=\s*(.*?)\s*error_message', variables_tf, re.M | re.S
)
assert len(checks) >= 30, f"variables.tf parse found only {len(checks)} check blocks"

HELPERS = {
    "lower": lambda s: str(s).lower(),
    "trimspace": lambda s: str(s).strip(),
    "lookup": lambda m, k, d: (m or {}).get(k, d),
}


def translate(condition):
    if "alltrue(" in condition or "?" in condition:
        return None
    expr = re.sub(r"var\.([A-Za-z0-9_]+)", r'cfg["\1"]', condition)
    expr = expr.replace("&&", " and ").replace("||", " or ")
    expr = re.sub(r"!(?!=)", " not ", expr)
    return " ".join(expr.split())


compiled, skipped = {}, []
for name, condition in checks:
    expr = translate(condition)
    if expr is None:
        skipped.append(name)
    else:
        compiled[name] = compile(expr, name, "eval")
# Two checks iterate a map of image refs; they constrain ref spelling, not
# toggle combinations. Anything else landing here needs teaching to translate().
assert sorted(skipped) == [
    "external_platform_image_refs_use_host_local_registry",
    "external_workload_image_refs_use_host_local_registry",
], f"check blocks this test cannot evaluate: {sorted(skipped)}"

presets = {(p["group"], p["id"]): p for p in options["presets"]}
groups = [g["id"] for g in options["preset_groups"]]
stages = [s["id"] for s in options["stages"]]


def substitute(value):
    if isinstance(value, str):
        return value.replace("${local_registry_runtime_host}", "registry.test:5002")
    if isinstance(value, dict):
        return {k: substitute(v) for k, v in value.items()}
    return value


def accepted(variant, stage, selection):
    chosen = {g: p for g, p in zip(groups, selection) if p != "default"}
    for group, preset_id in chosen.items():
        preset = presets[(group, preset_id)]
        if variant not in preset.get("variants", []):
            return False
        introduced = preset.get("introduced_at_stage", "")
        if introduced and int(stage) < int(introduced):
            return False
        for conflict in preset.get("conflicts_with", []):
            if chosen.get(conflict["group"]) in conflict["presets"]:
                return False
    return True


walked, failures = 0, {}
for variant in options["variants"]:
    base_dir = root / variant["path"]
    target = tfvars(base_dir / "targets" / f"{variant['id']}.tfvars")
    for stage in stages:
        (stage_file,) = (base_dir / "stages").glob(f"{stage}-*.tfvars")
        base = {**defaults, **target, **tfvars(stage_file)}
        choices = [sorted({"default", *next(g["presets"] for g in options["preset_groups"] if g["id"] == group)}) for group in groups]
        for selection in itertools.product(*choices):
            if not accepted(variant["id"], stage, selection):
                continue
            cfg = dict(base)
            for group, preset_id in zip(groups, selection):
                if preset_id != "default":
                    cfg.update(substitute(presets[(group, preset_id)]["overlay"]))
            walked += 1
            for name, code in compiled.items():
                if not eval(code, {"__builtins__": {}, "cfg": cfg, **HELPERS}):
                    shown = " ".join(f"{g}={p}" for g, p in zip(groups, selection) if p != "default") or "no presets"
                    failures.setdefault(name, f"{variant['id']} stage {stage}: {shown}")

assert walked > 1000, f"walked only {walked} selections; the enumeration is broken"
assert not failures, "accepted preset selections violate check blocks (first witness each):\n" + "\n".join(
    f"  {name}: {witness}" for name, witness in sorted(failures.items())
)
print(f"walked {walked} selections against {len(compiled)} check blocks, none violated")
PY

  # The assertion message names one witness per violated check; show it.
  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"none violated"* ]]
}

@test "platform workflow rejects presets that declare a conflict with each other" {
  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --preset resource-profile=local-idp-16gb \
    --preset app-set=sentiment-only

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Preset resource-profile=local-idp-16gb cannot be combined with app-set=sentiment-only"* ]]

  run "${SCRIPT}" preview --execute \
    --variant kind \
    --stage 900 \
    --preset resource-profile=local-idp-16gb \
    --preset app-set=no-reference-apps

  [ "${status}" -eq 0 ]

  run "${SCRIPT}" preview --execute --variant kind --stage 700 --preset image-distribution=pull

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Preset image-distribution=pull is not available for variant kind"* ]]
}

@test "generated tfvars assign each key once, with the later layer winning" {
  # The walk above models presets as dictionaries merged in group order. The
  # script renders text, and OpenTofu rejects a tfvars file that assigns a key
  # twice ("Attribute redefined"), which is what every selection whose presets
  # share a key used to produce. So hold the script to the model: for each
  # variant, a set of accepted selections covering every pair of presets that
  # share an overlay key, rendered by the real script and parsed strictly.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import itertools
import json
import os
import re
import subprocess
from pathlib import Path

root = Path(os.environ["REPO_ROOT"])
out_file = Path(os.environ["BATS_TEST_TMPDIR"]) / "generated.tfvars"
script = str(root / "scripts/platform-workflow.sh")
# The script's own view of the options: the source file plus each variant's contract.
options = json.loads(
    subprocess.run([script, "options", "--execute", "--output", "json"], check=True, capture_output=True, text=True).stdout
)
presets = {(p["group"], p["id"]): p for p in options["presets"]}
STAGE = options["stages"][-1]["id"]


def accepted(variant, selection):
    chosen = dict(selection)
    for group, preset_id in selection:
        preset = presets[(group, preset_id)]
        if variant not in preset.get("variants", []):
            return False
        if any(chosen.get(c["group"]) in c["presets"] for c in preset.get("conflicts_with", [])):
            return False
    return True


def sharing_pairs(selection):
    return {
        (a, b)
        for a, b in itertools.combinations(selection, 2)
        if set(presets[a]["overlay"]) & set(presets[b]["overlay"])
    }


def scalar(raw):
    return json.loads(raw) if raw[:1] in '"tf-0123456789' else raw


def parse_strict(text):
    out, in_map = {}, None
    for line in text.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        if in_map is not None:
            if line == "}":
                in_map = None
            else:
                key, value = line.strip().split(" = ", 1)
                out[in_map][json.loads(key) if key.startswith('"') else key] = scalar(value)
            continue
        match = re.match(r"([A-Za-z_][A-Za-z0-9_]*) = (.*)$", line)
        assert match, f"unparsed line: {line!r}"
        key, value = match.groups()
        assert key not in out, f"{key} is assigned twice; OpenTofu rejects the file"
        if value == "{":
            out[key], in_map = {}, key
        else:
            out[key] = scalar(value)
    return out


def substitute(value, host):
    if isinstance(value, str):
        return value.replace("${local_registry_runtime_host}", host)
    if isinstance(value, dict):
        return {k: substitute(v, host) for k, v in value.items()}
    return value


rendered = 0
for variant in options["variants"]:
    host = variant["variant_contract"]["registry"]["runtime_host"]
    choices = [[(g["id"], p) for p in g["presets"] if p != "default"] + [None] for g in options["preset_groups"]]
    selections = [
        tuple(s for s in combo if s is not None)
        for combo in itertools.product(*choices)
    ]
    selections = [s for s in selections if accepted(variant["id"], s)]
    uncovered = set().union(*(sharing_pairs(s) for s in selections))
    assert uncovered, f"{variant['id']}: no two presets share a key; this test has nothing to check"
    while uncovered:
        best = max(selections, key=lambda s: len(sharing_pairs(s) & uncovered))
        uncovered -= sharing_pairs(best)
        args = [arg for group, preset in best for arg in ("--preset", f"{group.replace('_', '-')}={preset}")]
        subprocess.run(
            [script, "preview", "--execute", "--variant", variant["id"],
             "--stage", STAGE, "--tfvars-file", str(out_file), *args],
            check=True, capture_output=True, text=True,
        )
        expected = {}
        for selected in best:
            expected.update(substitute(presets[selected]["overlay"], host))
        shown = f"{variant['id']} stage {STAGE}: " + " ".join(f"{g}={p}" for g, p in best)
        try:
            actual = parse_strict(out_file.read_text(encoding="utf-8"))
        except AssertionError as error:
            raise AssertionError(f"{shown}: {error}") from None
        assert actual == expected, f"{shown}: rendered {actual} but the layered overlays are {expected}"
        rendered += 1

print(f"rendered {rendered} selections, each key assigned once")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"each key assigned once"* ]]

  # --app and --set are the last two layers and overlap presets the same way.
  run "${SCRIPT}" preview --execute --variant kind --stage 900 \
    --preset resource-profile=minimal --preset app-set=reference-apps \
    --app sentiment=off --set enable_prometheus=on \
    --tfvars-file "${BATS_TEST_TMPDIR}/layered.tfvars"

  [ "${status}" -eq 0 ]
  run grep -E '^(enable_prometheus|enable_app_repo_sentiment) = ' "${BATS_TEST_TMPDIR}/layered.tfvars"
  [ "${output}" = $'enable_app_repo_sentiment = false\nenable_prometheus = true' ]
}
