#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=scripts/lib/timeout.sh
source "${REPO_ROOT}/scripts/lib/timeout.sh"

DOCKER_READ_TIMEOUT="${DOCKER_READ_TIMEOUT:-5}"
DOCKER_DF_TIMEOUT="${DOCKER_DF_TIMEOUT:-10}"

INCLUDE_BUILDER_CACHE=1
INCLUDE_DANGLING_IMAGES=1
INCLUDE_STOPPED_CONTAINERS=1
INCLUDE_UNUSED_IMAGES=1
BUILDER_CACHE_UNTIL="${BUILDER_CACHE_UNTIL:-24h}"
KIND_CONTAINER_PREFIX="${KIND_CONTAINER_PREFIX:-kind-local-}"
CACHE_CONTAINER_NAME="${CACHE_CONTAINER_NAME:-platform-local-image-cache}"
PROTECTED_IMAGE_REF_REGEX="${PROTECTED_IMAGE_REF_REGEX:-^(kindest/node:|registry:|127[.]0[.]0[.]1:5002/platform/|host[.]docker[.]internal:5002/platform/)}"

usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute] [options]

Run a conservative Docker cleanup that preserves the current kind cluster shape.

By default this prunes Docker build cache unused for at least 24 hours, dangling
images, unused non-protected tagged images, and stopped containers except kind
node containers and the local platform image-cache registry. It does not run
docker system prune -a and never prunes volumes.

Options:
  --skip-builder-cache       Do not run docker builder prune.
  --skip-dangling-images     Do not run docker image prune -f.
  --skip-unused-images       Do not remove unused tagged images.
  --skip-stopped-containers  Do not remove stopped non-kind containers.
  --builder-cache-until AGE  Prune builder cache unused since AGE (default: 24h).
$(shell_cli_standard_options)
EOF
}

fail() {
  echo "docker-safe-clean: $*" >&2
  exit 1
}

# Bounded for the same reason as the reads below: this is the first thing the
# preview calls, so an unbounded `docker info` against a wedged daemon stalls
# the lint probe before a single line of the plan is printed.
docker_ready() {
  command -v docker >/dev/null 2>&1 &&
    run_with_timeout "${DOCKER_READ_TIMEOUT}" docker info >/dev/null 2>&1
}

require_docker() {
  command -v docker >/dev/null 2>&1 || fail "docker not found in PATH"
  docker info >/dev/null 2>&1 || fail "docker daemon is not reachable"
}

# Every read below runs on the no-args preview path, which scripts/audit-shell-
# scripts.sh probes on each `make lint` -- so an unbounded read here stalls the
# lint gate, and the pre-push hook behind it, until someone notices. A busy
# daemon makes that routine rather than exotic: `docker system df` walks every
# image, volume and build cache entry, and has been measured here at over 45s
# while `docker images` took 17s.
#
# So reads are bounded and the plan degrades to a named gap. Only reads: the
# prune and rm calls on the --execute path stay unbounded, because killing a
# cleanup halfway is worse than waiting for it.
# print_docker_df already degrades when the daemon is slow. This did not, so a
# read that ran past its timeout returned 124 and took the whole script with it
# under set -e. On a busy daemon that turned a preview into a hard failure, and
# because the shell audit runs every entrypoint bare, it failed lint too.
docker_read() {
  local rc=0

  run_with_timeout "${DOCKER_READ_TIMEOUT}" docker "$@" || rc=$?
  if [[ "${rc}" -eq 124 && "${STRICT_READS:-0}" -eq 1 ]]; then
    echo "  docker $1 timed out after ${DOCKER_READ_TIMEOUT}s" >&2
    return 124
  fi
  if [[ "${rc}" -eq 124 ]]; then
    echo "  docker $1 timed out after ${DOCKER_READ_TIMEOUT}s; plan may be incomplete" >&2
    return 0
  fi

  return "${rc}"
}

print_docker_df() {
  local rc=0
  echo "Docker disk usage:"
  run_with_timeout "${DOCKER_DF_TIMEOUT}" docker system df 2>/dev/null || rc=$?
  if [[ "${rc}" -eq 124 ]]; then
    echo "  docker system df timed out after ${DOCKER_DF_TIMEOUT}s"
  elif [[ "${rc}" -ne 0 ]]; then
    echo "  docker system df unavailable"
  fi
}

print_preserved_containers() {
  echo "Preserved containers:"
  docker_read ps -a \
    --filter "name=^/${KIND_CONTAINER_PREFIX}" \
    --filter "name=^/${CACHE_CONTAINER_NAME}$" \
    --format '  {{.Names}}	{{.Image}}	{{.Status}}' |
    sed '/^$/d' || true
}

