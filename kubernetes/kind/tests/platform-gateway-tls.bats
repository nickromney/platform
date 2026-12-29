#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

@test "platform gateway is implemented by Cilium Gateway API" {
  manifest="${REPO_ROOT}/terraform/kubernetes/apps/platform-gateway/gateway.yaml"

  grep -Fq "gatewayClassName: cilium" "${manifest}"
  ! rg -q "gateway\.nginx\.org|NginxProxy|Snippets" "${REPO_ROOT}/terraform/kubernetes/apps/platform-gateway"
}

@test "platform gateway route rendering declares core Gateway API security headers" {
  gateway_manifest="${REPO_ROOT}/terraform/kubernetes/apps/platform-gateway/gateway.yaml"
  rewrite_script="${REPO_ROOT}/terraform/kubernetes/scripts/rewrite-gateway-route-filters.pl"

  grep -Fq "gatewayClassName: cilium" "${gateway_manifest}"
  rg -q 'type: ResponseHeaderModifier' "${rewrite_script}"
  rg -q 'name: Strict-Transport-Security' "${rewrite_script}"
  rg -q 'name: X-Content-Type-Options' "${rewrite_script}"
}

@test "platform gateway certificate covers every declared gateway route hostname" {
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
from pathlib import Path
import os

import yaml

repo_root = Path(os.environ["REPO_ROOT"])
cert_manifest = repo_root / "terraform/kubernetes/apps/cert-manager-config/platform-gateway-cert.yaml"
route_dirs = [
    repo_root / "terraform/kubernetes/apps/platform-gateway-routes",
    repo_root / "terraform/kubernetes/apps/platform-gateway-routes-sso",
]

certificate = yaml.safe_load(cert_manifest.read_text(encoding="utf-8"))
dns_names = set(certificate["spec"]["dnsNames"])

def covered_by_dns_name(hostname: str, dns_name: str) -> bool:
    if hostname == dns_name:
        return True
    if not dns_name.startswith("*."):
        return False
    suffix = dns_name[1:]
    if not hostname.endswith(suffix):
        return False
    prefix = hostname[: -len(suffix)]
    return prefix and "." not in prefix

missing = []
for route_dir in route_dirs:
    for route_manifest in sorted(route_dir.glob("httproute-*.yaml")):
        route = yaml.safe_load(route_manifest.read_text(encoding="utf-8"))
        for hostname in route["spec"].get("hostnames", []):
            if not any(covered_by_dns_name(hostname, dns_name) for dns_name in dns_names):
                missing.append(f"{hostname} ({route_manifest.relative_to(repo_root)})")

assert not missing, "missing gateway cert SAN coverage:\n" + "\n".join(missing)
print("validated gateway certificate SAN coverage for every HTTPRoute hostname")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated gateway certificate SAN coverage for every HTTPRoute hostname"* ]]
}

