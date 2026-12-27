#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export DEVCONTAINER="${REPO_ROOT}/.devcontainer"
  export RELEASES="${BATS_TEST_TMPDIR}/releases"
  mkdir -p "${RELEASES}" "${BATS_TEST_TMPDIR}/bin"

  # Serves ${RELEASES}/<last part of the URL>; anything else is a 404.
  cat >"${BATS_TEST_TMPDIR}/bin/curl" <<'STUB'
#!/usr/bin/env bash
out=/dev/stdout
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    http*) url="$1" ;;
  esac
  shift
done
echo "${url}" >>"${RELEASES}/../requests"
[ -f "${RELEASES}/${url##*/}" ] || exit 22
cat "${RELEASES}/${url##*/}" >"${out}"
STUB
  chmod +x "${BATS_TEST_TMPDIR}/bin/curl"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
}

fail() {
  echo "$*" >&2
  return 1
}

# Loads the library as the installers do, then runs the given code.
with_downloads() {
  run bash -c '
    set -euo pipefail
    source "${DEVCONTAINER}/toolchain-versions.sh"
    source "${DEVCONTAINER}/toolchain-downloads.sh"
    UV_VERSION="$(sed -nE "s#^COPY --from=ghcr.io/astral-sh/uv:([^ ]+).*#\1#p" "${DEVCONTAINER}/Dockerfile")"
    '"$1"
}

@test "every pinned download has exactly one recorded checksum, and none is left over" {
  # A version bump changes the URL, so it fails here until the checksums are
  # refreshed, rather than when somebody next builds the image.
  with_downloads '
    while read -r tool os arch; do
      toolchain_download "${tool}" "${os}" "${arch}" | cut -f1
    done < <(toolchain_downloads) | LC_ALL=C sort -u
  '
  [ "${status}" -eq 0 ]
  [ "$(wc -l <<<"${output}")" -gt 60 ]
  recorded="$(grep -v '^#' "${DEVCONTAINER}/toolchain-checksums.tsv" | cut -f2 | LC_ALL=C sort)"
  diff <(echo "${output}") <(echo "${recorded}") ||
    fail "run .devcontainer/refresh-toolchain-checksums.sh --execute"

  run grep -vE '^(#.*|[0-9a-f]{64}'$'\t''https://[^ ]+)$' "${DEVCONTAINER}/toolchain-checksums.tsv"
  [ "${status}" -ne 0 ] || fail "malformed rows: ${output}"
}

@test "a changed version finds no recorded checksum and installs nothing" {
  echo anything >"${RELEASES}/mkcert-v9.9.9-linux-amd64"
  MKCERT_VERSION=v9.9.9 with_downloads '
    toolchain_fetch mkcert linux amd64 "${RELEASES}/../dest"
    echo reached-the-install-step
  '
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"no checksum recorded for https://github.com/FiloSottile/mkcert/releases/download/v9.9.9/"* ]]
  [[ "${output}" != *"reached-the-install-step"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/requests" ]
}

@test "a download is installed only when it matches the recorded checksum" {
  export TOOLCHAIN_CHECKSUMS_FILE="${BATS_TEST_TMPDIR}/sums.tsv"
  echo "the real program" >"${RELEASES}/mkcert-v1.4.4-linux-amd64"
  digest="$(LC_ALL=C shasum -a 256 "${RELEASES}/mkcert-v1.4.4-linux-amd64" | cut -d' ' -f1)"
  printf '%s\t%s\n' "${digest}" \
    https://github.com/FiloSottile/mkcert/releases/download/v1.4.4/mkcert-v1.4.4-linux-amd64 >"${TOOLCHAIN_CHECKSUMS_FILE}"
  fetch='toolchain_fetch mkcert linux amd64 "${RELEASES}/../dest"; echo reached-the-install-step'

  with_downloads "${fetch}"
  [ "${status}" -eq 0 ]
  cmp "${RELEASES}/mkcert-v1.4.4-linux-amd64" "${BATS_TEST_TMPDIR}/dest"

  echo "something else" >"${RELEASES}/mkcert-v1.4.4-linux-amd64"
  with_downloads "${fetch}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"checksum mismatch for"* ]]
  [[ "${output}" != *"reached-the-install-step"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/dest" ]
}

@test "a download that fails stops the install" {
  with_downloads '
    toolchain_fetch mkcert linux amd64 "${RELEASES}/../dest"
    echo reached-the-install-step
  '
  [ "${status}" -ne 0 ]
  [[ "${output}" != *"reached-the-install-step"* ]]
}

@test "every tool the installers fetch is defined, and they fetch only through the check" {
  local installer
  for installer in "${DEVCONTAINER}/install-toolchain.sh" "${REPO_ROOT}/scripts/ci/install-ci-toolchain.sh"; do
    # curl as a command, not as the name of a package to look for.
    run grep -nE '(^|[^a-z_-])(curl|wget) +(-|")|arkade (get|install|oci)|https?://[^ ]+\.(sh|zip|gz|xz)' "${installer}"
    [ "${status}" -ne 0 ] || fail "${installer} downloads without a check: ${output}"
  done

  with_downloads '
    fetched="$(
      sed -nE "s/^ *(file=\"\\\$\()?download ([a-z0-9-]+).*/\2/p; s/^install_(program|from_tar) ([a-z0-9-]+).*/\2/p" \
        "${DEVCONTAINER}/install-toolchain.sh" "${DEVCONTAINER}/../scripts/ci/install-ci-toolchain.sh"
      printf "%s\n" "${DEVCONTAINER_ARKADE_TOOLS[@]%%=*}"
    )"
    [ "$(wc -l <<<"${fetched}")" -gt 25 ] || { echo "found only: ${fetched}"; exit 1; }
    for tool in ${fetched}; do
      toolchain_downloads | grep -q "^${tool} linux arm64$" || { echo "no download for ${tool}"; exit 1; }
    done
  '
  [ "${status}" -eq 0 ] || fail "${output}"
}

@test "an unknown tool or machine is an error" {
  with_downloads 'toolchain_download nonsense linux amd64'
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"no download is defined for nonsense"* ]]

  printf '#!/bin/sh\necho riscv64\n' >"${BATS_TEST_TMPDIR}/bin/uname"
  chmod +x "${BATS_TEST_TMPDIR}/bin/uname"
  with_downloads 'arch="$(toolchain_arch)"; echo "arch=${arch}"'
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"unsupported architecture: riscv64"* ]]
  [[ "${output}" != *"arch="* ]]
}

