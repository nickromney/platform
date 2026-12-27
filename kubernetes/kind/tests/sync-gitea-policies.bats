#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  source "${BATS_TEST_DIRNAME}/render-contract-fixture.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/sync-gitea-policies.sh"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  export CHART_VENDOR_CACHE_DIR="${BATS_TEST_TMPDIR}/chart-cache"
  mkdir -p "${TEST_BIN}"
  export PATH="${TEST_BIN}:${PATH}"

  cat >"${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/curl"

  cat >"${TEST_BIN}/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/git"

  cat >"${TEST_BIN}/helm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
shift || true
case "${cmd}" in
  lint)
    exit 0
    ;;
  repo)
    exit 0
    ;;
  pull)
    ref="${1:?missing chart ref}"
    shift
    chart="${ref##*/}"
    untardir=""
    destination=""
    version=""
    while [[ $# -gt 0 ]]; do
      case "${1}" in
        --version)
          version="${2}"
          shift 2
          ;;
        --untar)
          shift
          ;;
        --untardir)
          untardir="${2}"
          shift 2
          ;;
        --destination)
          destination="${2}"
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    workdir="$(mktemp -d)"
    mkdir -p "${workdir}/${chart}"
    cat >"${workdir}/${chart}/Chart.yaml" <<OUT
apiVersion: v2
name: ${chart}
version: ${version}
OUT
    printf '{}\n' >"${workdir}/${chart}/values.yaml"
    mkdir -p "${workdir}/${chart}/templates"
    cat >"${workdir}/${chart}/templates/deployment.yaml" <<OUT
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${chart}
OUT
    cat >"${workdir}/${chart}/templates/service.yaml" <<OUT
apiVersion: v1
kind: Service
metadata:
  name: ${chart}
OUT
    if [[ "${chart}" == "headlamp" ]]; then
      cat >"${workdir}/${chart}/templates/deployment.yaml" <<'OUT'
{{- if hasKey .Values.config "sessionTTL" }}
            - "-session-ttl={{ .Values.config.sessionTTL }}"
            {{- end }}
OUT
      cat >"${workdir}/${chart}/values.schema.json" <<'OUT'
{
  "properties": {
    "config": {
      "properties": {
        "sessionTTL": {
          "type": "integer",
          "description": "The time in seconds for the session to be valid",
          "default": 86400,
          "minimum": 1,
          "maximum": 31536000
        }
      }
    }
  }
}
OUT
    fi
    if [[ -n "${destination}" ]]; then
      mkdir -p "${destination}"
      tar -C "${workdir}" -czf "${destination}/${chart}-${version}.tgz" "${chart}"
      rm -rf "${workdir}"
      exit 0
    fi
    mkdir -p "${untardir}"
    cp -R "${workdir}/${chart}" "${untardir}/${chart}"
    rm -rf "${workdir}"
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "${TEST_BIN}/helm"

  export STACK_DIR="${BATS_TEST_TMPDIR}/stack"
  mkdir -p "${STACK_DIR}/scripts"
  cp "${REPO_ROOT}/terraform/kubernetes/scripts/gitea-local-access.sh" "${STACK_DIR}/scripts/"
  export GITEA_HTTP_BASE="http://127.0.0.1:30090"
  export GITEA_ADMIN_USERNAME="gitea-admin"
  export GITEA_ADMIN_PWD="test-admin-password"
  export GITEA_SSH_USERNAME="git"
  export GITEA_SSH_HOST="127.0.0.1"
  export GITEA_SSH_PORT="30022"
  export GITEA_REPO_OWNER="platform"
  export GITEA_REPO_NAME="policies"
  export DEPLOY_KEY_TITLE="argocd-policies-repo-key"
  export DEPLOY_PUBLIC_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey"
  export SSH_PRIVATE_KEY_PATH="${BATS_TEST_TMPDIR}/id_ed25519"
  export POLICIES_REPO_URL_CLUSTER="ssh://git@gitea-ssh.gitea.svc.cluster.local:22/platform/policies.git"
  touch "${SSH_PRIVATE_KEY_PATH}"
}

create_minimal_policy_stack() {
  local stack_dir="$1"
  mkdir -p \
    "${stack_dir}/scripts" \
    "${stack_dir}/cluster-policies" \
    "${stack_dir}/apps/argocd-apps" \
    "${stack_dir}/apps/agentgateway-ai-gateway" \
    "${stack_dir}/apps/idp" \
    "${stack_dir}/apps/platform-gateway" \
    "${stack_dir}/apps/platform-gateway-routes" \
    "${stack_dir}/apps/platform-gateway-routes-sso"

  cat >"${stack_dir}/scripts/gitea-local-access.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
gitea_local_access_setup() { return 0; }
gitea_local_access_reset() { return 0; }
gitea_local_access_cleanup() { return 0; }
EOF

  cat >"${stack_dir}/apps/argocd-apps/95-grafana.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: grafana
spec:
  source:
    repoURL: https://grafana.github.io/helm-charts
    chart: grafana
    targetRevision: 9.4.5
    helm:
      values: |
        image:
          registry: __GRAFANA_IMAGE_REGISTRY__
          repository: __GRAFANA_IMAGE_REPOSITORY__
          tag: __GRAFANA_IMAGE_TAG__
        sidecar:
          image:
            registry: __GRAFANA_SIDECAR_IMAGE_REGISTRY__
            repository: __GRAFANA_SIDECAR_IMAGE_REPOSITORY__
            tag: __GRAFANA_SIDECAR_IMAGE_TAG__
__GRAFANA_PLUGINS_VALUES__
        livenessProbe:
          initialDelaySeconds: __GRAFANA_LIVENESS_INITIAL_DELAY_SECONDS__
EOF
  cat >"${stack_dir}/apps/argocd-apps/73-agentgateway-ai-gateway.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: agentgateway-ai-gateway
spec:
  source:
    path: apps/agentgateway-ai-gateway
EOF
  cat >"${stack_dir}/apps/argocd-apps/68-agentgateway-crds.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: agentgateway-crds
spec:
  source:
    repoURL: ghcr.io/kgateway-dev/charts
    chart: agentgateway-crds
    targetRevision: v2.2.1
EOF
  cat >"${stack_dir}/apps/argocd-apps/69-agentgateway.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: agentgateway
spec:
  source:
    repoURL: ghcr.io/kgateway-dev/charts
    chart: agentgateway
    targetRevision: v2.2.1
EOF

  cat >"${stack_dir}/apps/agentgateway-ai-gateway/all.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: agentgateway-ai-gateway
spec:
  gatewayClassName: agentgateway
  infrastructure:
    parametersRef:
      group: agentgateway.dev
      kind: AgentgatewayParameters
      name: agentgateway-ai-gateway
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayParameters
metadata:
  name: agentgateway-ai-gateway
spec:
  deployment:
    spec:
      template:
        spec:
          securityContext:
            seccompProfile:
              type: RuntimeDefault
          containers:
            - name: agentgateway
              securityContext:
                seccompProfile:
                  type: RuntimeDefault
---
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayBackend
metadata:
  name: local-openai-compatible
spec:
  static:
    host: host.docker.internal
    port: 8000
  policies:
    auth:
      secretRef:
        name: omlx-secret
EOF

  cat >"${stack_dir}/apps/idp/all.yaml" <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: idp-core
EOF

  cat >"${stack_dir}/apps/platform-gateway-routes/kustomization.yaml" <<'EOF'
resources:
  - httproute-gitea.yaml
  - httproute-agentgateway-ai-gateway.yaml
  - httproute-hubble.yaml
  - referencegrant-agentgateway-ai-gateway.yaml
  - referencegrant-hubble.yaml
EOF
  cat >"${stack_dir}/apps/platform-gateway-routes/httproute-gitea.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: gitea
spec:
  hostnames:
    - gitea.admin.127.0.0.1.sslip.io
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - group: ""
          kind: Service
          name: oauth2-proxy-gitea
          namespace: sso
          port: 4180
          weight: 1
EOF
  cat >"${stack_dir}/apps/platform-gateway-routes/httproute-agentgateway-ai-gateway.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: agentgateway-ai-gateway
spec:
  hostnames:
    - llm.127.0.0.1.sslip.io
EOF
  cat >"${stack_dir}/apps/platform-gateway-routes/referencegrant-agentgateway-ai-gateway.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1beta1
kind: ReferenceGrant
metadata:
  name: allow-gateway-routes-agentgateway-ai-gateway
EOF
  touch \
    "${stack_dir}/apps/platform-gateway-routes/httproute-hubble.yaml" \
    "${stack_dir}/apps/platform-gateway-routes/referencegrant-hubble.yaml"

  cat >"${stack_dir}/apps/platform-gateway-routes-sso/kustomization.yaml" <<'EOF'
resources:
  - httproute-portal-api.yaml
  - httproute-hubble.yaml
  - httproute-grafana.yaml
  - httproute-agentgateway-ai-gateway.yaml
  - httproute-sentiment-dev.yaml
  - httproute-subnetcalc-dev.yaml
  - referencegrant-sso.yaml
  - referencegrant-agentgateway-ai-gateway.yaml
  - referencegrant-hubble.yaml
EOF
  touch \
    "${stack_dir}/apps/platform-gateway-routes-sso/httproute-portal-api.yaml" \
    "${stack_dir}/apps/platform-gateway-routes-sso/httproute-hubble.yaml" \
    "${stack_dir}/apps/platform-gateway-routes-sso/httproute-grafana.yaml" \
    "${stack_dir}/apps/platform-gateway-routes-sso/httproute-sentiment-dev.yaml" \
    "${stack_dir}/apps/platform-gateway-routes-sso/httproute-subnetcalc-dev.yaml" \
    "${stack_dir}/apps/platform-gateway-routes-sso/referencegrant-hubble.yaml"
  cp "${stack_dir}/apps/platform-gateway-routes/httproute-agentgateway-ai-gateway.yaml" \
    "${stack_dir}/apps/platform-gateway-routes-sso/httproute-agentgateway-ai-gateway.yaml"
  cp "${stack_dir}/apps/platform-gateway-routes/referencegrant-agentgateway-ai-gateway.yaml" \
    "${stack_dir}/apps/platform-gateway-routes-sso/referencegrant-agentgateway-ai-gateway.yaml"
  cat >"${stack_dir}/apps/platform-gateway-routes-sso/referencegrant-sso.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1beta1
kind: ReferenceGrant
spec:
  to:
    - group: ""
      kind: Service
      name: oauth2-proxy-hubble
    - group: ""
      kind: Service
      name: oauth2-proxy-idp-core
EOF
  cat >"${stack_dir}/apps/platform-gateway-routes-sso/observabilitypolicy-tracing.yaml" <<'EOF'
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      name: hubble
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      name: portal-api
EOF
}

copy_policy_render_fixture_stack() {
  local stack_dir="$1"
  local fixture_root="${REPO_ROOT}/kubernetes/kind/tests/fixtures/policy-render/source-stack"

  rm -rf "${stack_dir}"
  mkdir -p "$(dirname "${stack_dir}")"
  cp -R "${fixture_root}" "${stack_dir}"
}

assert_policy_render_tree_matches_golden() {
  local case_name="$1"
  local fixture_root="${REPO_ROOT}/kubernetes/kind/tests/fixtures/policy-render"
  local stack_dir="${BATS_TEST_TMPDIR}/stack-${case_name}"
  local actual_root="${BATS_TEST_TMPDIR}/render-${case_name}"
  local expected_repo="${fixture_root}/expected/${case_name}/repo"
  local contract_file="${BATS_TEST_TMPDIR}/${case_name}-contract.json"

  full_render_contract "$(cat "${fixture_root}/contracts/${case_name}.json")" >"${contract_file}"
  copy_policy_render_fixture_stack "${stack_dir}"

  run bash -lc "export STACK_DIR='${stack_dir}' GITOPS_RENDER_CONTRACT_FILE='${contract_file}'; source '${SCRIPT}'; render_policy_repo_tree '${actual_root}' >/dev/null"
  [ "${status}" -eq 0 ]

  run bash -lc "diff -ruN '${expected_repo}/apps' '${actual_root}/repo/apps' && diff -ruN '${expected_repo}/cluster-policies' '${actual_root}/repo/cluster-policies'"
  [ "${status}" -eq 0 ]
}

@test "rewrite_external_argocd_apps_to_vendored_charts vendors and rewrites external chart apps" {
  apps_dir="${BATS_TEST_TMPDIR}/apps"
  vendor_root="${BATS_TEST_TMPDIR}/vendor"
  mkdir -p "${apps_dir}"

  cat >"${apps_dir}/001-cert-manager.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cert-manager
spec:
  source:
    repoURL: https://charts.jetstack.io
    chart: cert-manager
    targetRevision: v1.20.2
    helm:
      releaseName: cert-manager
EOF

  run bash -lc "source '${SCRIPT}'; rewrite_external_argocd_apps_to_vendored_charts '${apps_dir}' '${vendor_root}'"

  [ "${status}" -eq 0 ]
  [ -f "${vendor_root}/cert-manager/Chart.yaml" ]
  grep -Fq "repoURL: ${POLICIES_REPO_URL_CLUSTER}" "${apps_dir}/001-cert-manager.application.yaml"
  grep -Fq "targetRevision: main" "${apps_dir}/001-cert-manager.application.yaml"
  grep -Fq "path: apps/vendor/charts/cert-manager" "${apps_dir}/001-cert-manager.application.yaml"
  [ "$(grep -Fc "chart: cert-manager" "${apps_dir}/001-cert-manager.application.yaml")" = "0" ]
}

