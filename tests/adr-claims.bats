#!/usr/bin/env bats
# shellcheck shell=bash

# Executable forms of claims the ADRs under docs/adr make and no other suite
# already enforced. Each test names its ADR; the ADR's "Verified by" line
# points back here. A claim that is enforced elsewhere stays there -- this file
# only holds what was prose.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export REPO_ROOT
}

# Non-test Go sources under the given directories, one per line. Untracked
# files count: the gate runs on the working tree, before anything is committed.
go_sources() {
  git -C "${REPO_ROOT}" ls-files --cached --others --exclude-standard -- "$@" | grep -E '\.go$' | grep -Ev '_test\.go$'
}

# --- Every ADR: the record names its checks, and the checks exist ------------

@test "every ADR has a Verified by section whose named checks exist" {
  # An ADR's "Verified by" bullets cite `path` -- "test name"; "test name".
  # A renamed or deleted test would otherwise leave the record pointing at
  # nothing, which reads the same as being enforced.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import os
import re
from pathlib import Path

root = Path(os.environ["REPO_ROOT"])
adrs = sorted((root / "docs/adr").glob("[0-9][0-9][0-9][0-9]-*.md"))
assert len(adrs) >= 16, f"found only {len(adrs)} ADRs"

GROUP = re.compile(r"`([^`]+\.(?:bats|go))` — ((?:\"[^\"]+\"(?:; )?)+)")
problems, cited = [], 0
for adr in adrs:
    text = adr.read_text(encoding="utf-8")
    if "\n## Verified by\n" not in text:
        problems.append(f"{adr.name}: no Verified by section")
        continue
    section = text.split("\n## Verified by\n", 1)[1].split("\n## ", 1)[0]
    groups = GROUP.findall(section)
    if not groups:
        problems.append(f"{adr.name}: Verified by cites no check")
    for path, names in groups:
        target = root / path
        if not target.is_file():
            problems.append(f"{adr.name}: {path} does not exist")
            continue
        source = target.read_text(encoding="utf-8")
        for name in re.findall(r"\"([^\"]+)\"", names):
            cited += 1
            needle = f'@test "{name}" {{' if path.endswith(".bats") else f"func {name}(t *testing.T)"
            if needle not in source:
                problems.append(f"{adr.name}: {path} has no check named {name!r}")

assert not problems, "\n".join(problems)
assert cited >= 60, f"only {cited} checks cited across the ADRs"
print(f"{len(adrs)} ADRs cite {cited} existing checks")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"existing checks"* ]]
}

# --- ADR 0003: domain cores stay separate from identity and mediation -------