stopped_container_ids_to_remove() {
  docker_read ps -a \
    --filter "status=created" \
    --filter "status=exited" \
    --filter "status=dead" \
    --format '{{.ID}}	{{.Names}}' |
    awk -v kind_prefix="${KIND_CONTAINER_PREFIX}" -v cache_name="${CACHE_CONTAINER_NAME}" '
      $2 == cache_name { next }
      index($2, kind_prefix) == 1 { next }
      { print $1 }
    '
}

# used_image_id REF: the ID behind the image of a container. A reference that no
# longer resolves is no image to protect. Every other failure, and an answer
# without an ID, means that what is in use is not known.
used_image_id() {
  local image_ref="$1" id="" rc=0 error_file=""

  error_file="$(mktemp "${TMPDIR:-/tmp}/docker-safe-clean-inspect.XXXXXX")"
  id="$(docker_read image inspect --format '{{.Id}}' "${image_ref}" 2>"${error_file}")" || rc=$?
  if [[ "${rc}" -ne 0 ]] && grep -qi 'no such image' "${error_file}"; then
    rm -f "${error_file}"
    return 0
  fi
  rm -f "${error_file}"
  if [[ "${rc}" -ne 0 || -z "${id}" ]]; then
    echo "  docker image inspect did not say which image ${image_ref} is" >&2
    [[ "${STRICT_READS:-0}" -eq 1 ]] && return 1
    return 0
  fi
  printf '%s\n' "${id}"
}

used_image_ids() {
  local image_ref=""

  docker_read ps -a --format '{{.Image}}' |
    while IFS= read -r image_ref; do
      [[ -z "${image_ref}" ]] && continue
      used_image_id "${image_ref}" || exit 1
    done |
    sed 's/^sha256://' |
    LC_ALL=C sort -u
}

protected_image_ids() {
  docker_read image ls --format '{{.ID}}	{{.Repository}}:{{.Tag}}' |
    awk -F '\t' -v protected_regex="${PROTECTED_IMAGE_REF_REGEX}" '
      $2 ~ protected_regex { print $1 }
    ' |
    LC_ALL=C sort -u
}

unused_image_rows() {
  local used_file=""
  local protected_file=""

  used_file="$(mktemp "${TMPDIR:-/tmp}/docker-safe-clean-used.XXXXXX")"
  protected_file="$(mktemp "${TMPDIR:-/tmp}/docker-safe-clean-protected.XXXXXX")"
  trap 'rm -f "${used_file}" "${protected_file}"' RETURN

  used_image_ids >"${used_file}" || return 1
  protected_image_ids >"${protected_file}" || return 1

  docker_read image ls --format '{{.ID}}	{{.Repository}}:{{.Tag}}	{{.Size}}' |
    awk -F '\t' -v used_file="${used_file}" -v protected_file="${protected_file}" '
      # `docker image inspect` returns the full sha256 ID, while
      # `docker image ls` truncates IDs to 12 characters by default. Keep the
      # comparison in the same short-ID form Docker displays in its table.
      function image_id_key(id) {
        sub(/^sha256:/, "", id)
        return substr(id, 1, 12)
      }
      BEGIN {
        while ((getline line < used_file) > 0) {
          if (line != "") used_map[image_id_key(line)] = 1
        }
        close(used_file)
        while ((getline line < protected_file) > 0) {
          if (line != "") protected_map[image_id_key(line)] = 1
        }
        close(protected_file)
      }
      $2 ~ /:<none>$/ { next }
      used_map[image_id_key($1)] { next }
      protected_map[image_id_key($1)] { next }
      seen[$1] { next }
      {
        seen[$1] = 1
        print $0
      }
    '
}

unused_image_ids_to_remove() {
  unused_image_rows | awk -F '\t' '{ print $1 }'
}

print_stopped_container_plan() {
  local rows=""

  rows="$(
    docker_read ps -a \
      --filter "status=created" \
      --filter "status=exited" \
      --filter "status=dead" \
      --format '{{.Names}}	{{.Image}}	{{.Status}}' |
      awk -v kind_prefix="${KIND_CONTAINER_PREFIX}" -v cache_name="${CACHE_CONTAINER_NAME}" '
        $1 == cache_name { next }
        index($1, kind_prefix) == 1 { next }
        { print "  " $0 }
      '
  )"

  echo "Stopped non-kind containers to remove:"
  if [[ -n "${rows}" ]]; then
    printf '%s\n' "${rows}"
  else
    echo "  none"
  fi
}

