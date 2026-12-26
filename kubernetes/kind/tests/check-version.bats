#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/check-component-version.sh"
  export TF_DEFAULTS_SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/tf-defaults.sh"
  export KIND_KUBECONFIG="${HOME}/.kube/kind-kind-local.yaml"
}

kind_argocd_app_synced_healthy() {
  local app="$1"
  local status=""

  status="$(
    KUBECONFIG="${KIND_KUBECONFIG}" kubectl -n argocd get app "${app}" \
      -o jsonpath='{.status.sync.status} {.status.health.status}' 2>/dev/null || true
  )"

  [ "${status}" = "Synced Healthy" ]
}

@test "check-version collects only project dependencies from pyproject arrays" {
  run bash -lc "
    tmp_root='${BATS_TEST_TMPDIR}/repo'
    mkdir -p \"\${tmp_root}/apps/with-comments\" \"\${tmp_root}/apps/empty-inline\"

    cat >\"\${tmp_root}/apps/with-comments/pyproject.toml\" <<'EOF'
[project]
name = \"with-comments\"
version = \"0.1.0\"
dependencies = [
    \"fastapi[standard]>=0.118.0\",  # inline comment
    \"httpx>=0.28.1\",
]

[project.optional-dependencies]
dev = [
    \"pytest>=8.0.0\",
]
EOF

    cat >\"\${tmp_root}/apps/empty-inline/pyproject.toml\" <<'EOF'
[project]
name = \"empty-inline\"
version = \"0.1.0\"
dependencies = []

[dependency-groups]
dev = [
    \"playwright>=1.55.0\",
]
EOF

    export CHECK_VERSION_LIB_ONLY=1
    source '${SCRIPT}'
    REPO_ROOT=\"\${tmp_root}\"
    collect_python_dependency_names | LC_ALL=C sort -u
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'fastapi\nhttpx')" ]
}

@test "check-version reports vendored Argo chart apps from live resource labels" {
  if ! command -v kubectl >/dev/null 2>&1; then
    skip "kubectl is required"
  fi

  if ! command -v timeout >/dev/null 2>&1; then
    skip "timeout is required"
  fi

  if [ ! -f "${KIND_KUBECONFIG}" ]; then
    skip "kind kubeconfig not found"
  fi

  if ! KUBECONFIG="${KIND_KUBECONFIG}" kubectl get ns --request-timeout=5s >/dev/null 2>&1; then
    skip "kind cluster is not reachable"
  fi

  local app=""
  for app in gitea policy-reporter prometheus; do
    if ! kind_argocd_app_synced_healthy "${app}"; then
      skip "kind cluster is reachable but required Argo CD app ${app} is not Synced/Healthy"
    fi
  done

  local expected_gitea expected_policy_reporter expected_prometheus
  expected_gitea="$(bash -lc "source '${TF_DEFAULTS_SCRIPT}'; tf_default_from_variables gitea_chart_version")"
  expected_policy_reporter="$(bash -lc "source '${TF_DEFAULTS_SCRIPT}'; tf_default_from_variables policy_reporter_chart_version")"
  expected_prometheus="$(bash -lc "source '${TF_DEFAULTS_SCRIPT}'; tf_default_from_variables prometheus_chart_version")"

  run env KUBECONFIG="${KIND_KUBECONFIG}" timeout 300 "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ gitea\ chart[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+[[:space:]]+${expected_gitea} ]]
  [[ "${output}" =~ policy-reporter[[:space:]]+${expected_policy_reporter}[[:space:]]+${expected_policy_reporter} ]]
  [[ "${output}" =~ prometheus\ chart[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+[[:space:]]+${expected_prometheus} ]]
  [[ ! "${output}" =~ gitea\ chart[[:space:]]+${expected_gitea}[[:space:]]+$ ]]
  [[ ! "${output}" =~ policy-reporter[[:space:]]+${expected_policy_reporter}[[:space:]]+$ ]]
  [[ ! "${output}" =~ prometheus\ chart[[:space:]]+${expected_prometheus}[[:space:]]+$ ]]
}

@test "check-version reports kind release and node tag status" {
  fake_bin="${BATS_TEST_TMPDIR}/kind-version-tools"
  mkdir -p "$fake_bin"
  export KIND_VERSION_CALLS="${BATS_TEST_TMPDIR}/calls"
  cat >"$fake_bin/kind" <<'EOF'
#!/usr/bin/env bash
printf 'kind %s\n' "$*" >>"$KIND_VERSION_CALLS"
[[ "$*" == "version -q" ]] || exit 72
printf 'v0.33.0\n'
EOF
  cat >"$fake_bin/curl" <<'EOF'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >>"$KIND_VERSION_CALLS"
case "$*" in
  *api.github.com/repos/kubernetes-sigs/kind/releases/latest*) printf '{"tag_name":"v0.33.0"}\n' ;;
  *hub.docker.com/v2/namespaces/kindest/repositories/node/tags*) printf '{"results":[{"name":"v1.37.1"}],"next":null}\n' ;;
  *) exit 72 ;;
esac
EOF
  chmod +x "$fake_bin/kind" "$fake_bin/curl"
  run env PATH="$fake_bin:$PATH" "$SCRIPT" --kind-only --execute
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ Kind\ versions ]]
  [[ "${output}" =~ kind\ release\ tag[[:space:]]+v?[0-9]+\.[0-9]+\.[0-9]+ ]]
  [[ "${output}" =~ kind\ node\ tag[[:space:]]+v[0-9]+\.[0-9]+\.[0-9]+ ]]
  [ "$(grep -c '^curl ' "$KIND_VERSION_CALLS")" -eq 2 ]
  [ "$(grep -c '^kind ' "$KIND_VERSION_CALLS")" -eq 1 ]
}

@test "check-version reports kind-load minimum for Kubernetes 1.36 node images" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; minimum=\"\$(kind_load_minimum_version_for_node_tag 'v1.36.1')\"; printf '%s\n' \"\${minimum}\"; print_observed_latest_row 'kind load minimum for node tag' 'v0.31.0' \"\${minimum}\" 'installed cli' 'minimum for v1.36.1 node image'"

  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "v0.32.0" ]
  [[ "${lines[1]}" == *$'kind load minimum for node tag\tv0.31.0\tv0.32.0\t'* ]]
  [[ "${lines[1]}" == *"installed cli != latest minimum for v1.36.1 node image (v0.31.0 vs v0.32.0)"* ]]
}