@test "vendor_chart retries helm fetches twice before succeeding" {
  vendor_root="${BATS_TEST_TMPDIR}/vendor"
  retry_state="${BATS_TEST_TMPDIR}/helm-pull-count"

  cat >"${TEST_BIN}/helm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
shift || true
case "${cmd}" in
  lint)
    exit 0
    ;;
  repo)
    exit 0
    ;;
  pull)
    count_file="${HELM_RETRY_COUNT_FILE:?}"
    count=0
    if [[ -f "${count_file}" ]]; then
      count="$(cat "${count_file}")"
    fi
    count=$((count + 1))
    printf '%s\n' "${count}" >"${count_file}"
    if [[ "${count}" -lt 3 ]]; then
      echo "connect: no route to host" >&2
      exit 7
    fi
    ref="${1:?missing chart ref}"
    shift
    chart="${ref##*/}"
    destination=""
    version=""
    while [[ $# -gt 0 ]]; do
      case "${1}" in
        --version)
          version="${2}"
          shift 2
          ;;
        --destination)
          destination="${2}"
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    workdir="$(mktemp -d)"
    mkdir -p "${workdir}/${chart}/templates" "${destination}"
    printf 'apiVersion: v2\nname: %s\nversion: %s\n' "${chart}" "${version}" >"${workdir}/${chart}/Chart.yaml"
    printf '{}\n' >"${workdir}/${chart}/values.yaml"
    printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: %s\n' "${chart}" >"${workdir}/${chart}/templates/deployment.yaml"
    printf 'apiVersion: v1\nkind: Service\nmetadata:\n  name: %s\n' "${chart}" >"${workdir}/${chart}/templates/service.yaml"
    tar -C "${workdir}" -czf "${destination}/${chart}-${version}.tgz" "${chart}"
    rm -rf "${workdir}"
    exit 0
    ;;
esac
exit 1
EOF
  chmod +x "${TEST_BIN}/helm"

  run bash -lc "export HELM_RETRY_COUNT_FILE='${retry_state}' CHART_VENDOR_RETRY_DELAYS='0 0'; source '${SCRIPT}'; vendor_chart 'https://charts.jetstack.io' 'cert-manager' 'v1.20.2' '${vendor_root}'"

  [ "${status}" -eq 0 ]
  [ "$(cat "${retry_state}")" = "3" ]
  [ -f "${vendor_root}/cert-manager/Chart.yaml" ]
  [ "$(printf '%s\n' "${output}" | grep -c 'WARN sync-gitea-policies: helm pull vendor-.*cert-manager v1.20.2 failed on attempt')" = "2" ]
}

@test "vendor_chart refetches cached chart archives without renderable content" {
  vendor_root="${BATS_TEST_TMPDIR}/vendor"
  cache_dir="${BATS_TEST_TMPDIR}/chart-cache"
  fetch_count="${BATS_TEST_TMPDIR}/helm-pull-count"
  repo_key="$(printf '%s' "https://charts.jetstack.io" | cksum | awk '{print $1}')"
  cache_archive="${cache_dir}/${repo_key}/cert-manager-v1.20.2.tgz"
  workdir="$(mktemp -d)"

  mkdir -p "${workdir}/cert-manager" "$(dirname "${cache_archive}")"
  printf 'apiVersion: v2\nname: cert-manager\nversion: v1.20.2\n' >"${workdir}/cert-manager/Chart.yaml"
  tar -C "${workdir}" -czf "${cache_archive}" cert-manager
  rm -rf "${workdir}"

  cat >"${TEST_BIN}/helm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
shift || true
case "${cmd}" in
  lint)
    exit 0
    ;;
  repo)
    exit 0
    ;;
  pull)
    count_file="${HELM_FETCH_COUNT_FILE:?}"
    count=0
    if [[ -f "${count_file}" ]]; then
      count="$(cat "${count_file}")"
    fi
    count=$((count + 1))
    printf '%s\n' "${count}" >"${count_file}"
    ref="${1:?missing chart ref}"
    shift
    chart="${ref##*/}"
    destination=""
    version=""
    while [[ $# -gt 0 ]]; do
      case "${1}" in
        --version)
          version="${2}"
          shift 2
          ;;
        --destination)
          destination="${2}"
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    workdir="$(mktemp -d)"
    mkdir -p "${workdir}/${chart}/templates" "${destination}"
    printf 'apiVersion: v2\nname: %s\nversion: %s\n' "${chart}" "${version}" >"${workdir}/${chart}/Chart.yaml"
    printf '{}\n' >"${workdir}/${chart}/values.yaml"
    printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: %s\n' "${chart}" >"${workdir}/${chart}/templates/deployment.yaml"
    printf 'apiVersion: v1\nkind: Service\nmetadata:\n  name: %s\n' "${chart}" >"${workdir}/${chart}/templates/service.yaml"
    tar -C "${workdir}" -czf "${destination}/${chart}-${version}.tgz" "${chart}"
    rm -rf "${workdir}"
    exit 0
    ;;
esac
exit 1
EOF
  chmod +x "${TEST_BIN}/helm"

  run bash -lc "export HELM_FETCH_COUNT_FILE='${fetch_count}' CHART_VENDOR_CACHE_DIR='${cache_dir}'; source '${SCRIPT}'; vendor_chart 'https://charts.jetstack.io' 'cert-manager' 'v1.20.2' '${vendor_root}'"

  [ "${status}" -eq 0 ]
  [ "$(cat "${fetch_count}")" = "1" ]
  [ -f "${vendor_root}/cert-manager/templates/deployment.yaml" ]
  [ -f "${vendor_root}/cert-manager/templates/service.yaml" ]
  [ -f "${vendor_root}/cert-manager/values.yaml" ]
  [[ "${output}" == *"cached chart archive ${cache_archive} is incomplete; refetching cert-manager v1.20.2"* ]]
}

@test "chart archive validation rejects metadata-only Kubernetes templates" {
  archive="${BATS_TEST_TMPDIR}/argo-rollouts-2.44.1.tgz"
  workdir="${BATS_TEST_TMPDIR}/metadata-only-chart"
  mkdir -p "${workdir}/argo-rollouts/templates"
  printf 'apiVersion: v2\nname: argo-rollouts\nversion: 2.44.1\n' >"${workdir}/argo-rollouts/Chart.yaml"
  printf '{}\n' >"${workdir}/argo-rollouts/values.yaml"
  printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: argo-rollouts\n' >"${workdir}/argo-rollouts/templates/deployment.yaml"
  printf 'apiVersion: v1\nkind: Service\nmetadata:\n  name: argo-rollouts\n' >"${workdir}/argo-rollouts/templates/service.yaml"
  tar -C "${workdir}" -czf "${archive}" argo-rollouts

  cat >"${TEST_BIN}/helm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "lint" ]] || exit 1
exit 1
EOF
  chmod +x "${TEST_BIN}/helm"

  run bash -lc "source '${SCRIPT}'; chart_archive_has_renderable_content '${archive}' argo-rollouts"

  [ "${status}" -ne 0 ]
}

@test "vendor_chart reuses cached chart archive without refetching" {
  vendor_root="${BATS_TEST_TMPDIR}/vendor"
  cache_dir="${BATS_TEST_TMPDIR}/chart-cache"
  fetch_count="${BATS_TEST_TMPDIR}/helm-pull-count"

  cat >"${TEST_BIN}/helm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
shift || true
case "${cmd}" in
  lint)
    exit 0
    ;;
  repo)
    exit 0
    ;;
  pull)
    count_file="${HELM_FETCH_COUNT_FILE:?}"
    count=0
    if [[ -f "${count_file}" ]]; then
      count="$(cat "${count_file}")"
    fi
    count=$((count + 1))
    printf '%s\n' "${count}" >"${count_file}"
    ref="${1:?missing chart ref}"
    shift
    chart="${ref##*/}"
    destination=""
    version=""
    while [[ $# -gt 0 ]]; do
      case "${1}" in
        --version)
          version="${2}"
          shift 2
          ;;
        --destination)
          destination="${2}"
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    workdir="$(mktemp -d)"
    mkdir -p "${workdir}/${chart}/templates" "${destination}"
    printf 'apiVersion: v2\nname: %s\nversion: %s\n' "${chart}" "${version}" >"${workdir}/${chart}/Chart.yaml"
    printf '{}\n' >"${workdir}/${chart}/values.yaml"
    printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: %s\n' "${chart}" >"${workdir}/${chart}/templates/deployment.yaml"
    printf 'apiVersion: v1\nkind: Service\nmetadata:\n  name: %s\n' "${chart}" >"${workdir}/${chart}/templates/service.yaml"
    tar -C "${workdir}" -czf "${destination}/${chart}-${version}.tgz" "${chart}"
    rm -rf "${workdir}"
    exit 0
    ;;
esac
exit 1
EOF
  chmod +x "${TEST_BIN}/helm"

  run bash -lc "export HELM_FETCH_COUNT_FILE='${fetch_count}' CHART_VENDOR_CACHE_DIR='${cache_dir}'; source '${SCRIPT}'; vendor_chart 'https://charts.jetstack.io' 'cert-manager' 'v1.20.2' '${vendor_root}/first'; vendor_chart 'https://charts.jetstack.io' 'cert-manager' 'v1.20.2' '${vendor_root}/second'"

  [ "${status}" -eq 0 ]
  [ "$(cat "${fetch_count}")" = "1" ]
  [ -f "${vendor_root}/first/cert-manager/Chart.yaml" ]
  [ -f "${vendor_root}/second/cert-manager/Chart.yaml" ]
  [ -f "$(find "${cache_dir}" -type f -name 'cert-manager-v1.20.2.tgz' | head -n 1)" ]
}

@test "clone_remote_repo disables ssh agents and prompts" {
  capture_file="${BATS_TEST_TMPDIR}/clone-ssh-command"

  cat >"${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '200'
EOF
  chmod +x "${TEST_BIN}/curl"

  cat >"${TEST_BIN}/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
shift || true
case "${cmd}" in
  clone)
    printf '%s\n' "${GIT_SSH_COMMAND:-}" >"${CAPTURE_FILE:?}"
    dest="${@: -1}"
    mkdir -p "${dest}"
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "${TEST_BIN}/git"

  run bash -lc "export PATH='${TEST_BIN}':\"\$PATH\" CAPTURE_FILE='${capture_file}'; source '${SCRIPT}'; clone_remote_repo '${BATS_TEST_TMPDIR}/remote'; cat '${capture_file}'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"-o IdentityAgent=none"* ]]
  [[ "${output}" == *"-o BatchMode=yes"* ]]
  [[ "${output}" == *"-o ConnectTimeout=5"* ]]
}

@test "push_rendered_repo disables ssh agents and prompts" {
  capture_file="${BATS_TEST_TMPDIR}/push-ssh-command"
  rendered_dir="${BATS_TEST_TMPDIR}/rendered"
  mkdir -p "${rendered_dir}"
  echo "policy: true" >"${rendered_dir}/policy.yaml"

  cat >"${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '200'
EOF
  chmod +x "${TEST_BIN}/curl"

  cat >"${TEST_BIN}/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
shift || true
case "${cmd}" in
  init|config|add|commit|branch)
    exit 0
    ;;
  diff)
    exit 1
    ;;
  remote)
    subcmd="${1:-}"
    case "${subcmd}" in
      get-url)
        exit 1
        ;;
      add|set-url)
        exit 0
        ;;
    esac
    ;;
  push)
    printf '%s\n' "${GIT_SSH_COMMAND:-}" >"${CAPTURE_FILE:?}"
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "${TEST_BIN}/git"

  run bash -lc "export PATH='${TEST_BIN}':\"\$PATH\" CAPTURE_FILE='${capture_file}'; source '${SCRIPT}'; push_rendered_repo '${rendered_dir}'; cat '${capture_file}'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"-o IdentityAgent=none"* ]]
  [[ "${output}" == *"-o BatchMode=yes"* ]]
  [[ "${output}" == *"-o ConnectTimeout=5"* ]]
}

@test "post_repo_deploy_key sends normalized SSH public key identity" {
  capture_file="${BATS_TEST_TMPDIR}/deploy-key-payload.json"

  cat >"${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
while [[ $# -gt 0 ]]; do
  case "${1}" in
    -d)
      printf '%s' "${2}" >"${CAPTURE_FILE:?}"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done
printf '201'
EOF
  chmod +x "${TEST_BIN}/curl"

  run bash -lc "export PATH='${TEST_BIN}':\"\$PATH\" CAPTURE_FILE='${capture_file}' DEPLOY_PUBLIC_KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey local-comment'; source '${SCRIPT}'; post_repo_deploy_key; printf '\n'; jq -r '.key' '${capture_file}'"

  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "201" ]
  [ "${lines[1]}" = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey" ]
}

@test "render_policy_repo_tree is callable without Gitea push runtime env" {
  stack_dir="${BATS_TEST_TMPDIR}/stack-render-only"
  create_minimal_policy_stack "${stack_dir}"

  run bash -lc "unset GITEA_ADMIN_USERNAME GITEA_ADMIN_PWD GITEA_SSH_USERNAME GITEA_REPO_OWNER GITEA_REPO_NAME DEPLOY_KEY_TITLE DEPLOY_PUBLIC_KEY SSH_PRIVATE_KEY_PATH GITEA_HTTP_BASE GITEA_SSH_HOST GITEA_SSH_PORT; export STACK_DIR='${stack_dir}' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_PROMETHEUS=false; source '${SCRIPT}'; render_policy_repo_tree '${BATS_TEST_TMPDIR}/render-only' >/dev/null; test -f '${BATS_TEST_TMPDIR}/render-only/repo/apps/platform-gateway-routes/httproute-gitea.yaml'; declare -f render_policy_repo_tree"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"push_rendered_repo"* ]]
  [[ "${output}" != *"wait_for_gitea"* ]]
  [[ "${output}" != *"refresh_gitea_git_access"* ]]
}

