#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

@test "docker compose up and build targets build the compose binaries before compose up" {
  for target in build up up-dev up-uat up-all; do
    # Naming the backend keeps this dry run off the Docker daemon, which
    # compose-backend.sh would otherwise need running to print anything.
    run make -C "${REPO_ROOT}/docker/compose" -n COMPOSE_CMD="docker compose" "${target}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"GOARCH=amd64"*"-C ../../apps/apim-simulator/app build-linux"* ]]
    [[ "${output}" == *"GOARCH=amd64"*"-C ../../apps/subnetcalc/app build-linux"* ]]

    binaries_line="$(printf '%s\n' "${output}" | grep -n 'build-linux' | head -1 | cut -d: -f1)"
    compose_line="$(printf '%s\n' "${output}" | grep -n 'docker compose' | tail -1 | cut -d: -f1)"
    [ -n "${binaries_line}" ]
    [ -n "${compose_line}" ]
    [ "${binaries_line}" -lt "${compose_line}" ]
  done
}

@test "docker compose binary GOARCH matches the platform pinned on the app images" {
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
from __future__ import annotations

import os
from pathlib import Path

import yaml

repo_root = Path(os.environ["REPO_ROOT"])
compose = yaml.safe_load((repo_root / "docker/compose/compose.yml").read_text(encoding="utf-8"))
platforms = {svc["platform"] for svc in compose["services"].values() if "platform" in svc}
assert platforms == {"linux/amd64"}, f"compose platforms drifted from GOARCH=amd64: {sorted(platforms)}"

for service in ("apim-simulator", "subnetcalc-api-dev", "subnetcalc-frontend-dev"):
    assert compose["services"][service]["platform"] == "linux/amd64"

print("validated compose binary GOARCH matches image platform")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated compose binary GOARCH matches image platform"* ]]
}

@test "docker compose publishes the Dex and APIM debug ports on loopback only" {
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
from __future__ import annotations

import os
from pathlib import Path

import yaml

repo_root = Path(os.environ["REPO_ROOT"])
compose = yaml.safe_load((repo_root / "docker/compose/compose.yml").read_text(encoding="utf-8"))
for service in ("dex", "apim-simulator"):
    for port in compose["services"][service]["ports"]:
        assert port.startswith("127.0.0.1:"), f"{service} publishes {port} on every interface"

# The preflight has to probe the address compose will really bind.
preflight = (repo_root / "docker/compose/scripts/check-host-ports.sh").read_text(encoding="utf-8")
for check in ("dex-debug", "apim-health"):
    assert f'"{check}|127.0.0.1|' in preflight, f"{check} preflight does not probe 127.0.0.1"

print("validated loopback-only debug ports")
PY

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"validated loopback-only debug ports"* ]]
}
