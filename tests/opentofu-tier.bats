#!/usr/bin/env bats

# The OpenTofu suite is 231s -- a third of the bats gate again -- so it is split:
# `--tier fast` (validations + smoke, 43s) runs in `make test-ci`, and the full
# suite runs on demand or when the Terraform module changes.
#
# Two things are guarded here:
#
# 1. Tier membership is COMPLETE. Every tracked .tftest.hcl must be named in
#    exactly one of FAST_TIER or FULL_ONLY_TIER in the runner. Without this a
#    new test file lands outside both tiers and is run by nothing -- which is
#    precisely how kubernetes/tests/*.bats came to be invisible, and how the
#    Go suites came to be unenforced.
#
# 2. The fast tier actually passes. It takes the providers from a local copy and
#    never downloads them, about 260 MB, inside a gate: without such a copy it
#    SKIPS. Some plans also read a Helm chart from its repository, so the tier
#    still needs the network. If tofu is absent this SKIPS too rather than
#    fails, because tofu is a heavyweight infra binary a contributor may
#    reasonably not have. The skip is visible in TAP output as
#    `ok N # skip ...`, which is deliberately not the same as a silent pass --
#    see scripts/lint-markdown.sh for the shape being avoided, where a missing
#    tool produced a green exit and no record that nothing had been checked.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  RUNNER="${REPO_ROOT}/terraform/kubernetes/scripts/run-opentofu-tests.sh"
  export RUNNER
}

tier_members() {
  # Extract a bash array literal's entries from the runner without sourcing it.
  local name="$1"
  awk -v name="${name}" '
    $0 ~ "^" name "=\\(" { inside = 1; next }
    inside && /^\)/ { inside = 0 }
    inside { gsub(/[[:space:]]/, "", $0); if ($0 != "") print }
  ' "${RUNNER}"
}

@test "every tracked tftest file belongs to exactly one OpenTofu tier" {
  local fast full declared tracked missing="" duplicated=""

  fast="$(tier_members FAST_TIER)"
  full="$(tier_members FULL_ONLY_TIER)"

  [ -n "${fast}" ]
  [ -n "${full}" ]

  declared="$(printf '%s\n%s\n' "${fast}" "${full}" | sed '/^$/d' | sort)"
  tracked="$(cd "${REPO_ROOT}/terraform/kubernetes" && git ls-files 'tests/*.tftest.hcl' | sort)"

  while IFS= read -r file; do
    [ -n "${file}" ] || continue
    printf '%s\n' "${declared}" | grep -qxF "${file}" || missing="${missing}${file}"$'\n'
  done <<<"${tracked}"

  duplicated="$(printf '%s\n' "${declared}" | uniq -d)"

  if [ -n "${missing}" ]; then
    printf 'tftest files in neither FAST_TIER nor FULL_ONLY_TIER:\n%s\n' "${missing}" >&2
    printf 'Add each to one tier in %s\n' "${RUNNER}" >&2
  fi
  if [ -n "${duplicated}" ]; then
    printf 'tftest files in BOTH tiers:\n%s\n' "${duplicated}" >&2
  fi

  [ -z "${missing}" ]
  [ -z "${duplicated}" ]
}

@test "no tier names a tftest file that does not exist" {
  local stale=""

  while IFS= read -r file; do
    [ -n "${file}" ] || continue
    [ -f "${REPO_ROOT}/terraform/kubernetes/${file}" ] || stale="${stale}${file}"$'\n'
  done < <(printf '%s\n%s\n' "$(tier_members FAST_TIER)" "$(tier_members FULL_ONLY_TIER)" | sed '/^$/d')

  if [ -n "${stale}" ]; then
    printf 'named in a tier but missing from disk:\n%s\n' "${stale}" >&2
  fi
  [ -z "${stale}" ]
}

