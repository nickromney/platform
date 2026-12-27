#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  SCRIPT="${REPO_ROOT}/scripts/check-advisories.sh"
  export TOOLCHAIN_VERSIONS_FILE="${BATS_TEST_TMPDIR}/versions.sh"
  export DEVCONTAINER_DOCKERFILE="${BATS_TEST_TMPDIR}/Dockerfile"
  export ADVISORY_SOURCES_FILE="${BATS_TEST_TMPDIR}/sources.tsv"
  export ADVISORY_ACCEPTED_FILE="${BATS_TEST_TMPDIR}/accepted.tsv"
  export OSV="${BATS_TEST_TMPDIR}/osv"

  printf 'STEP_VERSION="${STEP_VERSION:-v1.2.0}"\nNVM_VERSION="${NVM_VERSION:-0.40.4}"\n' >"${TOOLCHAIN_VERSIONS_FILE}"
  printf 'COPY --from=ghcr.io/astral-sh/uv:0.10.4 /uv /uv\n' >"${DEVCONTAINER_DOCKERFILE}"
  printf 'uv\tPyPI\tuv\tIMAGE:ghcr.io/astral-sh/uv\nstep\tGo\texample/step\tSTEP_VERSION\n' >"${ADVISORY_SOURCES_FILE}"
  : >"${ADVISORY_ACCEPTED_FILE}"
  mkdir -p "${OSV}" "${BATS_TEST_TMPDIR}/bin"
  printf '{"results":[{"vulns":[{"id":"GHSA-1"},{"id":"PYSEC-1"}]},{}]}\n' >"${OSV}/batch"
  advisory GHSA-1 '["CVE-1","PYSEC-1"]'
  advisory PYSEC-1 '["CVE-1","GHSA-1"]'

  # Serves the batch answer, or copies each advisory the curl config names.
  cat >"${BATS_TEST_TMPDIR}/bin/curl" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  case "$1" in
    --data) cp "${2#@}" "${OSV}/request" ;;
    --config)
      while IFS= read -r url && IFS= read -r out; do
        id="${url##*/}"; out="${out#output = \"}"
        cp "${OSV}/${id%\"}.json" "${out%\"}" || exit 22
      done <"$2"
      exit 0 ;;
  esac
  shift
done
[ ! -e "${OSV}/down" ] || exit 7
cat "${OSV}/batch"
EOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/curl"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
}

advisory() {
  jq -n --arg id "$1" --argjson aliases "$2" --argjson extra "${3:-{\}}" '{id: $id, aliases: $aliases, summary: "Bad thing",
    affected: [{package: {name: "uv"}, ranges: [{type: "ECOSYSTEM", events: [{introduced: "0"}, {fixed: "0.13.4"}]}]}]} + $extra' \
    >"${OSV}/$1.json"
}

@test "a known advisory fails and is listed once however many databases carry it" {
  run "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL uv 0.10.4: 1 known"* ]]
  [[ "${output}" == *"CVE-1 (fixed: 0.13.4) Bad thing"* ]]
  [[ "${output}" == *"OK   step v1.2.0"* ]]
}

@test "versions are sent in the form OSV matches" {
  printf 'nvm\tGIT\thttps://github.com/nvm-sh/nvm\tNVM_VERSION\nstep\tGo\texample/step\tSTEP_VERSION\n' >"${ADVISORY_SOURCES_FILE}"
  printf '{"results":[{},{}]}\n' >"${OSV}/batch"

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [ "$(jq -r '[.queries[].version] | join(" ")' "${OSV}/request")" = "v0.40.4 1.2.0" ]
}

@test "an accepted advisory passes under any of its IDs and shows the reason" {
  printf 'PYSEC-1\tuv\tnot reachable here\n' >"${ADVISORY_ACCEPTED_FILE}"

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"accepted CVE-1: not reachable here"* ]]
  [[ "${output}" != *"WARN"* ]]
}

