#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../../.." && pwd)}"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/operator-facts.sh"

RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
NC=$'\033[0m'

FAILURES=0
fail() { echo "${RED}✖${NC} $*" >&2; exit 1; }
fail_soft() { echo "${RED}✖${NC} $*" >&2; FAILURES=$((FAILURES + 1)); }
warn() { echo "${YELLOW}⚠${NC} $*"; }
ok() { echo "${GREEN}✔${NC} $*"; }
skip() { echo "${YELLOW}⊘${NC} $*"; }

require_cmd() { command -v "$1" >/dev/null 2>&1 || fail "$1 not found in PATH"; }
have_cmd() { command -v "$1" >/dev/null 2>&1; }

usage() {
  cat <<'EOF' | sed "s|@SCRIPT_NAME@|${0##*/}|g"
Usage: @SCRIPT_NAME@ [--var-file PATH]... [--dry-run] [--execute]

Runs read-only security posture diagnostics for the cluster and gateway.
EOF
  printf '\n%s\n' "$(shell_cli_standard_options)"
}

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
STACK_DIR=$(cd "${SCRIPT_DIR}/.." && pwd)
IMAGE_REGISTRY_POLICY_FILE="${STACK_DIR}/cluster-policies/kyverno/shared/restrict-image-registries.yaml"
POLICY_PROBE_NAMESPACE="uat"
POLICY_PROBE_POD="policy-probe"
POLICY_PROBE_IMAGE="curlimages/curl:8.24.0"
POLICY_PROBE_LABELS="app=sentiment,project=kindlocal,team=dolphin,tier=backend,role=backend,app.kubernetes.io/name=sentiment-api,app.kubernetes.io/component=backend"
POLICY_PROBE_CREATED=0

TFVARS_FILES=()
shell_cli_init_standard_flags
while [[ $# -gt 0 ]]; do
  if shell_cli_handle_standard_flag usage "$1"; then
    shift
    continue
  fi

  case "$1" in
    --var-file) TFVARS_FILES+=("${2:-}"); shift 2 ;;
    *) fail "Unknown argument: $1" ;;
  esac
done

shell_cli_maybe_execute_or_preview_summary usage "would run cluster security diagnostics"

require_cmd kubectl

for i in "${!TFVARS_FILES[@]}"; do
  if [[ -n "${TFVARS_FILES[$i]}" && ! -f "${TFVARS_FILES[$i]}" ]]; then
    if [[ -f "${STACK_DIR}/${TFVARS_FILES[$i]}" ]]; then
      TFVARS_FILES[i]="${STACK_DIR}/${TFVARS_FILES[$i]}"
    fi
  fi
done

operator_facts_load

# Read once, so that a namespace that is not there and a cluster that does not
# answer stay two different things.
NAMESPACES="$(kubectl get namespaces -o name)" || fail "The cluster does not answer, so nothing was checked"
has_namespace() { grep -qx "namespace/$1" <<<"${NAMESPACES}"; }

KIND_GATEWAY_PROBE_PORT=""
KIND_GATEWAY_PROBE_PID=""
KIND_GATEWAY_PROBE_LOG=""
KIND_GATEWAY_PROBE_WARNED=0

cleanup_kind_gateway_probe() {
  if [[ -n "${KIND_GATEWAY_PROBE_PID}" ]]; then
    kill "${KIND_GATEWAY_PROBE_PID}" >/dev/null 2>&1 || true
    wait "${KIND_GATEWAY_PROBE_PID}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${KIND_GATEWAY_PROBE_LOG}" ]]; then
    rm -f "${KIND_GATEWAY_PROBE_LOG}" >/dev/null 2>&1 || true
  fi
}

wait_for_kind_gateway_tls_probe() {
  local local_port="$1"
  local host
  host="$(operator_facts_admin_host argocd)"

  have_cmd openssl || return 0

  for _ in $(seq 1 25); do
    if echo | openssl s_client \
      -connect "127.0.0.1:${local_port}" \
      -servername "${host}" \
      -tls1_3 2>&1 | grep -q "TLSv1.3"; then
      return 0
    fi
    sleep 0.2
  done

  return 1
}

gateway_port_has_tls13() {
  local local_port="$1"
  local host
  host="$(operator_facts_admin_host argocd)"

  have_cmd openssl || return 1

  echo | openssl s_client \
    -connect "127.0.0.1:${local_port}" \
    -servername "${host}" \
    -tls1_3 2>&1 | grep -q "TLSv1.3"
}

