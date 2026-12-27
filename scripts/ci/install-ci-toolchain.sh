#!/usr/bin/env bash
set -euo pipefail

# The pinned toolchain the Linux CI job needs. macOS still runs the
# host-portable subset with brew; this script is written so that job can share
# the same pins later without copying a hundred-line YAML block.
#
# It lives here rather than inline in ci.yml because that is the shape this
# repo keeps finding defects in: the copies drift, and the one nobody looks at
# is the one that breaks. Every version comes from
# .devcontainer/toolchain-versions.sh, the single pin source, and every download
# has to match .devcontainer/toolchain-checksums.tsv. Nothing is taken from the
# runner image: that is how CI ended up on shellcheck 0.9.0 emitting 449 SC2317
# findings that no local run could reproduce.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../.." && pwd)}"

# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/lib/shell-cli.sh"

INSTALL_DIR="${INSTALL_CI_TOOLCHAIN_PREFIX:-/usr/local/bin}"

# npm global installs go to a prefix this job owns, not to the one npm inherits.
#
# `npm install --global` used to land in /usr/local on the GitHub runner and the
# job could write there, which is what the comment in ci.yml means when it says
# setup-node "makes the installer's global npm packages land somewhere the job
# can write". That stopped being true: since 2026-08-26 every lint-and-hermetic
# -bats run has died with EACCES symlinking
# /usr/local/bin/markdownlint-cli2, exit 243, before make lint ever ran.
#
# Not fixed with sudo, for three reasons. sudo resets PATH through secure_path,
# so `sudo npm` can be a different npm than the setup-node one and would install
# under a different prefix and Node version. npm runs package lifecycle scripts,
# and under sudo those get root and leave root-owned files behind. And
# tests/ci-workflow.bats pins the form of these lines with
# `grep -nE '^(uv tool install|npm install --global) '` to prove every tool is
# version-pinned: prefixing them with sudo drops them out of that grep silently,
# leaving the test green while it checks two fewer tools.
NPM_PREFIX="${INSTALL_CI_TOOLCHAIN_NPM_PREFIX:-${HOME}/.npm-global}"
export npm_config_prefix="${NPM_PREFIX}"
PATH="${NPM_PREFIX}/bin:${PATH}"
export PATH

# shellcheck disable=SC2329 # invoked by name through the shell_cli_* helpers
usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute]

Install the pinned lint and Bats toolchain for CI on Linux or macOS.

$(shell_cli_standard_options)
EOF
}

shell_cli_handle_standard_no_args usage \
  "would install the pinned CI toolchain into ${INSTALL_DIR}" "$@"

cd "${REPO_ROOT}"

# shellcheck source=/dev/null
source .devcontainer/toolchain-versions.sh
# shellcheck source=/dev/null
source .devcontainer/toolchain-downloads.sh

case "$(uname -s)" in
  Linux) os_name="linux" ;;
  Darwin) os_name="darwin" ;;
  *)
    printf 'unsupported operating system: %s\n' "$(uname -s)" >&2
    exit 1
    ;;
esac

arch="$(toolchain_arch)"

