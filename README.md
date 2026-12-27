# Platform

Local platform-engineering labs centered on one primary operator outcome:
bring up a useful Kubernetes stack on a laptop or workstation.

The main path in this repository is [`kubernetes/kind`](kubernetes/kind),
which takes a local cluster from a bare kind bootstrap to Cilium, Hubble,
Argo CD, Gitea, policy enforcement, observability, gateway TLS, and SSO.

## Start Here

The root `Makefile` is intentionally informational. Use it as a router, then
drop into the focused workflow:

```shell
make
make -C kubernetes/kind help
```

If you want the default local platform path, start with `kubernetes/kind`:

```shell
make init-env
make -C kubernetes/kind prereqs
make -C kubernetes/kind 100 plan
make -C kubernetes/kind 100 apply AUTO_APPROVE=1
make -C kubernetes/kind 900 apply AUTO_APPROVE=1
make -C kubernetes/kind 900 check-health
make -C kubernetes/kind show-urls
```

Common rebuild loop:

```shell
make -C kubernetes/kind reset AUTO_APPROVE=1
make -C kubernetes/kind 100 apply AUTO_APPROVE=1
make -C kubernetes/kind 900 apply AUTO_APPROVE=1
```

`make init-env` writes `.env` from `.env.example` and generates the credentials
the example file cannot ship with values, including `OAUTH2_PROXY_COOKIE_SECRET`,
which stage 100 hard-fails without. It never overwrites values you have already
set, so it is safe to re-run.

Important operator notes:

- Stage `100` is intentionally not fully healthy yet. The cluster exists, but
  Cilium does not arrive until stage `200`.
- Stages are cumulative. `900` means "bring the cluster to the full-stack
  shape", not "apply only the last step".
- The repo-owned kubeconfig defaults to `~/.kube/kind-kind-local.yaml`.
- On macOS the normal host runtime is Docker Desktop. On Linux, Docker Engine
  or Docker Desktop is fine.
- `make -C kubernetes/kind reset AUTO_APPROVE=1` is destructive local cleanup.

Read [kubernetes/kind/README.md](kubernetes/kind/README.md) for the full stage
ladder, host ports, architecture notes, and troubleshooting details.

## What Kind Gives You

The stage ladder is cumulative:

- `100`: kind cluster bootstrap
- `200`: Cilium as the CNI
- `300`: Hubble
- `400`: Argo CD core
- `500`: Gitea plus the full Argo CD controller set
- `600`: Kyverno, cert-manager, and Cilium policy controls
- `700`: app repos and the in-cluster Actions runner
- `800`: gateway TLS, Headlamp, Grafana, Prometheus, and VictoriaLogs
- `900`: Keycloak and `oauth2-proxy` single sign-on

## Choose A Path

| If you want... | Go here | First command |
| --- | --- | --- |
| The reference local Kubernetes workflow | [`kubernetes/kind`](kubernetes/kind) | `make -C kubernetes/kind help` |
| A much smaller cluster from plain YAML, with no stages or Terraform | [`minimal`](minimal) | `make -C minimal up` |
| Best-effort Lima VM workflow, validated on demand | [`kubernetes/lima`](kubernetes/lima) | `make -C kubernetes/lima help` |
| App and frontend work | [`apps`](apps) | `make -C apps help` |
| Docker Compose experiments | [`docker/compose`](docker/compose) | `make -C docker/compose help` |
| AKS-shaped Kind to external AI Foundry experiment | [`experiments/kind-aks-ai-foundry`](experiments/kind-aks-ai-foundry) | `make -C experiments/kind-aks-ai-foundry help` |

[`minimal`](minimal) is separate from the staged platform. Compare them in
[`sites/docs/content/concepts/minimal.mdx`](sites/docs/content/concepts/minimal.mdx).

Kind is the reference substrate for this repository. Lima remains available as
a best-effort path and is validated on demand rather than as the default local
platform workflow.

The most important secondary app path is
[`apps/subnetcalc`](apps/subnetcalc), which supplies the sample
workloads used by the local cluster stack.

## Repo-Level Commands

From the repository root:

```shell
make
make hooks
make lint
make test-ci
make fmt
make check-advisories
make check-version
make update-versions
make release-dry-run VERSION=0.3.0
make release-tag VERSION=0.3.0
```

Notes:

- `make` is a guide, not a mutating entrypoint.
- `make hooks` installs the lefthook-managed pre-commit and pre-push checks.
  Skip one non-push git hook with `LEFTHOOK=0 git <command>` (or `--no-verify`).
  The pre-push hook refuses both `LEFTHOOK=0` and `PLATFORM_SKIP_HOOKS=1`.
