#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export STACK="${REPO_ROOT}/terraform/kubernetes"
  export SCRIPT="${STACK}/scripts/preload-images.sh"
}

# used VARIANT TFVARS...: the images of that variant's list the configuration uses.
used() {
  local variant="$1" file
  local -a args=()
  shift
  for file in "$@"; do args+=(--tfvars "${REPO_ROOT}/kubernetes/${variant}/${file}"); done
  "${SCRIPT}" --execute --print-images --image-list "${REPO_ROOT}/kubernetes/${variant}/preload-images.txt" "${args[@]}" 2>/dev/null
}

@test "every listed image has exactly one rule, and every rule an image" {
  local listed="${BATS_TEST_TMPDIR}/listed"
  cat "${REPO_ROOT}"/kubernetes/*/preload-images.txt | sed -E '/^[[:space:]]*(#|$)/d' | sort -u |
    sed -E 's/@.*//; s/:[^/:]*$//; s#^[^/]+$#docker.io/library/&#; s#^[^./]+/#docker.io/&#' | sort -u >"${listed}"
  jq -r '.rules[].repositories[]' "${STACK}/preload-image-rules.json" | sort >"${BATS_TEST_TMPDIR}/ruled"
  [ -z "$(uniq -d "${BATS_TEST_TMPDIR}/ruled")" ]
  run diff "${BATS_TEST_TMPDIR}/ruled" "${listed}"
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
}

@test "terraform hands the preload every variable its image rules ask about" {
  local names given
  names="$(jq -r --slurpfile components "${STACK}/component-rules.json" \
    '.rules[].any_of[][] | split("=")[0] | select(in($components[0].components) | not)' "${STACK}/preload-image-rules.json" | sort -u)"
  given="$(sed -nE 's/^ +([a-z_]+) += (var\.|tostring\(var\.|local\.cni_provider).*/\1/p' "${STACK}/component-rules.tf" \
    <(sed -n '/preload_settings = merge/,/^}/p' "${STACK}/cluster.tf"))"
  local name
  for name in ${names}; do
    grep -Fxq "${name}" <<<"${given}" || { echo "not handed over: ${name}"; return 1; }
    grep -Fq "variable \"${name}\" {" "${STACK}/variables.tf" || { echo "no such variable: ${name}"; return 1; }
  done
}

@test "the hardened Argo CD image is needed only where it is chosen" {
  run used kind stages/400-argocd.tfvars targets/kind.tfvars
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"dhi.io/argocd:"* ]]

  local plain="${BATS_TEST_TMPDIR}/plain.tfvars"
  echo 'prefer_hardened_component_images = false' >"${plain}"
  run "${SCRIPT}" --execute --print-images --image-list "${REPO_ROOT}/kubernetes/kind/preload-images.txt" \
    --tfvars "${REPO_ROOT}/kubernetes/kind/stages/400-argocd.tfvars" --tfvars "${REPO_ROOT}/kubernetes/kind/targets/kind.tfvars" --tfvars "${plain}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Skipping "*"  - dhi.io/argocd:"* ]]
  [ -z "$(grep '^dhi.io/' <<<"${output}")" ] || { echo "needs a login for nothing: ${output}"; return 1; }
}

@test "each stage needs what it installs and nothing of the later ones" {
  local variant
  for variant in kind lima; do
    run used "${variant}" stages/100-cluster.tfvars "targets/${variant}.tfvars"
    [[ -z "${output}" || "${output}" != *quay.io/cilium* ]] || { echo "${variant} 100: ${output}"; return 1; }
    run used "${variant}" stages/200-cilium.tfvars "targets/${variant}.tfvars"
    [[ "${output}" == *"quay.io/cilium/cilium:"* && "${output}" != *dhi.io* && "${output}" != *hubble* ]] || { echo "${variant} 200: ${output}"; return 1; }
    run used "${variant}" stages/600-policies.tfvars "targets/${variant}.tfvars"
    [[ "${output}" == *"dhi.io/kyverno:"* && "${output}" != *keycloak* && "${output}" != *grafana* ]] || { echo "${variant} 600: ${output}"; return 1; }
    run used "${variant}" stages/900-sso.tfvars "targets/${variant}.tfvars"
    [[ "${output}" == *"keycloak:"* && "${output}" == *"opentelemetry-collector-contrib:"* && "${output}" == *"dhi.io/nginx:"* ]] || { echo "${variant} 900: ${output}"; return 1; }
  done
}

@test "a component brings its images when something else needs it" {
  # Gateway TLS needs cert-manager and Grafana needs the collector, with their
  # own toggles off.
  local tfvars="${BATS_TEST_TMPDIR}/needs.tfvars"
  printf 'enable_gateway_tls = true\nenable_cert_manager = false\nenable_prometheus = true\nenable_grafana = true\nenable_otel_gateway = false\n' >"${tfvars}"
  run "${SCRIPT}" --execute --print-images --tfvars "${tfvars}"
  [ "${status}" -eq 0 ]
  local used_images
  used_images="$(grep -v '^  - ' <<<"${output}")"
  [[ "${used_images}" == *"cert-manager-controller:"* && "${used_images}" == *"opentelemetry-collector-contrib:"* && "${used_images}" != *victoria-logs* ]] || { echo "${output}"; return 1; }
}

@test "without a configuration the whole list is used, and an unknown image always is" {
  local list="${BATS_TEST_TMPDIR}/images.txt" listed
  listed="$(sed -E '/^[[:space:]]*(#|$)/d' "${REPO_ROOT}/kubernetes/kind/preload-images.txt")"
  run "${SCRIPT}" --execute --print-images
  [ "${status}" -eq 0 ]
  [ "${output}" = "${listed}" ] || { diff <(echo "${output}") <(echo "${listed}"); return 1; }

  { echo 'registry.example/mine:1'; echo 'grafana/grafana:1'; } >"${list}"
  PRELOAD_ENABLE_GRAFANA=false run "${SCRIPT}" --execute --print-images --image-list "${list}"
  [[ "${output}" == *"registry.example/mine:1"* && "${output}" == *"  - grafana/grafana:1"* ]]
}

@test "both make routes give the preload the whole configuration, not one stage file" {
  local variant goal
  while read -r variant goal; do
    run make -n -C "${REPO_ROOT}/kubernetes/${variant}" "${goal}" STAGE=900
    [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
    [[ "${output}" == *"stages/900-sso.tfvars"*"targets/${variant}.tfvars"* ]] || { echo "${goal}: ${output}"; return 1; }
  done <<'GOALS'
kind preload-images
kind preload-images-pull-only
lima sync-image-cache
GOALS
  # No recipe keeps its own list of toggles to pass on.
  run grep -n 'PRELOAD_ENABLE_' "${REPO_ROOT}"/kubernetes/{kind,lima}/Makefile "${STACK}/cluster.tf"
  [ "${status}" -eq 1 ]
}