@test "subnetcalc frontend canary route exposes stable and canary backends with dev ReferenceGrant" {
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
from pathlib import Path
import os

import yaml

repo_root = Path(os.environ["REPO_ROOT"])
route_dirs = [
    repo_root / "terraform/kubernetes/apps/platform-gateway-routes",
    repo_root / "terraform/kubernetes/apps/platform-gateway-routes-sso",
]

for route_dir in route_dirs:
    route_path = route_dir / "httproute-subnetcalc-frontend-dev.yaml"
    grant_path = route_dir / "referencegrant-dev-subnetcalc-frontend.yaml"
    kustomization_path = route_dir / "kustomization.yaml"

    route = yaml.safe_load(route_path.read_text(encoding="utf-8"))
    assert route["metadata"]["name"] == "subnetcalc-frontend-dev"
    assert route["metadata"]["namespace"] == "gateway-routes"
    assert route["spec"]["hostnames"] == ["subnetcalc-frontend.dev.127.0.0.1.sslip.io"]
    parent = route["spec"]["parentRefs"][0]
    assert parent["name"] == "platform-gateway"
    assert parent["namespace"] == "platform-gateway"
    assert parent["sectionName"] == "https"

    backend_refs = route["spec"]["rules"][0]["backendRefs"]
    by_name = {ref["name"]: ref for ref in backend_refs}
    assert by_name["subnetcalc-frontend"]["namespace"] == "dev"
    assert by_name["subnetcalc-frontend"]["port"] == 8080
    assert by_name["subnetcalc-frontend"]["weight"] == 100
    assert by_name["subnetcalc-frontend-canary"]["namespace"] == "dev"
    assert by_name["subnetcalc-frontend-canary"]["port"] == 8080
    assert by_name["subnetcalc-frontend-canary"]["weight"] == 0

    grant = yaml.safe_load(grant_path.read_text(encoding="utf-8"))
    assert grant["metadata"]["namespace"] == "dev"
    assert grant["spec"]["from"] == [{
        "group": "gateway.networking.k8s.io",
        "kind": "HTTPRoute",
        "namespace": "gateway-routes",
    }]
    targets = {item["name"] for item in grant["spec"]["to"]}
    assert {"subnetcalc-frontend", "subnetcalc-frontend-canary"} <= targets

    kustomization = yaml.safe_load(kustomization_path.read_text(encoding="utf-8"))
    resources = set(kustomization["resources"])
    assert route_path.name in resources
    assert grant_path.name in resources

print("validated subnetcalc frontend canary route and ReferenceGrant")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated subnetcalc frontend canary route and ReferenceGrant"* ]]
}

@test "subnetcalc rollout uses flat Gateway API plugin route schema" {
  patch="${REPO_ROOT}/terraform/kubernetes/apps/dev/subnetcalc-frontend-rollout-patch.yaml"

  grep -Fq "httpRoute: subnetcalc-frontend-dev" "${patch}"
  grep -Fq "namespace: gateway-routes" "${patch}"
  if grep -Fq "name: subnetcalc-dev" "${patch}"; then
    return 1
  fi
}

# The NGINX directive checks went with NGINX Gateway Fabric: they read
# apps/platform-gateway/tls-hardening.yaml, a Gateway-scoped SnippetsPolicy the
# cutover deleted, and exec'd into a platform-gateway-nginx Deployment that no
# longer exists. Cilium terminates in its own Envoy and has no rendered config
# to read back.
@test "check-security reads its inputs from tfvars and the image registry policy" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-security.sh"

  grep -Fq "TFVARS_FILES=()" "${script}"
  grep -Fq 'TFVARS_FILES+=("${2:-}")' "${script}"
  grep -Fq "approved_image_prefixes_from_policy" "${script}"
  grep -Fq "restrict-image-registries.yaml" "${script}"
  grep -Fq "app.kubernetes.io/name=sentiment-api" "${script}"
  ! grep -Fq "live_platform_gateway_nginx_conf" "${script}"
}

@test "image registry policy no longer blanket-trusts Docker Hub" {
  policy="${REPO_ROOT}/terraform/kubernetes/cluster-policies/kyverno/shared/restrict-image-registries.yaml"

  grep -Fq 'host.docker.internal:5002/*' "${policy}"
  grep -Fq '192.168.64.1:5002/*' "${policy}"
  grep -Fq 'docker.io/bitnamilegacy/*' "${policy}"
  grep -Fq 'docker.io/grafana/*' "${policy}"
  grep -Fq 'docker.io/victoriametrics/*' "${policy}"
  ! grep -Fq 'docker.io/*"' "${policy}"
}