@test "check-version derives kind-load minimum from digest-pinned kindest node image refs" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; tag=\"\$(image_tag_from_ref 'kindest/node:v1.36.1@sha256:3489c086d30d6e72d53b706ae3b6fd43f9416a834873a3a0e9c3e9400ae987e6')\"; printf '%s\n%s\n' \"\${tag}\" \"\$(kind_load_minimum_version_for_node_tag \"\${tag}\")\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'v1.36.1\nv0.32.0')" ]
}

@test "check-version requires kind v0.33.0 for Kubernetes 1.37 node images" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; tag=\"\$(image_tag_from_ref 'kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5')\"; printf '%s\n%s\n' \"\${tag}\" \"\$(kind_load_minimum_version_for_node_tag \"\${tag}\")\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'v1.37.0\nv0.33.0')" ]
}

@test "check-version keeps running when kindest node tag lookup is unavailable" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; docker_hub_repo_tags() { return 1; }; kindest_node_latest_tag; printf 'after lookup\n'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "after lookup" ]
}

@test "check-version treats 1.10 as newer than 1.9 when selecting latest tags" {
  # Same trap as the provider checker: 1.9 vs 1.10 is where string sort lies.
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}';
    if version_gte 1.10.0 1.9.0; then printf 'gte=0\n'; else printf 'gte=1\n'; fi
    printf '%s\n' v1.9.0 v1.10.0 v1.2.0 | sort_semver | tail -n 1
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'gte=0\nv1.10.0')" ]
}

@test "check-version accepts --ci in dry-run mode" {
  run "${SCRIPT}" --dry-run --ci

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"would compare pinned platform component versions against current upstream releases"* ]]
}

@test "check-version derives preferred hardened tags from latest appVersion" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%s\n' \"\$(derive_tag_with_existing_suffix 'v3.3.5' '3.3.4-debian13')\" \"\$(derive_tag_with_existing_suffix '3.3.5' 'v3.3.4-debian13')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '3.3.5-debian13\nv3.3.5-debian13')" ]
}

@test "check-version reports the Grafana VictoriaLogs plugin version from Terraform defaults" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%s\n' \"\$(tf_default_from_variables grafana_victoria_logs_plugin_version)\" \"\$(tf_default_from_variables grafana_victoria_logs_plugin_sha256)\"; CLUSTER_OK=1; print_observed_latest_row 'grafana victorialogs plugin' \"\$(normalize_semver_like_tag \"\$(tf_default_from_variables grafana_victoria_logs_plugin_version)\")\" 'v0.36.1' 'codebase' 'release tag'"

  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "0.36.1" ]
  [[ "${lines[1]}" =~ ^[0-9a-f]{64}$ ]]
  [[ "${lines[2]}" == *$'grafana victorialogs plugin\tv0.36.1\tv0.36.1\t'* ]]
  [[ "${lines[2]}" == *"latest release tag (v0.36.1)"* ]]
}

@test "check-version reports Gitea chart image override as the code tag" {
  local stack_dir="${BATS_TEST_TMPDIR}/terraform/kubernetes"
  mkdir -p "${stack_dir}"
  cat >"${stack_dir}/gitea.tf" <<'EOF'
resource "kubectl_manifest" "argocd_app_gitea" {
  yaml_body = <<__YAML__
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: gitea
spec:
  source:
    chart: gitea
    targetRevision: 12.6.0
    helm:
      values: |
        image:
          repository: gitea/gitea
          tag: "1.26.0"
        service:
          http:
            type: ClusterIP
__YAML__
}
EOF

  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    source '${SCRIPT}'
    EXPECTED_CLUSTER_NAME='kind-local'
    CLUSTER_OK=1
    EXPECT_KIND_PROVISIONING='true'
    CODE_ARGOCD_IMAGE_REF=''
    CONFIGURED_ARGOCD_IMAGE_STATUS=''
    LATEST_PREFERRED_ARGOCD_IMAGE_REF=''
    LATEST_PREFERRED_ARGOCD_IMAGE_STATUS=''
    tag=\"\$(terraform_argocd_application_image_tag '${stack_dir}/gitea.tf' gitea)\"
    row=\"\$(print_row 'gitea chart' '12.6.0' '12.6.0' '12.6.0' '1.26.0' \"\${tag}\" '' '1.26.4' '0')\"
    emit_json_report \"\${row}\" '' '' '' '' | jq -r '.components[0] | [.code_tag, .latest_tag, .status_code, (.update_available | tostring), .status_text] | @tsv'
  "

  [ "${status}" -eq 0 ]
  [[ "${output}" == $'1.26.0\t1.26.4\tupdate_available\ttrue\t'* ]]
  [[ "${output}" == *"code tag != latest tag (1.26.0 vs 1.26.4)"* ]]
}

@test "check-version JSON reports deployed Gitea image tag drift separately from chart version" {
  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_FORMAT=json
    source '${SCRIPT}'
    EXPECTED_CLUSTER_NAME='kind-local'
    CLUSTER_OK=1
    EXPECT_KIND_PROVISIONING='true'
    CODE_ARGOCD_IMAGE_REF=''
    CONFIGURED_ARGOCD_IMAGE_STATUS=''
    LATEST_PREFERRED_ARGOCD_IMAGE_REF=''
    LATEST_PREFERRED_ARGOCD_IMAGE_STATUS=''
    row=\"\$(print_row 'gitea chart' '12.6.0' '12.6.0' '12.6.0' '1.25.5' '1.26.0' '' '1.26.0' '0')\"
    emit_json_report \"\${row}\" '' '' '' '' | jq -r '.components[0] | [.component, .status_code, .status_group, (.deployed_tag_drift | tostring), .status_text] | @tsv'
  "

  [ "${status}" -eq 0 ]
  [[ "${output}" == $'gitea chart\tdeployed_drift\tdrift\ttrue\t'* ]]
  [[ "${output}" == *"deployed tag != code tag (1.25.5 vs 1.26.0)"* ]]
}

@test "check-version treats Gitea rootless image tag as the same base app version" {
  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_FORMAT=json
    source '${SCRIPT}'
    EXPECTED_CLUSTER_NAME='kind-local'
    CLUSTER_OK=1
    EXPECT_KIND_PROVISIONING='true'
    CODE_ARGOCD_IMAGE_REF=''
    CONFIGURED_ARGOCD_IMAGE_STATUS=''
    LATEST_PREFERRED_ARGOCD_IMAGE_REF=''
    LATEST_PREFERRED_ARGOCD_IMAGE_STATUS=''
    row=\"\$(print_row 'gitea chart' '12.6.0' '12.6.0' '12.6.0' '1.26.4-rootless' '1.26.4' '' '1.26.4' '0')\"
    emit_json_report \"\${row}\" '' '' '' '' | jq -r '.components[0] | [.component, .status_code, .status_group, (.deployed_tag_drift | tostring), (.update_available | tostring), .status_text] | @tsv'
  "

  [ "${status}" -eq 0 ]
  [[ "${output}" == $'gitea chart\tcurrent\tcurrent\tfalse\tfalse\t'* ]]
  [[ "${output}" == *"deployed == codebase == latest (12.6.0)"* ]]
}

