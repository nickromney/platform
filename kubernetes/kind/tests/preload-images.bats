#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.sh"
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

  run env PATH="${stub_bin}:${PATH}" "${SCRIPT}" --execute --image-list "${image_list}" --cluster kind-local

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
  "image inspect busybox:latest")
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
  printf 'busybox:latest\t-\n' >"${lock_file}"

  run env PATH="${stub_bin}:${PATH}" "${SCRIPT}" --execute --image-list "${image_list}" --cluster kind-local --platform linux/amd64 --lock-file "${lock_file}" --parallelism 1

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
  "image inspect busybox:latest")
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
  printf 'busybox:latest\t-\n' >"${lock_file}"

  run env PATH="${stub_bin}:${PATH}" "${SCRIPT}" --execute --pull-only --image-list "${image_list}" --cluster kind-local --platform linux/amd64 --lock-file "${lock_file}" --parallelism 1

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

  run env PRELOAD_ENABLE_EXTERNAL_SECRETS=false "${SCRIPT}" --execute --print-images --image-list "${image_list}"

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

  run env PRELOAD_ENABLE_EXTERNAL_SECRETS=true "${SCRIPT}" --execute --print-images --image-list "${image_list}"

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

  run "${SCRIPT}" --execute --print-images --image-list "${image_list}" --tfvars "${REPO_ROOT}/kubernetes/kind/stages/100-cluster.tfvars"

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

  PRELOAD_ENABLE_PROGRESSIVE_DELIVERY=true run "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"quay.io/argoproj/argo-rollouts:v1.9.0"* ]]

  PRELOAD_ENABLE_PROGRESSIVE_DELIVERY=false PRELOAD_ENABLE_EXTERNAL_SECRETS=true run "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"quay.io/argoproj/argo-rollouts:v1.9.0"* ]]
}

@test "preload-images drops hubble images when hubble is disabled and keeps them by default" {
  local image_list
  image_list="$(preload_toggle_list)"

  PRELOAD_ENABLE_HUBBLE=false run "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"quay.io/cilium/hubble-relay:v1.20.1"* ]]
  [[ "${output}" != *"quay.io/cilium/hubble-ui:v0.13.5"* ]]
  [[ "${output}" == *"busybox:latest"* ]]

  # enable_hubble defaults to true in variables.tf, so an unset toggle must keep them.
  run "${SCRIPT}" --execute --print-images --image-list "${image_list}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"quay.io/cilium/hubble-relay:v1.20.1"* ]]
}

# pull_locked CACHED: preloads one locked and one unlocked image. Docker cannot
# pull the locked digest; CACHED=yes gives the daemon another image by that tag.
pull_locked() {
  local dir="${BATS_TEST_TMPDIR}/locked"
  mkdir -p "${dir}"
  cat >"${dir}/docker" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "image inspect registry.example/app:1"*) [ "${CACHED}" = yes ] ;;
  image\ inspect*) exit 1 ;;
  "pull registry.example/app@"*) echo "manifest unknown" >&2; exit 1 ;;
  pull\ *|info*) ;;
  *) echo "unexpected docker command: $*" >&2; exit 2 ;;
esac
EOF
  chmod +x "${dir}/docker"
  printf 'registry.example/app:1\nregistry.example/loose:1\n' >"${dir}/images.txt"
  printf 'registry.example/app:1\tregistry.example/app@sha256:%064d\nregistry.example/loose:1\t-\n' 1 >"${dir}/lock"
  CACHED="$1" PATH="${dir}:${PATH}" "${SCRIPT}" --execute --pull-only --platform linux/arm64 \
    --image-list "${dir}/images.txt" --lock-file "${dir}/lock" --parallelism 1
}

@test "preload-images stops when a locked digest cannot be pulled" {
  run pull_locked no

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"could not pull the locked digest of registry.example/app:1"* ]]
  [[ "${output}" == *"docker login dhi.io"* ]]
  [[ "${output}" == *"--refresh-lock"* ]]
  [[ "${output}" != *"Done"* ]]
}

@test "preload-images does not accept a cached tag in place of its locked digest" {
  run pull_locked yes

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"cached registry.example/app:1 is not the locked digest"* ]]
  [[ "${output}" != *"Done"* ]]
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
      dhi.io/golang:*|dhi.io/python:*|dhi.io/static:*|docker.io/postgres:*) continue ;;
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

  run env EXEC_LOG="${dir}/exec.log" PATH="${dir}:${PATH}" "${SCRIPT}" --execute --cluster kind-local \
    --platform linux/arm64 --image-list "${dir}/images.txt" --lock-file "${dir}/lock" --parallelism 1

  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"loaded  app:1"* ]]
  grep -qF "images pull --platform linux/arm64 docker.io/library/app@${digest}" "${dir}/exec.log"
  # Pods name the tag, so the node needs that name for the digest it pulled.
  grep -qF "images tag --force docker.io/library/app@${digest} docker.io/library/app:1" "${dir}/exec.log"
  run grep -F "images pull --platform linux/arm64 docker.io/library/app:1" "${dir}/exec.log"
  [ "${status}" -ne 0 ]
}
