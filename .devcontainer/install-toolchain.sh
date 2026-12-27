#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SHELL_CLI_SOURCE="${REPO_ROOT}/scripts/lib/shell-cli.sh"
TOOLCHAIN_VERSIONS_FILE="${TOOLCHAIN_VERSIONS_FILE:-${SCRIPT_DIR}/toolchain-versions.sh}"

if [[ -f "${SHELL_CLI_SOURCE}" ]]; then
  # shellcheck source=/dev/null
  source "${SHELL_CLI_SOURCE}"
else
  shell_cli_script_name() {
    basename "$0"
  }

  shell_cli_unknown_flag() {
    local script_name="$1"
    local flag="$2"

    printf '%s: unknown flag: %s\n' "${script_name}" "${flag}" >&2
  }

  shell_cli_unexpected_arg() {
    local script_name="$1"
    local arg="$2"

    printf '%s: unexpected argument: %s\n' "${script_name}" "${arg}" >&2
  }

  shell_cli_missing_value() {
    local script_name="$1"
    local flag="$2"

    printf '%s: missing value for %s\n' "${script_name}" "${flag}" >&2
  }

  shell_cli_print_dry_run_summary() {
    printf 'INFO dry-run: %s\n' "$*"
  }

  shell_cli_standard_options() {
    cat <<'EOF'
Options:
  --dry-run  Show a summary and exit before side effects
  --execute  Execute the script body; without it the script prints help and/or preview output
  -h, --help Show this message
EOF
  }

  shell_cli_init_standard_flags() {
    SHELL_CLI_DRY_RUN=0
    SHELL_CLI_EXECUTE=0
  }

  shell_cli_handle_standard_flag() {
    local usage_fn="$1"
    local arg="$2"

    case "${arg}" in
      -h|--help)
        "${usage_fn}"
        exit 0
        ;;
      --dry-run)
        SHELL_CLI_DRY_RUN=1
        return 0
        ;;
      --execute)
        SHELL_CLI_EXECUTE=1
        return 0
        ;;
    esac

    return 1
  }

  shell_cli_maybe_execute_or_preview_summary() {
    local usage_fn="$1"
    local dry_run_summary="$2"

    if [[ "${SHELL_CLI_DRY_RUN}" -eq 1 ]]; then
      shell_cli_print_dry_run_summary "${dry_run_summary}"
      exit 0
    fi

    if [[ "${SHELL_CLI_EXECUTE}" -ne 1 ]]; then
      "${usage_fn}"
      shell_cli_print_dry_run_summary "${dry_run_summary}"
      exit 0
    fi
  }
fi

if [[ ! -f "${TOOLCHAIN_VERSIONS_FILE}" ]]; then
  printf 'missing required toolchain version file: %s\n' "${TOOLCHAIN_VERSIONS_FILE}" >&2
  exit 1
fi

# shellcheck source=/dev/null
source "${TOOLCHAIN_VERSIONS_FILE}"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/toolchain-downloads.sh"

usage() {
  cat <<EOF
Usage: install-toolchain.sh [--username NAME] [--dry-run] [--execute]

Installs the devcontainer tools that apt does not carry from their projects'
releases. Each download has to match the checksum in toolchain-checksums.tsv.

Positional compatibility:
  install-toolchain.sh [username]

$(shell_cli_standard_options)
EOF
}

username=""
positional=()
shell_cli_init_standard_flags
while [[ $# -gt 0 ]]; do
  if shell_cli_handle_standard_flag usage "$1"; then
    shift
    continue
  fi

  case "$1" in
    --username)
      [[ $# -ge 2 ]] || {
        shell_cli_missing_value "$(shell_cli_script_name)" "--username"
        exit 1
      }
      username="$2"
      shift 2
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        positional+=("$1")
        shift
      done
      ;;
    -*)
      shell_cli_unknown_flag "$(shell_cli_script_name)" "$1"
      exit 1
      ;;
    *)
      positional+=("$1")
      shift
      ;;
  esac
done

if [[ -z "${username}" ]]; then
  username="${positional[0]:-vscode}"
fi
if [[ "${#positional[@]}" -gt 1 ]]; then
  shell_cli_unexpected_arg "$(shell_cli_script_name)" "${positional[1]}"
  exit 1
fi

OPENTOFU_INSTALL_DIR="${OPENTOFU_INSTALL_DIR:-/usr/local/lib/opentofu/${OPENTOFU_VERSION}}"
VIM_SENSIBLE_INSTALL_DIR="${VIM_SENSIBLE_INSTALL_DIR:-/usr/local/share/platform-devcontainer/vendor/vim-sensible}"

shell_cli_maybe_execute_or_preview_summary usage \
  "would install the devcontainer toolchain for ${username}"

arch="$(toolchain_arch)"
work_dir="$(mktemp -d)"
trap 'rm -rf "${work_dir}"' EXIT

# Downloads a tool to work_dir and prints the path. Nothing is unpacked or
# installed before its checksum has matched.
download() {
  toolchain_fetch "$1" linux "${arch}" "${work_dir}/$1" || return 1
  printf '%s\n' "${work_dir}/$1"
}

# A release that is the program itself.
install_program() {
  local file

  file="$(download "$1")"
  install "${file}" "/usr/local/bin/$1"
}

# install_from_tar TOOL MEMBER [COMMAND]: one program out of a tar archive.
install_from_tar() {
  local file unpacked="${work_dir}/$1.unpacked"

  file="$(download "$1")"
  mkdir -p "${unpacked}"
  tar -xf "${file}" -C "${unpacked}" "$2"
  install "${unpacked}/$2" "/usr/local/bin/${3:-$1}"
}