@test "check-version reads k3s pins from local variant Makefiles" {
  local makefile="${BATS_TEST_TMPDIR}/Makefile"
  cat >"${makefile}" <<'EOF'
OTHER_VERSION ?= v0.0.1
K3S_VERSION ?= v1.36.1+k3s1 # keep in sync with latest supported k3s
EOF

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%s\n' \"\$(makefile_variable_value '${makefile}' K3S_VERSION)\"; print_observed_latest_row 'lima k3s release tag' \"\$(makefile_variable_value '${makefile}' K3S_VERSION)\" 'v1.36.1+k3s1' 'codebase' 'release tag'"

  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "v1.36.1+k3s1" ]
  [[ "${lines[1]}" == *$'lima k3s release tag\tv1.36.1+k3s1\tv1.36.1+k3s1\t'* ]]
  [[ "${lines[1]}" == *"latest release tag (v1.36.1+k3s1)"* ]]
}

@test "check-version classifies docker manifest probe results" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/docker" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "manifest" ] && [ "$2" = "inspect" ]; then
  case "$3" in
    available/image:1) exit 0 ;;
    private/image:1) echo "unauthorized: authentication required" >&2; exit 1 ;;
    missing/image:1) echo "no such manifest" >&2; exit 1 ;;
  esac
fi
exit 2
EOF
  chmod +x "${stub_bin}/docker"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \"\$(image_ref_availability 'available/image:1')\" \"\$(image_ref_availability 'private/image:1')\" \"\$(image_ref_availability 'missing/image:1')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'available\nauth-required\nmissing')" ]
}

@test "check-version skips docker manifest probes in ci mode" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker should not be invoked in ci mode" >&2
exit 99
EOF
  chmod +x "${stub_bin}/docker"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_CI_MODE=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; image_ref_availability 'available/image:1'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "not-checked" ]
}

@test "check-version parses app cooldown policies and locked dependency versions" {
  local expected_cutoff
  local js_fixture="${BATS_TEST_TMPDIR}/js-app"
  mkdir -p "${js_fixture}"
  cat >"${js_fixture}/bunfig.toml" <<'EOF'
[install]
minimumReleaseAge = 604800
EOF
  cat >"${js_fixture}/bun.lock" <<'EOF'
{
  "lockfileVersion": 1,
  "workspaces": {
    "": {
      "dependencies": {
        "vite": "8.0.9"
      }
    }
  },
  "packages": {
    "vite": ["vite@8.0.9", "", {}, "sha512-demo"]
  }
}
EOF
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%s\n' \
    \"\$(js_dependency_cooldown_seconds '${js_fixture}')\" \
    \"\$(bun_lock_resolved_version '${js_fixture}/bun.lock' 'vite')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '604800\n8.0.9')" ]
}

@test "check-version classifies internal image refs and docker hub repositories" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; \
    if image_ref_is_internal 'localhost:30090/platform/subnetcalc-api:latest'; then echo internal; else echo external; fi; \
    if image_ref_is_internal 'ghcr.io/nginx/nginx-gateway-fabric:2.5.1'; then echo internal; else echo external; fi; \
    printf '%s\n' \"\$(image_ref_registry 'gitea/act_runner:0.4.1')\" \"\$(image_ref_repository 'gitea/act_runner:0.4.1')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'internal\nexternal\ndocker.io\ngitea/act_runner')" ]
}

@test "check-version reads image version-check policies from image catalog" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; \
    image_catalog_version_check_projection | awk -F '\t' '\$2 == \"sentiment-api\" { print \$1, \$2, \$6 } \$2 == \"grafana-victorialogs\" { print \$1, \$2, \$6 }'; \
    if image_ref_is_internal 'host.lima.internal:5002/platform/sentiment-api:0.1.0'; then echo catalog-local; else echo external; fi; \
    image_catalog_version_check_status_for_ref 'host.docker.internal:5002/platform/grafana-victorialogs:12.4.18-v0.36.1'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"workload sentiment-api local"* ]]
  [[ "${output}" == *"platform grafana-victorialogs checked-elsewhere"* ]]
  [[ "${output}" == *$'\ncatalog-local\n'* ]]
  [[ "${output}" == *"checked-elsewhere"* ]]
}

@test "check-version drives preload alignment from image catalog projection" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; \
    image_catalog_preload_alignment_projection | awk -F '\t' '\$1 == \"argocd\" { print \$1, \$2, \$3, \$7 } \$1 == \"prometheus\" { print \$1, \$2, \$3, \$7 } \$1 == \"playwright-e2e\" { print \$1, \$2, \$3, \$7 }'; \
    declare -f check_preload_image_version_alignment; \
    declare -f main"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"argocd ArgoCD exact-ref preferred-image"* ]]
  [[ "${output}" == *"prometheus Prometheus repo-tag chart-app-version"* ]]
  [[ "${output}" == *"playwright-e2e Playwright E2E repo-tag npm-playwright-core"* ]]
  [[ "${output}" == *"image_catalog_preload_alignment_projection"* ]]
  [[ "${output}" != *'check_preload_repo_tag_alignment "${preload_file}" "Prometheus"'* ]]
  [[ "${output}" == *'check_preload_image_version_alignment "${CODE_ARGOCD_IMAGE_REF}" "${CODETAG_PROMETHEUS}" "${CODETAG_GRAFANA}" "${CODETAG_VICTORIA_LOGS}"'* ]]
}

