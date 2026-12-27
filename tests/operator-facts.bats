#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/terraform/kubernetes/scripts/operator-facts.sh"
}

@test "operator facts last-wins across tfvars files" {
  dir="${BATS_TEST_TMPDIR}/tfvars"
  mkdir -p "${dir}"
  printf 'enable_sso = false\nplatform_base_domain = "first.example"\n' >"${dir}/a.tfvars"
  printf 'enable_sso = true\n' >"${dir}/b.tfvars"

  TFVARS_FILES=("${dir}/a.tfvars" "${dir}/b.tfvars")
  unset OPERATOR_FACTS_FILE || true
  operator_facts_load

  [ "$(operator_facts_get enable_sso)" = "true" ]
  [ "$(operator_facts_get platform_base_domain)" = "first.example" ]
  [ "$(operator_facts_bool enable_sso)" = "true" ]
}

@test "operator facts file wins over tfvars" {
  dir="${BATS_TEST_TMPDIR}/facts"
  mkdir -p "${dir}"
  printf 'enable_sso = false\n' >"${dir}/stage.tfvars"
  printf '{"enable_sso": true, "cluster_name": "from-json"}\n' >"${dir}/operator-facts.json"

  TFVARS_FILES=("${dir}/stage.tfvars")
  OPERATOR_FACTS_FILE="${dir}/operator-facts.json"
  operator_facts_load

  [ "$(operator_facts_get enable_sso)" = "true" ]
  [ "$(operator_facts_get cluster_name)" = "from-json" ]
}

@test "operator facts map get reads quoted HCL map entries" {
  dir="${BATS_TEST_TMPDIR}/maps"
  mkdir -p "${dir}"
  cat >"${dir}/images.tfvars" <<'EOF'
external_platform_image_refs = {
  "idp-core" = "host.docker.internal:5002/platform/idp-core:target"
  grafana = "dhi.io/grafana:ignored"
}
EOF

  [ "$(operator_facts_map_get "${dir}/images.tfvars" external_platform_image_refs idp-core missing)" = "host.docker.internal:5002/platform/idp-core:target" ]
  [ "$(operator_facts_map_get "${dir}/images.tfvars" external_platform_image_refs missing-key fallback)" = "fallback" ]
  [ "$(operator_facts_map_get "${dir}/absent.tfvars" external_platform_image_refs idp-core fallback)" = "fallback" ]
}

@test "terraform emits operator-facts.json from locals" {
  run grep -n 'resource "local_file" "operator_facts"' \
    "${REPO_ROOT}/terraform/kubernetes/operator-facts.tf"

  [ "${status}" -eq 0 ]

  run grep -n 'filename.*=.*operator-facts.json' \
    "${REPO_ROOT}/terraform/kubernetes/operator-facts.tf"

  [ "${status}" -eq 0 ]
}