@test "ADR 0003: identity enters subnetcalc and sentiment only at the server boundary" {
  # Token verification is a supporting context. The files that hold the
  # network-analysis and comment-classification rules must not import it;
  # only the HTTP server wiring and the process entrypoint may.
  local app importers allowed
  for app in subnetcalc sentiment; do
    importers="$(cd "${REPO_ROOT}" && go_sources "apps/${app}/app" | xargs grep -lE '"(platform\.local/idpauth|github\.com/coreos/go-oidc[^"]*)"' | LC_ALL=C sort)"
    allowed="$(printf '%s\n' "apps/${app}/app/cmd/${app}/main.go" "apps/${app}/app/internal/app/server.go" | LC_ALL=C sort)"
    [ "${importers}" = "${allowed}" ] || {
      echo "${app}: identity imports outside the boundary files:" >&2
      echo "${importers}" >&2
      false
    }
  done
}

@test "ADR 0003: lookup stays a frontend orchestration term, out of the subnetcalc backend" {
  run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- apps/subnetcalc/app | grep -E '\.go$' | grep -Ev '_test\.go$' | xargs grep -inE 'lookup'"

  [ "${status}" -eq 1 ] || {
    echo "${output}" >&2
    false
  }
}

@test "ADR 0003 and 0007: APIM is mediation config for the apps, never a Go dependency in either direction" {
  # "APIM remains a separate language at the boundary" and "a supporting
  # context, not a Shared Kernel with Subnetcalc".
  run bash -c "cd '${REPO_ROOT}' && grep -nE 'apim' apps/subnetcalc/app/go.mod apps/sentiment/app/go.mod"
  [ "${status}" -eq 1 ]

  run bash -c "cd '${REPO_ROOT}' && grep -nE 'subnetcalc|sentiment' apps/apim-simulator/app/go.mod"
  [ "${status}" -eq 1 ]

  run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- apps/subnetcalc/app apps/sentiment/app | grep -E '\.go$' | grep -Ev '_test\.go$' | xargs grep -ilE 'apim'"
  [ "${status}" -eq 1 ] || {
    echo "app domain code names APIM: ${output}" >&2
    false
  }
}

# --- ADR 0006: root make is a router, the TUI a thin UI ---------------------

@test "ADR 0006: the root Makefile invokes no stack tool directly" {
  # Root make is "the router and command catalog, not the place for
  # stack-specific mutation logic". A recipe that calls a cluster or IaC tool
  # itself has moved that logic up out of the variant subtree.
  local offenders
  offenders="$(
    grep -nE "^$(printf '\t')" "${REPO_ROOT}/Makefile" \
      | grep -vE "^[0-9]+:$(printf '\t')+(@?(echo|printf)[[:space:]]|')" \
      | grep -E '(^|[^A-Za-z0-9_./-])(kubectl|terraform|tofu|terragrunt|helm|limactl|kind|k3d|docker|podman)[[:space:]]+[a-z-]' || true
  )"
  # The recipes exist to be scanned; an empty Makefile would pass vacuously.
  [ "$(grep -cE "^$(printf '\t')" "${REPO_ROOT}/Makefile")" -ge 50 ]

  [ -z "${offenders}" ] || {
    echo "root Makefile runs a stack tool itself:" >&2
    echo "${offenders}" >&2
    false
  }
}

@test "ADR 0006: the TUI reads status through platform-status and detects no runtime itself" {
  # "platform-tui is a thin command UI over the status JSON and action set":
  # it may execute the status and workflow scripts, never the runtimes.
  run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- tools/platform-tui | grep -E '\.go$' | grep -Ev '_test\.go$' | xargs grep -nE 'exec\.Command(Context)?\('"
  [ "${status}" -eq 0 ]

  local offenders=""
  while IFS= read -r line; do
    case "${line}" in
      *"exec.Command(statusScript,"* | *"exec.Command(cfg.WorkflowScript,"* | *"exec.Command(m.cfg.WorkflowScript,"*) ;;
      *) offenders+="${line}"$'\n' ;;
    esac
  done <<<"${output}"

  [ -z "${offenders}" ] || {
    echo "platform-tui executes something other than the status and workflow scripts:" >&2
    echo "${offenders}" >&2
    false
  }
}

# --- ADR 0007 (supersedes 0005): APIM simulator is integrated, not vendored --

@test "ADR 0007: the vendored APIM subtree and its metadata stay removed and unreferenced" {
  [ ! -e "${REPO_ROOT}/apps/subnetcalc/apim-simulator" ]
  [ ! -e "${REPO_ROOT}/apps/subnetcalc/apim-simulator.vendor.json" ]

  # History (docs/, the docs site's cleanup plan) may name the old paths; code,
  # config and tests may not. This file names them to forbid them.
  run git -C "${REPO_ROOT}" grep --untracked -nE 'apps/subnetcalc/apim-simulator|apim-simulator\.vendor\.json' -- . \
    ':!docs' ':!sites/docs/content' ':!tests/adr-claims.bats'

  [ "${status}" -eq 1 ] || {
    echo "${output}" >&2
    false
  }
}

@test "ADR 0007: compose and the image catalog both build APIM from apps/apim-simulator" {
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import json
import os
from pathlib import Path

import yaml

root = Path(os.environ["REPO_ROOT"])
compose = yaml.safe_load((root / "docker/compose/compose.yml").read_text(encoding="utf-8"))
context = compose["services"]["apim-simulator"]["build"]["context"]
resolved = (root / "docker/compose" / context).resolve()
assert resolved == (root / "apps/apim-simulator").resolve(), f"compose builds APIM from {context}"

catalog = json.loads((root / "kubernetes/workflow/image-catalog.json").read_text(encoding="utf-8"))


def walk(node):
    if isinstance(node, dict):
        yield node
        for value in node.values():
            yield from walk(value)
    elif isinstance(node, list):
        for value in node:
            yield from walk(value)


contexts = {
    node["context"]
    for node in walk(catalog)
    if isinstance(node.get("context"), str) and "apim-simulator" in json.dumps(node)
}
assert contexts == {"apps/apim-simulator"}, f"image catalog APIM contexts: {sorted(contexts)}"
print("APIM builds from apps/apim-simulator")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"APIM builds from apps/apim-simulator"* ]]
}

