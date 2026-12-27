#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.sh"
}

# bare_repo_root: a repo root whose apps add no build images to a test's list.
bare_repo_root() {
  local root="${BATS_TEST_TMPDIR}/bare-root"
  mkdir -p "${root}/scripts"
  [ -e "${root}/scripts/lib" ] || ln -s "${REPO_ROOT}/scripts/lib" "${root}/scripts/lib"
  printf '%s\n' "${root}"
}

@test "preload-images compares kind versions numerically without GNU sort -V" {
  # v0.31 vs v0.32 can pass by accident; 0.9 vs 0.10 cannot. The script must
  # use the shared helper rather than `sort -V`.
  grep -Fq 'scripts/lib/semver.sh' "${SCRIPT}"
  run grep -nE '(^|[[:space:];|&])sort[[:space:]]+-V' "${SCRIPT}"
  [ "${status}" -ne 0 ]
}

@test "preload-images blocks kind load with kind older than v0.33.0" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  local image_list="${BATS_TEST_TMPDIR}/images.txt"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "version -q")
    printf 'v0.32.0\n'
    ;;
  *)
    printf 'unexpected kind command: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${stub_bin}/kind"
  printf 'busybox:latest\n' >"${image_list}"

  run env REPO_ROOT="$(bare_repo_root)" PATH="${stub_bin}:${PATH}" "${SCRIPT}" --execute --image-list "${image_list}" --cluster kind-local

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"kind load requires kind v0.33.0 or newer"* ]]
  [[ "${output}" == *"installed kind v0.32.0"* ]]
}

@test "preload-images allows kind load path with kind v0.33.0 or newer" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  local image_list="${BATS_TEST_TMPDIR}/images.txt"
  local lock_file="${BATS_TEST_TMPDIR}/preload.lock"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "version -q")
    printf 'v0.33.0\n'
    ;;
  "get clusters")
    ;;
  *)
    printf 'unexpected kind command: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${stub_bin}/kind"

  cat >"${stub_bin}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "image inspect busybox@sha256:"*|"tag busybox@sha256:"*)
    exit 0
    ;;
  *)
    printf 'unexpected docker command: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${stub_bin}/docker"
  printf 'busybox:latest\n' >"${image_list}"
  printf 'busybox:latest\tbusybox@sha256:%064d\n' 1 >"${lock_file}"

  run env REPO_ROOT="$(bare_repo_root)" PATH="${stub_bin}:${PATH}" "${SCRIPT}" --execute --image-list "${image_list}" --cluster kind-local --platform linux/amd64 --lock-file "${lock_file}" --parallelism 1

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Kind cluster 'kind-local' not found"* ]]
  [[ "${output}" != *"kind load requires kind v0.33.0 or newer"* ]]
}

@test "preload-images pull-only mode bypasses kind load version gate" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  local image_list="${BATS_TEST_TMPDIR}/images.txt"
  local lock_file="${BATS_TEST_TMPDIR}/preload.lock"
  mkdir -p "${stub_bin}"

  cat >"${stub_bin}/kind" <<'EOF'
#!/usr/bin/env bash
printf 'kind should not be invoked in pull-only mode: %s\n' "$*" >&2
exit 99
EOF
  chmod +x "${stub_bin}/kind"

  cat >"${stub_bin}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "image inspect busybox@sha256:"*|"tag busybox@sha256:"*)
    exit 0
    ;;
  *)
    printf 'unexpected docker command: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${stub_bin}/docker"
  printf 'busybox:latest\n' >"${image_list}"
  printf 'busybox:latest\tbusybox@sha256:%064d\n' 1 >"${lock_file}"

  run env REPO_ROOT="$(bare_repo_root)" PATH="${stub_bin}:${PATH}" "${SCRIPT}" --execute --pull-only --image-list "${image_list}" --cluster kind-local --platform linux/amd64 --lock-file "${lock_file}" --parallelism 1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Done (pull-only mode)."* ]]
  [[ "${output}" != *"kind should not be invoked"* ]]
  [[ "${output}" != *"kind load requires kind v0.33.0 or newer"* ]]
}