@test "every fact the health checkers read is published by terraform" {
  # operator_facts_get does not fail on a missing key: it falls back to the
  # variables.tf default. So a key a checker reads but operator-facts.tf never
  # publishes is silently checked against the default whenever the facts file
  # exists, whatever the stage tfvars say.
  local facts_tf="${REPO_ROOT}/terraform/kubernetes/operator-facts.tf"
  local scripts_dir="${REPO_ROOT}/terraform/kubernetes/scripts"
  local published read missing key
  # Secrets stay out of a 0644 JSON file; the reader takes them from the environment.
  local -a unpublished_on_purpose=(gitea_admin_pwd)

  published="$(awk '/operator_facts = \{/ {f = 1; next} f && /^  }/ {f = 0} f && $2 == "=" {print $1}' "${facts_tf}" | LC_ALL=C sort -u)"
  [ -n "${published}" ]

  read="$(
    grep -lE '^[[:space:]]*operator_facts_load' "${scripts_dir}"/*.sh | while IFS= read -r script; do
      # Comments mention these readers in prose; only code calls count.
      grep -vE '^[[:space:]]*#' "${script}" |
        grep -oE '(tfvar_get|tfvar_bool|tfvar_or_default|tfvar_list_entries|expected_from_tfvars|operator_facts_get|operator_facts_bool|operator_facts_list)( +"")? +"?[a-z][a-z0-9_]+' || true
    done | sed -E 's/.*[ "]([a-z][a-z0-9_]+)$/\1/' | LC_ALL=C sort -u
  )"
  [[ "${read}" == *"gitea_repo_owner"* ]]
  [[ "${read}" == *"enable_sso"* ]]

  missing=""
  while IFS= read -r key; do
    [[ -n "${key}" ]] || continue
    [[ " ${unpublished_on_purpose[*]} " == *" ${key} "* ]] && continue
    grep -qx -- "${key}" <<<"${published}" || missing="${missing} ${key}"
  done <<<"${read}"

  [ -z "${missing}" ] || {
    echo "read by a health checker but not published in operator-facts.tf:${missing}" >&2
    false
  }
}

# admin_hosts_for BASE ADMIN: argocd's host and the three domain variables, as
# the checkers get them from facts holding those two domains.
admin_hosts_for() {
  printf '{"platform_base_domain": "%s", "platform_admin_base_domain": "%s"}\n' "$1" "$2" \
    >"${BATS_TEST_TMPDIR}/operator-facts.json"
  TFVARS_FILES=()
  OPERATOR_FACTS_FILE="${BATS_TEST_TMPDIR}/operator-facts.json"
  operator_facts_load
  operator_facts_load_domains
  printf '%s %s %s %s\n' "$(operator_facts_admin_host argocd)" \
    "${PLATFORM_BASE_DOMAIN}" "${PLATFORM_ADMIN_BASE_DOMAIN}" "${SEPARATE_ADMIN_DOMAIN}"
}

@test "admin hosts sit under admin.BASE until an admin domain is configured" {
  [ "$(admin_hosts_for "" "")" = "argocd.admin.127.0.0.1.sslip.io 127.0.0.1.sslip.io 127.0.0.1.sslip.io 0" ]
  [ "$(admin_hosts_for apps.example "")" = "argocd.admin.apps.example apps.example apps.example 0" ]
  [ "$(admin_hosts_for apps.example ops.example)" = "argocd.ops.example apps.example ops.example 1" ]
}

@test "an admin domain equal to the base domain still counts as configured" {
  # locals.tf decides on trimspace(var.platform_admin_base_domain) != "", so
  # the hosts lose the admin. infix here. Deciding on inequality put them back.
  [ "$(admin_hosts_for apps.example apps.example)" = "argocd.apps.example apps.example apps.example 1" ]
}

@test "admin hosts drop case and surrounding spaces as terraform does" {
  [ "$(admin_hosts_for " Apps.Example " " OPS.Example ")" = "argocd.ops.example apps.example ops.example 1" ]
  [ "$(admin_hosts_for "Apps.Example" "  ")" = "argocd.admin.apps.example apps.example apps.example 0" ]
}

@test "the admin host rule agrees with locals.tf for both shapes" {
  local locals_tf="${REPO_ROOT}/terraform/kubernetes/locals.tf"

  grep -Fq 'separate_admin_domain_enabled        = trimspace(var.platform_admin_base_domain) != ""' "${locals_tf}"
  grep -Fq 'local.separate_admin_domain_enabled ? "argocd.${local.platform_admin_base_domain_effective}" : "argocd.admin.${local.platform_base_domain_effective}"' "${locals_tf}"
  [ "$(platform_admin_host argocd apps.example)" = "argocd.admin.apps.example" ]
  [ "$(platform_admin_host argocd apps.example ops.example)" = "argocd.ops.example" ]
}

@test "no checker keeps its own copy of the admin host rule" {
  local scripts_dir="${REPO_ROOT}/terraform/kubernetes/scripts"

  # The rule is the .admin. infix. It is written once, in operator-facts.sh.
  run grep -lE "printf '%s\.admin\.%s" "${scripts_dir}"/check-*.sh "${scripts_dir}/triage-sso.sh"
  [ "${status}" -eq 1 ]
  run grep -lE 'SEPARATE_ADMIN_DOMAIN=[01]' "${scripts_dir}"/check-cluster-health.sh "${scripts_dir}"/check-sso.sh \
    "${scripts_dir}"/check-security.sh "${scripts_dir}"/check-app.sh "${scripts_dir}/triage-sso.sh"
  [ "${status}" -eq 1 ]
}

@test "sso triage takes a set admin domain as configured, even one equal to the base" {
  local triage="${REPO_ROOT}/terraform/kubernetes/scripts/triage-sso.sh"
  local body

  # The script needs a cluster past this point, so run only its host rule.
  body="$(sed -n '/^admin_host() {/,/^}/p' "${triage}")"
  [ -n "${body}" ]
  run env -i PATH="${PATH}" PLATFORM_BASE_DOMAIN=apps.example PLATFORM_ADMIN_BASE_DOMAIN=apps.example bash --norc -c '
    source "$1"; eval "$2"; admin_host gitea' _ "${REPO_ROOT}/terraform/kubernetes/scripts/operator-facts.sh" "${body}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "gitea.apps.example" ]
  run env -i PATH="${PATH}" PLATFORM_BASE_DOMAIN=apps.example bash --norc -c '
    source "$1"; eval "$2"; admin_host gitea' _ "${REPO_ROOT}/terraform/kubernetes/scripts/operator-facts.sh" "${body}"
  [ "${output}" = "gitea.admin.apps.example" ]
}

@test "components another toggle needs count as on" {
  # These mirror the *_effective locals; effective_toggles.tftest.hcl holds
  # locals.tf to the same answers.
  local expected call
  while IFS='|' read -r expected call; do
    # shellcheck disable=SC2086  # the arguments are words
    [ "$(${call})" = "${expected}" ] || { echo "${call}: wanted ${expected}, got $(${call})"; return 1; }
  done <<'CASES'
true|cert_manager_effective false true
true|cert_manager_effective true false
false|cert_manager_effective false false
false|cert_manager_effective not-reported not-reported
true|otel_gateway_effective true false false false
true|otel_gateway_effective false true false false
true|otel_gateway_effective false false true false
true|otel_gateway_effective false false false true
false|otel_gateway_effective false false false false
true|observability_effective false false false true false
true|observability_effective false false false false true
false|observability_effective false false false false false
true|apim_simulator_effective true false false
true|apim_simulator_effective false true true
false|apim_simulator_effective false true false
false|apim_simulator_effective false false true
true|mcp_platform_effective true true false
true|mcp_platform_effective true false true
false|mcp_platform_effective true false false
false|mcp_platform_effective false true true
CASES
}

@test "no script keeps its own copy of the needed-by rules" {
  # Each rule names a component and what needs it on one line; written out
  # again, it drifts from locals.tf.
  run grep -nE 'CERT_MANAGER.*(\|\||any).*GATEWAY_TLS|(OTEL_GATEWAY|PROMETHEUS).*\|\|.*VICTORIA_LOGS|SUBNET_?CALC.*&&.*APIM_GATEWAY' \
    "${REPO_ROOT}"/terraform/kubernetes/scripts/*.sh
  echo "${output}"
  [ "${status}" -eq 1 ]
}
