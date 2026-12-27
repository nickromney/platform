#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../../scripts/lib/shell-cli.sh"

fail() {
  echo "ensure-local-image-cache: $*" >&2
  exit 1
}

ok() {
  echo "OK   $*"
}

# An IPv6 address may come with or without its brackets.
cache_bind_address="${CACHE_BIND_ADDRESS:-}"
cache_bind_address="${cache_bind_address#\[}"
cache_bind_address="${cache_bind_address%\]}"

# 0.0.0.0 is every IPv4 address of this machine and :: every IPv6 one, which can
# also be spelt 0:0:0:0:0:0:0:0 or ::0.
[[ ! "${cache_bind_address}" =~ ^[0:]*:[0:]*:[0:]*$ ]] || cache_bind_address="::"

# Where this script and the image builders reach the registry. It has to be an
# address the registry is published on, so it follows CACHE_BIND_ADDRESS.
default_push_host() {
  case "${cache_bind_address}" in
    ""|0.0.0.0) echo "127.0.0.1:5002" ;;
    ::) echo "[::1]:5002" ;;
    *:*) echo "[${cache_bind_address}]:5002" ;;
    *) echo "${cache_bind_address}:5002" ;;
  esac
}

cache_push_host="${CACHE_PUSH_HOST:-$(default_push_host)}"
cache_container_name="${CACHE_CONTAINER_NAME:-platform-local-image-cache}"
cache_container_image="${CACHE_CONTAINER_IMAGE:-registry:2}"
cache_node_network="${CACHE_NODE_NETWORK:-}"
port="${cache_push_host##*:}"

# A named volume rather than the anonymous one registry:2 declares. Anonymous
# volumes are opaque in `docker volume ls`, and whether `docker system prune
# --volumes` removes one depends on if the container happened to be running, so
# the cache could survive a clean that looked total. That is not hypothetical:
# it made a "from scratch" rebuild measure 13m36s when the real cold figure is
# 20m07s. A named volume makes the cache visible and deliberate to remove.
cache_volume_name="${CACHE_VOLUME_NAME:-platform-local-image-cache-data}"

# registry:2 warns on every start without this, and the warning is legitimate:
# the secret signs upload state, so it has to be stable across restarts or an
# in-flight layer upload breaks when the container recycles. Derived from the
# container name so it is deterministic rather than a checked-in credential;
# this registry holds no secrets.
cache_http_secret="${CACHE_HTTP_SECRET:-$(printf '%s' "platform-image-cache-${cache_container_name}" | LC_ALL=C shasum -a 256 | cut -d' ' -f1)}"

# shellcheck disable=SC2329 # invoked by name through the shell_cli_* helpers
usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute]

Ensures the local Docker registry cache container exists and is reachable.

The registry has no login, so it is published only on addresses that belong to
this machine: loopback under Docker Desktop, and with any other daemon loopback
plus the IPv4 gateways of Docker's default bridge and of CACHE_NODE_NETWORK,
which is where containers find the host. A container that an earlier run
published differently is replaced; its images are in a named volume and stay.

Environment:
  CACHE_PUSH_HOST     host:port used to reach the registry. Default
                      127.0.0.1:5002, or CACHE_BIND_ADDRESS:5002 when that is a
                      single address. An address, localhost or
                      host.docker.internal is refused when the registry would
                      not be published where it leads.
  CACHE_BIND_ADDRESS  The one IP address to publish on instead. 0.0.0.0 opens
                      the registry to the network over IPv4, and :: over IPv6.
  CACHE_NODE_NETWORK  Docker network the cluster nodes are on, created if it is
                      missing. "make -C kubernetes/kind" sets it to kind.

$(shell_cli_standard_options)
EOF
}

shell_cli_handle_standard_no_args usage "would ensure the local image cache ${cache_container_name} is reachable on ${cache_push_host}" "$@"

command -v curl >/dev/null 2>&1 || fail "curl not found in PATH"
command -v docker >/dev/null 2>&1 || fail "docker not found in PATH"

validate_addresses() {
  [[ "${cache_push_host}" == *:* && "${port}" =~ ^[0-9]{1,5}$ ]] ||
    fail "CACHE_PUSH_HOST must be host:port, got '${cache_push_host}'"
  [[ -n "${cache_bind_address}" ]] || return 0
  [[ "${cache_bind_address}" =~ ^[0-9]+(\.[0-9]+){3}$ || "${cache_bind_address}" =~ ^[0-9a-fA-F:.]*:[0-9a-fA-F.]*:[0-9a-fA-F:.]*$ ]] ||
    fail "CACHE_BIND_ADDRESS must be an IP address, got '${cache_bind_address}'"
}

# push_address NAME: the address NAME leads to, or nothing when only trying it
# can tell. A devcontainer pushes to host.docker.internal, which is the host's
# loopback under Docker Desktop and the default bridge with any other daemon.
push_address() {
  case "$1" in
    localhost) echo 127.0.0.1 ;;
    host.docker.internal)
      if [[ "$(docker_system)" == "Docker Desktop" ]]; then
        echo 127.0.0.1
      else
        ipv4_gateway bridge
      fi
      ;;
    *:*) echo "$1" ;;
    *[!0-9.]*) ;;
    *) echo "$1" ;;
  esac
}

