#!/usr/bin/env bash
# Pre-pull container images to the local Docker daemon and load them into a kind cluster.
# --help lists the options and variables.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../../.." && pwd)}"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/semver.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/operator-facts.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/tf-defaults.sh"
# shellcheck source=terraform/kubernetes/scripts/locked-images.sh
source "${SCRIPT_DIR}/locked-images.sh"

usage() {
  cat <<'EOF'
Pre-pull container images to the local Docker daemon and load them into a kind cluster.

Usage:
  preload-images.sh [OPTIONS]

Options:
  --pull-only       Pull images into Docker cache only (no kind cluster required)
  --print-images    Print the images the configuration uses and exit
  --print-locked    As --print-images, with the locked digest of each after a tab
  --discover        Dump all images from the running cluster (excludes localhost:30090/*)
  --image-list FILE Path to image list file (default: kubernetes/kind/preload-images.txt)
  --tfvars FILE     Leave out images this configuration does not use. Repeat it
                    for each file; a later file wins. Without it the whole list
                    is used.
  --cluster NAME    Kind cluster name (default: kind-local)
  --platform PLAT   Target platform for pulls (default: auto)
  --lock-file FILE  Digest lock file (default: scripts/preload-images.<platform>.lock)
  --refresh-lock    Refresh the lock file from registries
  --parallelism N   Number of parallel docker pulls (default: 4)

Every image is pulled by the digest in the lock file. One that cannot be stops
the run before anything is loaded.

Environment:
  PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS  Longest wait for one pull (default 600)
  PRELOAD_ALLOW_MISSING                Comma-separated images to go without, for
                                       example offline. The run names them at the
                                       end and succeeds if nothing else is missing.
  PRELOAD_<VARIABLE>                   A Terraform variable that decides which
                                       images are used, for example
                                       PRELOAD_ENABLE_GRAFANA=false. It comes
                                       before --tfvars.
EOF
  printf '\n%s\n' "$(shell_cli_standard_options)"
}

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

require_cmd() {
  have_cmd "$1" || {
    echo "$1 not found in PATH" >&2
    exit 1
  }
}

IMAGE_LIST="${REPO_ROOT}/kubernetes/kind/preload-images.txt"
CLUSTER_NAME="kind-local"
USER_PLATFORM=""
TFVARS_FILES=()
IMAGE_RULES_FILE="${SCRIPT_DIR}/../preload-image-rules.json"
LOCK_FILE=""
REFRESH_LOCK=0
PARALLELISM=4
MODE="default"
KIND_LOAD_MIN_VERSION="v0.33.0"
WORKFLOW_DOCKERFILES=(
  "apps/subnetcalc/app/Dockerfile"
  "apps/apim-simulator/app/Dockerfile"
  "apps/sentiment/app/Dockerfile"
  "apps/chatgpt-sim/app/Dockerfile"
  "apps/idp-core/app/Dockerfile"
  "apps/platform-mcp/app/Dockerfile"
)

shell_cli_init_standard_flags
while [[ $# -gt 0 ]]; do
  if shell_cli_handle_standard_flag usage "$1"; then
    shift
    continue
  fi

  case "$1" in
    --pull-only)    MODE="pull-only"; shift ;;
    --discover)     MODE="discover"; shift ;;
    --print-images) MODE="print-images"; shift ;;
    --print-locked) MODE="print-locked"; shift ;;
    --image-list)   IMAGE_LIST="$2"; shift 2 ;;
    --tfvars)       TFVARS_FILES+=("$2"); shift 2 ;;
    --cluster)      CLUSTER_NAME="$2"; shift 2 ;;
    --platform)     USER_PLATFORM="$2"; shift 2 ;;
    --lock-file)    LOCK_FILE="$2"; shift 2 ;;
    --refresh-lock) REFRESH_LOCK=1; shift ;;
    --parallelism)  PARALLELISM="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

shell_cli_maybe_execute_or_preview_summary usage \
  "would ${MODE} preload image workflow using ${IMAGE_LIST}"

# Which images the configuration uses -----------------------------------------

image_rule_components() {
  jq -r --slurpfile rules "${IMAGE_RULES_FILE}" \
    '.components | keys[] | select(. as $name | any($rules[0].rules[].any_of[][]; . == $name))' "${COMPONENT_RULES_FILE}"
}

# Every Terraform variable the image rules ask about, directly or through a
# component.
image_rule_variables() {
  local component
  {
    jq -r --slurpfile components "${COMPONENT_RULES_FILE}" '
      .rules[].any_of[][] | split("=")[0] | select(in($components[0].components) | not)
    ' "${IMAGE_RULES_FILE}"
    while IFS= read -r component; do
      component_rules_toggles "${component}"
    done < <(image_rule_components)
  } | sort -u
}

preload_variable_env_name() {
  printf 'PRELOAD_%s\n' "$(tr '[:lower:]' '[:upper:]' <<<"$1")"
}

# preload_setting VARIABLE: PRELOAD_<VARIABLE>, else the last tfvars file that
# sets it, else Terraform's own default.
preload_setting() {
  local env_name file value="" found
  env_name="$(preload_variable_env_name "$1")"
  if [[ -n "${!env_name:-}" ]]; then
    printf '%s\n' "${!env_name}"
    return 0
  fi
  for file in ${TFVARS_FILES[@]+"${TFVARS_FILES[@]}"}; do
    found="$(operator_facts_scalar_from_file "${file}" "$1")"
    value="${found:-${value}}"
  done
  [[ -n "${value}" ]] || value="$(tf_default_from_variables "$1")"
  printf '%s\n' "${value}"
}

preload_has_settings() {
  local variable env_name
  [[ "${#TFVARS_FILES[@]}" -eq 0 ]] || return 0
  while IFS= read -r variable; do
    env_name="$(preload_variable_env_name "${variable}")"
    [[ -z "${!env_name:-}" ]] || return 0
  done < <(image_rule_variables)
  return 1
}

# {"enable_sso":"true","cert_manager":"false",...}: what the image rules look up.
image_rule_answers() {
  local name value
  {
    while IFS= read -r name; do
      value="$(preload_setting "${name}")"
      ! toggle_is_on "${value}" || value=true
      printf '%s\t%s\n' "${name}" "${value}"
    done < <(image_rule_variables)
    while IFS= read -r name; do
      value="$(component_needed "${name}" preload_setting)" || return 1
      printf '%s\t%s\n' "${name}" "${value}"
    done < <(image_rule_components)
  } | jq -Rn '[inputs | split("\t") | {(.[0]): .[1]}] | add'
}

# sort_images_by_use: reads "image<TAB>full name" lines, and prints each with
# "use", or "skip" and what the image is for.
sort_images_by_use() {
  local answers
  answers="$(image_rule_answers)" || return 1
  jq -Rr --argjson answers "${answers}" --slurpfile rules "${IMAGE_RULES_FILE}" '
    def holds: split("=") as [$name, $wanted] | $answers[$name] == ($wanted // "true");
    split("\t") as [$image, $full] | ($full | sub("@.*$"; "") | sub(":[^/:]*$"; "")) as $repository
    | [$rules[0].rules[] | select(any(.repositories[]; . == $repository))] as $matching
    | if ($matching == []) or any($matching[].any_of[]; all(.[]; holds)) then "use\t\($image)\t"
      else "skip\t\($image)\t\($matching[0].why)" end
  '
}

# images_in_use LIST: LIST without the images the configuration does not use,
# which are named on stderr.
images_in_use() {
  local image verdict why sorted
  local -a unused=()

  if ! preload_has_settings; then
    printf '%s\n' "$1"
    return 0
  fi
  sorted="$(while IFS= read -r image; do
    [[ -z "${image}" ]] || printf '%s\t%s\n' "${image}" "$(canonicalize_image_ref "${image}")"
  done <<<"$1" | sort_images_by_use)" || return 1

  while IFS=$'\t' read -r verdict image why; do
    case "${verdict}" in
      use) printf '%s\n' "${image}" ;;
      skip) unused+=("${image}  (${why})") ;;
    esac
  done <<<"${sorted}"
  [[ "${#unused[@]}" -gt 0 ]] || return 0
  echo "Skipping ${#unused[@]} image(s) this configuration does not use:" >&2
  printf '  - %s\n' "${unused[@]}" >&2
}

normalize_arch() {
  case "${1:-}" in
    amd64|x86_64) echo "amd64" ;;
    arm64|aarch64) echo "arm64" ;;
    *) echo "${1:-}" ;;
  esac
}

kind_get_nodes_safe() {
  local timeout="${PRELOAD_KIND_GET_NODES_TIMEOUT_SECONDS:-20}"
  local tmp pid start elapsed rc

  tmp="$(mktemp)"
  kind get nodes --name "$CLUSTER_NAME" >"$tmp" 2>/dev/null &
  pid=$!
  start="$(date +%s)"

  while kill -0 "$pid" >/dev/null 2>&1; do
    elapsed=$(( $(date +%s) - start ))
    if [[ "$elapsed" -ge "$timeout" ]]; then
      terminate_pid_safe "$pid"
      rm -f "$tmp"
      echo "WARN: kind get nodes timed out after ${timeout}s" >&2
      return 124
    fi
    sleep 1
  done

  wait "$pid"
  rc=$?
  cat "$tmp"
  rm -f "$tmp"
  return "$rc"
}

kind_get_clusters_safe() {
  local timeout="${PRELOAD_KIND_GET_CLUSTERS_TIMEOUT_SECONDS:-10}"
  local tmp pid start elapsed rc

  tmp="$(mktemp)"
  kind get clusters >"$tmp" 2>/dev/null &
  pid=$!
  start="$(date +%s)"

  while kill -0 "$pid" >/dev/null 2>&1; do
    elapsed=$(( $(date +%s) - start ))
    if [[ "$elapsed" -ge "$timeout" ]]; then
      terminate_pid_safe "$pid"
      rm -f "$tmp"
      echo "WARN: kind get clusters timed out after ${timeout}s" >&2
      return 124
    fi
    sleep 1
  done

  wait "$pid"
  rc=$?
  cat "$tmp"
  rm -f "$tmp"
  return "$rc"
}

docker_info_field_safe() {
  local format="$1"
  local timeout="${PRELOAD_DOCKER_INFO_TIMEOUT_SECONDS:-10}"
  local tmp pid start elapsed rc

  tmp="$(mktemp)"
  docker info -f "$format" >"$tmp" 2>&1 &
  pid=$!
  start=$(date +%s)

  while kill -0 "$pid" >/dev/null 2>&1; do
    elapsed=$(( $(date +%s) - start ))
    if [[ "$elapsed" -ge "$timeout" ]]; then
      terminate_pid_safe "$pid"
      rm -f "$tmp"
      echo "WARN: docker info timed out after ${timeout}s for format ${format}" >&2
      return 1
    fi
    sleep 1
  done

  wait "$pid"
  rc=$?
  cat "$tmp"
  rm -f "$tmp"
  return "$rc"
}

docker_inspect_field_safe() {
  local target="$1"
  local format="$2"
  local timeout="${PRELOAD_DOCKER_INSPECT_TIMEOUT_SECONDS:-15}"
  local tmp pid start elapsed rc

  tmp="$(mktemp)"
  docker inspect -f "$format" "$target" >"$tmp" 2>&1 &
  pid=$!
  start=$(date +%s)

  while kill -0 "$pid" >/dev/null 2>&1; do
    elapsed=$(( $(date +%s) - start ))
    if [[ "$elapsed" -ge "$timeout" ]]; then
      terminate_pid_safe "$pid"
      rm -f "$tmp"
      echo "WARN: docker inspect timed out for $target after ${timeout}s" >&2
      return 1
    fi
    sleep 1
  done

  wait "$pid"
  rc=$?
  cat "$tmp"
  rm -f "$tmp"
  return "$rc"
}

kind_installed_version() {
  local version=""

  version="$(kind version -q 2>/dev/null | xargs || true)"
  if [[ -n "${version}" ]]; then
    printf '%s\n' "${version}"
    return 0
  fi

  kind --version 2>/dev/null | sed -E 's/^kind version[[:space:]]+//; s/[[:space:]].*$//' | xargs || true
}

semver_core() {
  local version="${1:-}"

  version="${version#v}"
  if [[ "${version}" =~ ^([0-9]+[.][0-9]+[.][0-9]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

semver_at_least() {
  local observed
  local minimum

  observed="$(semver_core "$1")"
  minimum="$(semver_core "$2")"
  [[ -n "${observed}" && -n "${minimum}" ]] || return 1

  version_gte "${observed}" "${minimum}"
}

ensure_kind_load_cli_compatible() {
  local installed=""

  require_cmd kind
  installed="$(kind_installed_version)"
  if semver_at_least "${installed}" "${KIND_LOAD_MIN_VERSION}"; then
    return 0
  fi

  echo "kind load requires kind ${KIND_LOAD_MIN_VERSION} or newer for Kubernetes 1.37 node images; installed kind ${installed:-unknown}." >&2
  echo "Upgrade kind or use --pull-only / registry image distribution instead of the kind load path." >&2
  exit 1
}

detect_target_platform() {
  if [[ -n "$USER_PLATFORM" ]]; then
    echo "$USER_PLATFORM"
    return 0
  fi

  if command -v kind >/dev/null 2>&1 && kind_get_clusters_safe | grep -qx "$CLUSTER_NAME"; then
    local node os arch
    node="$(kind_get_nodes_safe | head -n 1 || true)"
    if [[ -n "$node" ]]; then
      os="$(docker_inspect_field_safe "$node" '{{.Platform}}' 2>/dev/null || true)"
      arch="$(docker_inspect_field_safe "$node" '{{.ImageManifestDescriptor.platform.architecture}}' 2>/dev/null || true)"
      if [[ -n "$os" && -n "$arch" ]]; then
        arch="$(normalize_arch "$arch")"
        echo "${os}/${arch}"
        return 0
      fi
    fi
  fi

  local os arch
  os="$(docker_info_field_safe '{{.OSType}}' 2>/dev/null || true)"
  arch="$(docker_info_field_safe '{{.Architecture}}' 2>/dev/null || true)"
  arch="$(normalize_arch "$arch")"

  if [[ -z "$os" ]]; then
    os="linux"
  fi
  if [[ -z "$arch" ]]; then
    arch="$(normalize_arch "$(uname -m)")"
  fi
  echo "${os}/${arch}"
}

image_repo_no_tag() {
  # Strip any @digest, then strip a :tag only if it appears in the last path segment
  # (so we don't break registries with ports, e.g. localhost:5000/repo:tag).
  local ref="${1%@*}"
  local last="${ref##*/}"
  if [[ "$last" == *:* ]]; then
    echo "${ref%:*}"
  else
    echo "$ref"
  fi
}