@test "render_policy_repo_tree exposes APIM console on admin host behind SSO when APIM is enabled" {
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_APIM_SIMULATOR=true ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${BATS_TEST_TMPDIR}/render-apim-admin' >/dev/null; cat '${BATS_TEST_TMPDIR}/render-apim-admin/repo/apps/platform-gateway-routes-sso/httproute-apim.yaml'; printf '%s\n' '---GRANT---'; cat '${BATS_TEST_TMPDIR}/render-apim-admin/repo/apps/platform-gateway-routes-sso/referencegrant-sso.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"apim.admin.127.0.0.1.sslip.io"* ]]
  [[ "${output}" == *"name: oauth2-proxy-apim"* ]]
}

@test "render_policy_repo_tree prunes APIM console route and SSO grant when APIM is disabled" {
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_APIM_SIMULATOR=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${BATS_TEST_TMPDIR}/render-apim-disabled' >/dev/null; test ! -f '${BATS_TEST_TMPDIR}/render-apim-disabled/repo/apps/platform-gateway-routes-sso/httproute-apim.yaml'; ! grep -Fq 'oauth2-proxy-apim' '${BATS_TEST_TMPDIR}/render-apim-disabled/repo/apps/platform-gateway-routes-sso/referencegrant-sso.yaml'"

  [ "${status}" -eq 0 ]
}

@test "render_policy_repo_tree leaves no router pointing at an absent APIM simulator" {
  # nginx refuses to start when an upstream host does not resolve, so a router
  # left pointing at the APIM service crashloops in dev and uat both.
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=false ENABLE_SUBNETCALC_APIM_GATEWAY=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${BATS_TEST_TMPDIR}/render-no-apim' >/dev/null; ! grep -Fq 'subnetcalc-apim-simulator.apim.svc.cluster.local' '${BATS_TEST_TMPDIR}/render-no-apim/repo/apps/workloads/base/sentiment.yaml'"

  [ "${status}" -eq 0 ]
}

@test "render_policy_repo_tree emits parseable YAML with the subnetcalc gateway off" {
  # The direct-API rewrite deleted a label line without its indentation, which
  # left the next line over-indented. Argo CD reported it only as a kustomize
  # build failure across the whole cilium-policies tree.
  render_dir="${BATS_TEST_TMPDIR}/render-direct-api"
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=true ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=false ENABLE_SUBNETCALC_APIM_GATEWAY=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${render_dir}' >/dev/null"
  [ "${status}" -eq 0 ]

  run uv run --locked --project "${REPO_ROOT}" python - "${render_dir}/repo/cluster-policies" <<'PYEOF'
import sys
from pathlib import Path

import yaml

root = Path(sys.argv[1])
checked = 0
for path in sorted(root.rglob("*.yaml")):
    with path.open(encoding="utf-8") as handle:
        try:
            list(yaml.safe_load_all(handle))
        except yaml.YAMLError as error:
            raise AssertionError(f"{path.relative_to(root)}: {error}") from error
    checked += 1

assert checked, "no rendered policy files found"
print(f"parsed {checked} rendered policy file(s)")
PYEOF

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"rendered policy file(s)"* ]]
}

@test "render_policy_repo_tree keeps the APIM upstream when the simulator is deployed" {
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=true ENABLE_SUBNETCALC_APIM_GATEWAY=true ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${BATS_TEST_TMPDIR}/render-with-apim' >/dev/null; grep -Fq 'subnetcalc-apim-simulator.apim.svc.cluster.local' '${BATS_TEST_TMPDIR}/render-with-apim/repo/apps/workloads/base/sentiment.yaml'"

  [ "${status}" -eq 0 ]
}

@test "render_policy_repo_tree prunes MCP routes when no MCP surface is deployed" {
  # The MCP applications are already pruned by this condition. Routes left
  # behind advertise hostnames whose backends never exist, and the gateway
  # answers 500 on each, which fails check-gateway-urls at the end of an apply.
  render_dir="${BATS_TEST_TMPDIR}/render-no-mcp"
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=false ENABLE_SUBNETCALC_APIM_GATEWAY=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${render_dir}' >/dev/null"
  [ "${status}" -eq 0 ]

  for route in httproute-mcp.yaml httproute-mcp-console.yaml httproute-auth-chat.yaml httproute-chatgpt-sim.yaml; do
    [ ! -f "${render_dir}/repo/apps/platform-gateway-routes-sso/${route}" ]
  done
  run grep -Fq oauth2-proxy-mcp-console "${render_dir}/repo/apps/platform-gateway-routes-sso/referencegrant-sso.yaml"
  [ "${status}" -ne 0 ]
}

@test "render_policy_repo_tree keeps MCP routes when the AI gateway is deployed" {
  render_dir="${BATS_TEST_TMPDIR}/render-with-mcp"
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=false ENABLE_SUBNETCALC_APIM_GATEWAY=false ENABLE_AGENTGATEWAY_AI_GATEWAY=true ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${render_dir}' >/dev/null"
  [ "${status}" -eq 0 ]
  [ -f "${render_dir}/repo/apps/platform-gateway-routes-sso/httproute-mcp.yaml" ]
}

@test "render_policy_repo_tree keeps only the sample app whose repository is enabled" {
  # The apps shared one manifest, so a profile that wanted one of them got both,
  # and the routers of the unwanted one crashlooped against missing services.
  render_dir="${BATS_TEST_TMPDIR}/render-one-app"
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=false ENABLE_APIM_SIMULATOR=false ENABLE_SUBNETCALC_APIM_GATEWAY=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${render_dir}' >/dev/null"
  [ "${status}" -eq 0 ]

  base_dir="${render_dir}/repo/apps/workloads/base"
  [ -f "${base_dir}/sentiment.yaml" ]
  [ ! -f "${base_dir}/subnetcalc.yaml" ]
  run grep -Fq subnetcalc.yaml "${base_dir}/kustomization.yaml"
  [ "${status}" -ne 0 ]
}

@test "render_policy_repo_tree keeps both sample apps when both repositories are enabled" {
  render_dir="${BATS_TEST_TMPDIR}/render-both-apps"
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=true ENABLE_SUBNETCALC_APIM_GATEWAY=true ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${render_dir}' >/dev/null"
  [ "${status}" -eq 0 ]

  base_dir="${render_dir}/repo/apps/workloads/base"
  [ -f "${base_dir}/sentiment.yaml" ]
  [ -f "${base_dir}/subnetcalc.yaml" ]
}

@test "the pruned dev and uat overlays still build" {
  # kustomize fails the whole overlay when a patch names a Deployment that is
  # not in the resource list, so pruning an app has to take its patches too.
  render_dir="${BATS_TEST_TMPDIR}/render-kustomize"
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=false ENABLE_SUBNETCALC_APIM_GATEWAY=true ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true; source '${SCRIPT}'; render_policy_repo_tree '${render_dir}' >/dev/null"
  [ "${status}" -eq 0 ]

  [ ! -f "${render_dir}/repo/apps/uat/security-context-patches-sentiment.yaml" ]

  for overlay in dev uat; do
    run kubectl kustomize "${render_dir}/repo/apps/${overlay}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *sentiment* ]]
    [[ "${output}" == *subnetcalc-api* ]]
  done
}

@test "render_policy_repo_tree matches full golden tree for minimal contract" {
  assert_policy_render_tree_matches_golden "minimal"
}

@test "render_policy_repo_tree matches full golden tree for external observability contract" {
  assert_policy_render_tree_matches_golden "external-observability"
}

@test "GitOps feature Terraform test has a bounded runner" {
  runner="${REPO_ROOT}/terraform/kubernetes/scripts/tofu-test-gitops-features.sh"
  content="$(cat "${runner}")"

  [[ "${content}" == *"TOFU_GITOPS_FEATURES_TEST_TIMEOUT_SECONDS"* ]]
  [[ "${content}" == *"tests/gitops_features.tftest.hcl"* ]]
  [[ "${content}" == *"list_tofu_processes"* ]]
  [[ "${content}" == *"kill_process_tree"* ]]
  [[ "${content}" == *"return 124"* ]]

  run "${runner}" --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"would run bounded tofu test -filter=tests/gitops_features.tftest.hcl"* ]]
}

@test "rewrite_external_argocd_apps_to_vendored_charts rejects unpinned external chart versions" {
  apps_dir="${BATS_TEST_TMPDIR}/apps"
  vendor_root="${BATS_TEST_TMPDIR}/vendor"
  mkdir -p "${apps_dir}"

  cat >"${apps_dir}/999-custom.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: custom
spec:
  source:
    repoURL: https://example.invalid/charts
    chart: custom
    targetRevision: "*"
EOF

  run bash -lc "source '${SCRIPT}'; rewrite_external_argocd_apps_to_vendored_charts '${apps_dir}' '${vendor_root}'"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"must use a pinned version"* ]]
}

@test "vendor_direct_tf_only_charts vendors headlamp and oauth2-proxy" {
  vendor_root="${BATS_TEST_TMPDIR}/vendor"

  run bash -lc "source '${SCRIPT}'; vendor_direct_tf_only_charts '${vendor_root}'"

  [ "${status}" -eq 0 ]
  [ -f "${vendor_root}/headlamp/Chart.yaml" ]
  [ -f "${vendor_root}/oauth2-proxy/Chart.yaml" ]
  grep -Fq '{{- if hasKey .Values.config "sessionTTL" }}' "${vendor_root}/headlamp/templates/deployment.yaml"
  grep -Fq -- '- "-session-ttl={{ .Values.config.sessionTTL }}"' "${vendor_root}/headlamp/templates/deployment.yaml"
  grep -Fq '"minimum": 1' "${vendor_root}/headlamp/values.schema.json"
}

@test "render_otel_gateway_manifest routes logs to VictoriaLogs" {
  apps_dir="${BATS_TEST_TMPDIR}/apps"
  mkdir -p "${apps_dir}"

  run bash -lc "export ENABLE_PROMETHEUS=true ENABLE_GRAFANA=true ENABLE_VICTORIA_LOGS=true ENABLE_OTEL_GATEWAY=false OPENTELEMETRY_COLLECTOR_CHART_VERSION=0.158.1; source '${SCRIPT}'; render_otel_gateway_manifest '${apps_dir}'; cat '${apps_dir}/96-otel-collector-prometheus.application.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"otlphttp/victoria-logs"* ]]
  [[ "${output}" == *"/insert/opentelemetry/v1/logs"* ]]
}

@test "prune_argocd_app_manifests keeps cert-manager when gateway TLS is disabled but cert-manager stays enabled" {
  apps_dir="${BATS_TEST_TMPDIR}/apps"
  mkdir -p "${apps_dir}"

  cat >"${apps_dir}/001-cert-manager.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cert-manager
EOF

  cat >"${apps_dir}/002-nginx-gateway-fabric.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: nginx-gateway-fabric
EOF

  run bash -lc "export ENABLE_CERT_MANAGER=true ENABLE_GATEWAY_TLS=false; source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'"

  [ "${status}" -eq 0 ]
  [ -f "${apps_dir}/001-cert-manager.application.yaml" ]
  [ ! -f "${apps_dir}/002-nginx-gateway-fabric.application.yaml" ]
}

@test "sync-gitea-policies can load render inputs from a GitOps render contract" {
  contract_file="${BATS_TEST_TMPDIR}/gitops-render-contract.json"
  full_render_contract "$(cat <<'EOF'
{
  "enable_headlamp": true,
  "enable_prometheus": true,
  "enable_grafana": true,
  "enable_app_repo_sentiment": true,
  "prefer_external_images": true,
  "external_sentiment_api": "host.docker.internal:5002/platform/sentiment-api:contract",
  "external_sentiment_ui": "host.docker.internal:5002/platform/sentiment-auth-ui:contract",
  "prefer_external_platform": true,
  "external_platform_idp_core": "host.docker.internal:5002/platform/idp-core:contract",
  "grafana_image_registry": "host.docker.internal:5002",
  "grafana_image_repository": "platform/grafana-victorialogs",
  "grafana_image_tag": "contract",
  "grafana_victoria_logs_plugin_url": "",
  "grafana_liveness_initial_delay_seconds": 111
}
EOF
)" >"${contract_file}"

  run bash -lc "export GITOPS_RENDER_CONTRACT_FILE='${contract_file}'; source '${SCRIPT}'; printf '%s\n' \"\$ENABLE_HEADLAMP\" \"\$ENABLE_PROMETHEUS\" \"\$ENABLE_GRAFANA\" \"\$ENABLE_APP_REPO_SENTIMENT\" \"\$PREFER_EXTERNAL_WORKLOAD_IMAGES\" \"\$EXTERNAL_IMAGE_SENTIMENT_API\" \"\$PREFER_EXTERNAL_PLATFORM_IMAGES\" \"\$EXTERNAL_PLATFORM_IMAGE_IDP_CORE\" \"\$GRAFANA_IMAGE_REPOSITORY\" \"\$GRAFANA_LIVENESS_INITIAL_DELAY_SECONDS\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'true\ntrue\ntrue\ntrue\ntrue\nhost.docker.internal:5002/platform/sentiment-api:contract\ntrue\nhost.docker.internal:5002/platform/idp-core:contract\nplatform/grafana-victorialogs\n111')" ]
}