@test "oidc post-restart recovery script performs a controlled gateway restart after kube-apiserver restart" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/recover-kind-cluster-after-apiserver-restart.sh"
  helper="${REPO_ROOT}/terraform/kubernetes/scripts/kind-apiserver-oidc-lib.sh"

  grep -Fq 'KIND_OIDC_RECOVERY_FORCE_RUN="${KIND_OIDC_RECOVERY_FORCE_RUN:-0}"' "${script}"
  grep -Fq 'source "${SCRIPT_DIR}/kind-apiserver-oidc-lib.sh"' "${script}"
  grep -Fq 'if [[ "${KIND_OIDC_RECOVERY_FORCE_RUN}" != "1" ]] && kind_oidc_post_restart_dependencies_healthy; then' "${script}"
  grep -Fq 'ok "forcing the explicit post-restart recovery flow"' "${script}"
  grep -Fq "retry_webhook_fail()" "${helper}"
  grep -Fq "restart_deployment()" "${helper}"
  grep -Fq 'rollout restart "deploy/${deploy_name}"' "${helper}"
  grep -Fq 'retry_webhook_fail 12 kubectl -n "${namespace}" rollout restart "deploy/${deploy_name}"' "${helper}"
  # Cilium has no gateway control-plane Deployment and no gateway Service with
  # endpoints. Recycling cilium-operator is what re-establishes the watch.
  grep -Fq 'restart_deployment "${CILIUM_NAMESPACE}" "${CILIUM_OPERATOR_DEPLOY_NAME}"' "${script}"
  grep -Fq 'wait_for_deployment_rollout_with_early_recycle \' "${script}"
  grep -Fq '"cilium operator (${CILIUM_NAMESPACE}/${CILIUM_OPERATOR_DEPLOY_NAME})"' "${script}"
  ! grep -Fq 'NGINX_GATEWAY_NAMESPACE' "${script}"
}

@test "oidc apiserver patch script stops at apiserver readiness and leaves recovery to explicit follow-up steps" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/configure-kind-apiserver-oidc.sh"

  grep -Fq 'wait_for_kube_apiserver_ready 120 3' "${script}"
  ! grep -Fq 'restart_deployment "${NGINX_GATEWAY_NAMESPACE}" "${NGINX_GATEWAY_DEPLOY_NAME}"' "${script}"
  ! grep -Fq 'wait_for_deployment_recovery_after_apiserver_restart \' "${script}"
}

@test "oidc helper library tolerates missing deployment selector lookups after apiserver restart" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/kind-apiserver-oidc-lib.sh"

  grep -Fq 'deployment_selector()' "${script}"
  grep -Fq 'local selector=""' "${script}"
  grep -Fq 'set +e' "${script}"
  grep -Fq 'status=$?' "${script}"
  grep -Fq 'if [[ "${status}" -ne 0 ]]; then' "${script}"
  grep -Fq "printf '%s' \"\${selector}\"" "${script}"
}

@test "oidc helper library defaults the local Kubernetes SSO provider to Keycloak" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/kind-apiserver-oidc-lib.sh"
  health_script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'OIDC_ISSUER_URL="${OIDC_ISSUER_URL:-https://${OIDC_HOST}/realms/${KEYCLOAK_REALM}}"' "${script}"
  grep -Fq '[[ -n "${SSO_PROVIDER}" ]] || SSO_PROVIDER="keycloak"' "${health_script}"
  grep -Fq 'Keycloak admin: https://$(keycloak_host)${port_suffix}/admin/' "${health_script}"
}

@test "oidc helper library repairs node-local cilium when post-restart controllers lose kubernetes service reachability" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/kind-apiserver-oidc-lib.sh"

  grep -Fq 'recycle_cilium_on_nodes()' "${script}"
  grep -Fq 'kubectl -n kube-system get pods \' "${script}"
  grep -Fq -- '-l "k8s-app=cilium"' "${script}"
  grep -Fq -- '--field-selector "spec.nodeName=${node_name}"' "${script}"
  grep -Fq 'deployment_api_connectivity_failure_nodes()' "${script}"
  grep -Fq 'connect: connection refused' "${script}"
  grep -Fq 'recycling node-local Cilium for transient API connectivity recovery' "${script}"
  grep -Fq 'recycle_cilium_on_nodes "${failed_nodes}"' "${script}"
}

@test "cluster health script distinguishes gitea gateway reachability from direct api reachability" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq "Gitea HTTPS gateway" "${script}"
  grep -Fq "Gitea API NodePort reachable" "${script}"
  grep -Fq "repo/bootstrap automation will fail until it is" "${script}"
}