# A registry published on other addresses would never answer the check below.
require_reachable_push_host() {
  local push_name="${cache_push_host%:*}" address every=0.0.0.0

  push_name="${push_name#\[}"
  address="$(push_address "${push_name%\]}")"
  [[ -n "${address}" ]] || return 0
  [[ "${address}" != *:* ]] || every=::
  grep -Fqx -e "${address}" -e "${every}" <<<"${wanted}" ||
    fail "CACHE_PUSH_HOST ${cache_push_host} would not answer: the registry is published on $(paste -sd ' ' - <<<"${wanted}"); set CACHE_PUSH_HOST=$(default_push_host) or leave it unset"
}

registry_answers() { curl -fsS "http://${cache_push_host}/v2/" >/dev/null 2>&1; }

docker_system() { docker info --format '{{.OperatingSystem}}' 2>/dev/null || true; }

ipv4_gateway() {
  docker network inspect "$1" -f '{{range .IPAM.Config}}{{.Gateway}}{{"\n"}}{{end}}' 2>/dev/null |
    grep -E '^[0-9]+\.' | head -n 1 || true
}

# The addresses to publish on, one per line.
bind_addresses() {
  local docker_os gateway

  if [[ -n "${cache_bind_address}" ]]; then
    echo "${cache_bind_address}"
    return
  fi

  docker_os="$(docker_system)"
  [[ -n "${docker_os}" ]] ||
    fail "docker did not say which system it runs on, so the safe address to publish on is unknown; retry, or set CACHE_BIND_ADDRESS"

  echo "127.0.0.1"
  # Docker Desktop forwards host.docker.internal to the host's loopback.
  [[ "${docker_os}" == "Docker Desktop" ]] && return

  gateway="$(ipv4_gateway bridge)"
  [[ -z "${gateway}" ]] || echo "${gateway}"
  [[ -n "${cache_node_network}" ]] || return 0
  if ! docker network inspect "${cache_node_network}" >/dev/null 2>&1; then
    # What kind itself creates on a host without IPv6; kind uses it as it is.
    docker network create -d bridge -o com.docker.network.bridge.enable_ip_masquerade=true \
      "${cache_node_network}" >/dev/null || fail "could not create the docker network ${cache_node_network}"
  fi
  gateway="$(ipv4_gateway "${cache_node_network}")"
  [[ -n "${gateway}" ]] || fail "the docker network ${cache_node_network} has no IPv4 gateway for the nodes to reach the registry on"
  echo "${gateway}"
}

# Succeeds unless our own container is published on the wrong addresses.
published_as_wanted() {
  local published address

  published="$(docker container inspect \
    -f '{{if .State.Running}}{{range .HostConfig.PortBindings}}{{range .}}[{{.HostIp}}]{{"\n"}}{{end}}{{end}}{{end}}' \
    "${cache_container_name}" 2>/dev/null)" || return 0
  # Stopped: whatever answers is some other registry.
  [[ -n "${published}" ]] || return 0
  while IFS= read -r address; do
    grep -Fqx "[${address}]" <<<"${published}" || return 1
  done <<<"${wanted}"
  [[ "${cache_bind_address}" == "0.0.0.0" || "${cache_bind_address}" == "::" ]] || ! grep -Eqx '\[(0\.0\.0\.0|::)?\]' <<<"${published}"
}

validate_addresses
docker info >/dev/null 2>&1 || fail "docker daemon not reachable"
wanted="$(bind_addresses)"
wanted="$(awk '!seen[$0]++' <<<"${wanted}")"

if registry_answers && published_as_wanted; then
  ok "image cache available at http://${cache_push_host}/v2/"
  exit 0
fi

require_reachable_push_host
docker rm -f "${cache_container_name}" >/dev/null 2>&1 || true
if lsof -nP -iTCP:"${port}" -sTCP:LISTEN >/dev/null 2>&1; then
  fail "port ${port} is already in use and is not responding as a registry cache at http://${cache_push_host}/v2/"
fi
docker volume create "${cache_volume_name}" >/dev/null 2>&1 || true

publish_args=()
while IFS= read -r address; do
  [[ "${address}" == *:* ]] && address="[${address}]"
  publish_args+=(-p "${address}:${port}:5000")
done <<<"${wanted}"

docker run -d \
  --name "${cache_container_name}" \
  --restart unless-stopped \
  "${publish_args[@]}" \
  -v "${cache_volume_name}:/var/lib/registry" \
  -e "REGISTRY_HTTP_SECRET=${cache_http_secret}" \
  "${cache_container_image}" >/dev/null

for _ in $(seq 1 20); do
  if registry_answers; then
    ok "started image cache ${cache_container_name} on ${cache_push_host}, published on $(paste -sd ' ' - <<<"${wanted}")"
    exit 0
  fi
  sleep 1
done

fail "timed out waiting for registry cache ${cache_container_name} at http://${cache_push_host}/v2/"
