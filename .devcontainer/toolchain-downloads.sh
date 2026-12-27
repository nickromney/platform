#!/usr/bin/env bash
# shellcheck shell=bash
#
# Where each pinned tool is downloaded from, and the check that the file is the
# one this repo recorded. The devcontainer image, the CI installer and
# refresh-toolchain-checksums.sh all use it, so they cannot disagree.
#
# toolchain-checksums.tsv holds "sha256<TAB>url". The version is part of the
# URL, so a version bump without new checksums finds no row and stops.
#
# The caller sources toolchain-versions.sh first, and sets UV_VERSION for uv,
# whose pin is in the Dockerfile. Systems are linux and darwin; machines are
# amd64 and arm64.

TOOLCHAIN_CHECKSUMS_FILE="${TOOLCHAIN_CHECKSUMS_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/toolchain-checksums.tsv}"

toolchain_arch() {
  case "$(uname -m)" in
    x86_64 | amd64) echo amd64 ;;
    aarch64 | arm64) echo arm64 ;;
    *)
      printf 'unsupported architecture: %s\n' "$(uname -m)" >&2
      return 1
      ;;
  esac
}

toolchain_listed_version() {
  local entry
  for entry in "${DEVCONTAINER_ARKADE_TOOLS[@]}"; do
    [[ "${entry%%=*}" == "$1" ]] || continue
    printf '%s\n' "${entry#*=}"
    return 0
  done
  printf 'no version for %s in DEVCONTAINER_ARKADE_TOOLS\n' "$1" >&2
  return 1
}

# Every download this repo uses, one "tool system machine" per line.
toolchain_downloads() {
  local tool os arch
  for arch in amd64 arm64; do
    for tool in arkade bun cilium go helm hubble k3sup kind kubectx kubie lefthook \
      lima lima-guestagents mkcert opentofu starship step terragrunt vim-sensible; do
      echo "${tool} linux ${arch}"
    done
    for os in linux darwin; do
      for tool in bats deno jq kubectl kyverno ripgrep shellcheck uv yq; do
        echo "${tool} ${os} ${arch}"
      done
    done
  done
}

