#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=kubernetes/scripts/docker-local-registry-lib.sh
source "${REPO_ROOT}/kubernetes/scripts/docker-local-registry-lib.sh"
# shellcheck source=terraform/kubernetes/scripts/locked-images.sh
source "${REPO_ROOT}/terraform/kubernetes/scripts/locked-images.sh"

VARIANT_LABEL="${VARIANT_LABEL:-Kubernetes variant}"
IMAGE_LIST_FILE="${IMAGE_LIST_FILE:-}"
CACHE_PUSH_HOST="${CACHE_PUSH_HOST:-127.0.0.1:5002}"
OPTIONAL="${OPTIONAL:-0}"
PRELOAD_IMAGES_SCRIPT="${PRELOAD_IMAGES_SCRIPT:-${REPO_ROOT}/terraform/kubernetes/scripts/preload-images.sh}"

warn() { echo "WARN $*" >&2; }

usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute]

Mirrors the ${VARIANT_LABEL} preload images that the configuration uses into the
local Docker registry cache.

Every image is pulled by the digest in the preload lock. The run fails when one
cannot be pulled or copied, once it has tried them all.

Environment:
  IMAGE_LIST_FILE                      The preload image list. Required.
  PRELOAD_TFVARS_FILES                 The tfvars files of the configuration, one
                                       per line; a later file wins.
  OPTIONAL=1                           Succeed when there is no cache to fill.
  PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS  Longest wait for one pull (default 600)
  PRELOAD_ALLOW_MISSING                Comma-separated images to go without

$(shell_cli_standard_options)
EOF
}

skip_or_fail() {
  if [ "${OPTIONAL}" = "1" ]; then
    warn "$1"
    exit 0
  fi

  echo "sync-local-image-cache: $1" >&2
  exit 1
}

shell_cli_handle_standard_no_args usage "would sync ${VARIANT_LABEL} preload images from ${IMAGE_LIST_FILE:-<unset>} into ${CACHE_PUSH_HOST}" "$@"

[ -n "${IMAGE_LIST_FILE}" ] || skip_or_fail "IMAGE_LIST_FILE is required"
command -v curl >/dev/null 2>&1 || skip_or_fail "curl not found"
registry_require_tools

[ -f "${IMAGE_LIST_FILE}" ] || skip_or_fail "image list not found: ${IMAGE_LIST_FILE}"
[ -f "${PRELOAD_IMAGES_SCRIPT}" ] || skip_or_fail "preload helper not found: ${PRELOAD_IMAGES_SCRIPT}"
http_fetch -fsS "http://${CACHE_PUSH_HOST}/v2/" >/dev/null 2>&1 || skip_or_fail "local cache not reachable at http://${CACHE_PUSH_HOST}/v2/"

