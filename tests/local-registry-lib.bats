#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export HTTP_FETCH_LIB="${REPO_ROOT}/scripts/lib/http-fetch.sh"
  export REGISTRY_LIB="${REPO_ROOT}/kubernetes/scripts/docker-local-registry-lib.sh"
}

@test "registry_cache_repo_and_tag normalizes image refs" {
  run bash -lc "source '${HTTP_FETCH_LIB}'; source '${REGISTRY_LIB}'; printf '%s\n' \"\$(registry_cache_repo_and_tag 'docker.io/library/nginx:1.2.3')\" \"\$(registry_cache_repo_and_tag 'quay.io/keycloak/keycloak:26.6.3')\""

  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'library/nginx\t1.2.3\nkeycloak/keycloak\t26.6.3')" ]
}

@test "registry_tag_exists checks cached registry tags via HTTP" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"name":"library/nginx","tags":["1.2.3","latest"]}'
EOF
  chmod +x "${stub_bin}/curl"

  run bash -lc "export PATH='${stub_bin}:'\"\$PATH\"; source '${HTTP_FETCH_LIB}'; source '${REGISTRY_LIB}'; if registry_tag_exists '127.0.0.1:5002' 'library/nginx' '1.2.3'; then echo yes; else echo no; fi"

  [ "${status}" -eq 0 ]
  [ "${output}" = "yes" ]
}

# registry_push DOCKER_STUB: pushes with a home that has registry credentials;
# what is left in the temporary folder is in ${BATS_TEST_TMPDIR}/tmp.
registry_push() {
  mkdir -p "${BATS_TEST_TMPDIR}/tmp" "${BATS_TEST_TMPDIR}/bin" "${BATS_TEST_TMPDIR}/home/.docker"
  printf '#!/usr/bin/env bash\n%s\n' "$1" >"${BATS_TEST_TMPDIR}/bin/docker"
  chmod +x "${BATS_TEST_TMPDIR}/bin/docker"
  run env HOME="${BATS_TEST_TMPDIR}/home" TMPDIR="${BATS_TEST_TMPDIR}/tmp" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" \
    bash -c 'set -euo pipefail; source "$1"; trap "echo caller-trap" EXIT; docker_push_local_registry 127.0.0.1:5002/a:b' _ "${REGISTRY_LIB}"
}

@test "a push leaves no copy of the registry credentials, however it ends" {
  local config="${BATS_TEST_TMPDIR}/home/.docker/config.json"
  mkdir -p "$(dirname "${config}")"

  echo '{"auths":{"example.com":{"auth":"x"}},"credsStore":"desktop"}' >"${config}"
  registry_push '[[ "$3" != push ]] || { jq -e "(.auths | length) == 2 and (has(\"credsStore\") | not)" "$2/config.json" && ls -ld "$2" >&2; }'
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"drwx------"*"${BATS_TEST_TMPDIR}/tmp/"* ]]
  [[ "${output}" == *"caller-trap"* ]]
  [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ]

  registry_push '[[ "$3" != push ]] || exit 3'
  [ "${status}" -eq 3 ]
  [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ]

  registry_push '[[ "$3" != push ]] || { kill -TERM "$PPID"; sleep 1; }'
  [ "${status}" -ne 0 ]
  [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ]

  echo '{"auths":' >"${config}"
  registry_push 'exit 0'
  [ "${status}" -ne 0 ]
  [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ]
}
