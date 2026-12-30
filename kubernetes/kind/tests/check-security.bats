#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SECURITY_SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/check-security.sh"
}

@test "check-security uses a disposable curl probe pod for negative tests" {
  run grep -n 'POLICY_PROBE_POD="policy-probe"' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -n 'POLICY_PROBE_IMAGE="curlimages/curl:8.24.0"' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -n 'kubectl -n "\${POLICY_PROBE_NAMESPACE}" run "\${POLICY_PROBE_POD}"' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -n 'curl -sS -o /dev/null --connect-timeout 3 --max-time 5 "\${url}"' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]
}

# The live-config half of this went with NGINX Gateway Fabric. Cilium terminates
# in its own Envoy and exposes no rendered config to read back, so the response
# headers are the whole observable contract.
@test "check-security waits for gateway hardening before evaluating headers" {
  run grep -n 'wait_for_platform_gateway_hardening()' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -n 'PLATFORM_GATEWAY_HEADERS=' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -cn 'PLATFORM_GATEWAY_NGINX_CONF' "${SECURITY_SCRIPT}"

  [ "${status}" -ne 0 ]
}

@test "check-security waits for a real TLS handshake on the kind gateway port-forward" {
  run grep -n 'wait_for_kind_gateway_tls_probe()' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -n -- '-tls1_3' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -n 'wait_for_kind_gateway_tls_probe "${local_port}"' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]
}

@test "check-security prefers the live gateway host port before kind port-forward fallback" {
  run grep -n 'gateway_port_has_tls13 "${GATEWAY_HTTPS_HOST_PORT}"' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]

  run grep -n 'elif ensure_kind_gateway_probe; then' "${SECURITY_SCRIPT}"

  [ "${status}" -eq 0 ]
}

# security_check: runs the script against a stand-in cluster where only the
# network policy probes and the image audit have something to say.
security_check() {
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  cat >"${BATS_TEST_TMPDIR}/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "get namespaces -o name") [[ "${STUB_FAILS}" != cluster ]] && echo namespace/uat ;;
  *"configmap cilium-config"*) [[ "${STUB_FAILS}" != configmap ]] ;;
  *" run policy-probe "*) [[ "${STUB_FAILS}" != run ]] ;;
  *"curl --version"*) [[ "${STUB_FAILS}" != exec ]] ;;
  *"exec policy-probe"*) exit 28 ;;
  "-n uat get pods "*) [[ "${STUB_FAILS}" != list ]] ;;
esac
EOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/kubectl"
  printf 'enable_cilium_policies = true\nenable_policies = false\nenable_gateway_tls = false\nenable_cilium_wireguard = false\n' \
    >"${BATS_TEST_TMPDIR}/stage.tfvars"
  run env -u PLATFORM_TFVARS STUB_FAILS="$1" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" \
    "${SECURITY_SCRIPT}" --execute --var-file "${BATS_TEST_TMPDIR}/stage.tfvars"
}

@test "check-security calls traffic blocked only when the probe can run" {
  security_check nothing
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"blocked (negative test)"* ]]

  local broken
  for broken in run exec; do
    security_check "${broken}"
    [ "${status}" -ne 0 ]
    [[ "${output}" != *"blocked (negative test)"* ]]
  done
}

@test "check-security approves no image it could not list" {
  security_check list
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Could not list the images in uat"* ]]
  [[ "${output}" != *"All images in uat are from approved registries"* ]]

  security_check nothing
  [[ "${output}" == *"No image in uat was checked"* ]]
}

@test "check-security stops when the cluster does not answer" {
  security_check cluster
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"does not answer, so nothing was checked"* ]]
  [[ "${output}" != *"skipped"* ]]
}

@test "check-security does not call the audit mode disabled when it cannot read it" {
  security_check configmap
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"Could not read the Cilium policy audit mode"* ]]
  [[ "${output}" != *"audit mode disabled"* ]]
}