@test "cluster health script checks both direct and gateway admin surfaces" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq "Argo CD direct URL" "${script}"
  grep -Fq "Argo CD admin gateway URL" "${script}"
  grep -Fq "Hubble UI direct URL" "${script}"
  grep -Fq "Hubble admin gateway URL" "${script}"
  grep -Fq "Grafana admin gateway URL" "${script}"
  grep -Fq "Headlamp admin gateway URL" "${script}"
  grep -Fq "Kyverno admin gateway URL" "${script}"
}

# expected_apps_with NAME=VALUE...: the apps the health check expects when only
# these toggles are set. It runs the script's own functions, not its main path.
expected_apps_with() {
  env -i PATH="${PATH}" "$@" bash --norc -c '
    source "${1%/*}/operator-facts.sh"
    eval "$(sed -n "/^expected_toggle() {/,/^# --- Argo CD Application snapshot/p" "$1")"
    expected_argocd_apps
  ' _ "${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"
}

@test "cluster health expects no optional app when every toggle is off" {
  run expected_apps_with

  [ "${status}" -eq 0 ]
  printf "out=%s\n" "${output}"
  [ -z "${output}" ]
}

@test "cluster health expected inventory includes app-of-apps managed policy apps" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'EXPECT_APP_OF_APPS=$(expected_from_tfvars enable_app_of_apps)' "${script}"
  [ "$(expected_apps_with EXPECT_APP_OF_APPS=true)" = "app-of-apps" ]
  [ "$(expected_apps_with EXPECT_POLICIES=true EXPECT_CILIUM_POLICIES=true | xargs)" = "cilium-policies kyverno kyverno-policies policy-reporter" ]
  [ -z "$(expected_apps_with EXPECT_CILIUM_POLICIES=true)" ]
  grep -Fq 'EXPECT_CILIUM_POLICIES="${EXPECT_POLICIES}"' "${script}"
}

@test "cluster health expects cert-manager for either toggle that installs it" {
  # Stages 600 and 700 turn cert-manager on with gateway TLS still off.
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'EXPECT_CERT_MANAGER=$(expected_from_tfvars enable_cert_manager)' "${script}"
  [ "$(expected_apps_with EXPECT_CERT_MANAGER=true EXPECT_GATEWAY_TLS=false)" = "cert-manager" ]
  [ "$(expected_apps_with EXPECT_CERT_MANAGER=false EXPECT_GATEWAY_TLS=true | xargs)" = "cert-manager cert-manager-config platform-gateway platform-gateway-routes" ]
  [ "$(expected_apps_with EXPECT_GATEWAY_TLS=true | xargs)" = "cert-manager cert-manager-config platform-gateway platform-gateway-routes" ]
  [ -z "$(expected_apps_with EXPECT_CERT_MANAGER=false EXPECT_GATEWAY_TLS=false)" ]
}

@test "cluster health expects the collectors for every toggle that installs them" {
  for toggle in EXPECT_OTEL_GATEWAY EXPECT_PROMETHEUS EXPECT_GRAFANA EXPECT_VICTORIA_LOGS; do
    expected_apps_with "${toggle}=true" | grep -Fxq otel-collector-prometheus || { echo "${toggle}"; return 1; }
  done
  [ "$(expected_apps_with EXPECT_OBSERVABILITY_AGENT=true)" = "otel-collector-agent" ]
}

@test "cluster health expected inventory includes metrics-server when enabled" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'EXPECT_METRICS_SERVER=$(expected_from_tfvars enable_metrics_server)' "${script}"
  [ "$(expected_apps_with EXPECT_METRICS_SERVER=true | xargs)" = "metrics-server" ]
  grep -Fq 'Argo CD app metrics-server missing (enable_metrics_server=true${tfvars_hint})' "${script}"
  grep -Fq 'metrics-server deployment Ready' "${script}"
}

