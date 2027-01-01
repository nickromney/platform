#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

# compose_args DIR TARGET WORD: the -f files and --profile names that target
# hands to compose, one per line.
compose_args() {
  # Named here, so the answer does not depend on a compose plugin being found.
  make -n -C "$1" "$2" COMPOSE_CMD="docker compose" | grep -E "^[^#]*docker compose .*\\b$3\\b" |
    grep -Eo -- '(-f|--profile) [^ ]+' | sort -u
}

@test "down stops everything that any up target of the same folder starts" {
  local dir target started stopped checked=0
  for dir in "${REPO_ROOT}"/apps/*/ "${REPO_ROOT}/docker/compose/"; do
    [ -f "${dir}compose.yml" ] || continue
    stopped="$(compose_args "${dir}" down down || true)"
    while IFS= read -r target; do
      started="$(compose_args "${dir}" "${target}" up || true)"
      run comm -23 <(printf '%s\n' "${started}") <(printf '%s\n' "${stopped:--f compose.yml}")
      [ -z "${output}" ] || { echo "${dir} ${target}: down leaves out ${output}"; return 1; }
      checked=$((checked + 1))
    done < <(grep -Eo '^up[a-z-]*:' "${dir}Makefile" | tr -d : | sort -u)
  done
  [ "${checked}" -ge 12 ]
}

@test "every compose file but an overlay has a project name of its own" {
  local compose names="" name
  while IFS= read -r compose; do
    name="$(yq '.name // ""' "${REPO_ROOT}/${compose}")"
    [[ "${name}" == platform-?* || "${name}" == kind-aks-ai-foundry ]] || { echo "${compose}: '${name}'"; return 1; }
    names+="${name}"$'\n'
  done < <(git -C "${REPO_ROOT}" ls-files | grep -E '(^|/)compose\.ya?ml$')
  [ -n "${names}" ]
  [ -z "$(printf '%s' "${names}" | sort | uniq -d)" ]

  # What looks for the containers of docker/compose goes by the same name.
  name="$(yq .name "${REPO_ROOT}/docker/compose/compose.yml")"
  grep -Fq "COMPOSE_PROJECT_NAME:-${name}}" "${REPO_ROOT}/docker/compose/scripts/check-host-ports.sh"
  [ "$(grep -c "COMPOSE_PROJECT_NAME=${name} " "${REPO_ROOT}/docker/compose/Makefile")" -eq 2 ]
  grep -Fq "docker compose -p ${name} ps" "${REPO_ROOT}/skills/verify-platform/scripts/control.sh"
}

# sentiment_certs: runs the certs target on a copy of the app whose generator
# only records that it ran.
sentiment_certs() {
  rm -rf "${BATS_TEST_TMPDIR:?}/generated"
  run make -C "${COPY}/apps/sentiment" certs
  [ "${status}" -eq 0 ]
}

@test "the sentiment TLS stack creates its certificates when they are missing or expired" {
  export COPY="${BATS_TEST_TMPDIR}/copy"
  local pki="${COPY}/apps/sentiment/pki"
  mkdir -p "${pki}"
  cp -R "${REPO_ROOT}/mk" "${REPO_ROOT}/scripts" "${COPY}/"
  cp "${REPO_ROOT}/apps/sentiment/Makefile" "${COPY}/apps/sentiment/"
  printf '#!/bin/sh\necho "$*" >"%s"\n' "${BATS_TEST_TMPDIR}/generated" >"${pki}/gen-certs.sh"
  chmod +x "${pki}/gen-certs.sh"

  sentiment_certs
  [ "$(cat "${BATS_TEST_TMPDIR}/generated")" = "--execute" ]

  openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=localhost -days 30 \
    -keyout "${pki}/server.key" -out "${pki}/server-fullchain.crt" 2>/dev/null
  sentiment_certs
  [ ! -e "${BATS_TEST_TMPDIR}/generated" ]

  openssl req -x509 -key "${pki}/server.key" -subj /CN=localhost -days -1 \
    -out "${pki}/server-fullchain.crt" 2>/dev/null ||
    printf 'not a certificate\n' >"${pki}/server-fullchain.crt"
  sentiment_certs
  [ -e "${BATS_TEST_TMPDIR}/generated" ]

  grep -Eq '^up-tls: prereqs certs ' "${REPO_ROOT}/apps/sentiment/Makefile"
}

@test "the sentiment certificate is renewed without a terminal, under the same CA" {
  local copy="${BATS_TEST_TMPDIR}/renewal" stubs="${BATS_TEST_TMPDIR}/stubs"
  local pki="${copy}/apps/sentiment/pki"
  mkdir -p "${pki}" "${copy}/scripts" "${stubs}"
  cp -R "${REPO_ROOT}/scripts/lib" "${copy}/scripts/"
  cp "${REPO_ROOT}/apps/sentiment/pki/gen-certs.sh" "${pki}/"
  # step certificate create SUBJECT CRT KEY: like the real one, it asks on
  # /dev/tty before it replaces a file, unless it is given --force.
  cat >"${stubs}/step" <<'EOF'
#!/usr/bin/env bash
subject="$3" crt="$4" key="$5"
if [ -e "${crt}" ] && [[ " $* " != *" --force "* ]]; then
  echo "error allocating terminal: open /dev/tty" >&2
  exit 1
fi
echo "${subject} ${RANDOM}${RANDOM}" | tee "${crt}" >"${key}"
EOF
  printf '#!/bin/sh\necho "sha1 Fingerprint=AB:CD:12"\n' >"${stubs}/openssl"
  chmod +x "${stubs}/step" "${stubs}/openssl"

  PATH="${stubs}:${PATH}" "${pki}/gen-certs.sh" --execute </dev/null
  local ca server
  ca="$(cat "${pki}/root-ca.crt")"
  server="$(cat "${pki}/server.crt")"

  PATH="${stubs}:${PATH}" run "${pki}/gen-certs.sh" --execute </dev/null
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [ "$(cat "${pki}/root-ca.crt")" = "${ca}" ]
  [ "$(cat "${pki}/server.crt")" != "${server}" ]
  [ "$(cat "${pki}/server-fullchain.crt")" = "$(cat "${pki}/server.crt" "${pki}/root-ca.crt")" ]
  # The CA is offered to one person's keychain, for web pages only.
  [[ "${output}" == *"security add-trusted-cert -r trustRoot -p ssl"*"login.keychain-db"* ]]
  # The undo names this CA by its own fingerprint, so it cannot run with an empty one.
  [[ "${output}" == *"security delete-certificate -t "*"-Z ABCD12 "*"login.keychain-db"* ]]
  [[ "${output}" != *sudo* ]]

  printf '#!/bin/sh\nexit 1\n' >"${stubs}/openssl"
  PATH="${stubs}:${PATH}" run "${pki}/gen-certs.sh" --execute </dev/null
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [[ "${output}" != *delete-certificate* ]]
  [[ "${output}" == *"Keychain Access"* ]]
}

@test "a preview of a compose smoke test does not touch the running stack" {
  local script flag checked=0
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\necho "$*" >>"%s"\n' "${BATS_TEST_TMPDIR}/docker.log" >"${BATS_TEST_TMPDIR}/bin/docker"
  chmod +x "${BATS_TEST_TMPDIR}/bin/docker"
  : >"${BATS_TEST_TMPDIR}/docker.log"
  for script in "${REPO_ROOT}"/apps/*/tests/compose-smoke*.sh; do
    for flag in --dry-run --help; do
      run env PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" bash "${script}" "${flag}"
      [ ! -s "${BATS_TEST_TMPDIR}/docker.log" ] || { echo "${script} ${flag}: $(cat "${BATS_TEST_TMPDIR}/docker.log")"; return 1; }
    done
    checked=$((checked + 1))
  done
  [ "${checked}" -ge 7 ]
}

@test "no compose command removes orphans" {
  run git -C "${REPO_ROOT}" grep -n -e --remove-orphans -- apps docker experiments mk scripts skills
  [ "${status}" -eq 1 ]
}