ensure_kind_gateway_probe() {
  local local_port
  local -a port_candidates=(18443 19443 20443 21443)

  [[ "${EXPECT_KIND_PROVISIONING}" == "true" ]] || return 1

  if [[ -n "${KIND_GATEWAY_PROBE_PID}" ]] && kill -0 "${KIND_GATEWAY_PROBE_PID}" >/dev/null 2>&1; then
    return 0
  fi

  cleanup_kind_gateway_probe

  for local_port in "${port_candidates[@]}"; do
    KIND_GATEWAY_PROBE_LOG="$(mktemp)"
    kubectl -n platform-gateway port-forward svc/cilium-gateway-platform-gateway "${local_port}:443" >"${KIND_GATEWAY_PROBE_LOG}" 2>&1 &
    KIND_GATEWAY_PROBE_PID=$!
    KIND_GATEWAY_PROBE_PORT="${local_port}"

    for _ in $(seq 1 25); do
      if grep -q "Forwarding from" "${KIND_GATEWAY_PROBE_LOG}" 2>/dev/null; then
        if wait_for_kind_gateway_tls_probe "${local_port}"; then
          if [[ "${KIND_GATEWAY_PROBE_WARNED}" -eq 0 ]]; then
            warn "Using kubectl port-forward fallback for kind gateway TLS checks"
            KIND_GATEWAY_PROBE_WARNED=1
          fi
          return 0
        fi
        break
      fi
      if ! kill -0 "${KIND_GATEWAY_PROBE_PID}" >/dev/null 2>&1; then
        break
      fi
      sleep 0.2
    done

    cleanup_kind_gateway_probe
    KIND_GATEWAY_PROBE_PORT=""
  done

  return 1
}

gateway_https_probe_port() {
  if gateway_port_has_tls13 "${GATEWAY_HTTPS_HOST_PORT}"; then
    printf '%s\n' "${GATEWAY_HTTPS_HOST_PORT}"
  elif ensure_kind_gateway_probe; then
    printf '%s\n' "${KIND_GATEWAY_PROBE_PORT}"
  else
    printf '%s\n' "${GATEWAY_HTTPS_HOST_PORT}"
  fi
}

cleanup_policy_probe() {
  kubectl -n "${POLICY_PROBE_NAMESPACE}" delete pod "${POLICY_PROBE_POD}" --ignore-not-found >/dev/null 2>&1 || true
}

ensure_policy_probe() {
  if [[ "${POLICY_PROBE_CREATED}" -eq 1 ]]; then
    return 0
  fi

  cleanup_policy_probe
  kubectl -n "${POLICY_PROBE_NAMESPACE}" run "${POLICY_PROBE_POD}" \
    --image="${POLICY_PROBE_IMAGE}" \
    --restart=Never \
    --labels="${POLICY_PROBE_LABELS}" \
    --command -- sleep 3600 >/dev/null || return 1
  kubectl -n "${POLICY_PROBE_NAMESPACE}" wait --for=condition=Ready "pod/${POLICY_PROBE_POD}" --timeout=120s >/dev/null || return 1
  # Without this, a probe that can run nothing is blocked from everything.
  kubectl -n "${POLICY_PROBE_NAMESPACE}" exec "${POLICY_PROBE_POD}" -- curl --version >/dev/null || return 1
  POLICY_PROBE_CREATED=1
}

probe_must_block_url() {
  local description="$1"
  local url="$2"

  ensure_policy_probe || {
    fail_soft "Could not create the policy probe pod for ${description}"
    return 0
  }

  if kubectl -n "${POLICY_PROBE_NAMESPACE}" exec "${POLICY_PROBE_POD}" -- \
    curl -sS -o /dev/null --connect-timeout 3 --max-time 5 "${url}" >/dev/null 2>&1; then
    fail_soft "${description} reachable from ${POLICY_PROBE_POD}"
  else
    ok "${description} blocked (negative test)"
  fi
}

trap 'cleanup_policy_probe; cleanup_kind_gateway_probe' EXIT