image_digest_from_ref() {
  local ref="$1"
  local digest=""

  case "${ref}" in
    *@sha256:*)
      digest="${ref##*@}"
      ;;
  esac

  printf '%s\n' "${digest}"
}

canonicalize_image_ref() {
  local ref="$1"
  local digest=""
  local name="$ref"
  local last tag=""

  if [[ "$name" == *"@"* ]]; then
    digest="@${name##*@}"
    name="${name%@*}"
  fi

  last="${name##*/}"
  if [[ -z "$digest" && "$last" == *:* ]]; then
    tag=":${last##*:}"
    name="${name%:*}"
  fi

  local first="${name%%/*}"
  if [[ "$first" != *.* && "$first" != *:* && "$first" != "localhost" ]]; then
    if [[ "$name" == */* ]]; then
      name="docker.io/${name}"
    else
      name="docker.io/library/${name}"
    fi
  fi

  echo "${name}${tag}${digest}"
}

extract_external_images_from_dockerfile() {
  local dockerfile="$1"

  awk '
    toupper($1) == "FROM" {
      i = 2
      while (i <= NF && $i ~ /^--platform=/) i++
      img = $i
      if (img != "" && img !~ /^\$/) print img
    }
    {
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^--from=/) {
          img = $i
          sub(/^--from=/, "", img)
          if (img != "" && img !~ /^\$/ && img ~ /[\/.:]/) print img
        }
      }
    }
  ' "$dockerfile"
}

workflow_required_base_images() {
  local rel abs out=""

  for rel in "${WORKFLOW_DOCKERFILES[@]}"; do
    abs="${REPO_ROOT}/${rel}"
    if [[ ! -f "${abs}" ]]; then
      echo "WARN: workflow Dockerfile not found: ${rel}" >&2
      continue
    fi

    while IFS= read -r img; do
      [[ -z "${img}" ]] && continue
      out+="${img}"$'\n'
    done < <(extract_external_images_from_dockerfile "${abs}")
  done

  if [[ -z "${out}" ]]; then
    return 0
  fi

  printf '%s' "${out}" | sort -u
}

image_list_contains_ref() {
  local list="$1"
  local target="$2"
  local canonical_target canonical_candidate

  canonical_target="$(canonicalize_image_ref "${target}")"
  while IFS= read -r candidate; do
    [[ -z "${candidate}" ]] && continue
    canonical_candidate="$(canonicalize_image_ref "${candidate}")"
    if [[ "${canonical_candidate}" == "${canonical_target}" ]]; then
      return 0
    fi
  done <<< "${list}"
  return 1
}

candidate_refs_for_image() {
  local img="$1"
  local pinned_ref="${2:-}"
  local canonical_img canonical_pinned

  printf '%s\n' "$img"
  canonical_img="$(canonicalize_image_ref "$img")"
  if [[ "$canonical_img" != "$img" ]]; then
    printf '%s\n' "$canonical_img"
  fi

  if [[ -n "$pinned_ref" && "$pinned_ref" != "-" ]]; then
    printf '%s\n' "$pinned_ref"
    canonical_pinned="$(canonicalize_image_ref "$pinned_ref")"
    if [[ "$canonical_pinned" != "$pinned_ref" ]]; then
      printf '%s\n' "$canonical_pinned"
    fi
  fi
}

resolve_platform_digest() {
  local img="$1"
  local os="${TARGET_PLATFORM%/*}"
  local arch="${TARGET_PLATFORM#*/}"
  local digest=""

  if ! digest="$(
    docker buildx imagetools inspect --format '{{json .}}' "$img" 2>/dev/null | \
      jq -r \
        --arg os "$os" \
        --arg arch "$arch" \
        '
        .manifest as $manifest
        | ($manifest.manifests // []) as $manifests
        | (
            [ $manifests[]? | select((.platform.os // "") == $os and (.platform.architecture // "") == $arch) | .digest ]
            | map(select(. != null and . != ""))
            | .[0]
          ) // ($manifest.digest // "")
        '
  )"; then
    return 1
  fi

  [[ -n "${digest}" ]] || return 1
  printf '%s\n' "${digest}"
}

default_lock_file_for_platform() {
  local plat="$1"
  plat="${plat//\//-}"
  echo "${SCRIPT_DIR}/preload-images.${plat}.lock"
}

# The variants share one lock file, so refreshing it for a variant's list covers
# every variant's images, whatever features this run has turned off. A list from
# anywhere else gets a lock of its own images.
images_to_lock() {
  local shipped="${REPO_ROOT}/kubernetes"

  if [[ "${IMAGE_LIST}" -ef "${shipped}/kind/preload-images.txt" ||
    "${IMAGE_LIST}" -ef "${shipped}/lima/preload-images.txt" ||
    "${IMAGE_LIST}" -ef "${shipped}/docker-desktop/preload-images.txt" ]]; then
    { printf '%s\n' "${images}"; cat "${shipped}"/*/preload-images.txt; } |
      sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | awk 'NF && !/^#/ && !seen[$0]++'
    return
  fi
  printf '%s\n' "${images}"
}

generate_lock_file() {
  local out="$1"
  local tmp
  local explicit_digest digest repo locked
  require_cmd jq
  tmp="$(mktemp)"

  : >"$tmp"
  while IFS= read -r img; do
    [[ -z "$img" ]] && continue
    explicit_digest="$(image_digest_from_ref "$img")"
    if [[ -n "${explicit_digest}" ]]; then
      repo="$(image_repo_no_tag "$img")"
      printf '%s\t%s@%s\n' "$img" "$repo" "$explicit_digest" >>"$tmp"
      continue
    fi

    digest="$(resolve_platform_digest "$img" 2>/dev/null || true)"
    if [[ -z "$digest" ]]; then
      # dhi.io needs a login, so a refresh without one must not lose a digest.
      locked="$(awk -F '\t' -v img="$img" '$1 == img { print $2; exit }' "$out" 2>/dev/null || true)"
      if [[ "$locked" == *@sha256:* ]]; then
        echo "  WARN    unable to resolve digest for $img ($TARGET_PLATFORM); keeping the locked one" >&2
        printf '%s\t%s\n' "$img" "$locked" >>"$tmp"
        continue
      fi
      echo "  WARN    unable to resolve digest for $img ($TARGET_PLATFORM); it cannot be used until one is locked" >&2
      printf '%s\t-\n' "$img" >>"$tmp"
      continue
    fi
    repo="$(image_repo_no_tag "$img")"
    printf '%s\t%s@%s\n' "$img" "$repo" "$digest" >>"$tmp"
  done < <(images_to_lock)

  mv -f "$tmp" "$out"
}

# --- Discover mode: dump images from running cluster ---
if [[ "$MODE" == "discover" ]]; then
  require_cmd kubectl
  kubectl get pods --all-namespaces -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{range .spec.initContainers[*]}{.image}{"\n"}{end}{end}' \
    | sort -u \
    | grep -v '^$' \
    | grep -v '^localhost:30090/'
  exit 0
fi

# --- Parse image list ---
parse_images() {
  if [[ ! -f "$IMAGE_LIST" ]]; then
    echo "Image list not found: $IMAGE_LIST" >&2
    exit 1
  fi
  grep -v '^\s*#' "$IMAGE_LIST" | grep -v '^\s*$' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

images="$(parse_images)"

required_workflow_images="$(workflow_required_base_images)"
if [[ -n "${required_workflow_images}" ]]; then
  missing_required_images=""
  while IFS= read -r required_img; do
    [[ -z "${required_img}" ]] && continue
    if ! image_list_contains_ref "${images}" "${required_img}"; then
      missing_required_images+="${required_img}"$'\n'
    fi
  done <<< "${required_workflow_images}"

  if [[ -n "${missing_required_images}" ]]; then
    echo "Auto-adding workflow-required build base image(s) missing from ${IMAGE_LIST}:" >&2
    while IFS= read -r required_img; do
      [[ -z "${required_img}" ]] && continue
      echo "  - ${required_img}" >&2
    done <<< "${missing_required_images}"
    images="$(printf '%s\n%s' "${images}" "${missing_required_images}" | awk 'NF && !seen[$0]++')"
  fi
fi

locked_image_check_settings "$images" || exit 2
images="$(images_in_use "$images")"

if [[ -z "$images" ]]; then
  echo "No images found in $IMAGE_LIST"
  exit 0
fi

if [[ "$MODE" == "print-images" ]]; then
  printf '%s\n' "$images"
  exit 0
fi

if [[ "$MODE" == "default" ]]; then
  ensure_kind_load_cli_compatible
fi

require_cmd docker

total="$(wc -l <<<"$images" | tr -d ' ')"
echo "Found $total image(s) in $IMAGE_LIST" >&2

TARGET_PLATFORM="$(detect_target_platform)"
if [[ "$TARGET_PLATFORM" != */* ]]; then
  echo "WARN: unable to detect a valid platform; defaulting to linux/amd64" >&2
  TARGET_PLATFORM="linux/amd64"
fi
echo "Using platform: $TARGET_PLATFORM" >&2

if [[ -z "$LOCK_FILE" ]]; then
  LOCK_FILE="$(default_lock_file_for_platform "$TARGET_PLATFORM")"
fi

if [[ "$REFRESH_LOCK" -eq 1 || ! -f "$LOCK_FILE" ]]; then
  echo "Generating lock file: $LOCK_FILE" >&2
  generate_lock_file "$LOCK_FILE"
fi

if [[ "$MODE" == "print-locked" ]]; then
  while IFS= read -r img; do
    printf '%s\t%s\n' "$img" "$(locked_image_ref "$img" "$LOCK_FILE")"
  done <<<"$images"
  exit 0
fi

pairs_file="$(mktemp)"
PULL_RESULTS_DIR="$(mktemp -d)"
trap 'rm -f "$pairs_file"; rm -rf "$PULL_RESULTS_DIR"' EXIT
idx=0
while IFS= read -r img; do
  idx=$((idx + 1))
  pinned="$(locked_image_ref "$img" "$LOCK_FILE")"
  printf '%s\t%s\t%s\n' "$idx" "$img" "${pinned:--}" >>"$pairs_file"
done <<<"$images"

# --- Pull images ---
# pull_image IDX IMAGE LOCKED_REF records cached, pulled, missing or failed, and
# the line to print, in PULL_RESULTS_DIR. Runs in a shell of its own.
pull_image() {
  local prefix="$1/${total}" img="$2" ref="${3#-}" state="pulled" problem line

  if [[ -n "$ref" ]] && docker_image_exists "$ref"; then
    state="cached"
  fi
  if [[ "$state" == "pulled" ]] && locked_image_may_be_missing "$img"; then
    state="missing"
    line="  MISSING [$prefix] $img (PRELOAD_ALLOW_MISSING)"
  elif problem="$(ensure_locked_image "$img" "$ref")"; then
    line="  [$prefix] $state  $img (${ref##*@})"
  else
    state="failed"
    line="$(locked_image_report_failure "$img" "$problem")"
  fi
  printf '%s\n%s\n' "$state" "$line" >"${PULL_RESULTS_DIR}/$1.log"
}
export -f pull_image
export total PULL_RESULTS_DIR LOCKED_IMAGES_LIB="${SCRIPT_DIR}/locked-images.sh"

echo ""
echo "Pulling images (parallelism=$PARALLELISM)..."
# shellcheck disable=SC2016 # the inner shell expands these
xargs -P "$PARALLELISM" -n 3 <"$pairs_file" bash -c 'source "$LOCKED_IMAGES_LIB"; pull_image "$@"' _

echo "Pull results (ordered):"
pull_cached=0
missing=()
failed_pulls=()
ready_file="$(mktemp)"
trap 'rm -f "$pairs_file" "$ready_file"; rm -rf "$PULL_RESULTS_DIR"' EXIT
while IFS=$'\t' read -r idx img pinned_ref; do
  result="${PULL_RESULTS_DIR}/${idx}.log"
  [[ -f "$result" ]] || printf 'failed\n  FAIL    %s: the pull ended without a result\n' "$img" >"$result"
  sed 1d "$result"
  case "$(head -n 1 "$result")" in
    cached) pull_cached=$((pull_cached + 1)) ;;
    missing) missing+=("$img"); continue ;;
    failed) failed_pulls+=("$img"); continue ;;
  esac
  printf '%s\t%s\t%s\n' "$idx" "$img" "$pinned_ref" >>"$ready_file"
done <"$pairs_file"

if [[ "${#failed_pulls[@]}" -gt 0 ]]; then
  locked_image_stop "$LOCK_FILE" "${failed_pulls[@]}"
  exit 1
fi

if [[ "$MODE" == "pull-only" ]]; then
  echo ""
  locked_image_left_out ${missing[@]+"${missing[@]}"}
  echo "Done (pull-only mode). cached=$pull_cached missing=${#missing[@]} total=$total"
  exit 0
fi

# --- Load into kind cluster ---
if ! command -v kind >/dev/null 2>&1; then
  require_cmd kind
fi

if ! kind_get_clusters_safe | grep -qx "$CLUSTER_NAME"; then
  echo "Kind cluster '$CLUSTER_NAME' not found" >&2
  exit 1
fi

# Load images one-by-one so a single corrupt manifest doesn't block everything.
loaded=0
failed=0
cluster_cached=0
workdir="$(mktemp -d)"
cluster_refs_dir="$(mktemp -d)"
trap 'rm -rf "$workdir" "$cluster_refs_dir" "$pairs_file" "$ready_file" "$PULL_RESULTS_DIR"' EXIT

declare -a CLUSTER_NODES=()
while IFS= read -r node; do
  [[ -z "$node" ]] && continue
  CLUSTER_NODES+=("$node")
done < <(kind_get_nodes_safe || true)

for node in "${CLUSTER_NODES[@]}"; do
  docker exec "$node" ctr --namespace=k8s.io images ls -q >"${cluster_refs_dir}/${node}.txt" || true
done

cluster_has_image_on_all_nodes() {
  local img="$1"
  local pinned_ref="${2:-}"
  local refs_file node

  if [[ "${#CLUSTER_NODES[@]}" -eq 0 ]]; then
    return 1
  fi

  refs_file="$(mktemp)"
  candidate_refs_for_image "$img" "$pinned_ref" | sort -u >"$refs_file"

  for node in "${CLUSTER_NODES[@]}"; do
    if ! grep -Fxf "$refs_file" "${cluster_refs_dir}/${node}.txt" >/dev/null 2>&1; then
      rm -f "$refs_file"
      return 1
    fi
  done

  rm -f "$refs_file"
  return 0
}

save_image_archive() {
  local img="$1"
  local archive="$2"
  local save_timeout="${PRELOAD_SAVE_TIMEOUT_SECONDS:-120}"
  local pid start elapsed

  run_docker_save() {
    if docker save --platform "$TARGET_PLATFORM" -o "$archive" "$img" >/dev/null 2>&1; then
      return 0
    fi

    # Some registries/images do not round-trip cleanly with docker save --platform
    # even when the tag has already been pinned to the desired digest.
    docker save -o "$archive" "$img" >/dev/null 2>&1
  }

  rm -f "$archive"
  run_docker_save &
  pid=$!
  start="$(date +%s)"

  while kill -0 "$pid" >/dev/null 2>&1; do
    elapsed=$(( $(date +%s) - start ))
    if [[ "$elapsed" -ge "$save_timeout" ]]; then
      terminate_pid_safe "$pid"
      rm -f "$archive"
      echo "  WARN    docker save timed out for $img after ${save_timeout}s" >&2
      return 1
    fi
    sleep 1
  done

  wait "$pid"
}

# pull_on_every_node IMG REF: has each node fetch REF, the locked digest when
# there is one, and gives it the name IMG that the pods ask for.
pull_on_every_node() {
  local node nodes node_ref pull_ref
  # containerd only takes full names, so docker.io/library/node, not node.
  node_ref="$(canonicalize_image_ref "$1")"
  pull_ref="$(canonicalize_image_ref "$2")"

  nodes="$(kind_get_nodes_safe)" || return 1
  [[ -n "$nodes" ]] || return 1
  while IFS= read -r node; do
    docker exec --privileged "$node" ctr --namespace=k8s.io images pull --platform "$TARGET_PLATFORM" "$pull_ref" </dev/null >/dev/null 2>&1 || return 1
    [[ "$pull_ref" != "$node_ref" ]] || continue
    docker exec --privileged "$node" ctr --namespace=k8s.io images tag --force "$pull_ref" "$node_ref" </dev/null >/dev/null 2>&1 || return 1
  done <<<"$nodes"
}

load_image_with_fallback() {
  local img="$1"
  local archive="$2"
  local prefix="$3"
  local tmp_log
  local tmp_fallback_log

  tmp_log="$(mktemp)"
  if kind load image-archive --name "$CLUSTER_NAME" "$archive" >"$tmp_log" 2>&1; then
    rm -f "$tmp_log"
    return 0
  fi

  if grep -Eq 'content digest sha256:[0-9a-f]{64}: not found' "$tmp_log"; then
    echo "  INFO    [$prefix] archive import digest mismatch for $img; trying fallback loader..." >&2
    tmp_fallback_log="$(mktemp)"
    if kind load docker-image --name "$CLUSTER_NAME" "$img" >"$tmp_fallback_log" 2>&1; then
      rm -f "$tmp_fallback_log"
      rm -f "$tmp_log"
      return 0
    fi

    if pull_on_every_node "$img" "${4:-$img}"; then
      echo "  INFO    [$prefix] loaded $img via node pull fallback" >&2
      rm -f "$tmp_fallback_log"
      rm -f "$tmp_log"
      return 0
    fi

    rm -f "$tmp_fallback_log"
  fi

  cat "$tmp_log" >&2
  rm -f "$tmp_log"
  return 1
}

while IFS=$'\t' read -r idx img pinned_ref; do
  prefix="${idx}/${total}"
  # A name that carries its own digest was never given to the local image.
  load_ref="$img"
  [[ "$img" != *@sha256:* ]] || docker_image_exists "$img" || load_ref="$pinned_ref"

  if cluster_has_image_on_all_nodes "$img" "$pinned_ref"; then
    echo "  [$prefix] present $img (already in kind nodes)"
    cluster_cached=$((cluster_cached + 1))
    continue
  fi

  archive="${workdir}/image-$(echo "$load_ref" | tr '/:@' '___').tar"
  if ! save_image_archive "$load_ref" "$archive"; then
    echo "  WARN    [$prefix] failed to docker save $img for $TARGET_PLATFORM (continuing)" >&2
    failed=$((failed + 1))
    continue
  fi

  if load_image_with_fallback "$load_ref" "$archive" "$prefix" "$pinned_ref"; then
    loaded=$((loaded + 1))
    echo "  [$prefix] loaded  $img"
    continue
  fi

  echo "  INFO    [$prefix] load failed for $img; saving it again and retrying once..." >&2
  save_image_archive "$load_ref" "$archive" >/dev/null 2>&1 || true
  if load_image_with_fallback "$load_ref" "$archive" "$prefix" "$pinned_ref"; then
    loaded=$((loaded + 1))
    echo "  [$prefix] loaded  $img"
  else
    echo "  WARN    [$prefix] failed to load $img into kind (continuing)" >&2
    failed=$((failed + 1))
  fi
done <"$ready_file"

echo ""
locked_image_left_out ${missing[@]+"${missing[@]}"}
echo "Done. cached=$pull_cached cluster_cached=$cluster_cached loaded=$loaded missing=${#missing[@]} failed=$failed total=$total"
