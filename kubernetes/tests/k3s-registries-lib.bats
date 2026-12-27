#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/k3s-registries-lib.sh"
}

@test "k3s registries renderer emits cache, upstream fallbacks, docker.io canonical endpoint, and optional gitea mirror" {
  image_list="${BATS_TEST_TMPDIR}/preload-images.txt"
  cat >"${image_list}" <<'EOF'
nginx:1.27
ghcr.io/acme/app:v1
localhost:5001/local/app:v2
# comment

EOF

  run bash -lc "source '${SCRIPT}'; k3s_registries_render --image-list '${image_list}' --cache-host 'host.lima.internal:5002' --cache-scheme 'http' --gitea-host 'localhost:30090' --gitea-scheme 'http'"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *'"host.lima.internal:5002":'* ]]
  [[ "${output}" == *'"docker.io":'* ]]
  [[ "${output}" == *'https://registry-1.docker.io'* ]]
  [[ "${output}" == *'"ghcr.io":'* ]]
  [[ "${output}" == *'"localhost:5001":'* ]]
  [[ "${output}" == *'"localhost:30090":'* ]]
}

@test "k3s registries renderer emits no payload without cache or gitea mirrors" {
  image_list="${BATS_TEST_TMPDIR}/preload-images.txt"
  printf 'nginx:1.27\n' >"${image_list}"

  run bash -lc "source '${SCRIPT}'; k3s_registries_render --image-list '${image_list}'"

  [ "${status}" -eq 0 ]
  [[ -z "${output}" ]]
}

@test "a missing image list is an error, not a shorter mirror file" {
  run bash -lc "source '${SCRIPT}'; k3s_registries_render --image-list '${BATS_TEST_TMPDIR}/absent.txt' --cache-host 'host.lima.internal:5002'"

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"image list not found or not readable: ${BATS_TEST_TMPDIR}/absent.txt"* ]]
  [[ "${output}" != *"mirrors"* ]]

  # Not naming a list is still allowed.
  run bash -lc "source '${SCRIPT}'; k3s_registries_render --cache-host 'host.lima.internal:5002'"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *'"host.lima.internal:5002":'* ]]
}