install_bun() {
  local file

  file="$(download bun)"
  unzip -q -j "${file}" '*/bun' -d "${work_dir}/bun.unpacked"
  install "${work_dir}/bun.unpacked/bun" /usr/local/bin/bun
  ln -sf /usr/local/bin/bun /usr/local/bin/bunx
  mkdir -p "/home/${username}/.bun/bin"
  ln -sf /usr/local/bin/bun "/home/${username}/.bun/bin/bun"
  ln -sf /usr/local/bin/bunx "/home/${username}/.bun/bin/bunx"
  chown -R "${username}:${username}" "/home/${username}/.bun"
}

install_lima() {
  local tool file

  for tool in lima lima-guestagents; do
    file="$(download "${tool}")"
    tar -C /usr/local -xzf "${file}"
  done
}

install_lefthook() {
  local file

  file="$(download lefthook)"
  gunzip -c <"${file}" >"${work_dir}/lefthook.unpacked"
  install "${work_dir}/lefthook.unpacked" /usr/local/bin/lefthook
}

# Pinned rather than apt-installed so every host -- devcontainer, Ubuntu on
# slicer-mac, Arch on omarchy, and CI -- runs the same ripgrep. Ten gated Bats
# files call rg, and distro packages drift by years between them.
install_ripgrep() {
  local file

  file="$(download ripgrep)"
  mkdir -p "${work_dir}/ripgrep.unpacked"
  tar -xzf "${file}" -C "${work_dir}/ripgrep.unpacked" --strip-components=1
  install "${work_dir}/ripgrep.unpacked/rg" /usr/local/bin/rg
}

# Go was absent entirely, so tests/go-tests.bats -- 17 modules, ~9.5k lines --
# could never run in the devcontainer even though `make test-ci` claims to.
# GO_VERSION restates the modules' `go` directive because the image build sees
# only .devcontainer/ and cannot read go.mod; a test holds the two equal.
install_go() {
  local file

  file="$(download go)"
  rm -rf /usr/local/go
  tar -C /usr/local -xzf "${file}"
  ln -sf /usr/local/go/bin/go /usr/local/bin/go
  ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt
}

# Was apt's 0.9.0, which emits SC2317 ("Command appears to be unreachable")
# where 0.11.0 does not. #202 pinned CI away from exactly this and left the
# devcontainer on it, so `make lint` disagreed between the two.
install_shellcheck() {
  install_from_tar shellcheck "shellcheck-${SHELLCHECK_VERSION}/shellcheck"
}

# Was apt's 1.33.0 against CI's 1.38.0. uv is already in the image.
install_yamllint() {
  # The build runs as root but the container runs as vscode, so uv's defaults
  # (~/.local under root) leave the tool present and unreachable -- which is
  # exactly how the first attempt at this "installed" yamllint and still had
  # `command -v yamllint` fail. Put both the venv and the shim on system paths.
  UV_TOOL_DIR=/usr/local/share/uv/tools \
    UV_TOOL_BIN_DIR=/usr/local/bin \
    uv tool install --force --exclude-newer "7 days" "yamllint==${YAMLLINT_VERSION}"
  chmod -R a+rX /usr/local/share/uv
}

install_opentofu() {
  local file

  file="$(download opentofu)"
  mkdir -p "${OPENTOFU_INSTALL_DIR}"
  unzip -q -o "${file}" -d "${OPENTOFU_INSTALL_DIR}"
  ln -sf "${OPENTOFU_INSTALL_DIR}/tofu" /usr/local/bin/tofu
}

install_vim_sensible_source() {
  local file

  file="$(download vim-sensible)"
  rm -rf "${VIM_SENSIBLE_INSTALL_DIR}"
  mkdir -p "${VIM_SENSIBLE_INSTALL_DIR}"
  tar -xzf "${file}" --strip-components=1 -C "${VIM_SENSIBLE_INSTALL_DIR}"
  chmod -R a+rX "${VIM_SENSIBLE_INSTALL_DIR}"
}

install_listed_tool() {
  case "$1" in
    cilium | hubble) install_from_tar "$1" "$1" ;;
    helm) install_from_tar helm "linux-${arch}/helm" ;;
    *) install_program "$1" ;;
  esac
}

install_playwright_runtime_deps() {
  # Bake the Linux runtime packages only; tests still install the browser binary on demand.
  # The image has no package root, so bun x takes the cooldown from this home.
  local cooldown_home="${work_dir}/cooldown-home"

  mkdir -p "${cooldown_home}"
  printf '[install]\nminimumReleaseAge = 604800\n' >"${cooldown_home}/.bunfig.toml"
  HOME="${cooldown_home}" XDG_CACHE_HOME="${cooldown_home}/.cache" bun x playwright@1.66.1 install-deps chromium
}

cleanup_toolchain_caches() {
  rm -rf \
    /var/lib/apt/lists/* \
    /var/cache/apt/archives/* \
    /var/cache/apt/*.bin \
    "/home/${username}/.arkade" \
    "/home/${username}/.bun/install/cache" \
    "/home/${username}/.cache" \
    "/home/${username}/.npm" \
    /root/.arkade \
    /root/.cache \
    /root/.npm
}

install_program arkade
install_bun
install_from_tar starship starship
install_from_tar step "step_${STEP_VERSION#v}/bin/step"
install_from_tar kyverno kyverno
install_lefthook
install_lima
install_program mkcert
install_ripgrep
install_go
install_shellcheck
install_yamllint
install_vim_sensible_source

for entry in "${DEVCONTAINER_ARKADE_TOOLS[@]}"; do
  install_listed_tool "${entry%%=*}"
done

install_opentofu

cat >/usr/local/bin/compose <<'EOF'
#!/usr/bin/env bash
exec docker compose "$@"
EOF
chmod +x /usr/local/bin/compose

install_playwright_runtime_deps
cleanup_toolchain_caches