# --- ADR 0009: idpauth is the auth+HTTP integration layer -------------------

@test "ADR 0009: apphttp never depends on idpauth and grows no auth middleware" {
  run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- apps/shared/apphttp | xargs grep -nE 'platform\.local/idpauth|func RequireAuth|\) RequireAuth\('"

  [ "${status}" -eq 1 ] || {
    echo "${output}" >&2
    false
  }

  # The dependency that is intentional points the other way.
  grep -Eq '^\s*platform\.local/apphttp ' "${REPO_ROOT}/apps/shared/idpauth/go.mod"
}

@test "ADR 0009: the middleware, session writers and browser bundle are declared in idpauth" {
  local sources
  sources="$(cd "${REPO_ROOT}" && go_sources apps/shared/idpauth | sed "s|^|${REPO_ROOT}/|")"
  [ -n "${sources}" ]

  local pattern
  for pattern in \
    '^func \([a-z]+ \*?Authenticator\) Middleware\(' \
    '^func WriteClientPrincipalSession\(' \
    '^func WriteSessionArray\(' \
    '^func BrowserBundle\('; do
    # shellcheck disable=SC2086 # one path per word, none contain spaces
    grep -Eq "${pattern}" ${sources} || {
      echo "idpauth no longer declares ${pattern}" >&2
      false
    }
  done
}

# --- ADR 0010: one workflow core for both guided surfaces -------------------

@test "ADR 0010: both guided surfaces build workflow argv through the shared core" {
  local surface
  for surface in tools/platform-tui tools/platform-workflow-ui; do
    grep -Fq 'github.com/nickromney/platform/tools/platform-workflow-core' "${REPO_ROOT}/${surface}/go.mod"

    run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- '${surface}' | grep -E '\.go$' | grep -Ev '_test\.go$' | xargs grep -lF 'workflowcore.Args('"
    [ "${status}" -eq 0 ]

    # The selection flags are the core's vocabulary. A surface that spells one
    # is assembling its own argv again, which is how the two drifted.
    run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- '${surface}' | grep -E '\.go$' | grep -Ev '_test\.go$' | xargs grep -nE '\"--(action|preset|set|app|auto-approve)\"'"
    [ "${status}" -eq 1 ] || {
      echo "${surface} spells a workflow selection flag itself:" >&2
      echo "${output}" >&2
      false
    }
  done

  # ...and the core does spell them, so the check above is not vacuous.
  local flag
  for flag in action preset set app auto-approve; do
    grep -Fq "\"--${flag}\"" "${REPO_ROOT}/tools/platform-workflow-core/args.go"
  done
}

@test "ADR 0010: only the workflow core declares the shape of options.json" {
  # Top-level keys of the contract. A struct tag naming one means a surface is
  # parsing the file itself again.
  local tags='json:"(variants|stages|action_metadata|apps|preset_groups|presets|guided_surface_profiles|ui_rules|app_toggles)"'
  local surface
  for surface in tools/platform-tui tools/platform-workflow-ui; do
    run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- '${surface}' | grep -E '\.go$' | grep -Ev '_test\.go$' | xargs grep -nE '${tags}'"
    [ "${status}" -eq 1 ] || {
      echo "${surface} declares part of options.json itself:" >&2
      echo "${output}" >&2
      false
    }
  done

  # ...and the core does declare it, so the check above is not vacuous.
  grep -qE "${tags}" "${REPO_ROOT}/tools/platform-workflow-core/options.go"
}