@test "preload-images refresh-lock preserves explicit digest refs without retagging digest targets" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  local temp_root="${BATS_TEST_TMPDIR}/repo"
  local image_list="${BATS_TEST_TMPDIR}/images.txt"
  local lock_file="${BATS_TEST_TMPDIR}/preload.lock"
  local digest="sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  local image_ref="example.com/repo/app:v1@${digest}"
  mkdir -p "${stub_bin}" "${temp_root}/scripts/lib"
  ln -s "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${temp_root}/scripts/lib/shell-cli.sh"
  ln -s "${REPO_ROOT}/scripts/lib/semver.sh" "${temp_root}/scripts/lib/semver.sh"

  for rel in \
    apps/subnetcalc/app/Dockerfile \
    apps/apim-simulator/app/Dockerfile \
    apps/sentiment/app/Dockerfile \
    apps/chatgpt-sim/app/Dockerfile \
    apps/langfuse-demos/app/Dockerfile \
    apps/idp-core/app/Dockerfile \
    apps/platform-mcp/app/Dockerfile; do
    mkdir -p "${temp_root}/$(dirname "${rel}")"
    : >"${temp_root}/${rel}"
  done

  cat >"${stub_bin}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "info -f {{.OSType}}")
    printf 'linux\n'
    ;;
  "info -f {{.Architecture}}")
    printf 'arm64\n'
    ;;
  image\ inspect*)
    exit 1
    ;;
  pull\ example.com/repo/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)
    printf 'pulled digest\n'
    ;;
  tag*)
    printf 'unexpected docker tag for digest-pinned image: %s\n' "$*" >&2
    exit 2
    ;;
  buildx\ imagetools\ inspect*)
    printf 'unexpected digest resolution for explicit digest ref: %s\n' "$*" >&2
    exit 2
    ;;
  *)
    printf 'unexpected docker command: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${stub_bin}/docker"
  printf '%s\n' "${image_ref}" >"${image_list}"

  run env REPO_ROOT="${temp_root}" PATH="${stub_bin}:${PATH}" "${SCRIPT}" --execute --pull-only --image-list "${image_list}" --platform linux/arm64 --lock-file "${lock_file}" --refresh-lock --parallelism 1

  [ "${status}" -eq 0 ]
  [ "$(cat "${lock_file}")" = "$(printf '%s\texample.com/repo/app@%s\n' "${image_ref}" "${digest}")" ]
  [[ "${output}" == *"Done (pull-only mode)."* ]]
  [[ "${output}" != *"unexpected"* ]]
}

@test "preload-images refresh-lock covers every variant and keeps a digest it cannot read" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin" temp_root="${BATS_TEST_TMPDIR}/repo" variant
  local lock_file="${BATS_TEST_TMPDIR}/preload.lock"
  local old new
  old="sha256:$(printf 'a%.0s' {1..64})"
  new="sha256:$(printf 'b%.0s' {1..64})"
  mkdir -p "${stub_bin}" "${temp_root}/scripts/lib"
  ln -s "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${REPO_ROOT}/scripts/lib/semver.sh" "${temp_root}/scripts/lib/"
  for variant in kind lima docker-desktop; do
    mkdir -p "${temp_root}/kubernetes/${variant}"
    printf '# list\nregistry.example/shared:1\nregistry.example/%s-only:1\n' "${variant}" \
      >"${temp_root}/kubernetes/${variant}/preload-images.txt"
  done
  printf 'grafana/grafana:1\ndhi.io/private:1\n' >>"${temp_root}/kubernetes/kind/preload-images.txt"
  printf 'dhi.io/private:1\tdhi.io/private@%s\nregistry.example/gone:1\tregistry.example/gone@%s\n' "${old}" "${old}" >"${lock_file}"

  cat >"${stub_bin}/docker" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *imagetools*dhi.io*) exit 1 ;;
  *imagetools*) printf '{"manifest":{"digest":"${new}"}}\n' ;;
  image\ inspect*) exit 1 ;;
