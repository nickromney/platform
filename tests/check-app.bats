#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export ROUTES="${REPO_ROOT}/terraform/kubernetes/apps/platform-gateway-routes-sso"
  export STUB_BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${STUB_BIN}"
  # The inputs are printed before the cluster is asked for anything.
  printf '#!/bin/sh\nexit 1\n' >"${STUB_BIN}/kubectl"
  chmod +x "${STUB_BIN}/kubectl"
}

# input NAME ARGS...: one of the inputs check-app.sh settles on.
input() {
  local name="$1"
  shift
  PATH="${STUB_BIN}:${PATH}" "${REPO_ROOT}/terraform/kubernetes/scripts/check-app.sh" --execute "$@" 2>/dev/null |
    sed -nE "s/^${name}: +//p"
}

@test "check-app probes the host, path and proxy of every routed app" {
  local file app host proxy path checked=0
  for file in "${ROUTES}"/httproute-*.yaml; do
    app="$(yq '.metadata.name' "${file}")"
    host="$(yq '.spec.hostnames[0]' "${file}")"
    [ "$(input host --app "${app}")" = "${host}" ] || { echo "${app}: got $(input host --app "${app}"), want ${host}"; return 1; }

    path="$(input path --app "${app}")"
    P="${path}" yq -e '[.spec.rules[].matches[].path.value] | contains([strenv(P)])' "${file}" >/dev/null ||
      { echo "${app}: the route does not serve ${path}"; return 1; }

    proxy="$(yq '[.spec.rules[].backendRefs[].name | select(test("^oauth2-proxy-"))][0] // ""' "${file}")"
    [ -z "${proxy}" ] || [ "$(input oauth2_proxy --app "${app}")" = "sso/${proxy}" ]
    checked=$((checked + 1))
  done
  [ "${checked}" -ge 15 ]
  [ "$(input path --app mcp)" = "/mcp" ]
}

@test "check-app moves each host onto the configured domains" {
  local vars="${BATS_TEST_TMPDIR}/x.tfvars"
  printf 'platform_base_domain = "apps.example.test"\nplatform_admin_base_domain = "admin.example.test"\n' >"${vars}"

  [ "$(input host --var-file "${vars}" --app mcp)" = "mcp.apps.example.test" ]
  [ "$(input host --var-file "${vars}" --app grafana)" = "grafana.admin.example.test" ]
  [ "$(input host --var-file "${vars}" --app keycloak)" = "keycloak.admin.example.test" ]
  [ "$(input host --var-file "${vars}" --app subnetcalc-dev)" = "subnetcalc.dev.apps.example.test" ]
}

@test "check-app still takes a host, suffix, path and proxy by hand" {
  [ "$(input host --app mcp --host other.example.test)" = "other.example.test" ]
  [ "$(input host --app mcp --host-suffix .example.test)" = "mcp.example.test" ]
  [ "$(input host --app unrouted)" = "unrouted.admin.127.0.0.1.sslip.io" ]
  [ "$(input path --app mcp --path /healthz)" = "/healthz" ]
  [ "$(input oauth2_proxy --app grafana --oauth2-proxy mine)" = "sso/mine" ]
}