@test "check-version reports stale preload image candidates from catalog alignment checks" {
  local preload_file="${BATS_TEST_TMPDIR}/preload-images.txt"
  cat >"${preload_file}" <<'EOF'
quay.io/prometheus/prometheus:v2.54.0
quay.io/prometheus/prometheus:v2.55.0
docker.io/victoriametrics/victoria-logs:v1.34.0
docker.io/victoriametrics/victoria-logs:v1.35.0
EOF

  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    source '${SCRIPT}'
    image_catalog_preload_alignment_projection() {
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        'prometheus' \
        'Prometheus' \
        'repo-tag' \
        '^quay[.]io/prometheus/prometheus:' \
        's|^.*:([^[:space:]]+)$|\1|' \
        'prometheus_chart_app_version' \
        'latest' \
        'checked-elsewhere' \
        'warn' \
        'test-fixture' \
        'EXPECT_PROMETHEUS'
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        'victoria-logs' \
        'VictoriaLogs' \
        'repo-tag' \
        '^docker[.]io/victoriametrics/victoria-logs:' \
        's|^.*:([^[:space:]]+)$|\1|' \
        'victoria_logs_chart_app_version' \
        'latest' \
        'checked-elsewhere' \
        'warn' \
        'test-fixture' \
        'EXPECT_VICTORIA_LOGS'
    }
    PRELOAD_IMAGES_FILE='${preload_file}'
    EXPECT_PROMETHEUS=true
    EXPECT_VICTORIA_LOGS=true
    check_preload_image_version_alignment '' 'v2.55.0' '' 'v1.35.0'
  "

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"stale preload candidate (line 1): quay.io/prometheus/prometheus:v2.54.0 (expected Prometheus tag v2.55.0)"* ]]
  [[ "${output}" == *"Prometheus preload includes 1 non-matching tag line(s); expected tag is v2.55.0"* ]]
  [[ "${output}" == *"stale preload candidate (line 3): docker.io/victoriametrics/victoria-logs:v1.34.0 (expected VictoriaLogs tag v1.35.0)"* ]]
  [[ "${output}" == *"VictoriaLogs preload includes 1 non-matching tag line(s); expected tag is v1.35.0"* ]]
}

@test "check-version reports not deployed current components as current" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; CLUSTER_OK=1; print_row 'grafana chart' '' '8.10.4' '8.10.4' '' 'v8.10.4' '' 'v8.10.4' '0'"

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ not\ deployed\;\ codebase\ ==\ latest\ \(8\.10\.4\) ]]
  [[ ! "${output}" =~ not\ deployed\;\ latest\ ==\ 8\.10\.4 ]]
}

@test "check-version renders ci-skipped deployed status" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_DEPLOYED_REASON='ci mode skipped'; source '${SCRIPT}'; CLUSTER_OK=0; print_row 'grafana chart' 'Unavailable' '8.10.4' '8.10.4' 'Unavailable' 'v8.10.4' '' 'v8.10.4' '0'"

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ deployed\ \?\ \(ci\ mode\ skipped\) ]]
  [[ "${output}" =~ codebase\ ==\ latest\ \(8\.10\.4\) ]]
}

@test "check-version JSON component records include stable status codes" {
  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_FORMAT=json
    source '${SCRIPT}'
    CLUSTER_OK=1
    EXPECT_KIND_PROVISIONING=false
    EXPECTED_CLUSTER_NAME=kind-local
    CODE_ARGOCD_IMAGE_REF=''
    CODE_ARGOCD_IMAGE_REPO=''
    CONFIGURED_ARGOCD_IMAGE_STATUS=''
    LATEST_PREFERRED_ARGOCD_IMAGE_REF=''
    LATEST_PREFERRED_ARGOCD_IMAGE_STATUS=''

    current_row=\"\$(print_row 'current chart' '1.0.0' '1.0.0' '1.0.0' '' '' '' '' '0')\"
    update_row=\"\$(print_row 'stale chart' '1.0.0' '1.0.0' '1.1.0' '' '' '' '' '0')\"
    component_rows=\"\$(printf '%s\n%s\n' \"\${current_row}\" \"\${update_row}\")\"

    emit_json_report \"\${component_rows}\" '' '' '' '' | jq -r '
      . as \$report
      | (\$report.components[] | [.component, .status_code, .status_group] | @tsv),
        \"summary=\" + ((\$report.summary.component_status_counts.update_available // 0) | tostring)
    '
  "

  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'current chart\tcurrent\tcurrent'* ]]
  [[ "${output}" == *$'stale chart\tupdate_available\tupdate'* ]]
  [[ "${output}" == *"summary=1"* ]]
}

@test "check-version renders long tags with aligned spacing" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%s\n' \$'Component\tDeployTag\tCodeTag\tStatus' \$'---------\t---------\t-------\t------' \$'argo-cd chart\t3.4.3-debian13\tv3.3.8\tok' \$'cert-manager\tv1.20.2\tv1.20.2\tok' | render_tsv_table"

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ argo-cd\ chart[[:space:]]+3\.4\.3-debian13[[:space:]][[:space:]]+v3\.3\.8[[:space:]][[:space:]]+ok ]]
}

@test "check-version converts TSV rows into JSON objects without ANSI codes" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%b\n' \$'argo-cd chart\t9.5.2\t9.5.4\t\033[1;33mupdate available\033[0m' | tsv_rows_to_json_array '[\"component\",\"codebase\",\"latest\",\"status\"]'"

  [ "${status}" -eq 0 ]

  run jq -r '.[0].component + "|" + .[0].status' <<<"${output}"

  [ "${status}" -eq 0 ]
  [ "${output}" = "argo-cd chart|update available" ]
}

@test "check-version hides current-only apps from dependency audit text" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; rows=\$(printf '%b\n' \
  'apps/demo/current-ui\treact\t19.2.5\t19.2.5\t19.2.5\tcurrent' \
  'apps/demo/current-ui\treact-dom\t19.2.5\t19.2.5\t19.2.5\tcurrent' \
  'apps/demo/frontend-react\tleft-pad\t1.0.0\t1.0.1\t1.0.1\tupdate available'); rendered=\$(render_dependency_audit_text \"\${rows}\"); printf '%s\n%s\n' \
  \"\$(printf '%s\n' \"\${rendered}\" | awk '/^apps\\// { count++ } END { print count + 0 }')\" \
  \"\$(printf '%s\n' \"\${rendered}\" | awk '/^hidden current-only apps: 1 \\(dependencies hidden: 2\\)$/ { found = 1 } END { print found + 0 }')\""

  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "1" ]
  [ "${lines[1]}" = "1" ]
}

@test "check-version dependency audit renderer labels follow-up items without unresolved status" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; rows=\$(printf '%b\n' \
  'apps/demo/frontend-react\tleft-pad\t1.0.0\t\t1.0.1\tlatest lookup failed' \
  'apps/demo/frontend-react\tleft-pad-lock\t\t\t\tlockfile missing or unverified'); render_dependency_audit_text \"\${rows}\""

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ follow-up:\ 2 ]]
  [[ ! "${output}" =~ unresolved: ]]
  [[ "${output}" =~ lockfile\ missing\ or\ unverified ]]
}