# Run pulls and pushes under a scratch Docker config so no credential helper is
# invoked for the insecure localhost cache registry, which can hang or prompt.
#
# The scratch config must still carry the caller's registry credentials: this
# mirrors authenticated registries such as dhi.io, and an empty config makes
# every pull anonymous. dhi.io answers anonymous requests with 401, and Docker
# Hub applies anonymous rate limits, so a credential-free config silently
# degraded most of the image list to "could not pull".
if [ -z "${DOCKER_CONFIG:-}" ]; then
  docker_config_dir="$(mktemp -d "${TMPDIR:-/tmp}/docker-config.XXXXXX")"
  trap 'rm -rf "${docker_config_dir}"' EXIT
  mkdir -p "${docker_config_dir}"
  source_docker_dir="${HOME}/.docker"
  source_docker_config="${source_docker_dir}/config.json"
  if [ -f "${source_docker_config}" ] && command -v jq >/dev/null 2>&1; then
    # Keep auths and helper bindings, minus any binding for the cache host.
    jq --arg cache "${CACHE_PUSH_HOST}" '
      {auths: (.auths // {})}
      + (if .credsStore then {credsStore: .credsStore} else {} end)
      + (if .credHelpers then {credHelpers: (.credHelpers | del(.[$cache]))} else {} end)
    ' "${source_docker_config}" >"${docker_config_dir}/config.json" 2>/dev/null ||
      printf '{}\n' >"${docker_config_dir}/config.json"
  else
    printf '{}\n' >"${docker_config_dir}/config.json"
  fi
  # Docker discovers CLI plugins relative to DOCKER_CONFIG. Keep the caller's
  # buildx plugin visible in the scratch config or the registry-to-registry
  # fallback degrades to an opaque "unknown flag" Docker error.
  if [ -d "${source_docker_dir}/cli-plugins" ]; then
    ln -s "${source_docker_dir}/cli-plugins" "${docker_config_dir}/cli-plugins"
  fi
  export DOCKER_CONFIG="${docker_config_dir}"
fi

one_line() {
  tr '\n\t' '  ' | sed -E 's/ +/ /g; s/^ //; s/ $//'
}

# copy_to_cache LOCKED_REF CACHE_REF: prints the problem when neither way works.
copy_to_cache() {
  local ref="$1" cache_ref="$2" push_error imagetools_error

  push_error="$(docker tag "${ref}" "${cache_ref}" 2>&1 && docker push "${cache_ref}" 2>&1)" && return 0
  # With the containerd image store a multi-arch reference stays an index
  # locally, and pushing a tag that points at one fails with "does not provide
  # any platform". Copy registry-to-registry instead, which handles indexes.
  # --prefer-index=false preserves the source descriptor instead of wrapping it
  # in a fresh index, which registry:2 does not accept for every image.
  imagetools_error="$(docker buildx imagetools create --prefer-index=false --tag "${cache_ref}" "${ref}" 2>&1)" && return 0

  # Name both errors: one alone hides whether the local store or the
  # registry-to-registry copy is at fault.
  locked_image_problem "not copied into the cache. docker push: $(one_line <<<"${push_error:-no diagnostic}"). imagetools: $(one_line <<<"${imagetools_error:-no diagnostic}")" \
    "docker push ${cache_ref}"
  return 1
}

# mirror_image IMAGE LOCKED_REF: put the locked digest in the cache under
# IMAGE's own name and tag, which is where the nodes look for it.
mirror_image() {
  local image="$1" ref="$2" repo tag cache_ref problem

  IFS=$'\t' read -r repo tag < <(registry_cache_repo_and_tag "${image}")
  cache_ref="${CACHE_PUSH_HOST}/${repo}:${tag}"
  if [[ -n "${ref}" && "$(registry_tag_digest "${CACHE_PUSH_HOST}" "${repo}" "${tag}")" == "${ref##*@}" ]]; then
    echo "OK   cached ${cache_ref}"
    return 0
  fi
  if locked_image_may_be_missing "${image}" && { [[ -z "${ref}" ]] || ! docker_image_exists "${ref}"; }; then
    left_out+=("${image}")
    return 0
  fi

  echo "SYNC ${image} -> ${cache_ref}"
  problem="$(ensure_locked_image "${image}" "${ref}")" && problem="$(copy_to_cache "${ref}" "${cache_ref}")" && return 0
  locked_image_report_failure "${image}" "${problem}" >&2
  failed+=("${image}")
}

preload_args=(--execute --print-locked --image-list "${IMAGE_LIST_FILE}")
while IFS= read -r tfvars_file; do
  [[ -z "${tfvars_file}" ]] || preload_args+=(--tfvars "${tfvars_file}")
done <<<"${PRELOAD_TFVARS_FILES:-}"
locked_images="$("${PRELOAD_IMAGES_SCRIPT}" "${preload_args[@]}")"

failed=()
left_out=()
while IFS=$'\t' read -r image ref; do
  [[ -n "${image}" ]] || continue
  mirror_image "${image}" "${ref}" </dev/null
done <<<"${locked_images}"

locked_image_left_out ${left_out[@]+"${left_out[@]}"}
if [[ "${#failed[@]}" -gt 0 ]]; then
  locked_image_stop "the preload lock" "${failed[@]}"
  exit 1
fi