esac
EOF
  chmod +x "${stub_bin}/docker"

  # Grafana is turned off for this run; the lock is shared, so it stays in it.
  run env REPO_ROOT="${temp_root}" PATH="${stub_bin}:${PATH}" PRELOAD_ENABLE_GRAFANA=false \
    "${SCRIPT}" --execute --pull-only --platform linux/arm64 --lock-file "${lock_file}" --refresh-lock --parallelism 1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"unable to resolve digest for dhi.io/private:1 (linux/arm64); keeping the locked one"* ]]
  [ "$(cut -f1 "${lock_file}" | sort | tr '\n' ' ')" = "dhi.io/private:1 grafana/grafana:1 registry.example/docker-desktop-only:1 registry.example/kind-only:1 registry.example/lima-only:1 registry.example/shared:1 " ]
  grep -Fqx "dhi.io/private:1	dhi.io/private@${old}" "${lock_file}"
  grep -Fqx "registry.example/lima-only:1	registry.example/lima-only@${new}" "${lock_file}"
}

@test "preload-images kind load uses pinned digest ref when explicit digest image ref lacks a local tag" {
  local stub_bin="${BATS_TEST_TMPDIR}/bin"
  local temp_root="${BATS_TEST_TMPDIR}/repo"
  local image_list="${BATS_TEST_TMPDIR}/images.txt"
  local lock_file="${BATS_TEST_TMPDIR}/preload.lock"
  local saved_ref_file="${BATS_TEST_TMPDIR}/saved-ref"
  local kind_load_called="${BATS_TEST_TMPDIR}/kind-load-called"
  local digest="sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  local image_ref="example.com/repo/app:v1@${digest}"
  local pinned_ref="example.com/repo/app@${digest}"
  mkdir -p "${stub_bin}" "${temp_root}/scripts/lib"
  ln -s "${REPO_ROOT}/scripts/lib/shell-cli.sh" "${temp_root}/scripts/lib/shell-cli.sh"
  ln -s "${REPO_ROOT}/scripts/lib/semver.sh" "${temp_root}/scripts/lib/semver.sh"

  for rel in \
    apps/subnetcalc/app/Dockerfile \
    apps/apim-simulator/app/Dockerfile \
    apps/sentiment/app/Dockerfile \
    apps/chatgpt-sim/app/Dockerfile \
    apps/langfuse-demos/app/Dockerfile \
    apps/idp-core/app/Dockerfile \
    apps/platform-mcp/app/Dockerfile; do
    mkdir -p "${temp_root}/$(dirname "${rel}")"
    : >"${temp_root}/${rel}"
  done

  cat >"${stub_bin}/kind" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "$*" in
  "version -q")
    printf 'v0.33.0\n'
    ;;
  "get clusters")
    printf 'kind-local\n'
    ;;
  "get nodes --name kind-local")
    printf 'kind-local-control-plane\n'
    ;;
  load\ image-archive\ --name\ kind-local\ *)
    : >"${KIND_LOAD_CALLED:?}"
    ;;
  *)
    printf 'unexpected kind command: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${stub_bin}/kind"

  cat >"${stub_bin}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