print_unused_image_plan() {
  local rows=""
  local total_count=0

  rows="$(unused_image_rows)"
  total_count="$(printf '%s\n' "${rows}" | sed '/^$/d' | wc -l | tr -d ' ')"

  echo "Unused non-protected tagged images to remove:"
  if [[ "${total_count}" -eq 0 ]]; then
    echo "  none"
    return 0
  fi

  printf '%s\n' "${rows}" |
    sed -n '1,25p' |
    awk -F '\t' '{ printf "  %s\t%s\t%s\n", $1, $2, $3 }'
  if [[ "${total_count}" -gt 25 ]]; then
    printf '  ... %s more\n' "$((total_count - 25))"
  fi
}

print_plan() {
  if docker_ready; then
    print_docker_df
    echo ""
    print_preserved_containers
    echo ""
    print_stopped_container_plan
    echo ""
    if [[ "${INCLUDE_UNUSED_IMAGES}" -eq 1 ]]; then
      print_unused_image_plan
      echo ""
    fi
  fi

  echo "Cleanup actions:"
  if [[ "${INCLUDE_BUILDER_CACHE}" -eq 1 ]]; then
    echo "  docker builder prune -f --filter until=${BUILDER_CACHE_UNTIL}"
  fi
  if [[ "${INCLUDE_DANGLING_IMAGES}" -eq 1 ]]; then
    echo "  docker image prune -f"
  fi
  if [[ "${INCLUDE_UNUSED_IMAGES}" -eq 1 ]]; then
    echo "  docker rmi -f <unused non-protected tagged images>"
  fi
  if [[ "${INCLUDE_STOPPED_CONTAINERS}" -eq 1 ]]; then
    echo "  docker rm <stopped non-kind containers>"
  fi
  echo "  skipped: docker system prune -a"
  echo "  skipped: docker volume prune"
}

preview() {
  shell_cli_print_dry_run_summary "would run conservative Docker cleanup"
  if ! docker_ready; then
    echo "docker daemon not reachable; cleanup plan cannot inspect local state"
    return 0
  fi
  print_plan
}

run_execute() {
  local ids=()
  local image_ids=()
  local unused="" stopped=""

  require_docker
  print_plan
  echo ""

  if [[ "${INCLUDE_BUILDER_CACHE}" -eq 1 ]]; then
    docker builder prune -f --filter "until=${BUILDER_CACHE_UNTIL}"
  fi

  if [[ "${INCLUDE_DANGLING_IMAGES}" -eq 1 ]]; then
    docker image prune -f
  fi

  # What is removed follows from what is in use, so an incomplete answer about
  # that stops the cleanup; it does not make everything look unused.
  STRICT_READS=1

  if [[ "${INCLUDE_UNUSED_IMAGES}" -eq 1 ]]; then
    unused="$(unused_image_ids_to_remove)" ||
      fail "could not read which images are in use; no tagged image or container was removed. DOCKER_READ_TIMEOUT=60 waits longer"
    while IFS= read -r id; do
      [[ -n "${id}" ]] && image_ids+=("${id}")
    done <<<"${unused}"

    if [[ "${#image_ids[@]}" -gt 0 ]]; then
      docker rmi -f "${image_ids[@]}"
    else
      echo "No unused non-protected tagged images to remove."
    fi
  fi

  if [[ "${INCLUDE_STOPPED_CONTAINERS}" -eq 1 ]]; then
    stopped="$(stopped_container_ids_to_remove)" ||
      fail "could not read which containers are stopped; no container was removed"
    while IFS= read -r id; do
      [[ -n "${id}" ]] && ids+=("${id}")
    done <<<"${stopped}"

    if [[ "${#ids[@]}" -gt 0 ]]; then
      docker rm "${ids[@]}"
    else
      echo "No stopped non-kind containers to remove."
    fi
  fi

  echo ""
  print_docker_df
}

shell_cli_init_standard_flags
while [[ $# -gt 0 ]]; do
  if shell_cli_handle_standard_flag usage "$1"; then
    shift
    continue
  fi

  case "$1" in
    --skip-builder-cache)
      INCLUDE_BUILDER_CACHE=0
      shift
      ;;
    --skip-dangling-images)
      INCLUDE_DANGLING_IMAGES=0
      shift
      ;;
    --skip-unused-images)
      INCLUDE_UNUSED_IMAGES=0
      shift
      ;;
    --skip-stopped-containers)
      INCLUDE_STOPPED_CONTAINERS=0
      shift
      ;;
    --builder-cache-until)
      if [[ $# -lt 2 ]]; then
        shell_cli_missing_value "$(basename "$0")" "$1"
        exit 1
      fi
      BUILDER_CACHE_UNTIL="$2"
      shift 2
      ;;
    *)
      shell_cli_unknown_flag "$(basename "$0")" "$1"
      exit 1
      ;;
  esac
done

shell_cli_maybe_execute_or_preview usage preview
run_execute