@test "ADR 0010: no guided surface passes the action where the subcommand goes" {
  # The defect this ADR records: the browser UI put Selection.Action in the
  # positional subcommand slot. Every call site must name a real subcommand,
  # by literal or by package-level constant.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import os
import re
from pathlib import Path

root = Path(os.environ["REPO_ROOT"])
SUBCOMMANDS = {"options", "preview", "apply", "save-profile"}

ui = (root / "tools/platform-workflow-ui/cmd/platform-workflow-ui/main.go").read_text(encoding="utf-8")
constants = dict(re.findall(r"^\s*(\w+Subcommand)\s*=\s*\"([^\"]+)\"", ui, re.M))
assert constants, "browser UI declares no *Subcommand constants"
assert set(constants.values()) <= SUBCOMMANDS, constants

calls = []
ui_calls = re.findall(r"workflowCommand\(([^\n]*)\)", ui)
for arguments in ui_calls:
    parts = [p.strip() for p in arguments.split(",")]
    if parts[0].startswith("repoRoot string"):
        continue  # the declaration
    assert len(parts) == 5, f"unexpected workflowCommand call: {arguments}"
    assert parts[3] in constants, f"browser UI passes {parts[3]!r} as the subcommand"
    calls.append(parts[3])
assert len(calls) >= 2, f"found only {len(calls)} browser UI call sites"

tui_calls = []
for path in sorted((root / "tools/platform-tui").rglob("*.go")):
    if path.name.endswith("_test.go"):
        continue
    for argument in re.findall(r"\.(?:workflowArgs|WorkflowArgs)\(([^)]*)\)", path.read_text(encoding="utf-8")):
        if argument.strip() == "subcommand":
            continue  # forwarding its own parameter
        literal = re.fullmatch(r"\"([^\"]+)\"", argument.strip())
        assert literal and literal.group(1) in SUBCOMMANDS, f"{path.name} passes {argument!r} as the subcommand"
        tui_calls.append(literal.group(1))
assert len(tui_calls) >= 2, f"found only {len(tui_calls)} TUI call sites"
print(f"checked {len(calls)} browser UI and {len(tui_calls)} TUI call sites")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"checked "* ]]
}

# --- ADR 0012: hardened ingress admits world only where it is published -----

@test "ADR 0012: reserved:world is admitted only on published listener ports" {
  # "Do not widen the policies to admit reserved:world, and do not hardcode
  # the kind bridge CIDR into them." The resolution admitted world on exactly
  # two policies, port-scoped; anything broader is the widening it rejects.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import os
import re
from pathlib import Path

import yaml

root = Path(os.environ["REPO_ROOT"]) / "terraform/kubernetes/cluster-policies/cilium"
expected = {
    "platform-gateway-hardened": {"443"},
    "gitea-hardened": {"3000", "22", "2222"},
}
BROAD = {"world", "all"}
found, problems, scanned = {}, [], 0
for path in sorted(root.rglob("*.yaml")):
    text = path.read_text(encoding="utf-8")
    for doc in yaml.safe_load_all(text):
        if not isinstance(doc, dict) or not str(doc.get("kind", "")).startswith("Cilium"):
            continue
        scanned += 1
        name = doc["metadata"]["name"]
        specs = [doc["spec"]] if "spec" in doc else doc.get("specs", [])
        for spec in specs:
            for rule in spec.get("ingress", []) or []:
                if not BROAD & set(rule.get("fromEntities", []) or []):
                    continue
                ports = {str(p["port"]) for block in rule.get("toPorts", []) or [] for p in block.get("ports", [])}
                if not ports:
                    problems.append(f"{name} admits world on every port")
                found.setdefault(name, set()).update(ports)
            for rule in spec.get("ingress", []) or []:
                for cidr in (rule.get("fromCIDR", []) or []) + [
                    c.get("cidr", "") for c in rule.get("fromCIDRSet", []) or []
                ]:
                    if re.match(r"172\.(1[6-9]|2[0-9]|3[01])\.", str(cidr)):
                        problems.append(f"{name} hardcodes the container bridge range {cidr}")

assert scanned >= 20, f"scanned only {scanned} Cilium policies"
assert not problems, problems
assert found == expected, f"world is admitted on {found}, expected {expected}"
print(f"scanned {scanned} policies; world is port-scoped on {sorted(found)}")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"world is port-scoped on"* ]]
}