# apt is the fallback, not the path. ubuntu-latest ships all of these, and
# ripgrep -- the one tool the image lacks that the gate needs -- comes from its
# pinned GitHub release below like shellcheck and kyverno. That matters because
# `apt-get update` alone has taken over six minutes here when the Azure mirror
# Ign:s and the run falls back to archive.ubuntu.com.
#
# The check stays so a changed runner image surfaces as a named install rather
# than a confusing failure later. Package names match command names for every
# tool here, so there is no separate map.
if [[ "${os_name}" == "linux" ]]; then
  missing_packages=()
  for command_name in curl git gzip make tar unzip; do
    command -v "${command_name}" >/dev/null 2>&1 ||
      missing_packages+=("${command_name}")
  done
  [[ -s /etc/ssl/certs/ca-certificates.crt ]] ||
    missing_packages+=(ca-certificates)

  if ((${#missing_packages[@]})); then
    printf 'installing missing base tools: %s\n' "${missing_packages[*]}"
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends "${missing_packages[@]}"
    sudo rm -rf /var/lib/apt/lists/*
  else
    echo "OK   base tools already present on the runner image; skipping apt"
  fi
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

# download TOOL: fetches it to ${tmp_dir}/TOOL.download, checked.
download() {
  toolchain_fetch "$1" "${os_name}" "${arch}" "${tmp_dir}/$1.download"
}

# unpack TOOL: the archive's contents, without its top directory if asked.
unpack() {
  local tool="$1"
  shift
  mkdir -p "${tmp_dir}/${tool}"
  tar -xf "${tmp_dir}/${tool}.download" -C "${tmp_dir}/${tool}" "$@"
}

install_binary() {
  sudo install -m 0755 "$1" "${INSTALL_DIR}/$2"
}

# uv's pin lives in the devcontainer Dockerfile rather than toolchain-versions.sh.
UV_VERSION="$(
  sed -nE 's#^COPY --from=ghcr.io/astral-sh/uv:([^ ]+).*#\1#p' .devcontainer/Dockerfile
)"
# Empty or multi-line: a second COPY --from=uv line would concatenate into a
# broken URL rather than a loud parse failure.
if [[ -z "${UV_VERSION}" || "${UV_VERSION}" == *$'\n'* ]]; then
  printf 'could not parse uv version from .devcontainer/Dockerfile\n' >&2
  exit 1
fi
download uv
unpack uv --strip-components=1
install_binary "${tmp_dir}/uv/uv" uv

export PATH="${INSTALL_DIR}:${HOME}/.local/bin:${PATH}"

# bats installs from source, so one archive serves both systems.
download bats
unpack bats --strip-components=1
sudo "${tmp_dir}/bats/install.sh" "$(dirname "${INSTALL_DIR}")"

for tool in kubectl jq yq; do
  download "${tool}"
  install_binary "${tmp_dir}/${tool}.download" "${tool}"
done

# Pinned rather than installed from a package manager so no CI run pays for an
# apt-get update. Ten gated Bats files call rg.
download ripgrep
unpack ripgrep --strip-components=1
install_binary "${tmp_dir}/ripgrep/rg" rg

# Left to the runner image this was 0.9.0, which emits SC2317 ("Command appears
# to be unreachable") where 0.11.0 does not -- 449 findings no local run could
# reproduce.
download shellcheck
unpack shellcheck --strip-components=1
install_binary "${tmp_dir}/shellcheck/shellcheck" shellcheck

download kyverno
unpack kyverno
install_binary "${tmp_dir}/kyverno/kyverno" kyverno

uv tool install --exclude-newer "7 days" "yamllint==${YAMLLINT_VERSION}"
# make lint runs ruff over tests/app_contracts.py. Pinned rather than tracking
# latest so the rule set cannot change under a PR, the same reason ruff.toml
# states its selection explicitly.
uv tool install --exclude-newer "7 days" "ruff==${RUFF_VERSION}"
# --min-release-age is in days, and a global install reads no package .npmrc.
npm install --global --min-release-age=7 "markdownlint-cli2@${MARKDOWNLINT_CLI2_VERSION}"
# biome and deno are what apps/*/Makefile js-check calls. Neither was installed
# anywhere, so the browser JavaScript contracts skipped in CI and could only be
# exercised on a workstation that happened to have them.
npm install --global --min-release-age=7 "@biomejs/biome@${BIOME_VERSION}"

download deno
unzip -q -o "${tmp_dir}/deno.download" -d "${tmp_dir}"
install_binary "${tmp_dir}/deno" deno

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "${HOME}/.local/bin" >>"${GITHUB_PATH}"
  # The npm prefix needs the same handoff for the same reason .local/bin does:
  # `make lint` and `make test-ci` are separate steps in separate shells, so a
  # PATH exported here reaches the version checks below and nothing after them.
  echo "${NPM_PREFIX}/bin" >>"${GITHUB_PATH}"
fi

bats --version
kubectl version --client=true
jq --version
yq --version
rg --version
kyverno version
yamllint --version
ruff --version
shellcheck --version | sed -n 's/^version: /shellcheck /p'
markdownlint-cli2 --version
biome --version
deno --version