@test "check-version dependency audit renderer does not loop when visible and hidden apps are adjacent" {
  if ! command -v timeout >/dev/null 2>&1; then
    skip "timeout is required"
  fi

  run bash -lc "rows=\$(printf '%b\n' \
  'apps/demo/current-api\talpha\t1.0.0\t1.0.0\t1.0.0\tcurrent' \
  'apps/demo/current-ui\tbeta\t1.0.0\t1.0.0\t1.0.0\tcurrent' \
  'apps/demo/frontend-react\t@demo/shared-frontend\tfile:../shared-frontend\t\t\tlocal/path dependency' \
  'apps/demo/frontend-typescript-vite\tgamma\t1.0.0\t1.0.0\t1.0.0\tcurrent'); rendered=\$(timeout 5 bash -lc 'export CHECK_VERSION_LIB_ONLY=1; source \"\$1\"; render_dependency_audit_text \"\$2\"' _ '${SCRIPT}' \"\${rows}\"); printf '%s\n%s\n' \
  \"\$(printf '%s\n' \"\${rendered}\" | awk '/^apps\\/demo\\/frontend-react$/ { count++ } END { print count + 0 }')\" \
  \"\$(printf '%s\n' \"\${rendered}\" | awk '/^hidden current-only apps: 3 \\(dependencies hidden: 3\\)$/ { found = 1 } END { print found + 0 }')\""

  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "1" ]
  [ "${lines[1]}" = "1" ]
}

@test "check-version honors npm cooldown timestamps with fractional seconds" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"dist-tags":{"latest":"1.1.0"},"time":{"created":"2026-04-01T00:00:00.000Z","modified":"2099-04-17T00:00:00.000Z","1.0.0":"2026-04-01T00:00:00.000Z","1.1.0":"2099-04-15T00:00:00.000Z"}}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \"\$(npm_latest_eligible_version example 604800)\" \"\$(dependency_update_status 1.0.0 \"\$(npm_latest_eligible_version example 604800)\" \"\$(npm_latest_overall_version example)\")\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '1.0.0\ncooldown active')" ]
}

@test "check-version help advertises prerelease channel toggles as opt-in" {
  run bash "${SCRIPT}" --help

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"CHECK_VERSION_INCLUDE_CANARY=1"* ]]
  [[ "${output}" == *"CHECK_VERSION_INCLUDE_ALPHA=1"* ]]
  [[ "${output}" == *"CHECK_VERSION_INCLUDE_PRERELEASE=1"* ]]
  [[ "${output}" == *"All prerelease channels default to off"* ]]
}

@test "check-version keeps npm alpha releases disabled unless alpha is explicitly enabled" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"dist-tags":{"latest":"1.0.0"},"time":{"created":"2026-04-01T00:00:00.000Z","modified":"2026-04-17T00:00:00.000Z","1.0.0":"2026-04-01T00:00:00.000Z","1.1.0-alpha.1":"2026-04-05T00:00:00.000Z"}}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \"\$(npm_latest_eligible_version example 604800)\" \"\$(CHECK_VERSION_INCLUDE_PRERELEASE=1 npm_latest_eligible_version example 604800)\" \"\$(CHECK_VERSION_INCLUDE_ALPHA=1 npm_latest_eligible_version example 604800)\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '1.0.0\n1.0.0\n1.1.0-alpha.1')" ]
}

@test "check-version keeps npm canary releases disabled unless canary is explicitly enabled" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"dist-tags":{"latest":"19.2.5"},"time":{"created":"2026-04-01T00:00:00.000Z","modified":"2026-04-17T00:00:00.000Z","19.2.5":"2026-04-01T00:00:00.000Z","19.3.0-canary-fd524fe0-20251121":"2026-04-10T00:00:00.000Z"}}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \"\$(npm_latest_eligible_version example 604800)\" \"\$(CHECK_VERSION_INCLUDE_PRERELEASE=1 npm_latest_eligible_version example 604800)\" \"\$(CHECK_VERSION_INCLUDE_CANARY=1 npm_latest_eligible_version example 604800)\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '19.2.5\n19.2.5\n19.3.0-canary-fd524fe0-20251121')" ]
}

@test "check-version ignores PyPI prereleases by default during cooldown selection" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"info":{"version":"0.28.1"},"releases":{"0.28.1":[{"upload_time_iso_8601":"2026-04-01T00:00:00.000Z"}],"1.0.dev3":[{"upload_time_iso_8601":"2026-04-05T00:00:00.000Z"}]}}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \"\$(pypi_latest_eligible_version example 2026-04-10T00:00:00.000Z)\" \"\$(CHECK_VERSION_INCLUDE_PRERELEASE=1 pypi_latest_eligible_version example 2026-04-10T00:00:00.000Z)\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '0.28.1\n1.0.dev3')" ]
}

@test "check-version treats prerelease-only PyPI packages as current when current prerelease matches upstream" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"info":{"version":"0.62b0"},"releases":{"0.61b0":[{"upload_time_iso_8601":"2026-03-04T14:20:32.759Z"}],"0.62b0":[{"upload_time_iso_8601":"2026-04-09T14:40:36.438Z"}]}}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \
    \"\$(pypi_latest_overall_version example)\" \
    \"\$(pypi_latest_any_version example)\" \
    \"\$(dependency_update_status 0.62b0 \"\$(pypi_latest_eligible_version example 2026-04-18T00:00:00.000Z)\" \"\$(pypi_latest_overall_version example)\" \"\$(pypi_latest_any_version example)\")\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '\n0.62b0\ncurrent')" ]
}

@test "check-version respects Python requirement upper bounds during version selection" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"info":{"version":"7.34.1"},"releases":{"5.29.6":[{"upload_time_iso_8601":"2026-02-04T22:54:39.462Z"}],"7.34.1":[{"upload_time_iso_8601":"2026-04-12T00:00:00.000Z"}]}}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \
    \"\$(pypi_latest_overall_version example)\" \
    \"\$(pypi_latest_overall_version example '>=5.29.5,<6')\" \
    \"\$(dependency_update_status 5.29.6 \"\$(pypi_latest_eligible_version example 2026-04-18T00:00:00.000Z '>=5.29.5,<6')\" \"\$(pypi_latest_overall_version example '>=5.29.5,<6')\")\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '7.34.1\n5.29.6\ncurrent')" ]
}