@test "ADR 0012: no shipped preset changes node topology" {
  # "worker_count = 0 stays available and tested but is not part of any
  # shipped resource profile" -- and no other preset group may carry it either.
  run jq -r '[.presets[] | select(.overlay | has("worker_count")) | "\(.group)=\(.id)"] | join(" ")' \
    "${REPO_ROOT}/kubernetes/workflow/options.json"

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
  [ "$(jq '.presets | length' "${REPO_ROOT}/kubernetes/workflow/options.json")" -ge 15 ]
}

# --- ADR 0013: sizing profiles reduce only; composition profiles are listed ---

@test "ADR 0013: a sizing profile turns nothing on, and a composition profile only what is listed" {
  # The universal claim, walked over the whole space: variant x stage x
  # resource profile. A profile "forces on" a capability when its overlay
  # states true for a boolean the stage baseline (variables.tf default, then
  # the variant target tfvars, then the stage tfvars) does not already have on.
  #
  # A sizing profile forces nothing on. A composition profile (ADR 0013,
  # amendment of 2026-12-11) states a whole stack and is listed below with the
  # keys it forces on. The list is exact in both directions: a profile that
  # starts affirming fails, a composition profile that affirms more fails, and
  # so does one that affirms less without the list shrinking. Changing the
  # list means changing the ADR in the same commit.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import json
import os
import re
from pathlib import Path

root = Path(os.environ["REPO_ROOT"])
options = json.loads((root / "kubernetes/workflow/options.json").read_text(encoding="utf-8"))
variables_tf = (root / "terraform/kubernetes/variables.tf").read_text(encoding="utf-8")

COMPOSITION_PROFILES = {
    ("kind", "local-idp-16gb"): {
        "enable_app_repo_subnetcalc", "enable_argocd", "enable_argocd_oidc", "enable_cert_manager",
        "enable_gateway_tls", "enable_gitea", "enable_sso", "prefer_external_workload_images",
    },
    ("kind", "local-idp-12gb"): {
        "enable_app_repo_subnetcalc", "enable_argocd", "enable_argocd_oidc", "enable_cert_manager",
        "enable_gateway_tls", "enable_gitea", "enable_sso", "prefer_external_workload_images",
    },
    ("lima", "airplane"): {"enable_host_local_registry", "enable_image_preload"},
}


def booleans(text):
    out = {}
    for line in text.splitlines():
        match = re.match(r"\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(true|false)\b", line)
        if match:
            out[match.group(1)] = match.group(2) == "true"
    return out


defaults = {}
for name, body in re.findall(r'^variable "([^"]+)" \{\n(.*?)^\}', variables_tf, re.M | re.S):
    match = re.search(r"^  default\s*=\s*(true|false)\s*$", body, re.M)
    if match:
        defaults[name] = match.group(1) == "true"
assert len(defaults) >= 30, f"parsed only {len(defaults)} boolean defaults"

profiles = [p for p in options["presets"] if p["group"] == "resource_profile"]
assert len(profiles) >= 5, f"found only {len(profiles)} resource profiles"

walked, forced = 0, {}
for variant in options["variants"]:
    base_dir = root / variant["path"]
    target = booleans((base_dir / "targets" / f"{variant['id']}.tfvars").read_text(encoding="utf-8"))
    for stage in options["stages"]:
        (stage_file,) = (base_dir / "stages").glob(f"{stage['id']}-*.tfvars")
        baseline = {**defaults, **target, **booleans(stage_file.read_text(encoding="utf-8"))}
        for profile in profiles:
            if variant["id"] not in profile.get("variants", []):
                continue
            walked += 1
            turned_on = {k for k, v in profile["overlay"].items() if v is True and baseline.get(k) is not True}
            if turned_on:
                forced.setdefault((variant["id"], profile["id"]), set()).update(turned_on)

assert walked >= 90, f"walked only {walked} variant x stage x profile cases"
new = {k: sorted(v - COMPOSITION_PROFILES.get(k, set())) for k, v in forced.items() if v - COMPOSITION_PROFILES.get(k, set())}
assert not new, f"only a composition profile listed in ADR 0013 may force a capability on, and only its listed keys: {new}"
stale = {k: sorted(v - forced.get(k, set())) for k, v in COMPOSITION_PROFILES.items() if v - forced.get(k, set())}
assert not stale, f"listed affirmations no longer happen; shrink COMPOSITION_PROFILES and amend ADR 0013: {stale}"
reducing = sorted({p["id"] for p in profiles} - {profile for _, profile in forced})
composing = sorted({profile for _, profile in forced})
adr = (root / "docs/adr/0013-resource-profiles-reduce-only.md").read_text(encoding="utf-8")
(sizing_line,) = re.findall(r"A \*\*sizing profile\*\* \((.*?)\)", adr, re.S)
(composition_line,) = re.findall(r"A \*\*composition profile\*\* \((.*?)\)", adr, re.S)
assert sorted(re.findall(r"`([^`]+)`", sizing_line)) == reducing, f"ADR 0013 names sizing profiles {sizing_line!r}; found {reducing}"
assert sorted(re.findall(r"`([^`]+)`", composition_line)) == composing, f"ADR 0013 names composition profiles {composition_line!r}; found {composing}"
print(f"walked {walked} cases; sizing profiles: {' '.join(reducing)}; composition profiles: {' '.join(composing)}")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"sizing profiles: default local-12gb local-8gb minimal; composition profiles: airplane local-idp-12gb local-idp-16gb"* ]]
}

