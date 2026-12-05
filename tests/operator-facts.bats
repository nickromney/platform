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