@test "check-version registers and cleans temp paths used by HTTP cache helpers" {
  run bash -lc "runtime_root='${BATS_TEST_TMPDIR}/check-version-runtime'; export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_RUNTIME_ROOT=\"\${runtime_root}\"; source '${SCRIPT}'; ensure_check_version_cache_dir; cache_dir=\${HTTP_FETCH_CACHE_DIR}; session_dir=\${CHECK_VERSION_SESSION_DIR}; platform_mktemp_file temp_file; [ -d \"\${runtime_root}/tmp\" ]; [ -d \"\${session_dir}\" ]; [ -d \"\${cache_dir}\" ]; [ -f \"\${temp_file}\" ]; [[ \"\${session_dir}\" == \"\${runtime_root}\"/tmp/session.* ]]; [[ \"\${cache_dir}\" == \"\${session_dir}/cache\" ]]; [[ \"\${temp_file}\" == \"\${session_dir}\"/tmp.* ]]; cleanup_registered_temp_paths; [ -d \"\${runtime_root}/tmp\" ]; [ ! -e \"\${session_dir}\" ]; [ ! -e \"\${cache_dir}\" ]; [ ! -e \"\${temp_file}\" ]"

  [ "${status}" -eq 0 ]
}

@test "check-version prunes abandoned repo-owned sessions before starting a new one" {
  run bash -lc "runtime_root='${BATS_TEST_TMPDIR}/check-version-runtime'; stale_dir=\"\${runtime_root}/tmp/session.stale\"; mkdir -p \"\${stale_dir}\"; printf '999999\\n' >\"\${stale_dir}/owner.pid\"; export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_RUNTIME_ROOT=\"\${runtime_root}\"; source '${SCRIPT}'; ensure_check_version_cache_dir; [ ! -e \"\${stale_dir}\" ]; [ -d \"\${CHECK_VERSION_SESSION_DIR}\" ]"

  [ "${status}" -eq 0 ]
}

@test "check-version flags current prereleases ahead of stable by default" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; dependency_update_status '19.3.0-canary-fd524fe0-20251121' '19.2.5' '19.2.5'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "update available" ]
}

@test "check-version honors prerelease opt-in when current dependency is canary" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_INCLUDE_CANARY=1; source '${SCRIPT}'; dependency_update_status '19.3.0-canary-fd524fe0-20251121' '19.3.0-canary-fd524fe0-20251121' '19.2.5'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "current" ]
}

@test "check-version keeps cooldown active when current stable is ahead of the cooled-off floor" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; dependency_update_status '2.1.0' '2.0.0' '2.2.0'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "cooldown active" ]
}

@test "check-version reports cooldown active when no stable release has cooled off yet" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; dependency_update_status '2.13.0b3' '' '2.13.2' '2.13.2'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "cooldown active" ]
}

@test "check-version caches Docker Hub tag listings by repository" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  local call_counter="${BATS_TEST_TMPDIR}/curl-count"
  local cache_dir="${BATS_TEST_TMPDIR}/cache"
  mkdir -p "${stub_bin}" "${cache_dir}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
count_file="${CHECK_VERSION_TEST_CURL_COUNT_FILE:?}"
count=0
if [ -f "${count_file}" ]; then
  count="$(cat "${count_file}")"
fi
printf '%s\n' "$((count + 1))" >"${count_file}"
printf '%s\n' '{"results":[{"name":"1.2.3"},{"name":"latest"}],"next":null}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_CACHE_DIR='${cache_dir}' CHECK_VERSION_TEST_CURL_COUNT_FILE='${call_counter}' PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n--\n%s\n' \"\$(docker_hub_repo_tags 'library' 'curl')\" \"\$(docker_hub_repo_tags 'library' 'curl')\""

  [ "${status}" -eq 0 ]
  [ "$(cat "${call_counter}")" = "1" ]
  [ "${output}" = "$(printf '1.2.3\nlatest\n--\n1.2.3\nlatest')" ]
}

@test "check-version external image audit separates updates from skipped references" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; rows=\$(cat <<'EOF'
apps/demo/Dockerfile:10	mcr.microsoft.com/dotnet/aspnet:9.0	9.0	10.0.6	mcr.microsoft.com	update available
apps/demo/Dockerfile:12	dhi.io/python:3.13-debian13	3.13-debian13		dhi.io	vendor-managed mirror
terraform/kubernetes/apps/argocd-apps/95-grafana.application.yaml:46	__GRAFANA_IMAGE_REGISTRY__/__GRAFANA_IMAGE_REPOSITORY__:__GRAFANA_IMAGE_TAG__			docker.io	templated image reference
terraform/kubernetes/apps/argocd-apps/97-keycloak.application.yaml:52	__KEYCLOAK_IMAGE_REGISTRY__/__KEYCLOAK_IMAGE_REPOSITORY__:__KEYCLOAK_IMAGE_TAG__			quay.io	templated image reference
apps/sentiment/compose.yml:100	quay.io/oauth2-proxy/oauth2-proxy:v7.15.2	v7.15.2	v7.15.2	quay.io	current
EOF
); render_external_image_audit_text \"\${rows}\""

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ updates\ available:\ 1 ]]
  [[ "${output}" =~ non-updatable\ references:\ 3 ]]
  [[ "${output}" =~ current\ hidden:\ 1 ]]
  [[ "${output}" =~ Updates: ]]
  [[ "${output}" =~ Skipped\ /\ non-updatable: ]]
  [[ "${output}" =~ mcr\.microsoft\.com/dotnet/aspnet:9\.0\ \(9\.0\ \-\>\ 10\.0\.6,\ mcr\.microsoft\.com\) ]]
  [[ "${output}" =~ templated\ image\ reference,\ docker\.io ]]
  [[ "${output}" =~ vendor-managed\ mirror,\ dhi\.io ]]
}

@test "check-version does not report older discovered image tags as updates" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%s\n' \
    \"\$(external_image_update_status '26.6.3' '23.0.4')\" \
    \"\$(external_image_update_status 'v7.15.2' 'v7.14.2')\" \
    \"\$(external_image_update_status '9.0' '10.0.6')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'current\ncurrent\nupdate available')" ]
}

@test "check-version resolves latest pinned image tags within the current release series" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; \
    docker_hub_repo_tags() { printf '%s\n' '3.14.4-alpine3.23' '3.12.14-alpine3.23' '3.12.13-alpine3.23'; }; \
    oci_registry_repo_tags() { printf '%s\n' '26.7.0' '26.6.2' '26.6.3'; }; \
    printf '%s\n' \
      \"\$(docker_hub_latest_tag_for_ref 'python:3.12.13-alpine3.23')\" \
      \"\$(oci_registry_latest_tag_for_ref 'quay.io/keycloak/keycloak:26.6.3')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '3.12.14-alpine3.23\n26.6.3')" ]
}

@test "check-version follows OCI pagination when resolving latest pinned image tags" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

headers_file=""
body_file=""
url=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    -D|-o|-H|--connect-timeout|--max-time|--retry)
      if [ "$1" = "-D" ]; then
        headers_file="$2"
      elif [ "$1" = "-o" ]; then
        body_file="$2"
      fi
      shift 2
      ;;
    -*)
      shift
      ;;
    *)
      url="$1"
      shift
      ;;
  esac
