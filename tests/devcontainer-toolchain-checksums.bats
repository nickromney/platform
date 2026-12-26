#!/usr/bin/env bats

# install-toolchain.sh runs as root in the image build, so the test pulls out
# the function under test instead of running the script.
setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export INSTALLER="${REPO_ROOT}/.devcontainer/install-toolchain.sh"
  export RELEASE_DIR="${BATS_TEST_TMPDIR}/release"
  export DEST="${BATS_TEST_TMPDIR}/downloaded"
  mkdir -p "${RELEASE_DIR}"
  printf 'the real archive\n' >"${RELEASE_DIR}/tool.tar.gz"
  digest="$(LC_ALL=C shasum -a 256 "${RELEASE_DIR}/tool.tar.gz" | cut -d' ' -f1)"
}

fetch() {
  run bash -c "
    set -euo pipefail
    eval \"\$(awk '/^(sha256_of|require_sha256|download_verified)\(\) \{\$/,/^\}\$/' '${INSTALLER}')\"
    download_verified 'file://${RELEASE_DIR}/tool.tar.gz' 'file://${RELEASE_DIR}/SUMS' '${DEST}'
    echo reached-the-install-step
  "
}

@test "a download that matches its published checksum is accepted" {
  # The three layouts the pinned releases use: name, dir/name, bare digest.
  for line in "${digest}  tool.tar.gz" "${digest}  bin/tool.tar.gz" "${digest}"; do
    printf '%s\n' "${line}" >"${RELEASE_DIR}/SUMS"
    fetch
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"reached-the-install-step"* ]]
    cmp "${RELEASE_DIR}/tool.tar.gz" "${DEST}"
  done
}

@test "a download that does not match its published checksum stops the install" {
  printf '%s  tool.tar.gz\n' "${digest}" >"${RELEASE_DIR}/SUMS"
  printf 'something else\n' >"${RELEASE_DIR}/tool.tar.gz"

  fetch

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"checksum mismatch for tool.tar.gz"* ]]
  [[ "${output}" != *"reached-the-install-step"* ]]
}

@test "a checksum file that does not list the download stops the install" {
  printf '%s  other-tool.tar.gz\n' "${digest}" >"${RELEASE_DIR}/SUMS"

  fetch

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"no published checksum for tool.tar.gz"* ]]
  [[ "${output}" != *"reached-the-install-step"* ]]
}

@test "every install function that downloads also checks a checksum" {
  # vim-sensible is fetched by commit hash and the OpenTofu installer verifies
  # the release it downloads, so neither has a checksum to compare here.
  run awk '
    /^install_[a-z_]+\(\) \{$/ { name = $1; downloads = 0; checks = 0 }
    /curl |download_verified/ { downloads = 1 }
    /download_verified|require_sha256/ { checks = 1 }
    /^\}$/ && name != "" {
      if (downloads) seen++
      if (downloads && !checks && name !~ /^install_(opentofu|vim_sensible_source)\(/) print "unchecked: " name
      name = ""
    }
    END { print "download functions: " seen }
  ' "${INSTALLER}"

  [ "${status}" -eq 0 ]
  [ "${output}" = "download functions: 13" ]
}