@test "accepting an advisory for one tool does not accept it for another" {
  printf 'CVE-1\tstep\tnot reachable here\n' >"${ADVISORY_ACCEPTED_FILE}"

  run "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"FAIL uv 0.10.4: 1 known"* ]]
  [[ "${output}" == *"WARN CVE-1 is accepted for step but no longer matches; remove it"* ]]
}

@test "a withdrawn advisory is ignored" {
  advisory GHSA-1 '["CVE-1"]' '{"withdrawn":"2026-01-01T00:00:00Z"}'
  advisory PYSEC-1 '["CVE-1"]' '{"withdrawn":"2026-01-01T00:00:00Z"}'

  run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
}

@test "a lookup that fails or comes back incomplete is never a pass" {
  touch "${OSV}/down"
  run "${SCRIPT}" --execute
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"OSV query failed"* ]]
  rm "${OSV}/down"

  printf '{"results":[{}]}\n' >"${OSV}/batch"
  run "${SCRIPT}" --execute
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"incomplete answer"* ]]

  printf '{"results":[{"next_page_token":"x"},{}]}\n' >"${OSV}/batch"
  run "${SCRIPT}" --execute
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"incomplete answer"* ]]

  printf '{"results":[{"vulns":[{"id":"GHSA-1"}]},{}]}\n' >"${OSV}/batch"
  printf '{}\n' >"${OSV}/GHSA-1.json"
  run "${SCRIPT}" --execute
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"GHSA-1 could not be read"* ]]
}

@test "a pin that cannot be found fails" {
  : >"${DEVCONTAINER_DOCKERFILE}"

  run "${SCRIPT}" --execute

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"uv: pin IMAGE:ghcr.io/astral-sh/uv not found"* ]]
}

@test "every devcontainer pin names its OSV package" {
  local versions="${REPO_ROOT}/.devcontainer/toolchain-versions.sh" pins pin missing=""
  pins="$(
    # pnpm is pinned to "none": it is not installed.
    sed -nE '/:-none\}/d; s/^([A-Z0-9_]+_(VERSION|REF))="\$\{.*/\1/p' "${versions}" | grep -v '_FEATURE_REF$'
    awk '/^DEVCONTAINER_ARKADE_TOOLS=\(/ { on = 1; next } on && /^\)/ { exit } on { gsub(/[" ]/, ""); sub(/=.*/, ""); print "ARKADE:" $0 }' "${versions}"
    sed -nE 's/^COPY --from=([^ ]+):[^ ]+ .*/IMAGE:\1/p' "${REPO_ROOT}/.devcontainer/Dockerfile"
  )"
  [ "$(wc -l <<<"${pins}")" -gt 25 ]

  for pin in ${pins}; do
    cut -f4 "${REPO_ROOT}/.devcontainer/advisory-sources.tsv" | grep -Fxq "${pin}" || missing="${missing} ${pin}"
  done
  [ -z "${missing}" ] || { echo "add to .devcontainer/advisory-sources.tsv:${missing}"; return 1; }
}

@test "every accepted advisory gives a tool and a reason" {
  run awk -F'\t' '!/^#/ && NF && (NF != 3 || $3 == "")' "${REPO_ROOT}/.devcontainer/advisory-accepted.tsv"

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "the script reads this repo's own files from any directory" {
  # Without the overrides the setup exports, and with the network answering "none".
  cat >"${BATS_TEST_TMPDIR}/bin/curl" <<'EOF'
#!/usr/bin/env bash
while [ "$1" != --data ]; do shift; done
jq '{results: [.queries[] | {}]}' "${2#@}"
EOF
  cd "${BATS_TEST_TMPDIR}"
  run env -u REPO_ROOT -u TOOLCHAIN_VERSIONS_FILE -u DEVCONTAINER_DOCKERFILE \
    -u ADVISORY_SOURCES_FILE -u ADVISORY_ACCEPTED_FILE "${SCRIPT}" --execute

  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" == *"OK   uv "[0-9]* ]]
}
