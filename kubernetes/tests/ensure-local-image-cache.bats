#!/usr/bin/env bats

# The fakes keep the container's state in a file, and curl answers only on an
# address the container is published on. A fake that always answers hides the
# mistake this script is most likely to make.
setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export SCRIPT="${REPO_ROOT}/kubernetes/scripts/ensure-local-image-cache.sh"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${TEST_BIN}"
  unset CACHE_BIND_ADDRESS CACHE_PUSH_HOST CACHE_NODE_NETWORK CACHE_CONTAINER_NAME
  export FAKE_DOCKER_OS="Docker Desktop"
  fresh_machine

  # "none" in the published file means there is no container.
  cat >"${TEST_BIN}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${STATE}/log"
case "$1 $2" in
  "info ") exit 0 ;;
  "info --format")
    [[ -z "${FAKE_DOCKER_OS_FAILS:-}" ]] || exit 1
    printf '%s\n' "${FAKE_DOCKER_OS}"
    ;;
  "network inspect") cat "${STATE}/network-$3" 2>/dev/null || exit 1 ;;
  "network create") printf 'fd00::1\n172.18.0.1\n' >"${STATE}/network-${*: -1}" ;;
  "container inspect")
    [[ "$(cat "${STATE}/published")" != none ]] || exit 1
    cat "${STATE}/published"
    ;;
  "rm -f") echo none >"${STATE}/published" ;;
  "run -d")
    addresses=""
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == "-p" ]]; then
        address="${2%:*:*}"
        address="${address#\[}"
        addresses+="[${address%\]}]"$'\n'
      fi
      shift
    done
    printf '%s' "${addresses}" >"${STATE}/published"
    ;;
esac
STUB
  cat >"${TEST_BIN}/curl" <<'STUB'
#!/usr/bin/env bash
[[ -z "${FAKE_OTHER_REGISTRY:-}" ]] || exit 0
host="${*: -1}"
host="${host#http://}"
host="${host%/v2/}"
host="${host%:*}"
host="${host#\[}"
host="${host%\]}"
[[ "${host}" != localhost ]] || host=127.0.0.1
if [[ "${host}" == host.docker.internal ]]; then
  [[ "${FAKE_DOCKER_OS}" == "Docker Desktop" ]] && host=127.0.0.1 || host="$(cat "${STATE}/network-bridge")"
fi
# A wildcard answers for its own IP version only.
every='[0.0.0.0]'
[[ "${host}" != *:* ]] || every='[::]'
grep -Fqx -e "[${host}]" -e "${every}" "${STATE}/published"
STUB
  cat >"${TEST_BIN}/lsof" <<'STUB'
#!/usr/bin/env bash
exit "${FAKE_LSOF_STATUS:-1}"
STUB
  cat >"${TEST_BIN}/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "${TEST_BIN}/docker" "${TEST_BIN}/curl" "${TEST_BIN}/lsof" "${TEST_BIN}/sleep"
  export PATH="${TEST_BIN}:${PATH}"
}

# No registry container and no kind network yet.
fresh_machine() {
  STATE="$(mktemp -d "${BATS_TEST_TMPDIR}/state.XXXXXX")"
  export STATE
  echo 172.17.0.1 >"${STATE}/network-bridge"
  echo none >"${STATE}/published"
}

fail() {
  echo "$*" >&2
  return 1
}

published() { tr -d '[]' <"${STATE}/published" | paste -sd ' ' -; }
runs() { grep -c '^run ' "${STATE}/log" || true; }

@test "the image cache publishes on loopback only under Docker Desktop" {
  CACHE_NODE_NETWORK=kind run "${SCRIPT}" --execute

  [ "${status}" -eq 0 ]
  [ "$(published)" = "127.0.0.1" ]
  [ ! -e "${STATE}/network-kind" ]
}