done

case "${url}" in
  "https://quay.io/v2/keycloak/keycloak/tags/list?n=1000")
    printf 'HTTP/2 200\r\nlink: </v2/keycloak/keycloak/tags/list?n=100&last=26.6.3>; rel=\"next\"\r\n\r\n' >"${headers_file}"
    printf '%s\n' '{"tags":["26.6.3","26.5.9"]}' >"${body_file}"
    ;;
  "https://quay.io/v2/keycloak/keycloak/tags/list?n=100&last=26.6.3")
    printf 'HTTP/2 200\r\n\r\n' >"${headers_file}"
    printf '%s\n' '{"tags":["26.6.2","26.7.0"]}' >"${body_file}"
    ;;
  *)
    printf 'unexpected url: %s\n' "${url}" >&2
    exit 1
    ;;
esac
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 PATH='${stub_bin}:'\"\$PATH\"; source '${SCRIPT}'; printf '%s\n' \"\$(oci_registry_latest_tag_for_ref 'quay.io/keycloak/keycloak:26.6.3')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "26.6.3" ]
}

@test "check-version does not auto-upgrade floating track tags" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; \
    docker_hub_repo_tags() { printf '%s\n' '10.0.6' '9.0.9' '9.0'; }; \
    oci_registry_repo_tags() { printf '%s\n' '4.1036.0' '4.1035.0'; }; \
    printf '%s\n' \
      \"\$(docker_hub_latest_tag_for_ref 'mcr.microsoft.com/dotnet/aspnet:9.0')\" \
      \"\$(oci_registry_latest_tag_for_ref 'mcr.microsoft.com/azure-functions/python:4-python3.13')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '\n')" ]
}

@test "check-version classifies non-comparable image tags for manual follow-up" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; printf '%s\n' \
    \"\$(image_status_without_latest 'ghcr.io/example/floating:latest' 'ghcr.io')\" \
    \"\$(image_status_without_latest 'mcr.microsoft.com/dotnet/aspnet:9.0' 'mcr.microsoft.com')\" \
    \"\$(image_status_without_latest 'mcr.microsoft.com/azure-functions/python:4-python3.13' 'mcr.microsoft.com')\" \
    \"\$(image_status_without_latest 'ghcr.io/example/demo' 'ghcr.io')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'floating tag\nmajor.minor pin\nvendor composite tag\ntag missing from image reference')" ]
}

@test "check-version heartbeat wrapper emits progress while a phase is running" {
  local stderr_file="${BATS_TEST_TMPDIR}/heartbeat.stderr"

  run bash -lc "export CHECK_VERSION_LIB_ONLY=1 CHECK_VERSION_HEARTBEAT_SECONDS=1; source '${SCRIPT}'; slow_phase() { sleep 2; printf 'done\n'; }; run_with_heartbeat 'Still running test phase' slow_phase 2>'${stderr_file}'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "done" ]

  run cat "${stderr_file}"

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ Still\ running\ test\ phase ]]
}

@test "check-version JSON report exposes machine-friendly status fields for agents" {
  run bash -lc "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'; EXPECTED_CLUSTER_NAME='kind-local'; CLUSTER_OK=1; EXPECT_KIND_PROVISIONING='true'; CODE_ARGOCD_IMAGE_REF=''; CONFIGURED_ARGOCD_IMAGE_STATUS='not-checked'; LATEST_PREFERRED_ARGOCD_IMAGE_REF=''; LATEST_PREFERRED_ARGOCD_IMAGE_STATUS='not-checked'; emit_json_report \
    \$'argo-cd chart\t9.0.0\t9.0.0\t9.0.0\tv9.0.0\tv9.0.0\t\tv9.0.0\tcurrent' \
    '' \
    \$'kind release tag\tv0.29.0\tv0.29.0\tcurrent' \
    \$'apps/demo/frontend-react\tleft-pad\t1.0.0\t\t1.0.1\tlockfile missing or unverified' \
    \$'apps/demo/Dockerfile:10\tmcr.microsoft.com/dotnet/aspnet:9.0\t9.0\t\tmcr.microsoft.com\tmajor.minor pin\napps/sentiment/compose.yml:100\tquay.io/oauth2-proxy/oauth2-proxy:v7.15.2\tv7.15.2\tv7.15.2\tquay.io\tcurrent'"

  [ "${status}" -eq 0 ]

  run jq -r '[.app_dependencies[0].status_code, .app_dependencies[0].status_group, .external_images[0].status_code, .external_images[0].status_group, (.summary.app_dependency_status_counts.lockfile_missing_or_unverified // 0), (.summary.external_image_status_counts.major_minor_pin // 0)] | @tsv' <<<"${output}"

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'lockfile_missing_or_unverified\tfollow_up\tmajor_minor_pin\tfollow_up\t1\t1')" ]
}

@test "check-version parallel line mapper runs callbacks with bounded concurrency" {
  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    source '${SCRIPT}'
    input_file='${BATS_TEST_TMPDIR}/items.txt'
    output_dir='${BATS_TEST_TMPDIR}/out'
    active_dir='${BATS_TEST_TMPDIR}/active'
    samples_file='${BATS_TEST_TMPDIR}/samples'
    mkdir -p \"\${active_dir}\"
    callback() {
      touch \"\${active_dir}/\$1\"
      find \"\${active_dir}\" -type f | wc -l | tr -d ' ' >>\"\${samples_file}\"
      sleep 1
      rm -f \"\${active_dir}/\$1\"
      printf '%s\n' \"processed:\$1\"
    }
    printf 'a\nb\nc\n' >\"\${input_file}\"
    parallel_map_lines 2 callback \"\${input_file}\" \"\${output_dir}\"
    printf '__MAX_ACTIVE__=%s\n' \"\$(sort -nr \"\${samples_file}\" | sed -n '1p')\"
  "

  [ "${status}" -eq 0 ]
  [[ "${output}" =~ processed:a$'\n'processed:b$'\n'processed:c$'\n'__MAX_ACTIVE__= ]]
  [[ "${output}" =~ __MAX_ACTIVE__=2 ]]
}