# toolchain_download TOOL SYSTEM MACHINE prints the URL, then a tab and the URL
# of the checksums the project publishes for it, empty when it publishes none.
toolchain_download() {
  local tool="$1" os="$2" arch="$3"
  local gh="https://github.com" machine="x86_64" triple base file version

  [[ "${arch}" == amd64 ]] || machine="aarch64"
  triple="${machine}-unknown-linux-gnu"
  [[ "${os}" == linux ]] || triple="${machine}-apple-darwin"

  case "${tool}" in
    cilium | helm | hubble | jq | k3sup | kind | kubectl | kubectx | kubie | terragrunt | yq)
      version="$(toolchain_listed_version "${tool}")" || return 1
      ;;
  esac

  case "${tool}" in
    arkade)
      file="arkade"
      [[ "${arch}" == amd64 ]] || file="arkade-arm64"
      base="${gh}/alexellis/arkade/releases/download/${ARKADE_VERSION}/${file}"
      printf '%s\t%s\n' "${base}" "${base}.sha256"
      ;;
    bats)
      printf '%s\t\n' "${gh}/bats-core/bats-core/archive/refs/tags/v${CI_BATS_VERSION}.tar.gz"
      ;;
    bun)
      [[ "${arch}" == arm64 ]] || machine="x64"
      base="${gh}/oven-sh/bun/releases/download/${BUN_VERSION}"
      printf '%s\t%s\n' "${base}/bun-linux-${machine}.zip" "${base}/SHASUMS256.txt"
      ;;
    cilium | hubble)
      base="${gh}/cilium/${tool}/releases/download/${version}/${tool}-linux-${arch}.tar.gz"
      [[ "${tool}" == hubble ]] || base="${base/cilium\/cilium\//cilium/cilium-cli/}"
      printf '%s\t%s\n' "${base}" "${base}.sha256sum"
      ;;
    deno)
      base="${gh}/denoland/deno/releases/download/v${DENO_VERSION#v}/deno-${triple}.zip"
      printf '%s\t%s\n' "${base}" "${base}.sha256sum"
      ;;
    go)
      file="go${GO_VERSION}.linux-${arch}.tar.gz"
      printf '%s\t%s\n' "https://go.dev/dl/${file}" "https://dl.google.com/go/${file}.sha256"
      ;;
    helm)
      base="https://get.helm.sh/helm-${version}-linux-${arch}.tar.gz"
      printf '%s\t%s\n' "${base}" "${base}.sha256sum"
      ;;
    jq)
      file="jq-${os}-${arch}"
      base="${gh}/jqlang/jq/releases/download/${version}"
      printf '%s\t%s\n' "${base}/${file/darwin/macos}" "${base}/sha256sum.txt"
      ;;
    k3sup)
      file="k3sup"
      [[ "${arch}" == amd64 ]] || file="k3sup-arm64"
      base="${gh}/alexellis/k3sup/releases/download/${version}/${file}"
      printf '%s\t%s\n' "${base}" "${base}.sha256"
      ;;
    kind)
      base="${gh}/kubernetes-sigs/kind/releases/download/${version}/kind-linux-${arch}"
      printf '%s\t%s\n' "${base}" "${base}.sha256sum"
      ;;
    kubectl)
      base="https://dl.k8s.io/release/${version}/bin/${os}/${arch}/kubectl"
      printf '%s\t%s\n' "${base}" "${base}.sha256"
      ;;
    kubectx)
      # The shell version, the same file for every machine. It is not in the
      # release's checksums.txt.
      printf '%s\t\n' "${gh}/ahmetb/kubectx/releases/download/${version}/kubectx"
      ;;
    kubie)
      printf '%s\t\n' "${gh}/kubie-org/kubie/releases/download/${version}/kubie-linux-${arch}"
      ;;
    kyverno)
      [[ "${arch}" == amd64 ]] || machine="arm64"
      base="${gh}/kyverno/kyverno/releases/download/${KYVERNO_VERSION}"
      printf '%s\t%s\n' "${base}/kyverno-cli_${KYVERNO_VERSION}_${os}_${machine}.tar.gz" "${base}/checksums.txt"
      ;;
    lefthook)
      [[ "${arch}" == amd64 ]] || machine="arm64"
      base="${gh}/evilmartians/lefthook/releases/download/${LEFTHOOK_VERSION}"
      printf '%s\t%s\n' "${base}/lefthook_${LEFTHOOK_VERSION#v}_Linux_${machine}.gz" "${base}/lefthook_checksums.txt"
      ;;
    lima | lima-guestagents)
      file="${tool/guestagents/additional-guestagents}-${LIMA_VERSION#v}-Linux-${machine}.tar.gz"
      base="${gh}/lima-vm/lima/releases/download/${LIMA_VERSION}"
      printf '%s\t%s\n' "${base}/${file}" "${base}/SHA256SUMS"
      ;;
    mkcert)
      printf '%s\t\n' "${gh}/FiloSottile/mkcert/releases/download/${MKCERT_VERSION}/mkcert-${MKCERT_VERSION}-linux-${arch}"
      ;;
    opentofu)
      base="${gh}/opentofu/opentofu/releases/download/v${OPENTOFU_VERSION}/tofu_${OPENTOFU_VERSION}"
      printf '%s\t%s\n' "${base}_linux_${arch}.zip" "${base}_SHA256SUMS"
      ;;
    ripgrep)
      # musl on x86_64, so rg does not depend on the image's glibc. There is no
      # aarch64 musl build with the same guarantees.
      [[ "${os}-${arch}" != linux-amd64 ]] || triple="x86_64-unknown-linux-musl"
      base="${gh}/BurntSushi/ripgrep/releases/download/${RIPGREP_VERSION}/ripgrep-${RIPGREP_VERSION}-${triple}.tar.gz"
      printf '%s\t%s\n' "${base}" "${base}.sha256"
      ;;
    shellcheck)
      printf '%s\t\n' "${gh}/koalaman/shellcheck/releases/download/${SHELLCHECK_VERSION}/shellcheck-${SHELLCHECK_VERSION}.${os}.${machine}.tar.xz"
      ;;
    starship)
      [[ "${arch}" == amd64 ]] || triple="aarch64-unknown-linux-musl"
      base="${gh}/starship/starship/releases/download/${STARSHIP_VERSION}/starship-${triple}.tar.gz"
      printf '%s\t%s\n' "${base}" "${base}.sha256"
      ;;
    step)
      base="${gh}/smallstep/cli/releases/download/${STEP_VERSION}"
      printf '%s\t%s\n' "${base}/step_linux_${STEP_VERSION#v}_${arch}.tar.gz" "${base}/checksums.txt"
      ;;
    terragrunt)
      base="${gh}/gruntwork-io/terragrunt/releases/download/${version}"
      printf '%s\t%s\n' "${base}/terragrunt_linux_${arch}" "${base}/SHA256SUMS"
      ;;
    uv)
      base="${gh}/astral-sh/uv/releases/download/${UV_VERSION}/uv-${triple}.tar.gz"
      printf '%s\t%s\n' "${base}" "${base}.sha256"
      ;;
    vim-sensible)
      printf '%s\t\n' "${gh}/tpope/vim-sensible/archive/${VIM_SENSIBLE_REF}.tar.gz"
      ;;
    yq)
      base="${gh}/mikefarah/yq/releases/download/${version}"
      printf '%s\t%s\n' "${base}/yq_${os}_${arch}" "${base}/checksums"
      ;;
    *)
      printf 'no download is defined for %s\n' "${tool}" >&2
      return 1
      ;;
  esac
}

# The digest of a file, or of standard input when no file is given.
toolchain_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$@" | cut -d' ' -f1
  else
    LC_ALL=C shasum -a 256 "$@" | cut -d' ' -f1
  fi
}

toolchain_recorded_sha256() {
  awk -F'\t' -v url="$1" '$2 == url { print $1; exit }' "${TOOLCHAIN_CHECKSUMS_FILE}"
}

# toolchain_fetch TOOL SYSTEM MACHINE DEST downloads a tool to DEST. It fails,
# leaving nothing for the caller to install, unless the recorded digest matches.
toolchain_fetch() {
  local tool="$1" dest="$4" url expected actual

  url="$(toolchain_download "${tool}" "$2" "$3")" || return 1
  url="${url%%$'\t'*}"
  expected="$(toolchain_recorded_sha256 "${url}")" || return 1
  if [[ ! "${expected}" =~ ^[0-9a-f]{64}$ ]]; then
    printf 'no checksum recorded for %s; run .devcontainer/refresh-toolchain-checksums.sh --execute\n' "${url}" >&2
    return 1
  fi
  curl -fsSL "${url}" -o "${dest}" || return 1
  actual="$(toolchain_sha256 "${dest}")" || return 1
  if [[ "${actual}" != "${expected}" ]]; then
    rm -f "${dest}"
    printf 'checksum mismatch for %s: expected %s, got %s\n' "${url}" "${expected}" "${actual}" >&2
    return 1
  fi
}