@test "cluster health expected inventory includes external-secrets when enabled" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'EXPECT_EXTERNAL_SECRETS=$(expected_from_tfvars enable_external_secrets)' "${script}"
  [ "$(expected_apps_with EXPECT_EXTERNAL_SECRETS=true | xargs)" = "eso-demo external-secrets" ]
  grep -Fq 'Argo CD app external-secrets missing (enable_external_secrets=true${tfvars_hint})' "${script}"
  grep -Fq 'external-secrets deployment Ready' "${script}"
  grep -Fq 'eso-demo materialized Secret exists' "${script}"
}

@test "cluster health expected inventory includes argo-rollouts when progressive delivery is enabled" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'EXPECT_PROGRESSIVE_DELIVERY=$(expected_from_tfvars enable_progressive_delivery)' "${script}"
  [ "$(expected_apps_with EXPECT_PROGRESSIVE_DELIVERY=true | xargs)" = "argo-rollouts" ]
  grep -Fq 'Argo CD app argo-rollouts missing (enable_progressive_delivery=true${tfvars_hint})' "${script}"
  grep -Fq 'argo-rollouts deployment Ready' "${script}"
}

@test "cluster health expected inventory includes APIM SSO proxy app when APIM is enabled" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  [ "$(expected_apps_with EXPECT_APIM_SIMULATOR=true)" = "apim" ]
  expected_apps_with EXPECT_APIM_SIMULATOR=true EXPECT_SSO=true | grep -Fxq oauth2-proxy-apim
  # The report asks the rules for the proxies it checks, and names this one.
  grep -Eq "grep -xE .oauth2-proxy-\([a-z|]*apim[a-z|]*\).*expected_apps" "${script}"
}

@test "Cilium policies allow APIM admin oauth2 proxy to reach APIM upstream" {
  apim_policy="${REPO_ROOT}/terraform/kubernetes/cluster-policies/cilium/shared/apim-baseline.yaml"
  sso_policy="${REPO_ROOT}/terraform/kubernetes/cluster-policies/cilium/shared/sso-hardened.yaml"

  grep -Fq '"k8s:app.kubernetes.io/instance": oauth2-proxy-apim' "${apim_policy}"
  grep -Fq '"k8s:io.kubernetes.pod.namespace": sso' "${apim_policy}"
  grep -Fq 'port: "8000"' "${apim_policy}"

  grep -Fq '"k8s:io.kubernetes.pod.namespace": apim' "${sso_policy}"
  grep -Fq '"k8s:app.kubernetes.io/name": subnetcalc-apim-simulator' "${sso_policy}"
  grep -Fq 'port: "8000"' "${sso_policy}"
}

@test "platform gateway policy allows direct Hubble UI route backend" {
  policy="${REPO_ROOT}/terraform/kubernetes/cluster-policies/cilium/shared/platform-gateway-hardened.yaml"

  grep -Fq '"k8s:k8s-app": hubble-ui' "${policy}"
  grep -Fq 'port: "8081"' "${policy}"
}

@test "gateway URL check verifies SNI certificate hostname coverage" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-gateway-urls.sh"

  grep -Fq "TLS certificate hostname checks" "${script}"
  grep -Fq "probe_route_certificates()" "${script}"
  grep -Fq 'openssl s_client -connect "${connect_host}:${HOST_PORT}" -servername "${host}"' "${script}"
  grep -Fq 'openssl x509 -noout -checkhost "${host}"' "${script}"
  grep -Fq "TLS certificate hostnames not ready yet" "${script}"
}

@test "cluster health script hard-refreshes stale Argo apps while waiting for them to settle" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'APP_REFRESH_INTERVAL_SECONDS="${APP_REFRESH_INTERVAL_SECONDS:-30}"' "${script}"
  grep -Fq 'argocd_app_needs_hard_refresh()' "${script}"
  grep -Fq 'argocd_refresh_app()' "${script}"
  grep -Fq 'argocd.argoproj.io/refresh=hard' "${script}"
  grep -Fq 'argocd_refresh_app "${ns}" "${app}"' "${script}"
}

