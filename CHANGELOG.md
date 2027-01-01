# Changelog

Changes that a person running the platform will notice. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Release notes for each
tag are generated from the commit messages.

## [Unreleased]

Run one `apply` on each cluster after you update, at the stage that the cluster is
at now. A lower stage removes what the later ones added. `gitea-sync` needs the
files that this `apply` writes.

Stop the compose stacks before you update, because their project names change. For
one that still runs, see
[Compose Stacks](sites/docs/content/operations/reset-and-cleanup.mdx#compose-stacks).

### Added

- `PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS` sets the longest wait for one image pull.
  The default is 600 seconds.
- `PRELOAD_ALLOW_MISSING` names images to go without when you work offline. The
  run lists them in a warning.
- `make -C apps/sentiment certs` creates the local TLS certificates. `up-tls`
  runs it for you when they are missing or expired. It needs the `step` CLI.
- `AUTO_APPROVE=1` for `make clean-local-state`.
- `ALLOW_LOWER_STAGE=1` lets an unattended `apply` go to a lower stage.

### Changed

- `enable_docker_socket_mount` is off by default. It was on. The kind stages set
  it, so clusters made with the `load` and `baked` image modes stay as they are;
  `registry` and `hybrid` already turned it off. If you run Terraform with your own
  variables, the next plan replaces the kind cluster unless you set it to `true`;
  the Actions runner needs it.
- `gitea-sync` renders with the settings of the last `apply`. It stops before it
  changes anything when that cluster's operator facts, render contract, or deploy
  key is missing, unreadable, from an older version, or for another cluster.
- `terraform/kubernetes/scripts/sync-gitea.sh` needs `--target` and
  `KUBECONFIG_CONTEXT`. File paths and Gitea addresses in the environment are
  ignored with a warning.
- Lima has its own operator facts, render contract, and deploy key, in
  `terraform/kubernetes/.run/lima`.
- `apply` stops when a locked image digest cannot be pulled or copied. This holds
  for the preload and for the registry mirror that kind uses by default.
- Images that the configuration does not use are skipped, and listed as skipped.
  Pass `--tfvars FILE` to `preload-images.sh` to say what the configuration is, or
  set `PRELOAD_<VARIABLE>` for one Terraform variable, such as
  `PRELOAD_ENABLE_GRAFANA=false`. The variable wins over the file.
- `prereqs` for kind and Lima needs Go from stage `700`, where the sample app
  images are built. For kind it needs the `dhi.io` login from stage `400`, not `600`:
  Argo CD already runs a hardened image.
- When a kind node fetches an image itself, it fetches the locked digest.
- `make clean-local-state` lists what it will remove and asks first. Without a
  terminal it needs `AUTO_APPROVE=1` and otherwise removes nothing.
- `make -C apps/subnetcalc down` and `make -C apps/chatgpt-sim down` also stop the
  sign-in containers, and `make -C apps/sentiment down` the TLS proxy of `up-tls`.
- `check-app` probes the host and path of the app's route. `APP=mcp` now checks
  `mcp.127.0.0.1.sslip.io/mcp`.
- `gitea-repo-lifecycle-demo` signs in with `PLATFORM_ADMIN_PASSWORD`, so it finds
  the private repositories.
- `CACHE_BIND_ADDRESS=::` pushes to `[::1]:5002`.
- `apply` at a lower stage than the last one says that it removes what the later
  stages added, and asks. `AUTO_APPROVE=1` does not answer this question. It asks
  the same when it cannot tell which stage the cluster is at.
- `reset`, and `apply` above stage `200` on kind, stop before they change anything
  when the clusters or VMs cannot be listed.
- `docker-safe-clean` removes no tagged image or container when Docker does not
  say which are in use.
- `make clean-local-state` leaves other Git checkouts inside this one alone.
- The compose stacks have project names of their own, `platform-compose` and
  `platform-apps-<name>`, so another project in a folder called `compose` or
  `sentiment` is left alone. `make down` stops only the services in their own files.
- `make -C minimal cache-down` skips a `kind-registry` that minimal did not start.
- `check-policy-drift` fails when it compared nothing: no policy, no cluster, or a
  tool that is missing. `check-health` runs it only from stage `600`, which installs
  the policies.
- Install hints give a pinned version or one at least seven days old, and a
  checksum for each direct download. A tool with neither gets no hint.

### Removed

- Four images that nothing on a cluster runs are gone from the preload lists and
  the lock: `ghcr.io/astral-sh/uv`, `python` (slim), and both `dhi.io/python` tags.

### Fixed

- `make -C apps/sentiment certs` and `up-tls` renew an expired certificate without a
  terminal.
- A component stays while another one still needs it. cert-manager stays with
  gateway TLS, and the observability namespace with the node agent.
- The health check expects the telemetry collector's applications when Prometheus,
  Grafana, or VictoriaLogs is on.
- `enable_uat_apps = false` and `enable_cilium_policies = false` also remove the
  matching applications from the synced repository.
- `reset` and `apply` leave other clusters in a kubeconfig alone, also when its
  current context no longer exists, when it is a symbolic link, or when it cannot be
  read. No copies of it are left in the temporary folder.
- `--dry-run` and `--help` of the compose smoke tests no longer stop a running stack.
- Commands report failure where they reported success: the kubeconfig export for
  kind, the Hubble scripts, the `kubectl` wrapper on kind nodes, `init-env.sh`,
  `check-security`, `check-version`, and `check`, `smoke`, and `cache-down` in
  `minimal`.
- `init-env.sh` adds a key on a line of its own and keeps `.env` private.
- `make clean-local-state` keeps tracked folders in a linked Git worktree, and works
  with the Bash that macOS ships.
- The registry credential helper keeps the password out of process lists.
- The documentation's commands, stages, ports, and host names match the repository,
  and the gate checks them.