# --- ADR 0015: the Gateway Envoy allowance stays narrow ----------------------

@test "ADR 0015: every Cilium gateway ingress rule names its backend and its port" {
  # "A single endpointSelector: {} would have been one rule instead of ten. It
  # is rejected": each document must select one namespace's backend by label
  # and open named ports only.
  run uv run --locked --project "${REPO_ROOT}" python - <<'PY'
import os
from pathlib import Path

import yaml

policy = Path(os.environ["REPO_ROOT"]) / "terraform/kubernetes/cluster-policies/cilium/shared/cilium-gateway-ingress.yaml"
docs = [d for d in yaml.safe_load_all(policy.read_text(encoding="utf-8")) if d]
assert len(docs) >= 5, f"only {len(docs)} gateway ingress documents"
problems = []
for doc in docs:
    name = doc["metadata"]["name"]
    labels = (doc["spec"].get("endpointSelector") or {}).get("matchLabels") or {}
    if not any("namespace" in key for key in labels):
        problems.append(f"{name} selects endpoints in every namespace")
    if "egress" in doc["spec"]:
        problems.append(f"{name} carries egress; there is no gateway endpoint to attach it to")
    for rule in doc["spec"].get("ingress", []):
        ports = [p for block in rule.get("toPorts", []) or [] for p in block.get("ports", [])]
        if not ports:
            problems.append(f"{name} admits reserved:ingress on every port")
assert not problems, problems
print(f"{len(docs)} gateway ingress documents, each scoped to a namespace and ports")
PY

  [ "${status}" -eq 0 ] || {
    echo "${output}" >&2
    false
  }
  [[ "${output}" == *"each scoped to a namespace and ports"* ]]
}

# --- ADR 0016: Backstage is removed -----------------------------------------

@test "ADR 0016: nothing outside the historical record references Backstage" {
  # docs/ and the perf artifacts are history. Everywhere else, the word may
  # appear only in the files below, each of which exists to say it is gone
  # (or, for the APIM simulator descriptor, is the exception the ADR names).
  local expected
  expected="$(
    LC_ALL=C sort <<'EOF'
apps/apim-simulator/catalog-info.yaml
apps/idp-core/app/internal/app/server_test.go
kubernetes/kind/tests/render-operator-overrides.bats
kubernetes/workflow/image-catalog-context-lib.sh
tests/adr-claims.bats
tests/check-version.bats
tests/local-idp-contracts.bats
EOF
  )"

  run bash -c "cd '${REPO_ROOT}' && git ls-files --cached --others --exclude-standard -- . ':!docs' ':!tests/artifacts' | xargs grep -ilI backstage | LC_ALL=C sort"

  [ "${output}" = "${expected}" ] || {
    diff <(printf '%s\n' "${expected}") <(printf '%s\n' "${output}") >&2
    false
  }
}