write_chart_cooldown_index() {
  local cache_dir="$1"
  local recent old

  recent="$(date -u -v-1d '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d '1 day ago' '+%Y-%m-%dT%H:%M:%SZ')"
  old="$(date -u -v-30d '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d '30 days ago' '+%Y-%m-%dT%H:%M:%SZ')"

  mkdir -p "${cache_dir}"
  cat >"${cache_dir}/demo-index.yaml" <<__INDEX__
apiVersion: v1
entries:
  demo-chart:
    - version: 10.3.0
      created: "${recent}"
    - version: 10.2.1
      created: "${old}"
    - version: 10.2.2-rc.1
      created: "${old}"
    - version: 9.9.9
      created: "${recent}"
    - version: 10.1.0
      created: "${old}"
__INDEX__
}

@test "check-version chart cooldown resolves newest stable version older than the cooldown window" {
  local cache_dir="${BATS_TEST_TMPDIR}/helm-cache"
  write_chart_cooldown_index "${cache_dir}"

  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    export CHECK_VERSION_HELM_REPOSITORY_CACHE='${cache_dir}'
    source '${SCRIPT}'
    helm_latest_eligible_chart_version demo demo-chart 604800
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "10.2.1" ]
}

@test "check-version chart cooldown ignores recent backported releases when sorting by version" {
  local cache_dir="${BATS_TEST_TMPDIR}/helm-cache"
  write_chart_cooldown_index "${cache_dir}"

  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    export CHECK_VERSION_HELM_REPOSITORY_CACHE='${cache_dir}'
    source '${SCRIPT}'
    helm_latest_eligible_chart_version demo demo-chart 0
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "10.3.0" ]
}

@test "check-version chart cooldown falls back to helm search when the repo index is missing" {
  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    export CHECK_VERSION_HELM_REPOSITORY_CACHE='${BATS_TEST_TMPDIR}/no-such-cache'
    source '${SCRIPT}'
    ensure_helm_repo_ready() { :; }
    helm() {
      if [ \"\$1\" = 'search' ]; then
        printf '[{\"version\":\"10.3.0\"}]\n'
      fi
    }
    helm_latest_chart_version demo https://example.invalid demo-chart
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "10.3.0" ]
}

@test "check-version chart cooldown disabled resolves the absolute newest version via helm search" {
  local cache_dir="${BATS_TEST_TMPDIR}/helm-cache"
  write_chart_cooldown_index "${cache_dir}"

  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    export CHECK_VERSION_HELM_REPOSITORY_CACHE='${cache_dir}'
    export CHECK_VERSION_CHART_MIN_RELEASE_AGE=0
    source '${SCRIPT}'
    ensure_helm_repo_ready() { :; }
    helm() {
      if [ \"\$1\" = 'search' ]; then
        printf '[{\"version\":\"99.0.0\"}]\n'
      fi
    }
    helm_latest_chart_version demo https://example.invalid demo-chart
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "99.0.0" ]
}

@test "check-version chart cooldown emits a held-version row with the eligible date" {
  local cache_dir="${BATS_TEST_TMPDIR}/helm-cache"
  write_chart_cooldown_index "${cache_dir}"

  local expected_date
  expected_date="$(date -u -v+6d '+%Y-%m-%d' 2>/dev/null || date -u -d '+6 days' '+%Y-%m-%d')"

  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    export CHECK_VERSION_HELM_REPOSITORY_CACHE='${cache_dir}'
    source '${SCRIPT}'
    chart_cooldown_row 'demo chart' demo demo-chart 10.2.1
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'demo chart\t10.2.1\t10.3.0\t%s' "${expected_date}")" ]
}

@test "check-version chart cooldown emits no row when the eligible version is the overall newest" {
  local cache_dir="${BATS_TEST_TMPDIR}/helm-cache"
  write_chart_cooldown_index "${cache_dir}"

  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    export CHECK_VERSION_HELM_REPOSITORY_CACHE='${cache_dir}'
    source '${SCRIPT}'
    chart_cooldown_row 'demo chart' demo demo-chart 10.3.0
  "

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "check-version JSON report marks a cooldown-held chart component as cooldown_active" {
  run bash -lc "
    export CHECK_VERSION_LIB_ONLY=1
    source '${SCRIPT}'
    EXPECTED_CLUSTER_NAME='kind-local'
    CLUSTER_OK=1
    EXPECT_KIND_PROVISIONING='true'
    CODE_ARGOCD_IMAGE_REF=''
    CONFIGURED_ARGOCD_IMAGE_STATUS=''
    LATEST_PREFERRED_ARGOCD_IMAGE_REF=''
    LATEST_PREFERRED_ARGOCD_IMAGE_STATUS=''
    row=\"\$(print_row 'argo-cd chart' '10.2.1' '10.2.1' '10.2.1' 'v3.4.5' 'v3.4.5' '' 'v3.4.5' '0')\"
    cooldown=\$'argo-cd chart\t10.2.1\t10.3.0\t2026-08-12'
    emit_json_report \"\${row}\" '' '' '' '' \"\${cooldown}\" | jq -r '
      [
        .components[0].status_code,
        .components[0].status_group,
        .components[0].latest_overall,
        .components[0].cooldown_eligible_date,
        (.chart_cooldowns | length | tostring),
        (.summary.component_cooldown_count | tostring)
      ] | @tsv'
  "

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'cooldown_active\tcooldown\t10.3.0\t2026-08-12\t1\t1')" ]
}

@test "Python specifiers follow PEP 440" {
  run bash -c "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'
    while IFS='|' read -r specifiers version want; do
      got=no; python_version_satisfies_specifiers \"\${version}\" \"\${specifiers}\" && got=yes
      [ \$got = \$want ] || echo \"\${specifiers} \${version} gave \$got\"
    done" <<'EOF'
|1.0|yes
==1.2|1.2.0|yes
==1.2.*|1.2|yes
==1.2.*|1.20|no
!=1.2.*|1.2.5|no
!=1.2|1.2.0|no
>1.2|1.2.0|no
<1.2|1.2.0|no
<2|2.0|no
<2|2.0rc1|no
>=1.2,<2|1.9|yes
>=1.2,<2|2.0|no
~=1.2|1.9|yes
~=1.2|2.0|no
~=1.4.2|1.4.9|yes
~=1.4.2|1.5.0|no
===1.2|1.2.0|no
bogus|1.2|no
EOF

  [ "${status}" -eq 0 ]
  [ "${output}" = "" ]
}

@test "an older pre-release is not current when only pre-releases exist" {
  run bash -c "export CHECK_VERSION_LIB_ONLY=1; source '${SCRIPT}'
    dependency_update_status 0.62b0 '' '' 0.62b1; dependency_update_status 0.62b1 '' '' 0.62b1; dependency_update_status 0.63b0 '' '' 0.62b1"

  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "stable release unavailable; latest prerelease 0.62b1" ]
  [ "${lines[1]}" = "current" ]
  [ "${lines[2]}" = "current" ]
}