case "${1:-} ${2:-}" in
  "info -f")
    case "${3:-}" in
      "{{.OSType}}") printf 'linux\n' ;;
      "{{.Architecture}}") printf 'arm64\n' ;;
      *) printf 'unexpected docker info format: %s\n' "${3:-}" >&2; exit 2 ;;
    esac
    ;;
  "image inspect")
    case "${3:-}" in
      example.com/repo/app:v1@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)
        exit 1
        ;;
      example.com/repo/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)
        exit 0
        ;;
      *)
        printf 'unexpected docker image inspect ref: %s\n' "${3:-}" >&2
        exit 2
        ;;
    esac
    ;;
  "exec kind-local-control-plane")
    if [[ "${3:-}" == "ctr" && "${4:-}" == "--namespace=k8s.io" && "${5:-}" == "images" && "${6:-}" == "ls" && "${7:-}" == "-q" ]]; then
      exit 0
    fi
    printf 'unexpected docker exec command: %s\n' "$*" >&2
    exit 2
    ;;
  "save --platform")
    if [[ "${3:-}" != "linux/arm64" || "${4:-}" != "-o" ]]; then
      printf 'unexpected docker save platform command: %s\n' "$*" >&2
      exit 2
    fi
    printf '%s\n' "${6:-}" >"${DOCKER_SAVED_REF_FILE:?}"
    : >"${5:?}"
    ;;
  *)
    printf 'unexpected docker command: %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "${stub_bin}/docker"

  printf '%s\n' "${image_ref}" >"${image_list}"
  printf '%s\t%s\n' "${image_ref}" "${pinned_ref}" >"${lock_file}"

  run env REPO_ROOT="${temp_root}" PATH="${stub_bin}:${PATH}" DOCKER_SAVED_REF_FILE="${saved_ref_file}" KIND_LOAD_CALLED="${kind_load_called}" "${SCRIPT}" --execute --image-list "${image_list}" --cluster kind-local --platform linux/arm64 --lock-file "${lock_file}" --parallelism 1

  [ "${status}" -eq 0 ]
  [ "$(cat "${saved_ref_file}")" = "${pinned_ref}" ]
  [ -f "${kind_load_called}" ]
  [[ "${output}" == *"loaded  ${image_ref}"* ]]
  [[ "${output}" != *"skip    ${image_ref}"* ]]
  [[ "${output}" != *"unexpected"* ]]
}

@test "preload-images filters external-secrets image when disabled" {
  local image_list="${BATS_TEST_TMPDIR}/images.txt"
  cat >"${image_list}" <<'EOF'
ghcr.io/external-secrets/external-secrets:v2.7.0
busybox:latest
EOF

  run --separate-stderr env PRELOAD_ENABLE_EXTERNAL_SECRETS=false "${SCRIPT}" --execute --print-images --image-list "${image_list}"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"ghcr.io/external-secrets/external-secrets:v2.7.0"* ]]
  [[ "${output}" == *"busybox:latest"* ]]
}

@test "preload-images keeps external-secrets image when enabled" {
  local image_list="${BATS_TEST_TMPDIR}/images.txt"
  cat >"${image_list}" <<'EOF'
ghcr.io/external-secrets/external-secrets:v2.7.0
busybox:latest
EOF

  run --separate-stderr env PRELOAD_ENABLE_EXTERNAL_SECRETS=true "${SCRIPT}" --execute --print-images --image-list "${image_list}"

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ghcr.io/external-secrets/external-secrets:v2.7.0"* ]]
  [[ "${output}" == *"busybox:latest"* ]]
}

@test "preload-images filters argo-rollouts controller by progressive delivery toggle" {
  local image_list="${BATS_TEST_TMPDIR}/images.txt"

  cat >"${image_list}" <<'EOF'
quay.io/argoproj/argo-rollouts:v1.9.0
busybox:latest
EOF

  run --separate-stderr "${SCRIPT}" --execute --print-images --image-list "${image_list}" --tfvars "${REPO_ROOT}/kubernetes/kind/stages/100-cluster.tfvars"

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"quay.io/argoproj/argo-rollouts:v1.9.0"* ]]
  [[ "${output}" == *"busybox:latest"* ]]
}

# The toggle list is passed positionally, so a shifted or duplicated `local`
# binding silently makes one feature's toggle control another's images. These
# tests pin each of the late positional arguments to the images it actually owns.

