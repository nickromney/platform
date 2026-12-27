#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/sync-local-image-cache.sh"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  export LOG_FILE="${BATS_TEST_TMPDIR}/docker.log"
  export IMAGE_LIST_FILE="${BATS_TEST_TMPDIR}/images.txt"
  mkdir -p "${TEST_BIN}"
  export PATH="${TEST_BIN}:${PATH}"
}

@test "shared image cache sync skips cleanly when cache is unavailable in optional mode" {
  cat >"${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 1
EOF
  chmod +x "${TEST_BIN}/curl"

  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF
  chmod +x "${TEST_BIN}/docker"

  printf 'quay.io/argoproj/argocd:v3.3.4\n' >"${IMAGE_LIST_FILE}"

  run env OPTIONAL=1 IMAGE_LIST_FILE="${IMAGE_LIST_FILE}" CACHE_PUSH_HOST="127.0.0.1:5002" "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"local cache not reachable"* ]]
}

# The sync runs the real preload script for the list and the lock; the lock it
# would read is replaced by one of the test's own rows.
#
# cache_sync HELD PULL PUSH COPY [NAME=VALUE...]: HELD is the digest the cache
# already has under each tag. PULL, PUSH and COPY are ok or an error to print.
cache_sync() {
  local held="$1" pull="$2" push="$3" copy="$4"
  shift 4
  # A repo root whose apps add no build images to the test's list.
  mkdir -p "${BATS_TEST_TMPDIR}/bare-root/scripts"
  [ -e "${BATS_TEST_TMPDIR}/bare-root/scripts/lib" ] || ln -s "${REPO_ROOT}/scripts/lib" "${BATS_TEST_TMPDIR}/bare-root/scripts/lib"
  cat >"${TEST_BIN}/preload" <<EOF
#!/usr/bin/env bash
REPO_ROOT="${BATS_TEST_TMPDIR}/bare-root" exec "${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.sh" --platform linux/arm64 --lock-file "${BATS_TEST_TMPDIR}/lock" "\$@"
EOF
  cat >"${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
case "${@: -1}" in
  http://127.0.0.1:5002/v2/) printf '{}' ;;
  http://127.0.0.1:5002/v2/*/manifests/*) [[ -n "${HELD}" ]] || exit 22; printf 'HTTP/1.1 200 OK\r\nDocker-Content-Digest: %s\r\n' "${HELD}" ;;
  *) exit 1 ;;
esac
EOF
  cat >"${TEST_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${LOG_FILE}"
answer() { [[ "$1" == ok ]] || { echo "$1" >&2; exit 1; }; }
case "$1" in
  image) exit 1 ;;
  pull) answer "${PULL}" ;;
  tag) ;;
  push) answer "${PUSH}" ;;
  buildx) [[ -L "${DOCKER_CONFIG}/cli-plugins" ]] || { echo "no buildx plugin in the scratch Docker config" >&2; exit 99; }; answer "${COPY}" ;;
esac
EOF
  chmod +x "${TEST_BIN}/preload" "${TEST_BIN}/curl" "${TEST_BIN}/docker"
  mkdir -p "${BATS_TEST_TMPDIR}/home/.docker/cli-plugins"
  : >"${LOG_FILE}"
  env -u DOCKER_CONFIG HOME="${BATS_TEST_TMPDIR}/home" HELD="${held}" PULL="${pull}" PUSH="${push}" COPY="${copy}" "$@" \
    PRELOAD_IMAGES_SCRIPT="${TEST_BIN}/preload" CACHE_PUSH_HOST=127.0.0.1:5002 "${SCRIPT}" --execute
}

list_images() {
  local n=0 image name
  : >"${IMAGE_LIST_FILE}"
  : >"${BATS_TEST_TMPDIR}/lock"
  for image in "$@"; do
    n=$((n + 1))
    name="${image%:*}"
    echo "${image}" >>"${IMAGE_LIST_FILE}"
    printf '%s\t%s@sha256:%064d\n' "${image}" "${name}" "${n}" >>"${BATS_TEST_TMPDIR}/lock"
  done
}

@test "image cache sync pulls each image by its locked digest and never by tag" {
  list_images python:3.13-slim quay.io/argoproj/argocd:v3.3.4
  run cache_sync "" ok ok ok
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }

  grep -Fxq "pull python@sha256:$(printf '%064d' 1)" "${LOG_FILE}"
  grep -Fxq "pull quay.io/argoproj/argocd@sha256:$(printf '%064d' 2)" "${LOG_FILE}"
  run ! grep -E '^pull [^@]*$' "${LOG_FILE}"
  # Docker Hub's own images sit under library/ in the cache.
  grep -Fxq "tag python@sha256:$(printf '%064d' 1) 127.0.0.1:5002/library/python:3.13-slim" "${LOG_FILE}"
  grep -Fxq "push 127.0.0.1:5002/argoproj/argocd:v3.3.4" "${LOG_FILE}"
}

@test "image cache sync fails when a locked digest cannot be pulled, with the preload's own message" {
  list_images quay.io/one/app:1 quay.io/two/app:1
  run cache_sync "" "manifest unknown" ok ok
  [ "${status}" -eq 1 ]
  # Both are tried, so one run names everything that is wrong.
  [[ "${output}" == *"FAIL    quay.io/one/app:1: digest mismatch: quay.io does not have"* ]]
  [[ "${output}" == *"FAIL    quay.io/two/app:1: digest mismatch"* ]]
  [[ "${output}" == *"PRELOAD_ALLOW_MISSING=quay.io/one/app:1,quay.io/two/app:1"* ]]

  run cache_sync "" "unauthorized" ok ok OPTIONAL=1
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"next: docker login quay.io"* ]]

  run cache_sync "" "no such host" ok ok PRELOAD_ALLOW_MISSING=quay.io/one/app:1,quay.io/two/app:1
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"WARN: PRELOAD_ALLOW_MISSING is set, so 2 image(s) were left out:"* ]]
  run ! grep -E '^(push|tag)' "${LOG_FILE}"
}

@test "image cache sync accepts a cached tag only when it holds the locked digest" {
  list_images quay.io/one/app:1
  run cache_sync "sha256:$(printf '%064d' 1)" "should not pull" "should not push" "should not copy"
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"OK   cached 127.0.0.1:5002/one/app:1"* ]]
  run ! grep -E '^(pull|push|tag|buildx)' "${LOG_FILE}"

  run cache_sync "sha256:$(printf '%064d' 9)" ok ok ok
  [ "${status}" -eq 0 ]
  grep -Fxq "push 127.0.0.1:5002/one/app:1" "${LOG_FILE}"
}

@test "image cache sync copies between registries when a push fails, still by digest" {
  list_images quay.io/one/app:1
  run cache_sync "" ok "cannot push manifest index" ok
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  grep -Fxq "buildx imagetools create --prefer-index=false --tag 127.0.0.1:5002/one/app:1 quay.io/one/app@sha256:$(printf '%064d' 1)" "${LOG_FILE}"

  run cache_sync "" ok "cannot push manifest index" "server gave HTTP response"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"not copied into the cache. docker push: cannot push manifest index. imagetools: server gave HTTP response"* ]]
}

@test "image cache sync leaves out images the configuration does not use" {
  list_images grafana/grafana:1 quay.io/one/app:1
  echo 'enable_grafana = false' >"${BATS_TEST_TMPDIR}/off.tfvars"
  run cache_sync "" ok ok ok PRELOAD_TFVARS_FILES="${BATS_TEST_TMPDIR}/off.tfvars"
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"  - grafana/grafana:1"* ]]
  run ! grep -F grafana "${LOG_FILE}"
}
