#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export GLOSSARY="${REPO_ROOT}/docs/ddd/ubiquitous-language.md"
}

section_occurrence_count() {
  local heading="$1"
  local pattern="$2"

  awk -v heading="${heading}" '
    $0 == heading { in_section=1; next }
    in_section && /^## / { exit }
    in_section { print }
  ' "${GLOSSARY}" | rg -o "${pattern}" | wc -l | tr -d '[:space:]'
}

# Rows are matched as fixed strings. As regexes these were written with `\\|`
# inside single quotes, which ripgrep reads as a literal backslash followed by
# alternation; one alternative was a bare `$`, so they matched any glossary.

@test "ubiquitous language auth method values match the glossary-approved enum vocabulary" {
  run grep -Fx -- '| auth method | the backend auth strategy | `none, api_key, jwt, azure_swa, apim, azure_ad`. |' "${GLOSSARY}"

  [ "${status}" -eq 0 ]
  [ "$(printf '%s\n' "${output}" | wc -l | tr -d '[:space:]')" -eq 1 ]
}

@test "ubiquitous language confines Easy Auth to the Identity And Access section" {
  total_count="$(rg -o 'Easy Auth' "${GLOSSARY}" | wc -l | tr -d '[:space:]')"
  identity_count="$(section_occurrence_count '## Identity And Access Language' 'Easy Auth')"

  [ "${total_count}" -eq 1 ]
  [ "${identity_count}" -eq 1 ]
}

@test "ubiquitous language treats lookup as a frontend orchestration term" {
  run grep -Fx -- "| lookup | the frontend's combined query over validation, private-range, Cloudflare, and subnet-info checks | Frontend orchestration term; not a backend domain concept pre-launch. |" "${GLOSSARY}"

  [ "${status}" -eq 0 ]

  run rg -n 'Useful application term, not yet a clear domain term' "${GLOSSARY}"

  [ "${status}" -eq 1 ]
}

@test "ubiquitous language ratifies variant adapter contracts" {
  for term in "variant adapter" "context" "contract" "lifecycle mode" "state scope"; do
    run rg -n "^\\| ${term} \\|" "${GLOSSARY}"

    [ "${status}" -eq 0 ]
  done
}