@test "sync-gitea-policies keeps explicit render inputs ahead of a GitOps render contract" {
  contract_file="${BATS_TEST_TMPDIR}/gitops-render-contract.json"
  full_render_contract "$(cat <<'EOF'
{
  "enable_headlamp": false,
  "prefer_external_platform": true,
  "external_platform_idp_core": "host.docker.internal:5002/platform/idp-core:contract"
}
EOF
)" >"${contract_file}"

  run bash -lc "export GITOPS_RENDER_CONTRACT_FILE='${contract_file}' ENABLE_HEADLAMP=true PREFER_EXTERNAL_PLATFORM_IMAGES=true EXTERNAL_PLATFORM_IMAGE_IDP_CORE='host.docker.internal:5002/platform/idp-core:env'; source '${SCRIPT}' 2>/dev/null; printf '%s\n' \"\$ENABLE_HEADLAMP\" \"\$PREFER_EXTERNAL_PLATFORM_IMAGES\" \"\$EXTERNAL_PLATFORM_IMAGE_IDP_CORE\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'true\ntrue\nhost.docker.internal:5002/platform/idp-core:env')" ]
}

@test "render_prometheus_application_manifest injects alertmanager startup-safe resources" {
  apps_dir="${BATS_TEST_TMPDIR}/argocd-apps"
  mkdir -p "${apps_dir}"
  cat >"${apps_dir}/90-prometheus.application.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
spec:
  source:
    helm:
      values: |
        alertmanager:
          enabled: false
        extraScrapeConfigs: |
          - job_name: demo
EOF

  run bash -lc "export ENABLE_ALERTMANAGER=true HARDENED_IMAGE_REGISTRY='registry.example.test/dhi'; source '${SCRIPT}'; render_prometheus_application_manifest '${apps_dir}/90-prometheus.application.yaml'; cat '${apps_dir}/90-prometheus.application.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"repository: registry.example.test/dhi/alertmanager"* ]]
  [[ "${output}" == *$'resources:\n            requests:\n              cpu: 10m\n              memory: 32Mi\n            limits:\n              cpu: 40m\n              memory: 96Mi'* ]]
  [[ "${output}" != *"cpu: 200m"* ]]
  [[ "${output}" != *"memory: 256Mi"* ]]
}

@test "sync-gitea-policies contract renders external image tree changes" {
  repo_dir="${BATS_TEST_TMPDIR}/repo"
  workload_file="${repo_dir}/apps/sentiment/dev/all.yaml"
  idp_manifest="${repo_dir}/apps/idp/all.yaml"
  mcp_manifest="${repo_dir}/apps/mcp/all.yaml"
  chatgpt_manifest="${repo_dir}/apps/chatgpt-sim/all.yaml"
  contract_file="${BATS_TEST_TMPDIR}/gitops-render-contract.json"
  mkdir -p "$(dirname "${workload_file}")" "$(dirname "${idp_manifest}")" "$(dirname "${mcp_manifest}")" "$(dirname "${chatgpt_manifest}")"

  cat >"${workload_file}" <<'EOF'
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: sentiment-api
          image: platform/sentiment-api:latest
EOF
  cat >"${idp_manifest}" <<'EOF'
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: idp-core
          image: platform/idp-core:latest
EOF
  cat >"${mcp_manifest}" <<'EOF'
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: platform-mcp
          image: localhost:30090/platform/platform-mcp:latest
EOF
  cat >"${chatgpt_manifest}" <<'EOF'
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: chatgpt-sim
          image: localhost:30090/platform/chatgpt-sim:latest
EOF

  full_render_contract "$(cat <<'EOF'
{
  "prefer_external_images": true,
  "external_sentiment_api": "host.docker.internal:5002/platform/sentiment-api:golden",
  "external_platform_mcp": "host.docker.internal:5002/platform/platform-mcp:golden",
  "external_platform_chatgpt_sim": "host.docker.internal:5002/platform/chatgpt-sim:golden",
  "prefer_external_platform": true,
  "external_platform_idp_core": "host.docker.internal:5002/platform/idp-core:golden"
}
EOF
)" >"${contract_file}"

  run bash -lc "export GITOPS_RENDER_CONTRACT_FILE='${contract_file}'; source '${SCRIPT}'; apply_external_workload_images '${workload_file}'; apply_external_platform_images '${repo_dir}'; cat '${workload_file}' '${idp_manifest}' '${mcp_manifest}' '${chatgpt_manifest}'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(cat <<'EOF'
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: sentiment-api
          image: host.docker.internal:5002/platform/sentiment-api:golden
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: idp-core
          image: host.docker.internal:5002/platform/idp-core:golden
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: platform-mcp
          image: host.docker.internal:5002/platform/platform-mcp:golden
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: chatgpt-sim
          image: host.docker.internal:5002/platform/chatgpt-sim:golden
EOF
)" ]
}

@test "platform-mcp can render from platform image refs without workload shortcuts" {
  repo_dir="${BATS_TEST_TMPDIR}/repo"
  mcp_manifest="${repo_dir}/apps/mcp/all.yaml"
  contract_file="${BATS_TEST_TMPDIR}/gitops-render-contract.json"
  mkdir -p "$(dirname "${mcp_manifest}")"
  cat >"${mcp_manifest}" <<'EOF'
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
        - name: platform-mcp
          image: localhost:30090/platform/platform-mcp:latest
EOF
  full_render_contract "$(cat <<'EOF'
{
  "prefer_external_images": false,
  "prefer_external_platform": true,
  "external_platform_mcp": "host.docker.internal:5002/platform/platform-mcp:0.1.0"
}
EOF
)" >"${contract_file}"

  run bash -lc "export GITOPS_RENDER_CONTRACT_FILE='${contract_file}'; source '${SCRIPT}'; apply_external_workload_images '${mcp_manifest}'; apply_external_platform_images '${repo_dir}'; cat '${mcp_manifest}'"

  [ "${status}" -eq 0 ]
  grep -Fq "image: host.docker.internal:5002/platform/platform-mcp:0.1.0" <<<"${output}"
}

@test "render_grafana_application_manifest injects Grafana image and plugin values" {
  app_file="${BATS_TEST_TMPDIR}/95-grafana.application.yaml"

  cat >"${app_file}" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
spec:
  source:
    helm:
      values: |
        image:
          registry: __GRAFANA_IMAGE_REGISTRY__
          repository: __GRAFANA_IMAGE_REPOSITORY__
          tag: __GRAFANA_IMAGE_TAG__
        sidecar:
          image:
            registry: __GRAFANA_SIDECAR_IMAGE_REGISTRY__
            repository: __GRAFANA_SIDECAR_IMAGE_REPOSITORY__
            tag: __GRAFANA_SIDECAR_IMAGE_TAG__
__GRAFANA_PLUGINS_VALUES__
        livenessProbe:
          initialDelaySeconds: __GRAFANA_LIVENESS_INITIAL_DELAY_SECONDS__
EOF

  run bash -lc "export GRAFANA_IMAGE_REGISTRY='docker.io' GRAFANA_IMAGE_REPOSITORY='grafana/grafana' GRAFANA_IMAGE_TAG='12.3.1' GRAFANA_SIDECAR_IMAGE_REGISTRY='quay.io' GRAFANA_SIDECAR_IMAGE_REPOSITORY='kiwigrid/k8s-sidecar' GRAFANA_SIDECAR_IMAGE_TAG='2.5.0' GRAFANA_VICTORIA_LOGS_PLUGIN_URL='https://example.test/plugin.zip;victoriametrics-logs-datasource' GRAFANA_LIVENESS_INITIAL_DELAY_SECONDS='120'; source '${SCRIPT}'; render_grafana_application_manifest '${app_file}'"

  [ "${status}" -eq 0 ]
  grep -Fq "registry: docker.io" "${app_file}"
  grep -Fq "repository: grafana/grafana" "${app_file}"
  grep -Fq "tag: 12.3.1" "${app_file}"
  grep -Fq "registry: quay.io" "${app_file}"
  grep -Fq "repository: kiwigrid/k8s-sidecar" "${app_file}"
  grep -Fq "tag: 2.5.0" "${app_file}"
  grep -Fq "https://example.test/plugin.zip;victoriametrics-logs-datasource" "${app_file}"
  grep -Fq "initialDelaySeconds: 120" "${app_file}"
}

@test "apply_external_platform_images can switch Grafana to a prebaked host image" {
  repo_dir="${BATS_TEST_TMPDIR}/repo"
  app_file="${repo_dir}/apps/argocd-apps/95-grafana.application.yaml"
  mkdir -p "${repo_dir}/apps/argocd-apps" "${repo_dir}/apps/platform-gateway-routes-sso"

  cat >"${app_file}" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
spec:
  source:
    helm:
      values: |
        image:
          registry: __GRAFANA_IMAGE_REGISTRY__
          repository: __GRAFANA_IMAGE_REPOSITORY__
          tag: __GRAFANA_IMAGE_TAG__
__GRAFANA_PLUGINS_VALUES__
EOF

  run bash -lc "export PREFER_EXTERNAL_PLATFORM_IMAGES=true EXTERNAL_PLATFORM_IMAGE_GRAFANA='host.docker.internal:5002/platform/grafana-victorialogs:12.4.18-v0.36.1'; source '${SCRIPT}'; apply_external_platform_images '${repo_dir}'; render_grafana_application_manifest '${app_file}'"

  [ "${status}" -eq 0 ]
  grep -Fq "registry: host.docker.internal:5002" "${app_file}"
  grep -Fq "repository: platform/grafana-victorialogs" "${app_file}"
  grep -Fq "tag: 12.4.18-v0.36.1" "${app_file}"
  grep -Fq "plugins: []" "${app_file}"
}

@test "render_argo_rollouts_application_manifest injects local Gateway API plugin image" {
  repo_dir="${BATS_TEST_TMPDIR}/repo"
  app_file="${repo_dir}/apps/argocd-apps/87-argo-rollouts.application.yaml"
  mkdir -p "${repo_dir}/apps/argocd-apps"

  cat >"${app_file}" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
spec:
  source:
    helm:
      values: |
        controller:
          initContainers:
            - name: install-gatewayapi-plugin
              image: __ARGO_ROLLOUTS_GATEWAYAPI_PLUGIN_IMAGE__
          trafficRouterPlugins:
            - name: argoproj-labs/gatewayAPI
              location: file:///var/run/argo-rollouts/plugins/gatewayapi-plugin
EOF

  run bash -lc "export ARGO_ROLLOUTS_GATEWAYAPI_PLUGIN_IMAGE='host.docker.internal:5002/platform/argo-rollouts-gatewayapi-plugin:v0.5.0'; source '${SCRIPT}'; render_argo_rollouts_application_manifest '${app_file}'"

  [ "${status}" -eq 0 ]
  grep -Fq "image: host.docker.internal:5002/platform/argo-rollouts-gatewayapi-plugin:v0.5.0" "${app_file}"
  grep -Fq "location: file:///var/run/argo-rollouts/plugins/gatewayapi-plugin" "${app_file}"
}

@test "Argo Rollouts vendoring uses the source Application chart version" {
  apps_dir="${BATS_TEST_TMPDIR}/apps"
  vendor_dir="${BATS_TEST_TMPDIR}/vendor"
  mkdir -p "${apps_dir}" "${vendor_dir}"
  cp "${REPO_ROOT}/terraform/kubernetes/apps/argocd-apps/87-argo-rollouts.application.yaml" "${apps_dir}/87-argo-rollouts.application.yaml"

  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes'; source '${SCRIPT}'; vendor_chart() { printf '%s\\t%s\\t%s\\n' \"\$1\" \"\$2\" \"\$3\"; }; rewrite_argocd_app_to_vendored_chart() { :; }; rewrite_external_argocd_apps_to_vendored_charts '${apps_dir}' '${vendor_dir}'"

  [ "${status}" -eq 0 ]
  [ "${output}" = $'https://argoproj.github.io/argo-helm\targo-rollouts\t2.44.1' ]
}

@test "external image render-input module maps contract defaults and manifest replacements" {
  run bash -lc "source '${SCRIPT}'; render_external_image_inputs"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"workload|EXTERNAL_IMAGE_SENTIMENT_API|external_sentiment_api|sentiment-api"* ]]
  [[ "${output}" == *"workload|EXTERNAL_IMAGE_SUBNETCALC_FRONTEND|external_subnetcalc_frontend|subnetcalc-frontend"* ]]
  [[ "${output}" == *"platform|EXTERNAL_PLATFORM_IMAGE_PLATFORM_MCP|external_platform_mcp|platform-mcp"* ]]
  [[ "${output}" == *"platform|EXTERNAL_PLATFORM_IMAGE_IDP_CORE|external_platform_idp_core|idp-core"* ]]
  [[ "${output}" == *"platform|EXTERNAL_PLATFORM_IMAGE_ARGO_ROLLOUTS_GATEWAYAPI_PLUGIN|external_platform_argo_rollouts_gatewayapi_plugin|argo-rollouts-gatewayapi-plugin"* ]]
}

