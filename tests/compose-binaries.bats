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

@test "no compose file or script publishes a port on every interface" {
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import yaml

repo_root = Path(os.environ["REPO_ROOT"])


def tracked(*patterns: str) -> list[str]:
    return subprocess.check_output(["git", "ls-files", "--", *patterns], cwd=repo_root, text=True).split()


# The stacks carry demo logins, and every hostname they use resolves to 127.0.0.1.
published = 0
for name in tracked("*compose*.yml", "*compose*.yaml"):
    compose = yaml.safe_load((repo_root / name).read_text(encoding="utf-8")) or {}
    for service, body in (compose.get("services") or {}).items():
        assert body.get("network_mode") != "host", f"{name}: {service} uses the host network"
        for port in body.get("ports") or []:
            published += 1
            assert str(port).startswith("127.0.0.1:"), f"{name}: {service} publishes {port} on every interface"
assert published > 15, f"only {published} published ports found"

# "docker run -p PORT:PORT" is open to the network; "-p ADDRESS:PORT:PORT" is not.
flags = 0
for name in tracked("*.sh", "*Makefile", "*.mk"):
    text = (repo_root / name).read_text(encoding="utf-8")
    for flag in re.findall(r"""(?:^|[\s(])(?:-p|--publish)[ =]"?((?:\$\{\w+\}|[\w.]+):[^\s")]+)""", text):
        flags += 1
        assert flag.count(":") == 2, f"{name} publishes {flag} on every interface"
        assert not flag.startswith("0.0.0.0:"), f"{name} publishes {flag} on every interface"
assert flags >= 2, f"only {flags} docker run port flags found"

# The preflight has to probe the addresses compose will really bind.
preflight = (repo_root / "docker/compose/scripts/check-host-ports.sh").read_text(encoding="utf-8")
for check in ("edge-http", "edge-https", "dex-debug", "apim-health"):
    assert f'"{check}|127.0.0.1|' in preflight, f"{check} preflight does not probe 127.0.0.1"
assert "|0.0.0.0|" not in preflight

print("validated loopback-only published ports")
PY

  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  [[ "${output}" == *"validated loopback-only published ports"* ]]
}
