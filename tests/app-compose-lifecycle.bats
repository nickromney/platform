#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

@test "every app's down stops the services of every compose profile" {
  local compose app profile checked=0
  for compose in "${REPO_ROOT}"/apps/*/compose.yml; do
    app="$(dirname "${compose}")"
    while IFS= read -r profile; do
      [ -n "${profile}" ] || continue
      # Named here, so the answer does not depend on a compose plugin being found.
      run make -n -C "${app}" down COMPOSE_CMD="docker compose"
      [ "${status}" -eq 0 ]
      grep -Eq -- "--profile ${profile} .*down --remove-orphans|--profile ${profile} down --remove-orphans" <<<"${output}" ||
        { echo "${app}: down leaves the ${profile} profile running"; return 1; }
      checked=$((checked + 1))
    done < <(yq '[.services[].profiles // [] | .[]] | unique | .[]' "${compose}")
  done
  [ "${checked}" -ge 3 ]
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
  chmod +x "${stubs}/step"

  PATH="${stubs}:${PATH}" "${pki}/gen-certs.sh" --execute </dev/null
  local ca server
  ca="$(cat "${pki}/root-ca.crt")"
  server="$(cat "${pki}/server.crt")"

  PATH="${stubs}:${PATH}" run "${pki}/gen-certs.sh" --execute </dev/null
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  [ "$(cat "${pki}/root-ca.crt")" = "${ca}" ]
  [ "$(cat "${pki}/server.crt")" != "${server}" ]
  [ "$(cat "${pki}/server-fullchain.crt")" = "$(cat "${pki}/server.crt" "${pki}/root-ca.crt")" ]
}