@test "any other daemon publishes on this machine's own addresses, never on all of them" {
  local os
  for os in "Ubuntu 24.04.3 LTS" "OrbStack" "Alpine Linux v3.23" "Arch Linux"; do
    fresh_machine
    FAKE_DOCKER_OS="${os}" CACHE_NODE_NETWORK=kind run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ] || fail "${os}: ${output}"
    [ "$(published)" = "127.0.0.1 172.17.0.1 172.18.0.1" ] || fail "${os}: $(published)"
    # A second run finds the network and the container as they should be.
    FAKE_DOCKER_OS="${os}" CACHE_NODE_NETWORK=kind run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ]
    [ "$(runs)" -eq 1 ]
    [ "$(grep -c '^network create .* kind$' "${STATE}/log")" -eq 1 ]
  done
}

@test "without a node network, no network is created" {
  # Lima nodes reach the host's loopback.
  FAKE_DOCKER_OS="Arch Linux" run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [ "$(published)" = "127.0.0.1 172.17.0.1" ]
  run grep '^network create' "${STATE}/log"
  [ "${status}" -ne 0 ]
}

@test "an address that two networks share is published once" {
  FAKE_DOCKER_OS="Arch Linux" CACHE_NODE_NETWORK=bridge run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [ "$(published)" = "127.0.0.1 172.17.0.1" ]
}

@test "a node network without an IPv4 gateway is refused rather than left unreachable" {
  echo 'fd00::1' >"${STATE}/network-kind"
  FAKE_DOCKER_OS="Arch Linux" CACHE_NODE_NETWORK=kind run "${SCRIPT}" --execute

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"has no IPv4 gateway"* ]]
  [ "$(runs)" -eq 0 ]
}

@test "the registry is not published when docker does not name its system" {
  FAKE_DOCKER_OS_FAILS=1 run "${SCRIPT}" --execute
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"set CACHE_BIND_ADDRESS"* ]]

  FAKE_DOCKER_OS="" run "${SCRIPT}" --execute
  [ "${status}" -ne 0 ]
  [ "$(runs)" -eq 0 ]

  # The setting it names is a way out.
  FAKE_DOCKER_OS_FAILS=1 CACHE_BIND_ADDRESS=127.0.0.1 run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
}

@test "CACHE_BIND_ADDRESS alone is enough: the readiness check follows it" {
  local bind probe bare
  while read -r bind probe; do
    fresh_machine
    CACHE_BIND_ADDRESS="${bind}" run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ] || fail "${bind}: ${output}"
    bare="${bind#\[}"
    [[ "${output}" == *"on ${probe}, published on ${bare%\]}" ]] || fail "${bind}: ${output}"
  done <<'CASES'
172.18.0.1 172.18.0.1:5002
0.0.0.0 127.0.0.1:5002
127.0.0.1 127.0.0.1:5002
127.0.0.2 127.0.0.2:5002
fd00::5 [fd00::5]:5002
[fd00::5] [fd00::5]:5002
:: [::1]:5002
[::] [::1]:5002
CASES
}

@test "CACHE_PUSH_HOST that no published address answers is refused, and nothing is replaced" {
  local bind push
  while read -r bind push; do
    [ "${bind}" != default ] || bind=""
    CACHE_BIND_ADDRESS="${bind}" CACHE_PUSH_HOST="${push}" run "${SCRIPT}" --execute
    [ "${status}" -ne 0 ] || fail "${bind} ${push} was accepted"
    [[ "${output}" == *"${push} would not answer: the registry is published on ${bind:-127.0.0.1};"* ]] || fail "${output}"
  done <<'CASES'
172.18.0.1 127.0.0.1:5002
172.18.0.1 localhost:5002
127.0.0.1 172.18.0.1:5002
fd00::5 [::1]:5002
default 192.168.64.1:5002
172.18.0.1 host.docker.internal:5002
:: 127.0.0.1:5002
0.0.0.0 [::1]:5002
CASES
  run grep -E '^(run|rm) ' "${STATE}/log"
  [ "${status}" -ne 0 ]
}