- `make prereqs` and `make test` at the root are also informational. They tell
  you which focused subtree command to run next.
- `make lint` is the repo-wide reporting pass.
- `make test-ci` runs the PR-safe hermetic Bats subset. Local hooks plus
  `make lint` and `make test-ci` are the primary gate, run locally. No
  GitHub CI workflow runs them; `release.yml` is the only active workflow.
- `make fmt` applies the tracked markdown formatting pass.
- `make mutation SCRIPT=<path>` plans bash mutation testing for one script,
  and `make mutation-execute SCRIPT=<path>` runs the cycle and exits non-zero
  when mutants survive. See
  [`docs/bash-mutation-testing.md`](docs/bash-mutation-testing.md) for the
  operators, the current per-script baseline, and the triage order.
- `make check-version` verifies the root workflow pins, the vendored
  `apim-simulator` tag/SHA metadata, and the repo-local dependency age gates
  for npm, Bun, and uv-managed Python roots.
- `make check-advisories` looks up every pinned devcontainer tool in the
  [OSV](https://osv.dev) database and fails on a known advisory. It needs the
  network, so `make test-ci` does not run it. Accept one that does not apply
  here, with a reason, in `.devcontainer/advisory-accepted.tsv`. OSV misses
  advisories that a project publishes only on its own GitHub page.
- `make update-versions` gives one read-only report for tool, devcontainer,
  chart, package, provider, and image-lock updates; run
  `scripts/update-versions.sh --execute --apply` to run configured appliers and
  rerun the existing version audits.
  Prerelease channels stay off by default; opt in with
  `CHECK_VERSION_INCLUDE_CANARY=1`, `CHECK_VERSION_INCLUDE_ALPHA=1`, or
  `CHECK_VERSION_INCLUDE_PRERELEASE=1` when you explicitly want canary, alpha,
  beta, dev, preview, rc, or next versions considered.
- `make release VERSION=X.Y.Z` updates the root `VERSION` marker, runs the
  release gate, and creates a reviewable release commit.
- `make release-dry-run VERSION=X.Y.Z` previews that release-commit flow. The
  older `make release-preview VERSION=X.Y.Z` alias still works.

## Validation And Supporting Workflows

Useful references once the kind path is working:

- [`kubernetes/kind/docs/prerequisites.md`](kubernetes/kind/docs/prerequisites.md)
  for toolchain expectations
- [`kubernetes/kind/docs/tooling.md`](kubernetes/kind/docs/tooling.md) for the
  Terraform, Terragrunt, and kubeconfig model
- [`terraform/kubernetes/docs/README.md`](terraform/kubernetes/docs/README.md)
  for the shared stack internals
- [`apps/subnetcalc/README.md`](apps/subnetcalc/README.md) for
  the main sample application workflow
- [`docs/bash-mutation-testing.md`](docs/bash-mutation-testing.md) for how the
  bash test suites are measured for assertion strength
- [`docs/invariants.md`](docs/invariants.md) for the rules the code relies on
  and how each one was checked

## Devcontainer

There is an Ubuntu 24.04 devcontainer in
[`./.devcontainer`](.devcontainer) for Linux-friendly repo workflows.

Start with:

```shell
make -C .devcontainer prereqs
make -C .devcontainer build
make -C .devcontainer exec
```

The full setup and host-versus-container behavior are documented in
[`.devcontainer/README.md`](.devcontainer/README.md).

## Dependency Cooldown Policy

This repo intentionally keeps dependency age gates in-repo so the same safety
floor applies on every machine and to a subtree copied out of the repo.

- Bun roots use local `bunfig.toml` with `minimumReleaseAge = 604800`
- npm roots use local `.npmrc` with `min-release-age=7`
- `uv`-managed Python roots use `[tool.uv].exclude-newer = "7 days"`
- `tests/check-version.bats` fails when a package root has none of these
- A command that installs outside a package root carries the limit itself:
  `uv tool install --exclude-newer "7 days"`, `npm install --global
  --min-release-age=7`. A downloaded release has an exact version and a recorded
  checksum
- `tests/install-commands.bats` finds the install and download commands in every
  script, Makefile, Dockerfile, devcontainer file and workflow, and fails on one
  with neither. Homebrew, apt and pacman have no age limit to set, so
  `scripts/install-tool-hints.sh` only prints those commands for you to run