preload_toggle_list() {
  local image_list="${BATS_TEST_TMPDIR}/toggle-images.txt"

  cat >"${image_list}" <<'EOF'
docker.io/langfuse/langfuse:3
quay.io/argoproj/argo-rollouts:v1.9.0
quay.io/cilium/hubble-relay:v1.20.1
quay.io/cilium/hubble-ui:v0.13.5
busybox:latest
EOF

  printf '%s' "${image_list}"
}

@test "preload-images argo-rollouts images follow progressive delivery, not external secrets" {
  local image_list
  image_list="$(preload_toggle_list)"

  PRELOAD_ENABLE_PROGRESSIVE_DELIVERY=true run --separate-stderr "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"quay.io/argoproj/argo-rollouts:v1.9.0"* ]]

  PRELOAD_ENABLE_PROGRESSIVE_DELIVERY=false PRELOAD_ENABLE_EXTERNAL_SECRETS=true run --separate-stderr "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"quay.io/argoproj/argo-rollouts:v1.9.0"* ]]
}

@test "preload-images drops hubble images when hubble is disabled and keeps them by default" {
  local image_list
  image_list="$(preload_toggle_list)"

  PRELOAD_ENABLE_HUBBLE=false run --separate-stderr "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"quay.io/cilium/hubble-relay:v1.20.1"* ]]
  [[ "${output}" != *"quay.io/cilium/hubble-ui:v0.13.5"* ]]
  [[ "${output}" == *"busybox:latest"* ]]

  # enable_hubble defaults to true in variables.tf, so an unset toggle must keep them.
  run --separate-stderr "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"quay.io/cilium/hubble-relay:v1.20.1"* ]]
}

# pull_app PULL [NAME=VALUE...]: preloads two locked images. "ok" can be pulled;
# "app" cannot when PULL is anything but ok: docker then prints PULL and fails,
# or hangs when PULL is "hang". The daemon has another image under app's tag.
pull_app() {
  local dir="${BATS_TEST_TMPDIR}/locked" pull="$1"
  shift
  mkdir -p "${dir}"
  cat >"${dir}/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"${DOCKER_LOG}"
case "$*" in
  "image inspect registry.example/app:1") ;;
  image\ inspect*) exit 1 ;;
  "pull registry.example/app@"*)
    [[ "${PULL}" != ok ]] || exit 0
    [[ "${PULL}" != hang ]] || exec sleep 30
    echo "${PULL}" >&2
    exit 1
    ;;
  pull\ *|tag\ *|info*) ;;
  *) echo "unexpected docker command: $*" >&2; exit 2 ;;
esac
EOF
  chmod +x "${dir}/docker"
  : >"${dir}/log"
  printf 'registry.example/app:1\nregistry.example/ok:1\n' >"${dir}/images.txt"
  [ -s "${dir}/lock" ] ||
    printf 'registry.example/app:1\tregistry.example/app@sha256:%064d\nregistry.example/ok:1\tregistry.example/ok@sha256:%064d\n' 1 2 >"${dir}/lock"
  env REPO_ROOT="$(bare_repo_root)" PULL="${pull}" DOCKER_LOG="${dir}/log" PATH="${dir}:${PATH}" "$@" "${SCRIPT}" --execute --pull-only --platform linux/arm64 \
    --image-list "${dir}/images.txt" --lock-file "${dir}/lock" --parallelism 1
}