# --- refresh-toolchain-checksums.sh ---

# Starts from the real file, minus the mkcert rows.
prepare_refresh() {
  export TOOLCHAIN_CHECKSUMS_FILE="${BATS_TEST_TMPDIR}/sums.tsv"
  grep -v "$1" "${DEVCONTAINER}/toolchain-checksums.tsv" >"${TOOLCHAIN_CHECKSUMS_FILE}"
  cp "${TOOLCHAIN_CHECKSUMS_FILE}" "${BATS_TEST_TMPDIR}/before"
}

@test "refresh downloads only what has no checksum yet, and drops what is not pinned" {
  prepare_refresh /mkcert-
  printf '%064d\thttps://example.invalid/old-version\n' 0 >>"${TOOLCHAIN_CHECKSUMS_FILE}"
  echo one >"${RELEASES}/mkcert-v1.4.4-linux-amd64"
  echo two >"${RELEASES}/mkcert-v1.4.4-linux-arm64"

  run "${DEVCONTAINER}/refresh-toolchain-checksums.sh" --execute
  [ "${status}" -eq 0 ] || fail "${output}"
  [[ "${output}" == *"NOTE mkcert-v1.4.4-linux-amd64: the project publishes no checksum"* ]]
  [ "$(wc -l <"${BATS_TEST_TMPDIR}/requests")" -eq 2 ]
  grep -Fq "$(LC_ALL=C shasum -a 256 "${RELEASES}/mkcert-v1.4.4-linux-arm64" | cut -d' ' -f1)" "${TOOLCHAIN_CHECKSUMS_FILE}"
  # Everything else is as it was, in the same order.
  diff "${BATS_TEST_TMPDIR}/before" <(grep -v /mkcert- "${TOOLCHAIN_CHECKSUMS_FILE}")
}

@test "refresh refuses a download its project does not list, and changes nothing" {
  prepare_refresh /k3sup
  echo tampered >"${RELEASES}/k3sup"
  printf '%064d  k3sup\n' 0 >"${RELEASES}/k3sup.sha256"

  run "${DEVCONTAINER}/refresh-toolchain-checksums.sh" --execute
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"which is not in https://github.com/alexellis/k3sup/releases/"* ]]
  cmp "${BATS_TEST_TMPDIR}/before" "${TOOLCHAIN_CHECKSUMS_FILE}"
  # No half-written copy is left beside it.
  [ "$(find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name 'sums.tsv*' | wc -l)" -eq 1 ]
}

@test "refresh stops when a download or its checksum list is missing" {
  prepare_refresh /k3sup
  run "${DEVCONTAINER}/refresh-toolchain-checksums.sh" --execute
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"could not download"* ]]

  echo program >"${RELEASES}/k3sup"
  run "${DEVCONTAINER}/refresh-toolchain-checksums.sh" --execute
  [ "${status}" -ne 0 ]
  cmp "${BATS_TEST_TMPDIR}/before" "${TOOLCHAIN_CHECKSUMS_FILE}"
}