@test "cluster health script fails early when kubeconfig target is not answering" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'resolve_kubeconfig_target()' "${script}"
  grep -Fq 'KUBECONFIG_PATH:-' "${script}"
  grep -Fq 'export KUBECONFIG="${KUBECONFIG_TARGET}"' "${script}"
  grep -Fq 'assert_kubeconfig_target_answering "${KUBECONFIG_TARGET}" "${ctx}"' "${script}"
  grep -Fq 'kubectl --request-timeout=5s get ns kube-system -o name' "${script}"
  grep -Fq 'kubeconfig target not answering (mid-reconfiguration?)' "${script}"
  grep -Fq 'retry the health check after apiserver OIDC reconfiguration and kubeconfig regeneration settle' "${script}"
}

@test "cluster health script only tolerates stale aggregate degraded health when child resources are clean" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-cluster-health.sh"

  grep -Fq 'argocd_app_has_stale_aggregate_health()' "${script}"
  grep -Fq '[[ "${app}" == "platform-gateway-routes" ]] || return 1' "${script}"
  grep -Fq '[[ "${sync}" == "Synced" && "${health}" == "Degraded" ]] || return 1' "${script}"
  grep -Fq '[[ "${op_phase}" == "Succeeded" ]] || return 1' "${script}"
  grep -Fq '[[ -z "${conditions}" ]] || return 1' "${script}"
  grep -Fq '[[ -z "${child_sync_drift}" ]] || return 1' "${script}"
  grep -Fq '[[ -z "${child_bad_health}" ]] || return 1' "${script}"
  grep -Fq 'if argocd_app_has_stale_aggregate_health "${ns}" "${app}"; then' "${script}"
  grep -Fq 'stale aggregate Degraded health' "${script}"
}

@test "deployment health customization avoids Lua string library helpers in Argo health sandbox" {
  file="${REPO_ROOT}/terraform/kubernetes/locals.tf"

  grep -Fq 'Deployment rollout in progress (updated=' "${file}"
  ! grep -Fq 'string.format(' "${file}"
}

@test "gateway stack check supports direct Argo CD mode without app-of-apps" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-gateway-stack.sh"

  grep -Fq "detect_argocd_gitops_mode()" "${script}"
  grep -Fq 'Detected direct Argo CD mode (no app-of-apps parent)' "${script}"
  grep -Fq 'Detected Argo CD app-of-apps mode' "${script}"
}

@test "gateway stack check tolerates split kubeconfigs with no current-context" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/check-gateway-stack.sh"

  grep -Fq 'ctx="${KUBECONFIG_CONTEXT:-}"' "${script}"
  grep -Fq 'warn "kubectl current-context is empty; continuing"' "${script}"
  grep -Fq 'KUBECTL_CONTEXT_ARGS+=(--context "${KUBECONFIG_CONTEXT}")' "${script}"
}

@test "gateway stack make targets pass split kubeconfig env through to diagnostics" {
  kind_makefile="${REPO_ROOT}/kubernetes/kind/Makefile"
  lima_makefile="${REPO_ROOT}/kubernetes/lima/Makefile"
  lima_makefile="${REPO_ROOT}/kubernetes/lima/Makefile"

  grep -Fq 'KUBECONFIG="$(KUBECONFIG_PATH)" KUBECONFIG_CONTEXT="$(KUBECONFIG_CONTEXT)" "$(STACK_DIR)/scripts/check-gateway-stack.sh"' "${kind_makefile}"
  grep -Fq 'KUBECONFIG="$(KUBECONFIG_PATH)" KUBECONFIG_CONTEXT="$(KUBECONFIG_CONTEXT)" "$(STACK_DIR)/scripts/check-gateway-stack.sh"' "${lima_makefile}"
  grep -Fq 'KUBECONFIG="$(KUBECONFIG_PATH)" KUBECONFIG_CONTEXT="$(KUBECONFIG_CONTEXT)" "$(STACK_DIR)/scripts/check-gateway-stack.sh"' "${lima_makefile}"
}