@test "GitOps render-input module maps enablement and host contract defaults" {
  run bash -lc "source '${SCRIPT}'; render_gitops_render_inputs"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"bool|ENABLE_HUBBLE|enable_hubble|true"* ]]
  [[ "${output}" == *"bool|ENABLE_APP_REPO_SUBNETCALC|enable_app_repo_subnetcalc|false"* ]]
  [[ "${output}" == *"bool|ENABLE_PROGRESSIVE_DELIVERY|enable_progressive_delivery|false"* ]]
  [[ "${output}" == *"string|PLATFORM_BASE_DOMAIN|platform_base_domain|127.0.0.1.sslip.io"* ]]
  [[ "${output}" == *"string|ARGOCD_PUBLIC_HOST|argocd_public_host|"* ]]
  [[ "${output}" == *"string|SSO_PUBLIC_URL|sso_public_url|"* ]]
  [[ "${output}" == *"string|POLICIES_REPO_URL_CLUSTER|policies_repo_url_cluster|"* ]]
  [[ "${output}" == *"string|MCP_PUBLIC_HOST|mcp_public_host|"* ]]
  [[ "${output}" == *"bool|ENABLE_APIM_SIMULATOR|enable_apim_simulator|false"* ]]
  [[ "${output}" == *"bool|ENABLE_AGENTGATEWAY_AI_GATEWAY|enable_agentgateway_ai_gateway|false"* ]]
  [[ "${output}" == *"string|AGENTGATEWAY_AI_GATEWAY_PUBLIC_HOST|agentgateway_ai_gateway_public_host|"* ]]
  [[ "${output}" == *"string|AGENTGATEWAY_AI_GATEWAY_MODEL|agentgateway_ai_gateway_model|"* ]]
  [[ "${output}" == *"chart|AGENTGATEWAY_CHART_VERSION|agentgateway_chart_version|agentgateway_chart_version"* ]]
  [[ "${output}" == *"chart|GRAFANA_CHART_VERSION|grafana_chart_version|grafana_chart_version"* ]]
}

@test "progressive delivery render adds dev-only subnetcalc rollout overlay" {
  repo_dir="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${repo_dir}/apps/dev"
  printf '%s\n' \
    'namespace: dev' \
    'resources:' \
    '  - ../workloads/base' \
    'patches:' \
    '  - path: subnetcalc-router-gateway-canary-patch.yaml' \
    >"${repo_dir}/apps/dev/kustomization.yaml"

  run bash -lc "export ENABLE_PROGRESSIVE_DELIVERY=true ENABLE_APP_REPO_SUBNETCALC=true; source '${SCRIPT}'; configure_progressive_delivery '${repo_dir}'"

  [ "${status}" -eq 0 ]
  grep -Fq '  - subnetcalc-frontend-canary-service.yaml' "${repo_dir}/apps/dev/kustomization.yaml"
  grep -Fq 'path: subnetcalc-router-gateway-canary-patch.yaml' "${repo_dir}/apps/dev/kustomization.yaml"
  grep -Fq 'path: subnetcalc-frontend-rollout-patch.yaml' "${repo_dir}/apps/dev/kustomization.yaml"
  grep -Fq 'name: subnetcalc-frontend' "${repo_dir}/apps/dev/kustomization.yaml"
  [ "$(grep -c '^patches:' "${repo_dir}/apps/dev/kustomization.yaml")" -eq 1 ]
}

@test "progressive delivery render omits the gateway hairpin when Cilium owns Gateway API" {
  repo_dir="${BATS_TEST_TMPDIR}/repo-cilium-canary"
  mkdir -p "${repo_dir}/apps/dev"
  printf '%s\n' \
    'namespace: dev' \
    'resources:' \
    '  - ../workloads/base' \
    >"${repo_dir}/apps/dev/kustomization.yaml"

  run bash -lc "export ENABLE_PROGRESSIVE_DELIVERY=true ENABLE_APP_REPO_SUBNETCALC=true; source '${SCRIPT}'; configure_progressive_delivery '${repo_dir}'"

  [ "${status}" -eq 0 ]
  grep -Fq '  - subnetcalc-frontend-canary-service.yaml' "${repo_dir}/apps/dev/kustomization.yaml"
  grep -Fq 'path: subnetcalc-frontend-rollout-patch.yaml' "${repo_dir}/apps/dev/kustomization.yaml"
  # `grep -Fvq X file` only asks whether SOME line lacks X, which the seeded
  # `namespace: dev` line satisfies whatever the renderer writes. Assert that
  # NO line names the retired NGF hairpin patch.
  #
  # This guards against configure_progressive_delivery reintroducing the
  # hairpin; it does not cover its removal. Nothing here can write that entry,
  # so the assertion only fails if someone adds the ability. Removal is covered
  # by "cilium gateway render drops the subnetcalc canary gateway hairpin".
  ! grep -Fq 'subnetcalc-router-gateway-canary-patch.yaml' "${repo_dir}/apps/dev/kustomization.yaml"
}

@test "policy repo render vendors subnetcalc frontend canary route and dev ReferenceGrant" {
  run bash -lc "export STACK_DIR='${REPO_ROOT}/terraform/kubernetes' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=true ENABLE_APIM_SIMULATOR=true ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false ENABLE_SSO=true ENABLE_PROGRESSIVE_DELIVERY=true; source '${SCRIPT}'; render_policy_repo_tree '${BATS_TEST_TMPDIR}/render-canary-route' >/dev/null; test -f '${BATS_TEST_TMPDIR}/render-canary-route/repo/apps/platform-gateway-routes-sso/httproute-subnetcalc-frontend-dev.yaml'; test -f '${BATS_TEST_TMPDIR}/render-canary-route/repo/apps/platform-gateway-routes-sso/referencegrant-dev-subnetcalc-frontend.yaml'; grep -Fq 'subnetcalc-frontend-canary' '${BATS_TEST_TMPDIR}/render-canary-route/repo/apps/platform-gateway-routes-sso/httproute-subnetcalc-frontend-dev.yaml'; grep -Fq 'referencegrant-dev-subnetcalc-frontend.yaml' '${BATS_TEST_TMPDIR}/render-canary-route/repo/apps/platform-gateway-routes-sso/kustomization.yaml'; ! grep -Fq 'subnetcalc-router-gateway-canary-patch.yaml' '${BATS_TEST_TMPDIR}/render-canary-route/repo/apps/dev/kustomization.yaml'"

  [ "${status}" -eq 0 ]
}

@test "Terraform policies sync leaves chart and observability render values in GitOps contract" {
  gitops_tf="${REPO_ROOT}/terraform/kubernetes/gitops.tf"
  sync_block="$(sed -n '/resource \"null_resource\" \"sync_gitea_policies_repo\"/,/^}/p' "${gitops_tf}")"

  [[ "${sync_block}" == *"GITOPS_RENDER_CONTRACT_FILE"* ]]
  for env_name in \
    ENABLE_HUBBLE \
    ENABLE_POLICIES \
    ENABLE_GATEWAY_TLS \
    GATEWAY_HTTPS_HOST_PORT \
    PLATFORM_BASE_DOMAIN \
    PLATFORM_ADMIN_BASE_DOMAIN \
    ARGOCD_PUBLIC_HOST \
    SSO_PUBLIC_URL \
    GITEA_PUBLIC_HOST \
    GRAFANA_PUBLIC_HOST \
    HEADLAMP_PUBLIC_HOST \
    HUBBLE_PUBLIC_HOST \
    KYVERNO_PUBLIC_HOST \
    SENTIMENT_DEV_PUBLIC_HOST \
    SENTIMENT_UAT_PUBLIC_HOST \
    SUBNETCALC_DEV_PUBLIC_HOST \
    SUBNETCALC_UAT_PUBLIC_HOST \
    MCP_PUBLIC_HOST \
    MCP_CONSOLE_PUBLIC_HOST \
    ADMIN_ROUTE_ALLOWLIST_CIDRS \
    GATEWAY_TRUSTED_PROXY_CIDRS \
    ENABLE_CERT_MANAGER \
    ENABLE_ACTIONS_RUNNER \
    ENABLE_APP_REPO_SENTIMENT \
    ENABLE_APP_REPO_SUBNETCALC \
    ENABLE_APIM_SIMULATOR \
    ENABLE_AGENTGATEWAY_AI_GATEWAY \
    AGENTGATEWAY_AI_GATEWAY_PUBLIC_HOST \
    AGENTGATEWAY_AI_GATEWAY_MODEL \
    AGENTGATEWAY_CHART_VERSION \
    ENABLE_PROMETHEUS \
    ENABLE_GRAFANA \
    ENABLE_VICTORIA_LOGS \
    ENABLE_OTEL_GATEWAY \
    ENABLE_HEADLAMP \
    ENABLE_OBSERVABILITY_AGENT \
    HARDENED_IMAGE_REGISTRY \
    POLICIES_REPO_URL_CLUSTER \
    CERT_MANAGER_CHART_VERSION \
    GRAFANA_CHART_VERSION \
    GRAFANA_IMAGE_REGISTRY \
    GRAFANA_IMAGE_REPOSITORY \
    GRAFANA_IMAGE_TAG \
    GRAFANA_SIDECAR_IMAGE_REGISTRY \
    GRAFANA_SIDECAR_IMAGE_REPOSITORY \
    GRAFANA_SIDECAR_IMAGE_TAG \
    GRAFANA_VICTORIA_LOGS_PLUGIN_URL \
    GRAFANA_LIVENESS_INITIAL_DELAY_SECONDS \
    HEADLAMP_CHART_VERSION \
    KYVERNO_CHART_VERSION \
    OAUTH2_PROXY_CHART_VERSION \
    OPENTELEMETRY_COLLECTOR_CHART_VERSION \
    POLICY_REPORTER_CHART_VERSION \
    PROMETHEUS_CHART_VERSION \
    VICTORIA_LOGS_CHART_VERSION; do
    [[ "${sync_block}" != *"${env_name}"* ]]
  done
}

@test "Terraform policies sync waits for workload registry secrets before app-of-apps reconciliation" {
  gitops_tf="${REPO_ROOT}/terraform/kubernetes/gitops.tf"
  sync_block="$(awk '/resource \"null_resource\" \"sync_gitea_policies_repo\"/{capture=1} capture{print} /^# -----------------------------------------------------------------------------/{if (capture) exit}' "${gitops_tf}")"
  gitea_tf="${REPO_ROOT}/terraform/kubernetes/gitea.tf"
  registry_secret_block="$(awk '/resource \"kubernetes_secret_v1\" \"gitea_registry_creds\"/{capture=1} capture{print} /^resource \"kubectl_manifest\" \"argocd_app_gitea\"/{if (capture) exit}' "${gitea_tf}")"

  [[ "${sync_block}" == *"kubernetes_secret_v1.gitea_registry_creds"* ]]
  [[ "${registry_secret_block}" == *"kubernetes_namespace_v1.dev"* ]]
  [[ "${registry_secret_block}" == *"kubernetes_namespace_v1.uat"* ]]
  [[ "${registry_secret_block}" == *"kubernetes_namespace_v1.apim"* ]]
  [[ "${registry_secret_block}" == *"kubectl_manifest.namespace_mcp"* ]]
}

@test "Terraform policies sync waits for app-of-apps workload support secrets" {
  gitops_tf="${REPO_ROOT}/terraform/kubernetes/gitops.tf"
  sync_block="$(awk '/resource \"null_resource\" \"sync_gitea_policies_repo\"/{capture=1} capture{print} /^# -----------------------------------------------------------------------------/{if (capture) exit}' "${gitops_tf}")"

  [[ "${sync_block}" == *"kubernetes_secret_v1.headlamp_mkcert_ca"* ]]
}

@test "Terraform refreshes repo-backed child apps in app-of-apps mode" {
  rules="${REPO_ROOT}/terraform/kubernetes/component-rules.json"

  for app in app-of-apps cilium-policies platform-gateway-routes; do
    jq -e --arg app "${app}" '.argocd_apps[] | select(.name == $app) | .refresh and ([.any_of[][]] | index("enable_app_of_apps") == (if $app == "app-of-apps" then 0 else null end))' "${rules}" >/dev/null || { echo "${app}"; return 1; }
  done
  grep -Fq 'for app in local.argocd_apps_needed : app.name if app.refresh' "${REPO_ROOT}/terraform/kubernetes/locals.tf"
}

@test "app-of-apps render prunes SSO children when SSO is disabled" {
  apps_dir="${BATS_TEST_TMPDIR}/argocd-apps"
  mkdir -p "${apps_dir}"
  touch \
    "${apps_dir}/78-idp.application.yaml" \
    "${apps_dir}/79-mcp.application.yaml" \
    "${apps_dir}/80-chatgpt-sim.application.yaml"

  run bash -lc "export ENABLE_SSO=false ENABLE_HEADLAMP=false ENABLE_POLICIES=false ENABLE_CERT_MANAGER=false ENABLE_GATEWAY_TLS=false ENABLE_ACTIONS_RUNNER=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_APIM_SIMULATOR=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_GRAFANA=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false; source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'; find '${apps_dir}' -maxdepth 1 -type f -print"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"78-idp.application.yaml"* ]]
  [[ "${output}" != *"79-mcp.application.yaml"* ]]
  [[ "${output}" != *"80-chatgpt-sim.application.yaml"* ]]
}

@test "app-of-apps render creates Headlamp child application when enabled" {
  apps_dir="${BATS_TEST_TMPDIR}/argocd-apps"
  mkdir -p "${apps_dir}"

  run bash -lc "export POLICIES_REPO_URL_CLUSTER='ssh://git@gitea-ssh.gitea.svc.cluster.local:22/platform/policies.git' ENABLE_HEADLAMP=true ENABLE_SSO=false HEADLAMP_CLUSTER_ROLE_BINDING_CREATE=true; source '${SCRIPT}'; render_headlamp_application_manifest '${apps_dir}'; cat '${apps_dir}/85-headlamp.application.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"name: headlamp"* ]]
  [[ "${output}" == *"path: apps/vendor/charts/headlamp"* ]]
  [[ "${output}" != *"sessionTTL:"* ]]
  [[ "${output}" == *"probes:"* ]]
  [[ "${output}" == *"initialDelaySeconds: 20"* ]]
  [[ "${output}" == *"initialDelaySeconds: 10"* ]]
  [[ "${output}" == *"CreateNamespace=false"* ]]
}