@test "malformed addresses are refused before docker runs" {
  local value
  for value in 5002 host.docker.internal 127.0.0.1: 127.0.0.1:port; do
    CACHE_PUSH_HOST="${value}" run "${SCRIPT}" --execute
    [ "${status}" -ne 0 ] || fail "${value} was accepted"
    [[ "${output}" == *"CACHE_PUSH_HOST must be host:port"* ]] || fail "${output}"
  done
  for value in localhost all "127.0.0.1 0.0.0.0" 127.0.0.1:5002; do
    CACHE_BIND_ADDRESS="${value}" run "${SCRIPT}" --execute
    [ "${status}" -ne 0 ] || fail "${value} was accepted"
    [[ "${output}" == *"CACHE_BIND_ADDRESS must be an IP address"* ]] || fail "${value}: ${output}"
  done
  [ ! -e "${STATE}/log" ]
}

@test "compatible CACHE_BIND_ADDRESS and CACHE_PUSH_HOST pairs work" {
  local bind push
  while read -r bind push; do
    fresh_machine
    CACHE_BIND_ADDRESS="${bind}" CACHE_PUSH_HOST="${push}" run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ] || fail "${bind} ${push}: ${output}"
  done <<'CASES'
127.0.0.1 localhost:5002
127.0.0.1 host.docker.internal:5002
172.18.0.1 172.18.0.1:6000
0.0.0.0 172.18.0.1:5002
0.0.0.0 host.docker.internal:5002
:: [fd00::5]:5002
CASES
}

@test "a devcontainer's push host is checked against where that name leads" {
  # With any daemon but Docker Desktop it is the default bridge.
  FAKE_DOCKER_OS="Arch Linux" CACHE_PUSH_HOST=host.docker.internal:5002 run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ] || fail "${output}"

  fresh_machine
  FAKE_DOCKER_OS="Arch Linux" CACHE_BIND_ADDRESS=127.0.0.1 CACHE_PUSH_HOST=host.docker.internal:5002 run "${SCRIPT}" --execute
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"host.docker.internal:5002 would not answer: the registry is published on 127.0.0.1;"* ]] || fail "${output}"
  [ "$(runs)" -eq 0 ]
}

@test "every spelling of the IPv6 wildcard is the same address" {
  local bind
  for bind in :: '[::]' ::0 0::0 0:0:0:0:0:0:0:0; do
    fresh_machine
    CACHE_BIND_ADDRESS="${bind}" run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ] || fail "${bind}: ${output}"
    [ "$(published)" = "::" ] || fail "${bind}: $(published)"
  done
}

@test "a container an earlier run opened to the network is replaced, keeping its images" {
  local before
  # Docker records a publish without an address as an empty one.
  for before in '[0.0.0.0]' '[]' '[::]' '[127.0.0.1][0.0.0.0]'; do
    fresh_machine
    printf '%s\n' "${before//][/]$'\n'[}" >"${STATE}/published"
    FAKE_OTHER_REGISTRY=1 run "${SCRIPT}" --execute
    [ "${status}" -eq 0 ] || fail "${before}: ${output}"
    [ "$(published)" = "127.0.0.1" ] || fail "${before} left $(published)"
    grep -Fq -- '-v platform-local-image-cache-data:/var/lib/registry' "${STATE}/log"
  done

  # Now it is right, so it is left alone.
  run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"image cache available"* ]]
  [ "$(runs)" -eq 1 ]
}

@test "a registry opened to the network on request stays that way" {
  echo '[0.0.0.0]' >"${STATE}/published"
  CACHE_BIND_ADDRESS=0.0.0.0 run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"image cache available"* ]]
  [ "$(runs)" -eq 0 ]
}

@test "a registry that is not this container is used as it is" {
  FAKE_OTHER_REGISTRY=1 run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"image cache available"* ]]

  # Our own container is there but stopped, so it lists no addresses.
  : >"${STATE}/published"
  FAKE_OTHER_REGISTRY=1 run "${SCRIPT}" --execute
  [ "${status}" -eq 0 ]
  [ "$(runs)" -eq 0 ]
}

@test "something else on the port stops the script" {
  FAKE_LSOF_STATUS=0 run "${SCRIPT}" --execute
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"port 5002 is already in use"* ]]
  [ "$(runs)" -eq 0 ]
}