approved_image_prefixes_from_policy() {
  awk '
    /^[[:space:]]*value:[[:space:]]*$/ { in_value=1; next }
    in_value && /^[[:space:]]*-[[:space:]]*"/ {
      line=$0
      sub(/^[[:space:]]*-[[:space:]]*"/, "", line)
      sub(/".*$/, "", line)
      print line
      next
    }
    in_value && /^[[:space:]]+[[:alnum:]_-]+:/ { exit }
  ' "${IMAGE_REGISTRY_POLICY_FILE}"
}

load_approved_image_prefixes() {
  local prefix
  APPROVED_PREFIXES=()

  while IFS= read -r prefix; do
    [[ -n "${prefix}" ]] || continue
    APPROVED_PREFIXES+=("${prefix}")
  done < <(approved_image_prefixes_from_policy)
}

platform_gateway_headers() {
  local probe_port port_suffix=""
  probe_port="$(gateway_https_probe_port)"
  [[ "${probe_port}" != "443" ]] && port_suffix=":${probe_port}"
  curl -skI "https://$(operator_facts_admin_host argocd)${port_suffix}/" 2>/dev/null || true
}

platform_gateway_headers_ready() {
  local headers="$1"
  echo "${headers}" | grep -qi "strict-transport-security" &&
    echo "${headers}" | grep -qi "x-content-type-options.*nosniff"
}

PLATFORM_GATEWAY_HEADERS=""

wait_for_platform_gateway_hardening() {
  local deadline=$((SECONDS + 60))

  while (( SECONDS < deadline )); do
    PLATFORM_GATEWAY_HEADERS="$(platform_gateway_headers)"
    if platform_gateway_headers_ready "${PLATFORM_GATEWAY_HEADERS}"; then
      return 0
    fi

    sleep 3
  done

  PLATFORM_GATEWAY_HEADERS="$(platform_gateway_headers)"
  return 1
}

EXPECT_WIREGUARD=$(tfvar_bool enable_cilium_wireguard)
EXPECT_GATEWAY_TLS=$(tfvar_bool enable_gateway_tls)
EXPECT_POLICIES=$(tfvar_bool enable_policies)
EXPECT_CILIUM_POLICIES=$(tfvar_bool enable_cilium_policies)
EXPECT_CILIUM_POLICY_AUDIT_MODE=$(tfvar_bool enable_cilium_policy_audit_mode)
EXPECT_KIND_PROVISIONING=$(tfvar_bool provision_kind_cluster)
GATEWAY_HTTPS_HOST_PORT=$(tfvar_get gateway_https_host_port)
[[ -z "${GATEWAY_HTTPS_HOST_PORT}" ]] && GATEWAY_HTTPS_HOST_PORT=443
[[ -z "${EXPECT_KIND_PROVISIONING}" ]] && EXPECT_KIND_PROVISIONING=false
[[ -n "${EXPECT_CILIUM_POLICIES}" ]] || EXPECT_CILIUM_POLICIES="${EXPECT_POLICIES}"
[[ -n "${EXPECT_CILIUM_POLICY_AUDIT_MODE}" ]] || EXPECT_CILIUM_POLICY_AUDIT_MODE=false
operator_facts_load_domains

echo "=== Security checks ==="
echo ""

# -------------------------------------------------------------------------
# 1. WireGuard encryption
# -------------------------------------------------------------------------
echo "--- WireGuard transparent encryption ---"
if [[ "${EXPECT_WIREGUARD}" == "true" ]]; then
  wg_status=$(kubectl -n kube-system exec ds/cilium -c cilium-agent -- \
    cilium-dbg status 2>/dev/null | grep -i "Encryption" || true)
  if echo "${wg_status}" | grep -qi "wireguard"; then
    ok "Cilium WireGuard encryption is active: ${wg_status}"
  else
    fail_soft "WireGuard not detected in Cilium status (enable_cilium_wireguard=true)"
    warn "cilium-dbg status output: ${wg_status:-<empty>}"
  fi

  peer_count=$(kubectl -n kube-system exec ds/cilium -c cilium-agent -- \
    cilium-dbg status 2>/dev/null | sed -nE 's/.*Peers: ([0-9]+).*/\1/p' | head -n 1)
  [[ -n "${peer_count}" ]] || peer_count="0"
  if [[ "${peer_count}" -gt 0 ]]; then
    ok "WireGuard has ${peer_count} peer(s)"
  else
    fail_soft "WireGuard has 0 peers (expected >= 1 for multi-node)"
  fi
else
  skip "WireGuard not enabled (enable_cilium_wireguard=${EXPECT_WIREGUARD:-unset})"
fi
echo ""

# -------------------------------------------------------------------------
# 2. TLS 1.3 on the platform gateway
# -------------------------------------------------------------------------
echo "--- TLS 1.3 enforcement on platform gateway ---"
if [[ "${EXPECT_GATEWAY_TLS}" == "true" ]]; then
  probe_port="$(gateway_https_probe_port)"
  port_suffix=""
  [[ "${probe_port}" != "443" ]] && port_suffix=":${probe_port}"

  if have_cmd openssl; then
    tls_info=$(echo | openssl s_client \
      -connect "127.0.0.1:${probe_port}" \
      -servername "$(operator_facts_admin_host argocd)" \
      -tls1_3 2>&1 || true)

    if echo "${tls_info}" | grep -q "TLSv1.3"; then
      ok "TLS 1.3 connection successful to platform gateway"
    else
      fail_soft "TLS 1.3 connection failed to platform gateway"
    fi

    # NGF used SnippetsFilter to reject TLS 1.2. Cilium Gateway has no
    # equivalent, so TLS 1.2 stays available (TLS 1.3 still negotiates).
    skip "TLS 1.2 rejection was NGF-only; Cilium Gateway keeps 1.2 available"
  else
    skip "openssl not found; skipping black-box TLS probes"
  fi

  # Check HTTP/2 ALPN
  if have_cmd curl; then
    h2_check=$(curl -sk --http2 -o /dev/null -w '%{http_version}' \
      "https://$(operator_facts_admin_host argocd)${port_suffix}/" 2>/dev/null || true)
    if [[ "${h2_check}" == "2" ]]; then
      ok "HTTP/2 negotiated via ALPN"
    else
      warn "HTTP/2 not negotiated (got version: ${h2_check:-not reported})"
    fi
  fi

  # Give the controller a short settle window so the first post-apply security
  # check does not race the Gateway's response-header filters becoming
  # observable.
  wait_for_platform_gateway_hardening || true

  # Check security headers
  if have_cmd curl; then
    headers="${PLATFORM_GATEWAY_HEADERS}"
    if [[ -z "${headers}" ]]; then
      headers="$(platform_gateway_headers)"
    fi
    if echo "${headers}" | grep -qi "strict-transport-security"; then
      ok "HSTS header present"
    else
      warn "HSTS header missing"
    fi
    if echo "${headers}" | grep -qi "x-content-type-options.*nosniff"; then
      ok "X-Content-Type-Options: nosniff present"
    else
      warn "X-Content-Type-Options header missing"
    fi
  fi

  echo ""
  echo "--- Platform gateway config integrity ---"
  # Cilium terminates Gateway API traffic in its own Envoy, which has no
  # rendered config to read back the way NGINX Gateway Fabric did. The security
  # headers checked above are the observable contract.
  skip "no gateway config to inspect (Cilium terminates in Envoy)"
else
  skip "Gateway TLS checks skipped (enable_gateway_tls=${EXPECT_GATEWAY_TLS:-unset})"
fi
echo ""

# -------------------------------------------------------------------------
# 1b. Policy audit mode
# -------------------------------------------------------------------------
echo "--- Cilium policy audit mode ---"
if ! audit_mode="$(kubectl -n kube-system get configmap cilium-config --ignore-not-found -o jsonpath='{.data.policy-audit-mode}')"; then
  fail_soft "Could not read the Cilium policy audit mode"
elif [[ "${EXPECT_CILIUM_POLICY_AUDIT_MODE}" == "true" ]]; then
  if [[ "${audit_mode}" == "true" ]]; then
    ok "Cilium policy audit mode is enabled"
  else
    fail_soft "Cilium policy audit mode not detected (enable_cilium_policy_audit_mode=true)"
  fi
else
  if [[ "${audit_mode}" == "true" ]]; then
    warn "Detected Cilium policy audit mode while enable_cilium_policy_audit_mode=${EXPECT_CILIUM_POLICY_AUDIT_MODE}"
  else
    ok "Cilium policy audit mode disabled"
  fi
fi
echo ""

# -------------------------------------------------------------------------
# 3. Kyverno default-deny NetworkPolicies
# -------------------------------------------------------------------------
echo "--- Kyverno default-deny NetworkPolicies ---"
if [[ "${EXPECT_POLICIES}" == "true" ]]; then
  for ns in dev uat sit; do
    if kubectl -n "${ns}" get networkpolicy default-deny >/dev/null 2>&1; then
      ok "default-deny NetworkPolicy present in ${ns}"
    else
      fail_soft "default-deny NetworkPolicy missing in ${ns} (Kyverno should generate it via kyverno.io/isolate label)"
    fi
  done

  for ns in gitea gitea-runner headlamp sso observability; do
    if has_namespace "${ns}"; then
      isolate_label=$(kubectl get ns "${ns}" -o jsonpath='{.metadata.labels.kyverno\.io/isolate}' 2>/dev/null || true)
      if [[ "${isolate_label}" == "true" ]]; then
        ok "Namespace ${ns} has kyverno.io/isolate=true"
        if kubectl -n "${ns}" get networkpolicy default-deny >/dev/null 2>&1; then
          ok "default-deny NetworkPolicy present in ${ns}"
        else
          warn "default-deny NetworkPolicy not yet generated for ${ns} (Kyverno may still be reconciling)"
        fi
      else
        fail_soft "Namespace ${ns} missing kyverno.io/isolate=true label"
      fi
    fi
  done
else
  skip "Kyverno policy checks skipped (enable_policies=${EXPECT_POLICIES:-unset})"
fi
echo ""

# -------------------------------------------------------------------------
# 4. Cilium network policy enforcement - prove the negative
# -------------------------------------------------------------------------
echo "--- Cilium policy enforcement (negative tests) ---"
if [[ "${EXPECT_CILIUM_POLICIES}" == "true" && "${EXPECT_CILIUM_POLICY_AUDIT_MODE}" != "true" ]]; then
  if has_namespace "${POLICY_PROBE_NAMESPACE}"; then
    probe_must_block_url \
      "Cross-project traffic from sentiment to subnetcalc in uat" \
      "http://subnetcalc-router.uat.svc.cluster.local:8080/"
    probe_must_block_url \
      "Direct UAT application traffic to Gitea" \
      "http://gitea-http.gitea.svc.cluster.local:3000/"
    probe_must_block_url \
      "Direct UAT application traffic to Argo CD" \
      "http://argocd-server.argocd.svc.cluster.local:8080/"
  else
    skip "Cilium negative tests skipped (namespace ${POLICY_PROBE_NAMESPACE} not found)"
  fi
else
  skip "Cilium policy enforcement tests skipped (enable_cilium_policies=${EXPECT_CILIUM_POLICIES:-unset}, enable_cilium_policy_audit_mode=${EXPECT_CILIUM_POLICY_AUDIT_MODE:-unset})"
fi
echo ""

# -------------------------------------------------------------------------
# 5. Namespace labels audit
# -------------------------------------------------------------------------
echo "--- Namespace labels audit ---"
for ns in uat dev sit; do
  if has_namespace "${ns}"; then
    labels=$(kubectl get ns "${ns}" -o jsonpath='{.metadata.labels}' 2>/dev/null || true)
    ok "Namespace ${ns} labels: ${labels}"
  fi
done

uat_sensitivity=$(kubectl get ns uat -o go-template='{{ index .metadata.labels "platform.publiccloudexperiments.net/sensitivity" }}' 2>/dev/null || true)
if [[ "${uat_sensitivity}" == "private" ]]; then
  ok "UAT namespace has sensitivity=private"
else
  warn "UAT namespace missing sensitivity=private label (got: ${uat_sensitivity:-<empty>})"
fi
echo ""

# -------------------------------------------------------------------------
# 6. Image registry audit (runtime check)
# -------------------------------------------------------------------------
echo "--- Image registry audit (uat namespace) ---"
if has_namespace uat; then
  load_approved_image_prefixes
  if [[ "${#APPROVED_PREFIXES[@]}" -eq 0 ]]; then
    fail_soft "Could not read approved image prefixes from ${IMAGE_REGISTRY_POLICY_FILE}"
    APPROVED_PREFIXES=()
  fi
  unapproved=0
  if ! uat_images="$(kubectl -n uat get pods -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}')"; then
    fail_soft "Could not list the images in uat"
    uat_images=""
  fi
  while IFS= read -r image; do
    [[ -z "${image}" ]] && continue
    approved=0
    for prefix in "${APPROVED_PREFIXES[@]}"; do
      # shellcheck disable=SC2254
      case "${image}" in
        ${prefix})
          approved=1
          break
          ;;
      esac
    done
    if [[ "${approved}" -eq 0 ]]; then
      warn "Unapproved image in uat: ${image}"
      unapproved=$((unapproved + 1))
    fi
  done <<<"${uat_images}"

  if [[ -z "${uat_images}" ]]; then
    skip "No image in uat was checked"
  elif [[ "${unapproved}" -eq 0 ]]; then
    ok "All images in uat are from approved registries"
  else
    fail_soft "${unapproved} unapproved image(s) found in uat"
  fi
else
  skip "Image registry audit skipped (uat namespace not found)"
fi
echo ""

# -------------------------------------------------------------------------
# Summary
# -------------------------------------------------------------------------
echo "=== Security check summary ==="
if [[ "${FAILURES}" -gt 0 ]]; then
  fail "Security check failed (${FAILURES} issue(s))"
fi
ok "All security checks passed"