@test "app-of-apps render wires Headlamp OIDC to provider-aware SSO issuer" {
  apps_dir="${BATS_TEST_TMPDIR}/argocd-apps"
  mkdir -p "${apps_dir}"

  run bash -lc "export POLICIES_REPO_URL_CLUSTER='ssh://git@gitea-ssh.gitea.svc.cluster.local:22/platform/policies.git' ENABLE_HEADLAMP=true ENABLE_SSO=true SSO_PUBLIC_URL='https://keycloak.127.0.0.1.sslip.io/realms/platform' HEADLAMP_PUBLIC_HOST='headlamp.admin.127.0.0.1.sslip.io' HEADLAMP_OIDC_CLIENT_SECRET='secret' HEADLAMP_CLUSTER_ROLE_BINDING_CREATE=true HEADLAMP_OIDC_SKIP_TLS_VERIFY=true; source '${SCRIPT}'; render_headlamp_application_manifest '${apps_dir}'; cat '${apps_dir}/85-headlamp.application.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"issuerURL: https://keycloak.127.0.0.1.sslip.io/realms/platform"* ]]
  [[ "${output}" == *"scopes: openid,profile,email,groups"* ]]
}

@test "app-of-apps render uses direct gateway routes before SSO" {
  apps_dir="${BATS_TEST_TMPDIR}/argocd-apps"
  mkdir -p "${apps_dir}"
  cat >"${apps_dir}/50-platform-gateway-routes.application.yaml" <<'EOF'
spec:
  source:
    path: apps/platform-gateway-routes-sso
EOF

  run bash -lc "export ENABLE_SSO=false; source '${SCRIPT}'; render_platform_gateway_routes_application_manifest '${apps_dir}'; cat '${apps_dir}/50-platform-gateway-routes.application.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"path: apps/platform-gateway-routes"* ]]
  [[ "${output}" != *"path: apps/platform-gateway-routes-sso"* ]]
}

@test "app-of-apps render uses SSO gateway routes when SSO is enabled" {
  apps_dir="${BATS_TEST_TMPDIR}/argocd-apps"
  mkdir -p "${apps_dir}"
  cat >"${apps_dir}/50-platform-gateway-routes.application.yaml" <<'EOF'
spec:
  source:
    path: apps/platform-gateway-routes
EOF

  run bash -lc "export ENABLE_SSO=true; source '${SCRIPT}'; render_platform_gateway_routes_application_manifest '${apps_dir}'; cat '${apps_dir}/50-platform-gateway-routes.application.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"path: apps/platform-gateway-routes-sso"* ]]
}

# The admin allowlist moved from an NGF SnippetsFilter to a Cilium
# CiliumClusterwideNetworkPolicy, which has its own test below. The security
# headers come from the shared route rewriter rather than from each manifest.
@test "render_repo golden renders gateway route host, forwarded and security headers" {
  stack_dir="${BATS_TEST_TMPDIR}/stack-render"
  create_minimal_policy_stack "${stack_dir}"

  run bash -lc "export STACK_DIR='${stack_dir}' PLATFORM_BASE_DOMAIN='apps.example.test' PLATFORM_ADMIN_BASE_DOMAIN='admin.example.test' GATEWAY_HTTPS_HOST_PORT='8443' ADMIN_ROUTE_ALLOWLIST_CIDRS='10.0.0.0/8, 192.168.0.0/16' ENABLE_HUBBLE=true ENABLE_POLICIES=true ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=true ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_PROMETHEUS=true; source '${SCRIPT}'; render_repo '${BATS_TEST_TMPDIR}/render-out' >/dev/null; cat '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes/httproute-gitea.yaml'; printf '%s\n' '---NO-NGF-FILTER---'; ls '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes/' | grep -c snippetsfilter || true"

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(cat <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: gitea
spec:
  hostnames:
    - gitea.admin.example.test
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      filters:
        - type: RequestHeaderModifier
          requestHeaderModifier:
            set:
              - name: X-Forwarded-Host
                value: gitea.admin.example.test:8443
              - name: X-Forwarded-Port
                value: "8443"
              - name: X-Forwarded-Proto
                value: https
        - type: ResponseHeaderModifier
          responseHeaderModifier:
            set:
              - name: Strict-Transport-Security
                value: "max-age=63072000; includeSubDomains"
              - name: X-Content-Type-Options
                value: "nosniff"
              - name: X-Frame-Options
                value: "DENY"
              - name: Referrer-Policy
                value: "strict-origin-when-cross-origin"
      backendRefs:
        - group: ""
          kind: Service
          name: oauth2-proxy-gitea
          namespace: sso
          port: 4180
          weight: 1
---NO-NGF-FILTER---
0
EOF
)" ]
}

@test "admin hosts follow locals.tf when only the domains are given" {
  local base admin expected
  while IFS='|' read -r base admin expected; do
    run env -u ARGOCD_PUBLIC_HOST -u APIM_PUBLIC_HOST bash -c "export PLATFORM_BASE_DOMAIN='${base}' PLATFORM_ADMIN_BASE_DOMAIN='${admin}'; source '${SCRIPT}'; echo \"\${ARGOCD_PUBLIC_HOST} \${APIM_PUBLIC_HOST}\""
    [ "${status}" -eq 0 ]
    [ "${output}" = "argocd.${expected} apim.${expected}" ] || { echo "${base}|${admin}: ${output}"; return 1; }
  done <<'CASES'
apps.example.test||admin.apps.example.test
apps.example.test|ops.example.test|ops.example.test
apps.example.test|apps.example.test|apps.example.test
CASES
}

@test "a render contract settles the hosts, whatever admin domain it or the environment gives" {
  local contract="${BATS_TEST_TMPDIR}/contract.json" env_admin contract_admin
  for contract_admin in "" ops.example.test; do
    full_render_contract "{\"platform_admin_base_domain\": \"${contract_admin}\", \"argocd_public_host\": \"argocd.applied.example.test\", \"keycloak_public_host\": \"keycloak.applied.example.test\"}" >"${contract}"
    for env_admin in "" env.example.test; do
      run env -u ARGOCD_PUBLIC_HOST -u KEYCLOAK_PUBLIC_HOST PLATFORM_ADMIN_BASE_DOMAIN="${env_admin}" GITOPS_RENDER_CONTRACT_FILE="${contract}" \
        bash -c "source '${SCRIPT}' 2>/dev/null; echo \"\${ARGOCD_PUBLIC_HOST} \${KEYCLOAK_PUBLIC_HOST}\""
      [ "${status}" -eq 0 ]
      [ "${output}" = "argocd.applied.example.test keycloak.applied.example.test" ] || { echo "${contract_admin}|${env_admin}: ${output}"; return 1; }
    done
  done
}

@test "the renderer refuses a render contract with any key missing" {
  local contract="${BATS_TEST_TMPDIR}/contract.json" partial="${BATS_TEST_TMPDIR}/partial.json" key
  full_render_contract >"${contract}"
  run env GITOPS_RENDER_CONTRACT_FILE="${contract}" bash -c "source '${SCRIPT}'; echo loaded"
  [ "${output}" = "loaded" ] || { echo "${output}"; return 1; }

  for key in argocd_public_host platform_admin_base_domain enable_sso prometheus_chart_version external_platform_idp_core; do
    jq --arg key "${key}" 'del(.[$key])' "${contract}" >"${partial}"
    run env GITOPS_RENDER_CONTRACT_FILE="${partial}" bash -c "source '${SCRIPT}'; echo loaded"
    [ "${status}" -ne 0 ] || { echo "accepted without ${key}"; return 1; }
    [[ "${output}" == *"does not give: ${key}."* && "${output}" != *loaded* ]] || { echo "${output}"; return 1; }
    jq --arg key "${key}" '.[$key] = null' "${contract}" >"${partial}"
    run env GITOPS_RENDER_CONTRACT_FILE="${partial}" bash -c "source '${SCRIPT}'; echo loaded"
    [ "${status}" -ne 0 ] || { echo "accepted a null ${key}"; return 1; }
  done

  # An empty host would be derived again, which is what the contract prevents.
  for key in $(jq -r 'keys[] | select(test("_public_(host|url)$"))' "${contract}"); do
    jq --arg key "${key}" '.[$key] = ""' "${contract}" >"${partial}"
    run env GITOPS_RENDER_CONTRACT_FILE="${partial}" bash -c "source '${SCRIPT}'; echo loaded"
    [ "${status}" -ne 0 ] || { echo "accepted an empty ${key}"; return 1; }
  done

  for version in '1' '3' '"2x"' 'null'; do
    jq --argjson version "${version}" '.schema_version = $version' "${contract}" >"${partial}"
    run env GITOPS_RENDER_CONTRACT_FILE="${partial}" bash -c "source '${SCRIPT}'; echo loaded"
    [[ "${status}" -ne 0 && "${output}" == *"schema_version"* ]] || { echo "accepted version ${version}"; return 1; }
  done
}

@test "a push needs a render contract" {
  run env -u GITOPS_RENDER_CONTRACT_FILE STACK_DIR="${REPO_ROOT}/terraform/kubernetes" bash "${SCRIPT}" --execute
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"GITOPS_RENDER_CONTRACT_FILE is required"* ]]
}

@test "prune keeps the observability namespace for the node agent alone" {
  apps_dir="${BATS_TEST_TMPDIR}/agent-apps"
  mkdir -p "${apps_dir}"
  touch "${apps_dir}/80-observability.namespace.yaml" "${apps_dir}/100-otel-collector-agent.application.yaml"

  run bash -c "export $(uat_apps_prune_env) ENABLE_OBSERVABILITY_AGENT=true; source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'"
  [ "${status}" -eq 0 ]
  [ -f "${apps_dir}/80-observability.namespace.yaml" ]
  [ -f "${apps_dir}/100-otel-collector-agent.application.yaml" ]

  run bash -c "export $(uat_apps_prune_env); source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'"
  [ "${status}" -eq 0 ]
  [ -z "$(ls "${apps_dir}")" ]
}

@test "render_repo golden prunes disabled SSO routes" {
  stack_dir="${BATS_TEST_TMPDIR}/stack-render"
  create_minimal_policy_stack "${stack_dir}"

  run bash -lc "export STACK_DIR='${stack_dir}' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_PROMETHEUS=false; source '${SCRIPT}'; render_repo '${BATS_TEST_TMPDIR}/render-out' >/dev/null; cat '${BATS_TEST_TMPDIR}/render-out/repo/apps/idp/all.yaml'; printf '%s\n' '---KUSTOMIZATION---'; cat '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes-sso/kustomization.yaml'; printf '%s\n' '---GRANT---'; cat '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes-sso/referencegrant-sso.yaml'"

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(cat <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: idp-core
---KUSTOMIZATION---
resources:
  - httproute-portal-api.yaml
  - referencegrant-sso.yaml
---GRANT---
apiVersion: gateway.networking.k8s.io/v1beta1
kind: ReferenceGrant
spec:
  to:
    - group: ""
      kind: Service
      name: oauth2-proxy-idp-core
EOF
)" ]
}

@test "render_repo prunes disabled agentgateway AI gateway resources" {
  stack_dir="${BATS_TEST_TMPDIR}/stack-render"
  create_minimal_policy_stack "${stack_dir}"

  run bash -lc "export STACK_DIR='${stack_dir}' ENABLE_HUBBLE=false ENABLE_POLICIES=false ENABLE_GATEWAY_TLS=true ENABLE_HEADLAMP=false ENABLE_GRAFANA=false ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false; source '${SCRIPT}'; render_repo '${BATS_TEST_TMPDIR}/render-out' >/dev/null; test ! -e '${BATS_TEST_TMPDIR}/render-out/repo/apps/argocd-apps/68-agentgateway-crds.application.yaml'; test ! -e '${BATS_TEST_TMPDIR}/render-out/repo/apps/argocd-apps/69-agentgateway.application.yaml'; test ! -e '${BATS_TEST_TMPDIR}/render-out/repo/apps/argocd-apps/73-agentgateway-ai-gateway.application.yaml'; test ! -e '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes/httproute-agentgateway-ai-gateway.yaml'; test ! -e '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes-sso/httproute-agentgateway-ai-gateway.yaml'; ! grep -R 'agentgateway-ai-gateway' '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes' '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes-sso'"

  [ "${status}" -eq 0 ]
}

@test "render_repo renders agentgateway AI gateway route from GitOps contract" {
  stack_dir="${BATS_TEST_TMPDIR}/stack-render"
  contract_file="${BATS_TEST_TMPDIR}/gitops-render-contract.json"
  create_minimal_policy_stack "${stack_dir}"
  full_render_contract "$(cat <<'EOF'
{
  "enable_agentgateway_ai_gateway": true,
  "agentgateway_ai_gateway_public_host": "llm.apps.example.test"
}
EOF
)" >"${contract_file}"

  run bash -lc "export STACK_DIR='${stack_dir}' GITOPS_RENDER_CONTRACT_FILE='${contract_file}'; source '${SCRIPT}'; render_repo '${BATS_TEST_TMPDIR}/render-out' >/dev/null; cat '${BATS_TEST_TMPDIR}/render-out/repo/apps/agentgateway-ai-gateway/all.yaml'; printf '%s\n' '---ROUTE---'; cat '${BATS_TEST_TMPDIR}/render-out/repo/apps/platform-gateway-routes/httproute-agentgateway-ai-gateway.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"name: local-openai-compatible"* ]]
  [[ "${output}" == *"host: host.docker.internal"* ]]
  [[ "${output}" == *"port: 8000"* ]]
  [[ "${output}" == *"llm.apps.example.test"* ]]
  [[ "${output}" == *"kind: AgentgatewayParameters"* ]]
  [[ "${output}" == *"parametersRef:"* ]]
  [[ "${output}" == *"seccompProfile:"* ]]
  [[ "${output}" == *"type: RuntimeDefault"* ]]
}