@test "preload-images stops when a locked digest cannot be pulled, and says why and what to run" {
  local pull reason next
  while IFS='|' read -r pull reason next; do
    run pull_app "${pull}"
    [ "${status}" -eq 1 ] || { echo "${pull}: ${output}"; return 1; }
    [[ "${output}" == *"FAIL    registry.example/app:1: ${reason}"* ]] || { echo "wanted '${reason}': ${output}"; return 1; }
    [[ "${output}" == *"next: ${next}"* ]] || { echo "wanted '${next}': ${output}"; return 1; }
    [[ "${output}" == *"PRELOAD_ALLOW_MISSING=registry.example/app:1"* && "${output}" != *"Done"* ]]
  done <<EOF
unauthorized: authentication required|not signed in: registry.example refused the pull|docker login registry.example
pull access denied for app|not signed in: registry.example refused the pull|docker login registry.example
error from registry: 401 Unauthorized|not signed in: registry.example refused the pull|docker login registry.example
manifest unknown|digest mismatch: registry.example does not have sha256:|${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.sh --execute --pull-only --refresh-lock
failed to copy: unexpected digest sha256:0a401b|digest mismatch: registry.example sent something other than sha256:|docker pull registry.example/app@sha256:
dial tcp: lookup registry.example: no such host|network: dial tcp: lookup registry.example: no such host|docker pull registry.example/app@sha256:
layer a401b: connection reset by peer|network: layer a401b: connection reset by peer|docker pull registry.example/app@sha256:
EOF
}

@test "preload-images says a pull timed out, after how long, and how to allow longer" {
  run pull_app hang PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS=1
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"registry.example/app:1: timeout: the pull did not finish in 1 seconds"* ]]
  [[ "${output}" == *"next: PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS=3"* ]]

  local limit
  for limit in 10m 0 -5 1.5 abc; do
    run pull_app ok PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS="${limit}"
    [ "${status}" -eq 2 ] || { echo "${limit}: ${output}"; return 1; }
    [[ "${output}" == *"must be a whole number of seconds, not '${limit}'"* ]]
  done
}

@test "preload-images never pulls a tag, nor uses a cached one that is not locked" {
  run pull_app "manifest unknown"
  [ "${status}" -eq 1 ]
  run ! grep -E '^pull [^@]*$' "${BATS_TEST_TMPDIR}/locked/log"

  # Once it can be pulled, the tag is moved onto the locked digest.
  run pull_app ok
  [ "${status}" -eq 0 ]
  grep -Fxq "tag registry.example/app@sha256:$(printf '%064d' 1) registry.example/app:1" "${BATS_TEST_TMPDIR}/locked/log"

  # An image without a digest in the lock is an error, not a pull by tag.
  printf 'registry.example/app:1\t-\nregistry.example/ok:1\tregistry.example/ok@sha256:%064d\n' 2 >"${BATS_TEST_TMPDIR}/locked/lock"
  run pull_app ok
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"registry.example/app:1: not locked"*"--refresh-lock"* ]]
  run ! grep -E '^pull [^@]*$' "${BATS_TEST_TMPDIR}/locked/log"
}

@test "PRELOAD_ALLOW_MISSING goes without the named images only, and says so" {
  run pull_app "no such host" PRELOAD_ALLOW_MISSING=registry.example/app:1
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"WARN: PRELOAD_ALLOW_MISSING is set, so 1 image(s) were left out:"*"registry.example/app:1"*"missing=1"* ]]
  run ! grep -E 'app@.* registry.example/app:1|^pull [^@]*$' "${BATS_TEST_TMPDIR}/locked/log"

  # Permission for one image is not permission for another.
  run pull_app "no such host" PRELOAD_ALLOW_MISSING=registry.example/ok:1
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL    registry.example/app:1"* ]]

  run pull_app ok PRELOAD_ALLOW_MISSING=registry.example/ap:1
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"not in the list: registry.example/ap:1"* ]]
}

@test "images left out on purpose are not loaded into kind either" {
  local dir="${BATS_TEST_TMPDIR}/leave-out"
  mkdir -p "${dir}"
  cat >"${dir}/kind" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "version -q") echo v0.33.0 ;;
  "get clusters") echo kind-local ;;
  "get nodes --name kind-local") echo node-1 ;;
  load\ *) echo "$*" >>"${KIND_LOG}" ;;
