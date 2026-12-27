#!/usr/bin/env bash
# Fetch images by the digest the preload lock records, for every script that
# fetches one. A tag is only ever a name given to the digest that was fetched:
# nothing here pulls a tag, and an image that cannot be fetched stops its caller.
#
#   PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS  Longest wait for one pull (default 600)
#   PRELOAD_ALLOW_MISSING                Comma-separated images to go without
#
# shellcheck shell=bash

LOCKED_IMAGE_PRELOAD_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/preload-images.sh"

# terminate_pid_safe PID [GRACE_SECONDS]
terminate_pid_safe() {
  local pid="$1" grace="${2:-2}" waited=0

  kill "$pid" >/dev/null 2>&1 || true
  while kill -0 "$pid" >/dev/null 2>&1 && [[ "$waited" -lt "$grace" ]]; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" >/dev/null 2>&1; then
    kill -9 "$pid" >/dev/null 2>&1 || true
  fi
  wait "$pid" >/dev/null 2>&1 || true
}

# run_with_timeout SECONDS COMMAND...: the command's own status, or 124.
run_with_timeout() {
  local limit="$1" pid start
  shift
  "$@" &
  pid=$!
  start="${SECONDS}"
  while kill -0 "$pid" >/dev/null 2>&1; do
    if [[ $((SECONDS - start)) -ge "$limit" ]]; then
      terminate_pid_safe "$pid"
      return 124
    fi
    sleep 0.1
  done
  wait "$pid"
}

docker_image_exists() {
  local limit="${PRELOAD_DOCKER_INSPECT_TIMEOUT_SECONDS:-15}" rc=0
  run_with_timeout "$limit" docker image inspect "$1" >/dev/null 2>&1 || rc=$?
  [[ "$rc" -ne 124 ]] || echo "WARN: docker image inspect timed out for $1 after ${limit}s" >&2
  return "$rc"
}

# locked_image_ref IMAGE LOCK_FILE: the repo@sha256:... the lock gives IMAGE, or
# nothing when it gives none.
locked_image_ref() {
  [[ -f "$2" ]] || return 0
  awk -F '\t' -v image="$1" '$1 == image && $2 ~ /@sha256:/ { print $2; exit }' "$2"
}

# A problem is two fields: what is wrong, and the command to run next.
locked_image_problem() {
  printf '%s\t%s\n' "$1" "$2"
}

locked_image_refresh_command() {
  printf '%s --execute --pull-only --refresh-lock' "${LOCKED_IMAGE_PRELOAD_SCRIPT}"
}

# locked_image_pull_problem REF STATUS OUTPUT: why "docker pull REF" failed.
locked_image_pull_problem() {
  local ref="$1" output="$3" host="${1%%/*}"
  local limit="${PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS:-600}"
  [[ "$host" == *.* || "$host" == *:* ]] || host="docker.io"

  if [[ "$2" -eq 124 ]]; then
    locked_image_problem "timeout: the pull did not finish in ${limit} seconds" \
      "PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS=$((limit * 3)), and run the same command again"
  elif grep -Eiq 'digest mismatch|unexpected digest|(digest|size).*(verif|does not match)|failed.*verif' <<<"$output"; then
    locked_image_problem "digest mismatch: ${host} sent something other than ${ref##*@}" "docker pull ${ref}"
  elif grep -Eiq 'unauthorized|authentication required|no basic auth|access denied|denied:|forbidden|(^|[^0-9a-f])40[13]([^0-9a-f]|$)' <<<"$output"; then
    locked_image_problem "not signed in: ${host} refused the pull" "docker login ${host}"
  elif grep -Eiq 'manifest unknown|not found|(^|[^0-9a-f])404([^0-9a-f]|$)' <<<"$output"; then
    locked_image_problem "digest mismatch: ${host} does not have ${ref##*@}" \
      "$(locked_image_refresh_command), then read the diff of the lock"
  else
    locked_image_problem "network: $(tr '\n\t' '  ' <<<"${output:-docker pull gave no reason}" | sed -E 's/ +/ /g; s/^ //; s/ $//')" \
      "docker pull ${ref}"
  fi
}

pull_locked_ref() {
  local ref="$1" output rc=0
  output="$(run_with_timeout "${PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS:-600}" docker pull "$ref" 2>&1)" || rc=$?
  [[ "$rc" -ne 0 ]] || return 0
  locked_image_pull_problem "$ref" "$rc" "$output"
  return 1
}

# ensure_locked_image IMAGE LOCKED_REF: have the locked digest locally, under the
# name IMAGE. Prints the problem and fails when that cannot be done.
ensure_locked_image() {
  local image="$1" ref="$2"

  if [[ -z "$ref" ]]; then
    locked_image_problem "not locked: the lock file has no digest for it" "$(locked_image_refresh_command)"
    return 1
  fi
  docker_image_exists "$ref" || pull_locked_ref "$ref" || return 1
  # A name that carries its own digest cannot be given to an image.
  [[ "$image" != *@sha256:* ]] || return 0
  docker tag "$ref" "$image" && return 0
  locked_image_problem "docker could not name it" "docker tag ${ref} ${image}"
  return 1
}

# locked_image_may_be_missing IMAGE: the operator named it in PRELOAD_ALLOW_MISSING.
locked_image_may_be_missing() {
  local allowed="${PRELOAD_ALLOW_MISSING:-}"
  [[ ",${allowed//[[:space:]]/}," == *",$1,"* ]]
}

# locked_image_check_settings IMAGES: the time limit is a number, and every name
# in PRELOAD_ALLOW_MISSING is a line of IMAGES, so a misspelt one cannot pass for
# permission.
locked_image_check_settings() {
  local allowed="${PRELOAD_ALLOW_MISSING:-}" name unknown=""
  if [[ ! "${PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS:-600}" =~ ^[1-9][0-9]*$ ]]; then
    echo "PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS must be a whole number of seconds, not '${PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS}'" >&2
    return 1
  fi
  while IFS= read -r name; do
    [[ -z "$name" ]] || grep -Fxq -- "$name" <<<"$1" || unknown="${unknown} ${name}"
  done <<<"$(tr ',' '\n' <<<"${allowed//[[:space:]]/}")"
  [[ -n "$unknown" ]] || return 0
  echo "PRELOAD_ALLOW_MISSING names images that are not in the list:${unknown}" >&2
  return 1
}

# locked_image_report_failure IMAGE PROBLEM
locked_image_report_failure() {
  printf '  FAIL    %s: %s\n          next: %s\n' "$1" "${2%%$'\t'*}" "${2#*$'\t'}"
}

# locked_image_stop LOCK_FILE IMAGE...: the closing message for images that
# could not be fetched. The caller exits.
locked_image_stop() {
  local lock_file="$1" names
  shift
  names="$(IFS=,; printf '%s' "$*")"
  cat >&2 <<MESSAGE
ERROR: $# image(s) could not be fetched at the digest in ${lock_file}
No tag was used in their place. Each FAIL line above gives the reason and what to run next.
To go without them on purpose, for example offline, name them:
  PRELOAD_ALLOW_MISSING=${names}
MESSAGE
}

# locked_image_left_out IMAGE...: say loudly what PRELOAD_ALLOW_MISSING did.
locked_image_left_out() {
  [[ $# -gt 0 ]] || return 0
  echo "WARN: PRELOAD_ALLOW_MISSING is set, so $# image(s) were left out:" >&2
  printf 'WARN:   %s\n' "$@" >&2
  echo "WARN: a pod that needs one asks the registry for it by tag, outside the lock." >&2
}