@test "render_repo golden renders Grafana chart values from GitOps contract" {
  stack_dir="${BATS_TEST_TMPDIR}/stack-render"
  contract_file="${BATS_TEST_TMPDIR}/gitops-render-contract.json"
  create_minimal_policy_stack "${stack_dir}"
  full_render_contract "$(cat <<'EOF'
{
  "enable_prometheus": true,
  "enable_grafana": true,
  "grafana_chart_version": "9.9.9",
  "grafana_image_registry": "registry.example.test",
  "grafana_image_repository": "platform/grafana-victorialogs",
  "grafana_image_tag": "12.3.4-contract",
  "grafana_sidecar_image_registry": "sidecar.example.test",
  "grafana_sidecar_image_repository": "platform/k8s-sidecar",
  "grafana_sidecar_image_tag": "2.3.4-contract",
  "grafana_victoria_logs_plugin_url": "",
  "grafana_liveness_initial_delay_seconds": 77
}
EOF
)" >"${contract_file}"

  run bash -lc "export STACK_DIR='${stack_dir}' GITOPS_RENDER_CONTRACT_FILE='${contract_file}'; source '${SCRIPT}'; render_repo '${BATS_TEST_TMPDIR}/render-out' >/dev/null; cat '${BATS_TEST_TMPDIR}/render-out/repo/apps/argocd-apps/95-grafana.application.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"repoURL: ${POLICIES_REPO_URL_CLUSTER}"* ]]
  [[ "${output}" == *"targetRevision: main"* ]]
  [[ "${output}" == *"path: apps/vendor/charts/grafana"* ]]
  [[ "${output}" == *"registry: registry.example.test"* ]]
  [[ "${output}" == *"repository: platform/grafana-victorialogs"* ]]
  [[ "${output}" == *"tag: 12.3.4-contract"* ]]
  [[ "${output}" == *"registry: sidecar.example.test"* ]]
  [[ "${output}" == *"repository: platform/k8s-sidecar"* ]]
  [[ "${output}" == *"tag: 2.3.4-contract"* ]]
  [[ "${output}" == *"plugins: []"* ]]
  [[ "${output}" == *"initialDelaySeconds: 77"* ]]
}

uat_apps_prune_env() {
  printf '%s' "ENABLE_SSO=false ENABLE_HEADLAMP=false ENABLE_POLICIES=false ENABLE_CERT_MANAGER=false ENABLE_GATEWAY_TLS=false ENABLE_ACTIONS_RUNNER=false ENABLE_APIM_SIMULATOR=false ENABLE_AGENTGATEWAY_AI_GATEWAY=false ENABLE_PROMETHEUS=false ENABLE_GRAFANA=false ENABLE_VICTORIA_LOGS=false ENABLE_OTEL_GATEWAY=false ENABLE_OBSERVABILITY_AGENT=false"
}

seed_dev_uat_apps() {
  apps_dir="${BATS_TEST_TMPDIR}/argocd-apps"
  mkdir -p "${apps_dir}"
  touch \
    "${apps_dir}/74-dev.application.yaml" \
    "${apps_dir}/76-uat.application.yaml"
}

@test "app-of-apps render keeps dev and uat when uat apps are enabled" {
  seed_dev_uat_apps

  run bash -lc "export $(uat_apps_prune_env) ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=false ENABLE_UAT_APPS=true; source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'; find '${apps_dir}' -maxdepth 1 -type f -print"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"74-dev.application.yaml"* ]]
  [[ "${output}" == *"76-uat.application.yaml"* ]]
}

@test "app-of-apps render drops only the uat workload sync when uat apps are disabled" {
  seed_dev_uat_apps

  run bash -lc "export $(uat_apps_prune_env) ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=false ENABLE_UAT_APPS=false; source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'; find '${apps_dir}' -maxdepth 1 -type f -print"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"74-dev.application.yaml"* ]]
  [[ "${output}" != *"76-uat.application.yaml"* ]]
}

@test "app-of-apps render defaults to deploying uat apps when ENABLE_UAT_APPS is unset" {
  seed_dev_uat_apps

  run bash -lc "export $(uat_apps_prune_env) ENABLE_APP_REPO_SENTIMENT=true ENABLE_APP_REPO_SUBNETCALC=false; unset ENABLE_UAT_APPS; source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'; find '${apps_dir}' -maxdepth 1 -type f -print"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"76-uat.application.yaml"* ]]
}

@test "app-of-apps render still prunes dev and uat together when no app repo is enabled" {
  seed_dev_uat_apps

  run bash -lc "export $(uat_apps_prune_env) ENABLE_APP_REPO_SENTIMENT=false ENABLE_APP_REPO_SUBNETCALC=false ENABLE_UAT_APPS=true; source '${SCRIPT}'; prune_argocd_app_manifests '${apps_dir}'; find '${apps_dir}' -maxdepth 1 -type f -print"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"74-dev.application.yaml"* ]]
  [[ "${output}" != *"76-uat.application.yaml"* ]]
}

seed_platform_gateway_app() {
  repo_dir="${BATS_TEST_TMPDIR}/policy-repo"
  gateway_dir="${repo_dir}/apps/platform-gateway"
  mkdir -p "${gateway_dir}"
  touch \
    "${gateway_dir}/namespace.yaml" \
    "${gateway_dir}/gateway.yaml"

  shared_policies="${repo_dir}/cluster-policies/cilium/shared"
  mkdir -p "${shared_policies}"
  touch "${shared_policies}/cilium-gateway-ingress.yaml" "${shared_policies}/argocd-hardened.yaml"
  cat >"${shared_policies}/kustomization.yaml" <<'EOF'
resources:
  - argocd-hardened.yaml
  - cilium-gateway-ingress.yaml
EOF
  printf 'gatewayClassName: cilium\n' >"${gateway_dir}/gateway.yaml"

  # Seed the resources the cutover retires. Without them the render tests assert
  # the absence of files that were never created, which passes whatever the
  # renderer does. gateway-cilium.yaml is seeded too: it declares the same
  # Gateway that gateway.yaml now declares, so the renderer must delete the file
  # as well as its kustomization entry.
  local retired
  for retired in nginxproxy.yaml proxysettingspolicy-oauth-response-buffers.yaml \
    tls-hardening.yaml gateway-service.yaml agent-tls-bootstrap.yaml \
    gateway-cilium.yaml; do
    printf '# Retired by the Cilium cutover\n' >"${gateway_dir}/${retired}"
  done

  cat >"${gateway_dir}/kustomization.yaml" <<'EOF'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: platform-gateway
resources:
  - namespace.yaml
  - gateway.yaml
  - gateway-cilium.yaml
  - nginxproxy.yaml
  - proxysettingspolicy-oauth-response-buffers.yaml
  - tls-hardening.yaml
  - gateway-service.yaml
  - agent-tls-bootstrap.yaml
EOF
}

@test "cilium gateway render drops the subnetcalc canary gateway hairpin" {
  seed_platform_gateway_app
  mkdir -p "${repo_dir}/apps/dev"
  cat >"${repo_dir}/apps/dev/kustomization.yaml" <<'EOF'
patches:
  - path: subnetcalc-router-gateway-canary-patch.yaml
EOF
  cat >"${repo_dir}/apps/dev/subnetcalc-router-gateway-canary-patch.yaml" <<'EOF'
        proxy_pass https://platform-gateway-nginx-internal.platform-gateway.svc.cluster.local:443;
EOF

  run bash -lc "source '${SCRIPT}'; render_platform_gateway_for_cilium '${repo_dir}'; test ! -f '${repo_dir}/apps/dev/subnetcalc-router-gateway-canary-patch.yaml'; ! grep -Fq 'subnetcalc-router-gateway-canary-patch.yaml' '${repo_dir}/apps/dev/kustomization.yaml'; cat '${repo_dir}/apps/dev/kustomization.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"subnetcalc-router-gateway-canary-patch.yaml"* ]]
}

@test "cilium gateway render drops NGF gateway egress from subnetcalc-router" {
  seed_platform_gateway_app
  mkdir -p "${repo_dir}/cluster-policies/cilium/projects/subnetcalc"
  cat >"${repo_dir}/cluster-policies/cilium/projects/subnetcalc/subnetcalc-http-routes.yaml" <<'EOF'
    - toEndpoints:
        - matchLabels:
            "k8s:io.kubernetes.pod.namespace": platform-gateway
            "k8s:app.kubernetes.io/name": platform-gateway-nginx
            "k8s:gateway.networking.k8s.io/gateway-name": platform-gateway
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
EOF

  run bash -lc "source '${SCRIPT}'; render_platform_gateway_for_cilium '${repo_dir}'; cat '${repo_dir}/cluster-policies/cilium/projects/subnetcalc/subnetcalc-http-routes.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"platform-gateway-nginx"* ]]
  [[ "${output}" != *"toEntities:"* ]]
}

@test "platform gateway render is Cilium-only" {
  seed_platform_gateway_app

  run bash -lc "source '${SCRIPT}'; render_platform_gateway_for_cilium '${repo_dir}'; cat '${gateway_dir}/gateway.yaml'; find '${gateway_dir}' -maxdepth 1 -type f -print"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"gatewayClassName: cilium"* ]]
  [[ "${output}" != *"nginxproxy.yaml"* ]]
}

@test "platform gateway render swaps to the cilium gateway and drops NGF-only resources" {
  seed_platform_gateway_app

  run bash -lc "source '${SCRIPT}'; render_platform_gateway_for_cilium '${repo_dir}'; cat '${gateway_dir}/gateway.yaml'; find '${gateway_dir}' -maxdepth 1 -type f -print"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"gatewayClassName: cilium"* ]]
  [[ "${output}" != *"gatewayClassName: nginx"* ]]
  [[ "${output}" == *"namespace.yaml"* ]]
  # Six of the seven resources are NGF-coupled and cannot survive the cutover.
  [[ "${output}" != *"nginxproxy.yaml"* ]]
  [[ "${output}" != *"proxysettingspolicy-oauth-response-buffers.yaml"* ]]
  [[ "${output}" != *"tls-hardening.yaml"* ]]
  [[ "${output}" != *"gateway-service.yaml"* ]]
  [[ "${output}" != *"agent-tls-bootstrap.yaml"* ]]
  [[ "${output}" != *"gateway-cilium.yaml"* ]]
}

@test "platform gateway render prunes NGF-only entries from the kustomization" {
  seed_platform_gateway_app

  run bash -lc "source '${SCRIPT}'; render_platform_gateway_for_cilium '${repo_dir}'; cat '${gateway_dir}/kustomization.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"- gateway.yaml"* ]]
  [[ "${output}" == *"- namespace.yaml"* ]]
  [[ "${output}" != *"- nginxproxy.yaml"* ]]
  [[ "${output}" != *"- tls-hardening.yaml"* ]]
  [[ "${output}" != *"- gateway-service.yaml"* ]]
  [[ "${output}" != *"- agent-tls-bootstrap.yaml"* ]]
  [[ "${output}" != *"- proxysettingspolicy-oauth-response-buffers.yaml"* ]]
  [[ "${output}" != *"- gateway-cilium.yaml"* ]]
}

@test "platform gateway render deletes the orphan gateway-cilium.yaml, not just its entry" {
  seed_platform_gateway_app

  # gateway-cilium.yaml declares the same Gateway that gateway.yaml now declares.
  # Dropping only the kustomization entry would leave a second file for one
  # resource in the repo.
  run bash -lc "source '${SCRIPT}'; test -f '${gateway_dir}/gateway-cilium.yaml'; render_platform_gateway_for_cilium '${repo_dir}'; test ! -f '${gateway_dir}/gateway-cilium.yaml'; cat '${gateway_dir}/kustomization.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"gateway-cilium.yaml"* ]]
}

@test "platform gateway render ships the reserved ingress policy only in cilium mode" {
  seed_platform_gateway_app

  run bash -lc "source '${SCRIPT}'; render_platform_gateway_for_cilium '${repo_dir}'; find '${shared_policies}' -maxdepth 1 -type f -print; cat '${shared_policies}/kustomization.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"cilium-gateway-ingress.yaml"* ]]
  [[ "${output}" == *"argocd-hardened.yaml"* ]]
}

@test "platform gateway render retains the reserved ingress policy" {
  seed_platform_gateway_app

  run bash -lc "source '${SCRIPT}'; render_platform_gateway_for_cilium '${repo_dir}'; find '${shared_policies}' -maxdepth 1 -type f -print; cat '${shared_policies}/kustomization.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"cilium-gateway-ingress.yaml"* ]]
  [[ "${output}" == *"argocd-hardened.yaml"* ]]
}