@test "gateway bootstrap CRD waiter tolerates missing status conditions during early reconciliation" {
  script="${REPO_ROOT}/terraform/kubernetes/scripts/wait-for-gateway-crds.sh"

  grep -Fq 'CRD_WAIT_SECONDS="${CRD_WAIT_SECONDS:-180}"' "${script}"
  grep -Fq 'deadline=$((SECONDS + CRD_WAIT_SECONDS))' "${script}"
  grep -Fq "jq -r '.status.conditions[]? | select(.type==\"Established\") | .status'" "${script}"
  grep -Fq 'established="$(kubectl "${kubectl_args[@]}" get "crd/${crd}" -o json 2>/dev/null | jq -r '\''.status.conditions[]? | select(.type=="Established") | .status'\'' | head -n1 || true)"' "${script}"
  grep -Fq 'Timed out waiting for CRD/${crd} to become Established' "${script}"
  grep -Fq 'kubectl "${kubectl_args[@]}" wait --for=condition=Established --timeout=10s "crd/${crd}" >/dev/null' "${script}"

  # The body left a Terraform heredoc, where `$$` escaped a literal `$`. A
  # surviving `$$` in the plain script would be a botched extraction.
  ! grep -Fq '$$' "${script}"
}

@test "gateway bootstrap local-exec delegates to the extracted CRD waiter" {
  file="${REPO_ROOT}/terraform/kubernetes/gateway-bootstrap.tf"

  grep -Fq 'scripts/wait-for-gateway-crds.sh' "${file}"
  grep -Fq 'filesha256("${local.stack_dir}/scripts/wait-for-gateway-crds.sh")' "${file}"

  run grep -E 'command[[:space:]]*=[[:space:]]*<<' "${file}"

  [ "${status}" -ne 0 ]
}

@test "cert-manager config app retries through webhook warmup before gateway TLS is required" {
  cert_manager_tf="${REPO_ROOT}/terraform/kubernetes/cert-manager.tf"
  app_manifest="${REPO_ROOT}/terraform/kubernetes/apps/argocd-apps/10-cert-manager-config.application.yaml"

  grep -Fq 'retry:' "${cert_manager_tf}"
  grep -Fq 'limit: 20' "${cert_manager_tf}"
  grep -Fq 'backoff:' "${cert_manager_tf}"
  grep -Fq 'duration: 15s' "${cert_manager_tf}"
  grep -Fq 'maxDuration: 5m' "${cert_manager_tf}"
  grep -Fq 'retry:' "${app_manifest}"
  grep -Fq 'limit: 20' "${app_manifest}"
}

@test "kind oidc bootstrap waits for platform gateway TLS readiness instead of racing Argo reconciliation" {
  sso_tf="${REPO_ROOT}/terraform/kubernetes/sso.tf"
  wait_script="${REPO_ROOT}/terraform/kubernetes/scripts/wait-for-platform-gateway-tls.sh"

  grep -Fq 'resource "null_resource" "wait_for_platform_gateway_tls"' "${sso_tf}"
  grep -Fq 'wait-for-platform-gateway-tls.sh' "${sso_tf}"
  grep -Fq 'null_resource.wait_for_platform_gateway_tls' "${sso_tf}"
  grep -Fq 'kubectl_manifest.argocd_app_cert_manager_config' "${sso_tf}"
  grep -Fq 'kubectl_manifest.argocd_app_platform_gateway' "${sso_tf}"
  grep -Fq 'kubectl_manifest.argocd_app_platform_gateway_routes' "${sso_tf}"
  grep -Fq 'argocd.argoproj.io/refresh=hard' "${wait_script}"
  grep -Fq 'CERT_MANAGER_CONFIG_APP="${CERT_MANAGER_CONFIG_APP:-cert-manager-config}"' "${wait_script}"
  grep -Fq 'PLATFORM_GATEWAY_TLS_SECRET="${PLATFORM_GATEWAY_TLS_SECRET:-platform-gateway-tls}"' "${wait_script}"
  grep -Fq 'gateway listener programmed' "${wait_script}"
}