esac
EOF
  printf '#!/usr/bin/env bash\n[[ "$*" != "image inspect app@"* ]]\n' >"${dir}/docker"
  chmod +x "${dir}/kind" "${dir}/docker"
  printf 'app:1\n' >"${dir}/images.txt"
  printf 'app:1\tapp@sha256:%064d\n' 1 >"${dir}/lock"
  : >"${dir}/kind.log"

  run env REPO_ROOT="$(bare_repo_root)" KIND_LOG="${dir}/kind.log" PRELOAD_ALLOW_MISSING=app:1 PATH="${dir}:${PATH}" "${SCRIPT}" --execute --cluster kind-local \
    --platform linux/arm64 --image-list "${dir}/images.txt" --lock-file "${dir}/lock" --parallelism 1
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"loaded=0 missing=1"* ]]
  [ ! -s "${dir}/kind.log" ]
}

@test "every listed preload image is an exact version locked to a digest" {
  local lock="${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.linux-arm64.lock" image row
  local listed="${BATS_TEST_TMPDIR}/listed"

  cat "${REPO_ROOT}"/kubernetes/*/preload-images.txt | sed -E '/^[[:space:]]*(#|$)/d' | sort -u >"${listed}"
  [ -s "${listed}" ]
  while IFS= read -r image; do
    row="$(awk -F '\t' -v image="${image}" '$1 == image {print $2}' "${lock}")"
    [[ "${row}" =~ @sha256:[0-9a-f]{64}$ ]] || { echo "not locked to one digest: ${image}"; return 1; }
    # dhi.io publishes its language bases by minor version, and postgres has no
    # third number. Anything else that moves would drift from its digest.
    case "${image}" in
      dhi.io/golang:*|dhi.io/static:*|docker.io/postgres:*) continue ;;
    esac
    [[ "${image##*:}" =~ [0-9]+\.[0-9]+\.[0-9]+ || "${image}" == *@sha256:* ]] || { echo "moving tag: ${image}"; return 1; }
  done <"${listed}"
}

@test "preload-images node pull fallback asks for the locked digest, not the tag" {
  local dir="${BATS_TEST_TMPDIR}/fallback" digest
  digest="sha256:$(printf '%064d' 1)"
  mkdir -p "${dir}"
  cat >"${dir}/kind" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "version -q") echo v0.33.0 ;;
  "get clusters") echo kind-local ;;
  "get nodes --name kind-local") echo node-1 ;;
  load\ *) echo "content digest sha256:$(printf '%064d' 2): not found" >&2; exit 1 ;;
esac
EOF
  cat >"${dir}/docker" <<'EOF'
#!/usr/bin/env bash
[[ "$1" != exec ]] || echo "$*" >>"${EXEC_LOG}"
if [[ "$1" == save ]]; then
  while [[ $# -gt 0 ]]; do [[ "$1" != -o ]] || : >"$2"; shift; done
fi
EOF
  chmod +x "${dir}/kind" "${dir}/docker"
  printf 'app:1\n' >"${dir}/images.txt"
  printf 'app:1\tapp@%s\n' "${digest}" >"${dir}/lock"

  run env REPO_ROOT="$(bare_repo_root)" EXEC_LOG="${dir}/exec.log" PATH="${dir}:${PATH}" "${SCRIPT}" --execute --cluster kind-local \
    --platform linux/arm64 --image-list "${dir}/images.txt" --lock-file "${dir}/lock" --parallelism 1

  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"loaded  app:1"* ]]
  grep -qF "images pull --platform linux/arm64 docker.io/library/app@${digest}" "${dir}/exec.log"
  # Pods name the tag, so the node needs that name for the digest it pulled.
  grep -qF "images tag --force docker.io/library/app@${digest} docker.io/library/app:1" "${dir}/exec.log"
  run grep -F "images pull --platform linux/arm64 docker.io/library/app:1" "${dir}/exec.log"
  [ "${status}" -ne 0 ]
}