seed_gateway_routes() {
  repo_dir="${BATS_TEST_TMPDIR}/policy-repo"
  routes_dir="${repo_dir}/apps/platform-gateway-routes"
  mkdir -p "${routes_dir}"

  cat >"${routes_dir}/httproute-argocd.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: argocd
  namespace: gateway-routes
spec:
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      filters:
        - type: ExtensionRef
          extensionRef:
            group: gateway.nginx.org
            kind: SnippetsFilter
            name: admin-allowlist
      backendRefs:
        - name: oauth2-proxy-argocd
          port: 4180
EOF

  cat >"${routes_dir}/httproute-keycloak.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: keycloak
  namespace: gateway-routes
spec:
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      filters:
        - type: ExtensionRef
          extensionRef:
            group: gateway.nginx.org
            kind: SnippetsFilter
            name: keycloak-admin
      backendRefs:
        - name: keycloak
          port: 8080
EOF

  touch "${routes_dir}/snippetsfilter-admin-allowlist.yaml"
  cat >"${routes_dir}/kustomization.yaml" <<'EOF'
resources:
  - httproute-argocd.yaml
  - httproute-keycloak.yaml
  - snippetsfilter-admin-allowlist.yaml
EOF
}

@test "cilium route render replaces the NGINX ExtensionRef with a core Gateway API filter" {
  seed_gateway_routes

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS=; source '${SCRIPT}'; render_gateway_routes_for_cilium '${repo_dir}'; cat '${routes_dir}/httproute-argocd.yaml'"

  [ "${status}" -eq 0 ]
  # The CRD does not exist in this mode, so any surviving ExtensionRef would put
  # the route into ResolvedRefs=False.
  [[ "${output}" != *"ExtensionRef"* ]]
  [[ "${output}" != *"gateway.nginx.org"* ]]
  [[ "${output}" == *"ResponseHeaderModifier"* ]]
  # Dropping these while the route kept working would be a silent regression.
  [[ "${output}" == *"Strict-Transport-Security"* ]]
  [[ "${output}" == *"X-Content-Type-Options"* ]]
  [[ "${output}" == *"Referrer-Policy"* ]]
  [[ "${output}" == *'value: "DENY"'* ]]
  [[ "${output}" == *"oauth2-proxy-argocd"* ]]
}

@test "cilium route render keeps same-origin framing for keycloak admin" {
  seed_gateway_routes

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS=; source '${SCRIPT}'; render_gateway_routes_for_cilium '${repo_dir}'; cat '${routes_dir}/httproute-keycloak.yaml'"

  [ "${status}" -eq 0 ]
  # Keycloak admin uses same-origin iframes for its browser storage check, so
  # DENY here would break the admin console.
  [[ "${output}" == *'value: "SAMEORIGIN"'* ]]
  [[ "${output}" != *'value: "DENY"'* ]]
}

@test "cilium route render drops the SnippetsFilter manifests and kustomization entries" {
  seed_gateway_routes

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS=; source '${SCRIPT}'; render_gateway_routes_for_cilium '${repo_dir}'; find '${routes_dir}' -maxdepth 1 -type f -print; cat '${routes_dir}/kustomization.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"snippetsfilter-admin-allowlist.yaml"* ]]
  [[ "${output}" == *"httproute-argocd.yaml"* ]]
}

@test "cilium route render turns a configured admin allowlist into a reserved ingress policy" {
  seed_gateway_routes
  mkdir -p "${repo_dir}/cluster-policies/cilium/shared"
  printf 'resources:\n' >"${repo_dir}/cluster-policies/cilium/shared/kustomization.yaml"
  cat >"${routes_dir}/httproute-argocd.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: argocd
spec:
  hostnames:
    - argocd.admin.example.test
  rules:
    - filters:
        - type: ExtensionRef
          extensionRef:
            group: gateway.nginx.org
            kind: SnippetsFilter
            name: admin-allowlist
EOF
  cat >"${routes_dir}/httproute-public.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: public
spec:
  hostnames:
    - subnetcalc.example.test
  rules: []
EOF

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS='10.0.0.0/8'; source '${SCRIPT}'; render_gateway_routes_for_cilium '${repo_dir}'; cat '${repo_dir}/cluster-policies/cilium/shared/cilium-gateway-admin-allowlist.yaml'; cat '${repo_dir}/cluster-policies/cilium/shared/kustomization.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"name: cilium-gateway-admin-allowlist"* ]]
  [[ "${output}" == *"key: reserved:ingress"* ]]
  [[ "${output}" == *"cidr: 10.0.0.0/8"* ]]
  [[ "${output}" == *'host: "^argocd\\.admin\\.example\\.test$"'* ]]
  [[ "${output}" == *"cidr: 0.0.0.0/0"* ]]
  [[ "${output}" == *'host: "^subnetcalc\\.example\\.test$"'* ]]
  [[ "${output}" == *"- cilium-gateway-admin-allowlist.yaml"* ]]
}

@test "cilium admin policy parses host rules and multiple CIDRs into separate ingress entries" {
  repo_dir="${BATS_TEST_TMPDIR}/parsed-policy-repo"
  routes_dir="${repo_dir}/apps/platform-gateway-routes"
  policy_dir="${repo_dir}/cluster-policies/cilium/shared"
  mkdir -p "${routes_dir}" "${policy_dir}"
  printf 'resources:\n' >"${policy_dir}/kustomization.yaml"

  cat >"${routes_dir}/httproute-argocd.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: argocd
spec:
  hostnames:
    - argocd.admin.apps.example.test
  rules: []
EOF
  cat >"${routes_dir}/httproute-keycloak.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: keycloak
spec:
  hostnames:
    - keycloak.admin.example.test
  rules: []
EOF
  cat >"${routes_dir}/httproute-subnetcalc.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: subnetcalc
spec:
  hostnames:
    - subnetcalc.uat.apps.example.test
  rules: []
EOF

  run bash -lc "export PLATFORM_BASE_DOMAIN='apps.example.test' PLATFORM_ADMIN_BASE_DOMAIN='admin.example.test' ADMIN_ROUTE_ALLOWLIST_CIDRS='10.0.0.0/8, 192.168.0.0/16'; source '${SCRIPT}'; render_cilium_admin_allowlist_policy '${repo_dir}'"

  [ "${status}" -eq 0 ]
  policy_file="${policy_dir}/cilium-gateway-admin-allowlist.yaml"
  run yq -o=json "${policy_file}"
  [ "${status}" -eq 0 ]
  json_file="${BATS_TEST_TMPDIR}/parsed-policy.json"
  printf '%s\n' "${output}" >"${json_file}"

  run jq -e '
    (.spec.ingress | length == 2)
    and ((.spec.ingress[0].fromCIDRSet | map(.cidr)) == ["10.0.0.0/8", "192.168.0.0/16"])
    and ((.spec.ingress[0].toPorts[0].rules.http | map(.host)) == ["^argocd\\.admin\\.apps\\.example\\.test$"])
    and ((.spec.ingress[1].fromCIDRSet | map(.cidr)) == ["0.0.0.0/0", "::/0"])
    and ((.spec.ingress[1].toPorts[0].rules.http | map(.host)) == ["^keycloak\\.admin\\.example\\.test$", "^subnetcalc\\.uat\\.apps\\.example\\.test$"])
  ' "${json_file}"
  [ "${status}" -eq 0 ]
}

@test "cilium admin policy fails explicitly when route directories are missing" {
  repo_dir="${BATS_TEST_TMPDIR}/missing-route-policy-repo"
  policy_dir="${repo_dir}/cluster-policies/cilium/shared"
  mkdir -p "${policy_dir}"
  printf 'resources:\n' >"${policy_dir}/kustomization.yaml"

  run bash -lc "export PLATFORM_BASE_DOMAIN='apps.example.test' PLATFORM_ADMIN_BASE_DOMAIN='admin.example.test' ADMIN_ROUTE_ALLOWLIST_CIDRS='10.0.0.0/8'; source '${SCRIPT}'; render_cilium_admin_allowlist_policy '${repo_dir}'"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"no admin HTTPRoute hostnames were found"* ]]
}

@test "cilium admin policy cleanup removes an empty allowlist from kustomization" {
  repo_dir="${BATS_TEST_TMPDIR}/empty-allowlist-policy-repo"
  policy_dir="${repo_dir}/cluster-policies/cilium/shared"
  policy_file="${policy_dir}/cilium-gateway-admin-allowlist.yaml"
  mkdir -p "${policy_dir}"
  printf '%s\n' 'resources:' '  - cilium-gateway-admin-allowlist.yaml' >"${policy_dir}/kustomization.yaml"
  printf '%s\n' 'apiVersion: cilium.io/v2' >"${policy_file}"

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS=; source '${SCRIPT}'; render_cilium_admin_allowlist_policy '${repo_dir}'"

  [ "${status}" -eq 0 ]
  [ ! -e "${policy_file}" ]
  ! grep -Fq 'cilium-gateway-admin-allowlist.yaml' "${policy_dir}/kustomization.yaml"
}

@test "cilium route render gives the global headers to routes that never had a filter" {
  seed_gateway_routes

  # Under NGF these came from tls-hardening.yaml, a Gateway-scoped SnippetsPolicy
  # covering every route. Translating only the per-route filters left roughly
  # twenty routes with no HSTS, framing, nosniff or referrer policy at all.
  cat >"${routes_dir}/httproute-portal.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: portal
  namespace: gateway-routes
spec:
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - name: portal
          port: 8080
EOF

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS=; source '${SCRIPT}'; render_gateway_routes_for_cilium '${repo_dir}'; cat '${routes_dir}/httproute-portal.yaml'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ResponseHeaderModifier"* ]]
  [[ "${output}" == *"Strict-Transport-Security"* ]]
  [[ "${output}" == *'value: "DENY"'* ]]
  [[ "${output}" == *"backendRefs"* ]]
  [[ "${output}" == *"portal"* ]]
}

@test "cilium route render covers every rule of a multi-rule route" {
  seed_gateway_routes

  cat >"${routes_dir}/httproute-mcp.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: mcp
  namespace: gateway-routes
spec:
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /a
      backendRefs:
        - name: a
          port: 8080
    - matches:
        - path:
            type: PathPrefix
            value: /b
      backendRefs:
        - name: b
          port: 8080
EOF

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS=; source '${SCRIPT}'; render_gateway_routes_for_cilium '${repo_dir}'; grep -c ResponseHeaderModifier '${routes_dir}/httproute-mcp.yaml'"

  [ "${status}" -eq 0 ]
  # One per rule; a single insertion would leave the second path unprotected.
  [[ "${output}" == *"2"* ]]
}

@test "cilium route render covers unfiltered rules in a route that also has a filtered one" {
  seed_gateway_routes

  # The guard on the second rewrite pass has to be per rule. A file-wide check
  # for an existing ResponseHeaderModifier is satisfied by the swapped rule and
  # then skips every other rule in the same file, which serves those paths with
  # no security headers and reports nothing.
  cat >"${routes_dir}/httproute-mixed.yaml" <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: mixed
  namespace: gateway-routes
spec:
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /admin
      filters:
        - type: ExtensionRef
          extensionRef:
            group: gateway.nginx.org
            kind: SnippetsFilter
            name: admin-allowlist
      backendRefs:
        - name: admin-backend
          port: 8080
    - matches:
        - path:
            type: PathPrefix
            value: /public
      backendRefs:
        - name: public-backend
          port: 8080
EOF

  run bash -lc "export ADMIN_ROUTE_ALLOWLIST_CIDRS=; source '${SCRIPT}'; render_gateway_routes_for_cilium '${repo_dir}'; grep -c ResponseHeaderModifier '${routes_dir}/httproute-mixed.yaml'"

  [ "${status}" -eq 0 ]
  # One per rule: the swapped /admin rule and the previously bare /public rule.
  [[ "${output}" == *"2"* ]]
}

@test "every render-input contract key is supplied by the Terraform render contract" {
  # A key the renderer asks for but Terraform never sends does not fail: the
  # renderer silently falls back to its own default and the operator's tfvars
  # are ignored. That is how apim_public_host stayed wrong under a separate
  # admin domain, so assert the two sides of the contract still line up.
  locals_tf="${REPO_ROOT}/terraform/kubernetes/locals.tf"

  registry_keys="$(bash -lc "source '${SCRIPT}'; render_gitops_render_inputs; render_external_image_inputs" |
    awk -F'|' 'NF >= 3 && $3 != "" {print $3}' | LC_ALL=C sort -u)"
  [ -n "${registry_keys}" ]

  contract_keys="$(awk '
    /^  policies_repo_render_contract = \{/ {inside = 1; depth = 1; next}
    inside {
      depth += gsub(/\{/, "{") - gsub(/\}/, "}")
      if (depth == 0) {exit}
      if ($0 ~ /^ +[a-z0-9_]+ +=/) {print $1}
    }
  ' "${locals_tf}" | LC_ALL=C sort -u)"
  [ -n "${contract_keys}" ]

  missing="$(comm -23 <(printf '%s\n' "${registry_keys}") <(printf '%s\n' "${contract_keys}"))"
  [ -z "${missing}" ] || {
    echo "render inputs with no Terraform contract key: ${missing}" >&2
    false
  }

  # The other direction is dead weight rather than a wrong value, but it is
  # still confusing: six keys were sent for a renderer that never read them.
  # content_hash is sent only so a changed stack directory redeploys; the other
  # three identify the contract, for require_complete_contract and sync-gitea.sh.
  unread="$(comm -13 <(printf '%s\n' "${registry_keys}") <(printf '%s\n' "${contract_keys}") |
    grep -vxE 'content_hash|schema_version|target|cluster_name' || true)"
  [ -z "${unread}" ] || {
    echo "Terraform contract keys no render input reads: ${unread}" >&2
    false
  }
}