@test "ADR 0016: the Backstage app, its toggles, ports, host and Yarn workspace are gone" {
  [ ! -e "${REPO_ROOT}/apps/backstage" ]

  # The toggle and its operator variable, outside the test that proves the
  # variable is now ignored.
  run git -C "${REPO_ROOT}" grep --untracked -nE 'enable_backstage|KIND_ENABLE_BACKSTAGE' -- . \
    ':!docs' ':!tests/artifacts' ':!tests/adr-claims.bats' ':!kubernetes/kind/tests/render-operator-overrides.bats'
  [ "${status}" -eq 1 ]

  # The Cilium holes for the Backstage backend and its metrics port.
  run git -C "${REPO_ROOT}" grep --untracked -nE '"?(7007|9465)"?' -- terraform/kubernetes/cluster-policies
  [ "${status}" -eq 1 ]

  # "Stage 900 no longer has a portal. host. The IDP API stays at portal-api."
  # No route, proxy, certificate, tile or setting may name the retired host.
  # The one mention left is the IDP Core test that rejects it as a CORS origin.
  run bash -c "cd '${REPO_ROOT}' && git grep --untracked -nE '(^|[^A-Za-z0-9_-])portal\.(127|\\$|admin|dev|uat|compose)' -- . ':!docs' ':!tests/artifacts' ':!tests/adr-claims.bats' | cut -d: -f1 | LC_ALL=C sort -u"
  [ "${output}" = "apps/idp-core/app/internal/app/server_test.go" ]
  # IDP_PUBLIC_URL was the portal's address. Nothing read it after the portal
  # went, so the setting is gone rather than repointed.
  run git -C "${REPO_ROOT}" grep --untracked -nE 'IDP_PUBLIC_URL|idp[-_]public[-_]url' -- . ':!docs' ':!tests/adr-claims.bats'
  [ "${status}" -eq 1 ]
  run git -C "${REPO_ROOT}" grep --untracked -lF 'portal-api.' -- terraform/kubernetes
  [ "${status}" -eq 0 ]

  # No Yarn workspace, and the dependency checker parses no Yarn lockfile.
  [ -z "$(git -C "${REPO_ROOT}" ls-files --cached --others --exclude-standard -- '*yarn.lock' '*.yarnrc.yml' '**/.yarn/**')" ]
  run grep -inE 'yarn' "${REPO_ROOT}/scripts/check-repo-version.sh" "${REPO_ROOT}/terraform/kubernetes/scripts/check-component-version.sh"
  [ "${status}" -eq 1 ]

  # Per-app catalog descriptors and TechDocs configs: only the vendored APIM
  # simulator keeps its upstream descriptor.
  [ "$(git -C "${REPO_ROOT}" ls-files --cached --others --exclude-standard -- '*catalog-info.yaml' '*mkdocs.yml')" = "apps/apim-simulator/catalog-info.yaml" ]
}

@test "ADR 0016: the scaffolder's replacement exists end to end" {
  [ -d "${REPO_ROOT}/templates/platform-service" ]
  [ -f "${REPO_ROOT}/tools/platform-helpers/cmd/render-service-template/main.go" ]
  [ -x "${REPO_ROOT}/terraform/kubernetes/scripts/scaffold-platform-service.sh" ]

  run make -n -C "${REPO_ROOT}/kubernetes/kind" scaffold-service NAME=adr-claims-probe
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"scaffold-platform-service.sh"* ]]
}

@test "ADR 0011: the text does not tell anyone to run or keep a workflow that no longer exists" {
  adr="${REPO_ROOT}/docs/adr/0011-run-the-full-gate-locally-with-a-receipt.md"
  [ ! -e "${REPO_ROOT}/.github/workflows/ci.yml" ]

  run grep -nE 'gh workflow run|Dispatch the workflow|must not be removed|keeps `push: branches' "${adr}"
  [ "${status}" -eq 1 ]

  # Every workflow file the ADR names without calling it removed must exist.
  while IFS= read -r line; do
    [[ "${line}" == *removed* ]] && continue
    for name in $(printf '%s\n' "${line}" | grep -oE '[a-z-]+\.yml' | sort -u); do
      [ -f "${REPO_ROOT}/.github/workflows/${name}" ] || {
        echo "ADR 0011 names ${name} as if it existed: ${line}" >&2
        return 1
      }
    done
  done < <(grep -E '`[a-z-]+\.yml`' "${adr}")
}