# local_providers: the first folder that holds every provider of the lock file for
# this kind of computer. A plugin cache, the module's own .terraform/providers and
# an implied mirror are all laid out alike.
local_providers() {
  local module="${REPO_ROOT}/terraform/kubernetes" config folder provider missing os
  local folders=("${TF_PLUGIN_CACHE_DIR:-}")
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  for config in "${TF_CLI_CONFIG_FILE:-}" "${HOME}/.tofurc" "${HOME}/.terraformrc"; do
    [[ -f "${config}" ]] || continue
    folder="$(sed -n 's/^[[:space:]]*plugin_cache_dir[[:space:]]*=[[:space:]]*"\(.*\)".*/\1/p' "${config}")"
    folders+=("${folder/#\$HOME/${HOME}}")
  done
  folders+=("${HOME}/.terraform.d/plugin-cache" "${HOME}/.terraform.d/plugins" "${module}/.terraform/providers")
  for folder in "${folders[@]}"; do
    [[ -n "${folder}" && -d "${folder}" ]] || continue
    missing=0
    while IFS= read -r provider; do
      compgen -G "${folder}/${provider}/${os}_*" >/dev/null || missing=1
    done < <(awk -F '"' '/^provider /{p=$2} /^  version /{print p "/" $2}' "${module}/.terraform.lock.hcl")
    [[ "${missing}" -eq 1 ]] || { printf '%s\n' "${folder}"; return 0; }
  done
  return 1
}

@test "the fast tier's providers count as local only when every one is there" {
  local provider
  export HOME="${BATS_TEST_TMPDIR}/home" TF_PLUGIN_CACHE_DIR="${BATS_TEST_TMPDIR}/cache"
  mkdir -p "${HOME}" "${TF_PLUGIN_CACHE_DIR}"
  [ ! -d "${REPO_ROOT}/terraform/kubernetes/.terraform/providers" ] || skip "this checkout has its providers already"

  run local_providers
  [ "${status}" -eq 1 ]
  while IFS= read -r provider; do
    run local_providers
    [ "${status}" -eq 1 ]
    mkdir -p "${TF_PLUGIN_CACHE_DIR}/${provider}/$(uname -s | tr '[:upper:]' '[:lower:]')_any"
  done < <(awk -F '"' '/^provider /{p=$2} /^  version /{print p "/" $2}' "${REPO_ROOT}/terraform/kubernetes/.terraform.lock.hcl")
  run local_providers
  [ "${output}" = "${TF_PLUGIN_CACHE_DIR}" ]

  # The same folder, named by the configuration file.
  printf 'plugin_cache_dir = "$HOME/../cache"\n' >"${HOME}/.tofurc"
  unset TF_PLUGIN_CACHE_DIR
  run local_providers
  [ "${output}" = "${HOME}/../cache" ]
}

@test "the fast OpenTofu tier passes" {
  local providers
  if ! command -v tofu >/dev/null 2>&1; then
    skip "tofu not installed; the fast OpenTofu tier cannot be vouched for on this host"
  fi
  providers="$(local_providers)" ||
    skip "no local copy of the OpenTofu providers; terraform/kubernetes/scripts/run-opentofu-tests.sh --execute --tier fast downloads them and runs this tier"

  # Only the local copy: a provider that is not in it is an error, not a download.
  printf 'provider_installation {\n  filesystem_mirror {\n    path = "%s"\n  }\n}\n' "$(cd "${providers}" && pwd -P)" \
    >"${BATS_TEST_TMPDIR}/tofurc"
  run env -u TF_PLUGIN_CACHE_DIR TF_CLI_CONFIG_FILE="${BATS_TEST_TMPDIR}/tofurc" TF_CLI_ARGS_init="-lockfile=readonly" \
    TF_DATA_DIR="${BATS_TEST_TMPDIR}/terraform-data" "${RUNNER}" --execute --tier fast --timeout-seconds 600
  if [ "${status}" -eq 127 ]; then
    skip "tofu not runnable; the fast OpenTofu tier cannot be vouched for on this host"
  fi

  if [ "${status}" -ne 0 ]; then
    printf '%s\n' "${output}" >&2
  fi
  [ "${status}" -eq 0 ]
}
