# kind

Local Kubernetes cluster, built in cumulative stages from a bare kind bootstrap to a full local platform stack.

If you intend to expose any Kubernetes target off-host, read the shared
[OWASP analysis and public-demo checklist](../../docs/OWASP-analysis.md)
before you apply a public-facing profile.

## Environment

This README covers the Docker-backed teaching path for the repo.

- Validated on macOS with Docker Desktop.
- Validated on Linux with a local Docker daemon.
- Kind is the reference substrate for this repository.
- Lima remains a best-effort substrate, validated on demand.
- On macOS, Docker Desktop must be running before you plan, apply, or reset.
- On Linux, Docker Engine is enough; Docker Desktop is not required.
- `kind` is still required on a bare Ubuntu host even if Docker is already installed.

## Operational truths

- Stage `100` is expected to look unhealthy. The cluster exists, but there is no CNI until stage `200` installs Cilium. Kind stages pin a single-node cluster (`worker_count = 0`) with Cilium Gateway and kube-proxy replacement from this stage, because those flags rewrite kind config (host 443 container port and `kubeProxyMode`).
- The stage model is cumulative. `make kind apply 900` means "bring the stack to the stage-900 shape", not "apply only the last step". After `reset`, `900 apply` is enough; `100 apply` then `900 apply` is the same ladder, useful when you want to watch the first stage land.
- Treat every planned destroy as something to explain before apply. In this stack, some `null_resource` replacements are expected orchestration churn, but they should still be inspected.
- kind uses the local Docker daemon. On macOS that normally means Docker Desktop; on Linux Docker Engine is enough.
- Exposed service ports bind to `127.0.0.1` by default, not `0.0.0.0`, so the local platform stays local and can coexist with other local VM-based stacks. If you intentionally override the HTTPS gateway bind for a public demo, keep the direct admin NodePorts disabled.
- Kind ingress is Cilium Gateway (host-network Envoy on the control-plane node). Host `127.0.0.1:443` maps to container `443`. NGINX Gateway Fabric stays in-tree as a migration reference for lima and tofu tests; it is not a supported kind operator path.
- `make reset` is destructive local cleanup. Without `AUTO_APPROVE=1`, it should prompt before removing cluster, kubeconfig, or local state.
- The repo-owned kubeconfig stays at `~/.kube/kind-kind-local.yaml` by default. Use `kubie` to work across split kubeconfigs, and only run `make merge-default-kubeconfig` if you intentionally want this context copied into `~/.kube/config`.
- The Terraform module anchors generated files to the real `terraform/kubernetes` checkout path, not Terragrunt's cache copy. If you stay on the same clone path, switching between the host shell and the devcontainer should no longer create cache-path drift; the kubeconfig rewrite remains the only intentional host-vs-devcontainer shape difference.
- Stage `900` is the confidence path when you drive it through `make`. A successful `make kind apply 900` now runs `check-health`, `check-gateway-urls`, and `check-sso-e2e` before returning success on both the host and the devcontainer. Stage `800` also runs `check-health` and `check-gateway-urls` after apply so the shared HTTPS entrypoints have to be up, not just rendered. Raw Terragrunt/OpenTofu applies remain apply-only.
- Stage-first positional Make syntax remains supported, for example
  `make 100 apply` and `make kind 100 apply`.
- Read-only Make targets now pass `--execute` to the underlying scripts
  explicitly. Set `DRY_RUN=1` on those targets to flip the underlying script
  call to `--dry-run` without changing the Make target shape.

## Prerequisites

Install a working Docker daemon first. On macOS that usually means Docker Desktop. On Linux, Docker Engine or Docker Desktop is fine. The commands below use Homebrew for the CLI toolchain, but `make prereqs` is the source of truth for what must exist.

Core tools:

```bash
brew install jq kind kubernetes-cli make opentofu terragrunt
```

Browser/E2E tools:

```bash
brew install bun node
```

On the host, `make -C kubernetes/kind 900 apply` runs `check-gateway-urls` and `check-sso-e2e` before it
returns success, so `bun` and `node` are part of the practical stage-900
toolchain.
`make check-sso-working` is the optional second Playwright suite: every app must
show real data (Hubble service map, listed repos, populated dashboards), not
just a logged-in 200. It is not part of `900 apply`.
`node` provides `npm` and `npx`; Playwright stays project-local in the repo.

Optional tools:

```bash
brew install cilium-cli helm hubble kubectx kubie kyverno mkcert yamllint yq
mkcert -install
```

Then start the Docker daemon, give it enough resources, and run:

```bash
make prereqs
```

The default operator shape is now a split kubeconfig plus `kubie`, not a repo
context merged into `~/.kube/config`.

Why these tools exist, what `make prereqs` checks, and the extra host-side LLM requirement for the sentiment demo are documented in [docs/prerequisites.md](docs/prerequisites.md).

### Docker Hardened Images credentials

Some platform images are pulled from the Docker Hardened Images mirror at
`dhi.io`. On macOS, Docker Desktop commonly stores those credentials through
`credsStore: "desktop"`, which routes helper reads through the user keychain.
That is fine for interactive runs, but unattended kind runs can hang when the
screen is locked and `docker-credential-desktop` waits on the keychain.

For this repo, the `dhi.io` credentials are pull-only mirror credentials. It is
acceptable to store only those credentials in a file-backed Docker credential
helper so unattended platform runs do not depend on a human session:

```bash
make -C kubernetes/kind dhi-creds-offline DRY_RUN=1
make -C kubernetes/kind dhi-creds-offline
```

The migration reads the current `dhi.io` credential once through
`docker-credential-desktop`, so run it from an unlocked session. It writes the
credential to
`${PLATFORM_DOCKER_CREDS_FILE:-$HOME/.config/platform/docker-creds.json}` with
mode `0600`, installs a `docker-credential-platform-file` symlink in
`${PLATFORM_DOCKER_CREDENTIAL_HELPER_BIN_DIR:-$HOME/.local/bin}`, backs up
`~/.docker/config.json`, and sets:

```json
{
  "credHelpers": {
    "dhi.io": "platform-file"
  }
}
```

Docker must be launched with the helper directory on `PATH`; otherwise it cannot
resolve `docker-credential-platform-file`. Revert by restoring the printed
backup of `~/.docker/config.json`, or by removing `credHelpers["dhi.io"]`, then
delete the credentials file and symlink if they are no longer needed.

#### On Linux

Docker Engine ships no credential helper. With none configured, `docker login`
writes the credential base64-encoded into `~/.docker/config.json`, which is
encoding rather than encryption and leaves the password readable by anything
that can read the file. Install a helper before logging in:

- `docker-credential-secretservice` stores credentials in the Secret Service
  keyring, so it suits a desktop session that already unlocks a keyring.
- `docker-credential-pass` stores them in GPG-backed `pass`, which suits
  headless hosts because it does not need a graphical session.

Set the chosen helper as `credsStore` in `~/.docker/config.json`:

```json
{
  "credsStore": "secretservice"
}
```

The `dhi-creds-offline` flow described above also works on Linux and is the
right choice for unattended runs, because a file-backed helper at mode `0600`
does not depend on an unlocked keyring.

#### Authenticating to dhi.io

`dhi.io` authenticates with an ordinary Docker Hub account. There is no separate
registration for the mirror and no paid tier for the core images this repo pulls.
When `docker login dhi.io` fails, the cause is almost always one of two things:

- no `dhi.io` entry in `~/.docker/config.json`, so every pull goes out anonymous
  and the registry answers `401`
- a password supplied where the account requires a personal access token

An empty Docker config is not a neutral state on Docker Engine. Docker Desktop
injects credentials that Engine does not, so a config that pulls fine on macOS
can turn every pull anonymous on Linux.

## Preferred command syntax

Run from `platform/kubernetes/kind`:

```bash
make 100 plan
make 100 apply AUTO_APPROVE=1
make 900 apply AUTO_APPROVE=1
make 900 check-health
make exercise-oidc-recovery OIDC_RECOVERY_FORMAT=json
make 900 check-health DRY_RUN=1
make docker-prune-estimate
make reset AUTO_APPROVE=1
```

If you prefer to stay at repo root, use `make -C kubernetes/kind ...`. The old
target-prefixed compatibility form, such as `make kind 100 apply`, still works.

`make exercise-oidc-recovery` is the explicit operator drill for the post-OIDC
apiserver-restart recovery path. It intentionally restarts the nginx gateway
controller to force the recovery branch, then delegates to the shared
`recover-kind-cluster-after-apiserver-restart.sh` step. Set
`OIDC_RECOVERY_FORMAT=json` for a single machine-readable result object that
non-human callers can consume.

This wrapper drives the Terraform stack in `../../terraform/kubernetes` using the kind target profile in `targets/kind.tfvars`.

Why Terragrunt is here, why OpenTofu is the default, and the raw non-`make` commands are documented in [docs/tooling.md](docs/tooling.md).

Image preloading is explicit. The preload helper still stays opt-in:

- `KIND_PRELOAD_IMAGES_MODE=off` means `apply` does not preload images for you.
- `KIND_PRELOAD_IMAGES_MODE=auto|on` tells `apply` to run the existing
  `preload-images` step before Terraform.

Every image in the preload list is locked to a digest in
`terraform/kubernetes/scripts/preload-images.linux-arm64.lock`. Both routes into
the cluster pull that digest and never a tag: the preload, and
`sync-image-cache`, which the default `registry` mode runs in every `apply` from
stage `200`. If a locked digest cannot be pulled, the run stops, and so does the
`apply` it belongs to. The message names each image, the reason, and the command
to run next: the reasons are not signed in, digest mismatch, timeout and network.

Only the images the configuration uses are pulled. The rest are listed as
skipped, with what each is for. `terraform/kubernetes/preload-image-rules.json`
holds the rules. The `dhi.io` images need `docker login dhi.io`; without
Argo CD's hardened image (`prefer_hardened_component_images = false`), the first
stage that uses one is `600`.

| Variable | Default | Meaning |
| --- | --- | --- |
| `PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS` | `600` | The longest wait for one pull. |
| `PRELOAD_ALLOW_MISSING` | none | Images to go without, separated by commas, exactly as the list spells them. For working offline: the run names them in a warning and succeeds if nothing else is missing. |

To refresh the lock, sign in, run the command below, and read the diff before you
commit it. An image it cannot look up keeps its old digest and prints a warning.

```bash
terraform/kubernetes/scripts/preload-images.sh --execute --pull-only --refresh-lock
```

`make -C kubernetes/kind gitea-sync` works from the files that the last `apply`
wrote to `terraform/kubernetes/.run/kind`: the operator facts, the render
contract, and the deploy key. It stops before it changes anything when one is
missing, unreadable, or for another cluster. Run an `apply` to write them again.

Kind now also has an operator-facing image distribution knob. The default is the faster Docker Desktop path:

- `KIND_IMAGE_DISTRIBUTION_MODE=registry` is the default. It disables `kind load`, disables the in-cluster Actions runner path, mirrors the hot image set into the shared host registry on `127.0.0.1:5002`, and points workload manifests at `host.docker.internal:5002/...`.
- `KIND_IMAGE_DISTRIBUTION_MODE=load` keeps the old `kind load` path and requires `kind` v0.33.0 or newer for the Kubernetes 1.37 node images.
- `KIND_IMAGE_DISTRIBUTION_MODE=hybrid` does the same registry-based workload path, but also requires `KIND_BAKED_NODE_IMAGE=<image-ref>` so the stable node hot set can already be present in the custom kind node image.
- `KIND_IMAGE_DISTRIBUTION_MODE=baked` disables `kind load` and uses `KIND_BAKED_NODE_IMAGE=<image-ref>`, while leaving the later-stage in-cluster Actions path intact.

The registry path is intentionally the portable cache model. The same host-side registry can be reused by other targets; `kind` just consumes it through `host.docker.internal:5002`.

The registry has no login, so `ensure-image-cache` publishes it only on this machine's own addresses: loopback under Docker Desktop, and loopback plus the Docker bridge and `kind` network gateways with any other daemon. It replaces a registry container that an earlier version opened to the network; the images are in a named volume and stay. If nodes cannot pull from it, `CACHE_BIND_ADDRESS=0.0.0.0 make -C kubernetes/kind ensure-image-cache` opens it to the network again; `::` does the same over IPv6. Any `CACHE_BIND_ADDRESS` but `0.0.0.0` also needs `KIND_LOCAL_IMAGE_CACHE_PUSH_HOST=<address>:5002`, which for `::` is `[::1]:5002`. In the devcontainer that variable is `host.docker.internal:5002`, and the registry has to be published where the name leads: loopback under Docker Desktop, the Docker bridge with any other daemon. The addresses are tested against a fake Docker; image pulls by kind nodes, Lima guests, OrbStack, Colima and Docker Engine have not been tried since this changed.

### Local image signing

Image signing is opt-in and disabled by default. To sign images built into the
shared local registry, first check the optional tool:

```bash
make -C kubernetes/kind image-signing-prereqs
```

Then run the local image build helpers with signing enabled:

```bash
ENABLE_IMAGE_SIGNING=true make -C kubernetes/kind build-local-platform-images
ENABLE_IMAGE_SIGNING=true make -C kubernetes/kind build-local-workload-images
```

The first signing-enabled build creates the cosign keypair under
`.run/image-signing/local-platform-cosign.key` and
`.run/image-signing/local-platform-cosign.pub`. The `.run/` tree is ignored by
git; do not move the private key into source control.

The matching Kyverno `verifyImages` policy is gated separately by Terraform:

```hcl
enable_image_signing = true
```

When enabled, the policy verifies local-registry workload images in `dev`,
`sit`, and `uat` with the generated public key. It starts in `Audit` mode so
reviewers can inspect signature coverage and image-reference edge cases before
using signature failures as an admission blocker.

### Progressive delivery canary

Stage `900` enables the opt-in progressive-delivery teaching rung:

```hcl
enable_progressive_delivery = true
```

It installs Argo Rollouts via the app-of-apps tree and converts only
`dev/subnetcalc-frontend` from a Deployment into a Rollout. `uat` remains a
plain Deployment. The demo canary uses Gateway API traffic routing against the
`gateway-routes/subnetcalc-frontend-dev` HTTPRoute with these steps:

```text
25% -> pause 30s -> 50% -> pause 30s -> 100% -> pause 15s
```

The browser entrypoint stays the SSO-protected app route:
`platform-gateway` -> `gateway-routes/subnetcalc-dev` ->
`sso/oauth2-proxy-subnetcalc-dev` -> `dev/subnetcalc-router`. The router
keeps `/api` on APIM and proxies frontend paths to
`subnetcalc-frontend` in-cluster, the same as UAT. Argo Rollouts shifts
canary traffic on Cilium HTTPRoute `gateway-routes/subnetcalc-frontend-dev`
between `dev/subnetcalc-frontend` and `dev/subnetcalc-frontend-canary`.

Watch the rollout and the route weights:

```bash
kubectl -n dev argo rollouts get rollout subnetcalc-frontend --watch
kubectl -n gateway-routes get httproute subnetcalc-frontend-dev -o yaml --watch
kubectl -n gateway-routes get httproute subnetcalc-frontend-dev -o jsonpath='{range .spec.rules[0].backendRefs[*]}{.name}{"="}{.weight}{"\n"}{end}'
kubectl -n argo-rollouts port-forward svc/argo-rollouts-dashboard 3100:3100
```

Trigger a canary by changing the `subnetcalc-frontend` image tag through the
existing app build flow. In the stage-900 GitOps path, Argo CD reconciles the
rendered policies repo from in-cluster Gitea, so after changing Terraform-owned
manifests run:

```bash
make -C kubernetes/kind gitea-sync AUTO_APPROVE=1
```

Then hard-refresh or wait for the `dev` Argo CD app. Argo CD applies the Rollout
spec; Argo Rollouts owns the stepwise promotion and Gateway API weights.

Reviewer notes: chart `argo-rollouts` is pinned at `2.44.1`, controller image
`quay.io/argoproj/argo-rollouts:v1.11.0` is preloaded when the toggle is true,
and the Gateway API traffic-router plugin is pinned to `v0.5.0`. The local
platform image builder mirrors the plugin binary into
`platform/argo-rollouts-gatewayapi-plugin:v0.5.0`, and the chart initContainer
copies it into the controller pod so cluster startup does not fetch the plugin
from GitHub.

To start a new service with the review-environment workflow already wired in,
seed a Gitea repository from `templates/platform-service`:

```bash
make -C kubernetes/kind scaffold-service NAME=orders ENVIRONMENTS=dev,uat
```

## 16GB Local IDP Profile

Use the local IDP resource profile when you want the SSO/GitOps developer
platform essentials without the full stage-900 teaching stack:

```bash
scripts/platform-workflow.sh preview --execute \
  --variant kind \
  --stage 900 \
  --action plan \
  --preset resource-profile=local-idp-16gb \
  --preset image-distribution=local-cache
```

```bash
scripts/platform-workflow.sh apply --execute \
  --variant kind \
  --stage 900 \
  --action apply \
  --preset resource-profile=local-idp-16gb \
  --preset image-distribution=local-cache \
  --auto-approve
```

The generated command layers `.run/operator/kind-stage900.tfvars` over stage
`900` and `targets/kind.tfvars` through `PLATFORM_TFVARS`. It keeps kind,
Cilium, Argo CD, Gitea, gateway TLS, Keycloak SSO, oauth2-proxy, the Portal API,
and subnetcalc as the single sample workload, along with the visibility stack:
Hubble, Prometheus, Grafana, VictoriaLogs and the collector. It disables APIM,
agentgateway, chatgpt-sim, auth-chat, Headlamp, Langfuse, and the in-cluster
Actions runner.

Measured on a Mac with a 9.36 GB Docker VM, a clean run of this profile takes
about 30 seconds for stage `100` and eleven minutes for stage `900`, and peaks
around 6.5 GiB of container memory. Those numbers assume the
`image-distribution=local-cache` preset shown above; see
[Pass the image-distribution preset](#pass-the-image-distribution-preset) for
what omitting it costs.

## 8GB Local Profile

`resource-profile=local-8gb` is the everyday small shape. It keeps SSO and
Keycloak, the metrics and dashboards, logs and Hubble, and `sentiment` as its
single sample app. It drops the second app repository, the APIM simulator and
the agentgateway AI gateway, which also removes the MCP server, its inspector,
auth-chat and chatgpt-sim, and it drops Alertmanager, External
Secrets, Headlamp, progressive delivery, the UAT workload sync, and the Argo CD
ApplicationSet and notifications controllers.

```bash
scripts/platform-workflow.sh apply --execute \
  --variant kind \
  --stage 900 \
  --action apply \
  --preset resource-profile=local-8gb \
  --preset image-distribution=local-cache \
  --auto-approve
```

The API gateway and AI gateway lessons are not lost; they live in the default
stage-900 shape, which drops nothing.

The profile only ever reduces. It is layered over every stage, not just `900`,
so affirming a capability here would force it on at stage `100` where its
dependencies do not exist yet. Capabilities it keeps come from the stage tfvars.

Grafana is not separable from Prometheus: `enable_grafana` requires
`enable_prometheus`, so a profile that wants dashboards keeps both.

Memory-constrained profiles also lower the Docker VM preflight threshold, which
otherwise demands 8GiB for every shape. The budget lives beside each profile in
[`options.json`](../workflow/options.json) as `preflight.docker_memory_gb`, and
an explicit `KIND_PREFLIGHT_MIN_DOCKER_MEM_GB` in your environment still wins.
Measured peak for this profile is 6.25 GiB of container memory, so a 4GiB
Docker VM is not enough for it today.

### Pass the image-distribution preset

`--preset image-distribution=local-cache` is what points the cluster's
containerd at the host registry that the build step already fills. Without it
there is no `KIND_LOCAL_IMAGE_CACHE_HOST` in the generated command and the node
pulls every image from upstream. Pass it to stage `100` as well as `900`: the
mirror is written into the kind config when the cluster is created, not when the
platform is applied.

Measured on the same machine, same profile, same day, the difference is not
marginal:

| Stage 900 | Outcome |
| --- | --- |
| 632s with the preset | health passed |
| 2331s without it | failed; the Hubble UI rollout timed out mid-apply waiting on downloads |

An apply that leaves the group unset now says so in the preview warnings, so the
omission is visible before the run rather than after it.

This is intentionally a workflow/operator-tfvars profile rather than a `950`
stage. Stages are cumulative and monotonic; a lighter shape after stage `900`
would break that ladder contract.

The full Kind path remains the reference/default shape. Its target profile pins
`gitea_local_access_mode = "nodeport"`, so host-side automation continues to
use the stable localhost NodePorts that Kind already owns.

## Stage ladder

Stages are cumulative. `make kind apply 300 AUTO_APPROVE=1` means "bring the cluster to the stage-300 shape", not "run only stage 300 in isolation".

```mermaid
flowchart LR
    s100["100<br/>Cluster Available"] --> s200["200<br/>Cilium"]
    s200 --> s300["300<br/>Hubble"]
    s300 --> s400["400<br/>Argo CD"]
    s400 --> s500["500<br/>Gitea"]
    s500 --> s600["600<br/>Policies"]
    s600 --> s700["700<br/>App Repos"]
    s700 --> s800["800<br/>Observability"]
    s800 --> s900["900<br/>SSO"]
```

| Stage | Intent | Main toggles |
| --- | --- | --- |
| `100` | Make the cluster available. | `worker_count=0`, `cilium_kube_proxy_replacement=true`, `cni_provider="none"`, `kind_disable_default_cni=true` |
| `200` | Install Cilium as the CNI. | `cni_provider="cilium"` |
| `300` | Add Hubble on top of Cilium. | `enable_hubble=true` |
| `400` | Add Argo CD for GitOps. | `enable_argocd=true`, `argocd_applicationset_enabled=false`, `argocd_notifications_enabled=false` |
| `500` | Add Gitea and re-enable the full Argo CD controller set. | `enable_gitea=true`, `argocd_applicationset_enabled=true`, `argocd_notifications_enabled=true` |
| `600` | Add Kyverno and Cilium policy controls. | `enable_policies=true`, `enable_cert_manager=true`, `enable_cilium_wireguard=true` |
| `700` | Make app repos available to GitOps. | `enable_actions_runner=true`, app repo flags enabled |
| `900` | Add SSO with Keycloak, `oauth2-proxy`, and the secrets lifecycle teaching rung. | `enable_sso=true`, `enable_external_secrets=true` |

## Stage-by-stage control knobs

### Stage 100: cluster available

Stage 100 makes a minimal kind cluster available: one control-plane node, no
extra workers. It is intentionally created without a pod network so later
stages can install Cilium without recreating the cluster.

Cilium Gateway and kube-proxy replacement are pinned here even though Cilium
itself arrives at stage 200. Both rewrite kind config: host 443 must map to
container 443 (Cilium binds the listener on the node host network, not a
NodePort), and `kubeProxyMode` must be `none`. Changing either later recreates
the cluster.

```mermaid
flowchart TB
    subgraph docker["Docker host"]
        cp["kind-local-control-plane<br/>API server + workloads"]
    end
```

- `worker_count = 0` creates a single-node cluster. Terraform clears the control-plane `NoSchedule` taint for that topology with a kubeadm config patch, so workloads still schedule.
- `worker_count = 1` creates a 2-node cluster: 1 control-plane node and 1 worker node. Use `KIND_WORKER_COUNT=1` when you explicitly want that shape.
- `KIND_WORKER_COUNT` pins the worker count at the wrapper layer. `0` means 1 total node, `1` means 2 total nodes, `2` means 3 total nodes, and so on. Leave it unset to let the stage baseline decide. The `local-8gb` resource profile does not change node count.
- `cilium_kube_proxy_replacement = true` is the kind ingress substrate. Cilium owns Gateway API; NGINX Gateway Fabric is not installed.
- `cni_provider = "none"` and `kind_disable_default_cni = true` mean there is no working pod network yet.
- `kubeconfig_context = ""` leaves bootstrap free to create the cluster before the final context name exists.

Stage 100 also reserves the host ports that later stages will use. The Kind port mappings are defined in [`locals.tf`](../../terraform/kubernetes/locals.tf) and the default values for this stage live in [`100-cluster.tfvars`](stages/100-cluster.tfvars).

| Host bind | Var(s) | Intended later use |
| --- | --- | --- |
| `127.0.0.1:6443` | `kind_api_server_port` | Kubernetes API server |
| `127.0.0.1:443` | `gateway_https_host_port` -> container `443` | HTTPS Cilium Gateway at stage `800+` |
| `127.0.0.1:30080` | `argocd_server_node_port` | Argo CD UI at stage `400+` |
| `127.0.0.1:31235` | `hubble_ui_node_port` | Hubble UI at stage `300+` |
| `127.0.0.1:30090` | `gitea_http_node_port` | Gitea HTTP at stage `500+` |
| `127.0.0.1:30022` | `gitea_ssh_node_port` | Gitea SSH at stage `500+` |
| `127.0.0.1:3302` | `grafana_ui_host_port` -> `grafana_ui_node_port=30302` | Grafana UI at stage `800+` |

If any of those host ports are already taken on your machine, override them in a local tfvars file and pass that via `PLATFORM_TFVARS=...`. The preflight check in `make kind apply ...` uses the shared [`check-target-host-ports.sh`](../scripts/check-target-host-ports.sh) adapter to catch conflicts before apply.

Running Lima VMs by themselves are not conflicts for kind. Kind only
needs the shared localhost ports to be free, so `check-lima-stopped` fails when
the Lima gateway proxy is active and `check-lima-stopped` fails when Lima
host forwards or the Lima gateway proxy are active. Use
`make -C kubernetes/lima stop-host-gateway-proxy` or
`make -C kubernetes/lima stop-host-forwards` to release those bindings without
stopping the VM.

Expected behavior: after stage 100, the cluster exists, but node and pod readiness will look wrong because there is no CNI yet.

### Stage 200: add Cilium as the CNI

Stage 200 installs [Cilium](https://docs.cilium.io/en/stable/overview/intro/) as the cluster's [Container Network Interface (CNI)](https://kubernetes.io/docs/concepts/extend-kubernetes/compute-storage-net/network-plugins/). In practice, this is the point where pod-to-pod networking becomes real and the cluster starts looking healthy.

```mermaid
flowchart LR
    subgraph cp["control-plane node"]
        cpa["Cilium agent"]
        pod["Application pod"]
    end
    cpa --> pod
```

- `cni_provider = "cilium"` switches networking over to Cilium.
- `kubeconfig_context = "kind-kind-local"` locks later stages to the created cluster context.
- `enable_hubble = false` keeps observability off for one stage so networking can settle first.

### Stage 300: add Hubble

```mermaid
flowchart LR
    client["client"] --> fe["frontend pod"]
    fe --> ce["Cilium eBPF datapath"]
    ce --> be["backend pod"]
    ce -. "flow events<br/>DNS, TCP, HTTP" .-> relay["Hubble Relay"]
    relay --> ui["Hubble UI"]
```

- `enable_hubble = true` enables Hubble Relay and the UI.
- `cni_provider = "cilium"` stays unchanged because Hubble is additive to Cilium, not a separate network layer.
- `hubble_ui_node_port = 31235` exposes the UI for local inspection.

Think of the split this way:

- Cilium is the datapath and policy engine.
- Hubble is the visibility layer over that datapath.

### Stage 400: add Argo CD for GitOps

Stage 400 introduces [Argo CD](https://argo-cd.readthedocs.io/) so the cluster can reconcile itself from Git. This stage keeps the rollout intentionally conservative by enabling the core Argo CD control plane first, while leaving ApplicationSet and Notifications off until the next step.

```mermaid
flowchart LR
    git["Git source"] --> repo["Argo CD repo server"]
    repo --> ctrl["Argo CD application controller"]
    ctrl --> cluster["Kubernetes cluster"]
    off1["ApplicationSet"] -. "disabled at 400" .- ctrl
    off2["Notifications"] -. "disabled at 400" .- ctrl
```

- `enable_argocd = true` adds the GitOps control plane.
- `argocd_applicationset_enabled = false` limits the initial controller footprint.
- `argocd_notifications_enabled = false` keeps the early install smaller and quieter.

### Stage 500: add Gitea and the full Argo CD controller set

Stage 500 brings [Gitea](https://about.gitea.com/) into the cluster and turns the rest of Argo CD back on. This is the point where the platform starts to look like a self-hosted GitOps environment rather than just a cluster with add-ons.

```mermaid
flowchart LR
    author["platform repo"] --> seed["sync / seed step"]
    seed --> gitea["Gitea"]
    gitea --> argocd["Argo CD"]
    argocd --> cluster["cluster state"]
```

- `enable_gitea = true` adds the in-cluster Git service.
- `argocd_applicationset_enabled = true` re-enables Argo CD fan-out patterns.
- `argocd_notifications_enabled = true` restores the full controller set after the core install is stable.

Gitea keeps a Terraform-owned NetworkPolicy, `allow-gitea-bootstrap`, opening
its HTTP and SSH ports. Kyverno generates a default-deny for every isolated
namespace, and the Cilium rules that reopen Gitea are delivered by Argo CD,
which reads them from Gitea. An apply interrupted between those two steps used
to seal Gitea off with no way back: every repo-backed Application went to
`sync=Unknown` because the repo server could not read the repository holding the
policy that would let it read the repository. The rule names no source, because
a NetworkPolicy that selects a pod turns on isolation for it, and an
argocd-only rule would have cut off the NodePort Terraform itself uses to
create the org. Its egress half covers kube-dns and Gitea's own database:
serving a git fetch means answering an SSH key lookup, and a Gitea that cannot
reach Postgres reports a perfectly good deploy key as `permission denied`.

### Stage 600: add policy controls

Stage 600 adds the policy layer. The useful mental model is that Cilium policies control runtime network paths, while Kyverno policies control what Kubernetes objects are allowed or mutated at admission time.

```mermaid
flowchart LR
    subgraph runtime["runtime path"]
        poda["pod A"] --> cnp["Cilium policy"]
        cnp --> podb["pod B"]
    end
    subgraph admission["admission path"]
        apply["kubectl / Argo CD"] --> kyv["Kyverno"]
        kyv --> api["Kubernetes API"]
    end
```

- `enable_policies = true` turns on the policy stack.
- `enable_cilium_wireguard = true` adds encrypted node-to-node transport in the Cilium layer.
- `enable_cert_manager = true` lays groundwork for the later TLS stages.

### Stage 700: app repos

Stage 700 is where app repos become available to GitOps. The platform seeds
the app repos into Gitea, enables the in-cluster runner when that path is in
use, and gives Argo CD real application sources to watch.

```mermaid
flowchart LR
    seed["repo seed"] --> gitea["Gitea app repos"]
    gitea --> runner["Actions runner"]
    gitea --> argocd["Argo CD"]
    runner --> builds["build / test"]
    argocd --> apps["deployed apps"]
```

- `enable_actions_runner = true` adds the in-cluster CI executor.
- `enable_app_repo_subnetcalc = true` and `enable_app_repo_sentiment = true` seed the demo application repos.

With the default `KIND_IMAGE_DISTRIBUTION_MODE=registry` path, the served workloads stay the same but this stage takes the faster Docker-host route instead: the host registry becomes the image source of truth and the in-cluster Actions runner path is disabled for that run. Switch back to `load` if you explicitly want the old `kind load` behavior.

The demo applications are explained in [docs/sample-apps.md](docs/sample-apps.md).

### Stage 800: observability

Stage 800 makes the platform feel more like a real environment: HTTPS routes
are enabled, Headlamp is added for cluster UI access, and the

```mermaid
flowchart LR
    user["browser"] --> https["HTTPS gateway"]
    https --> apps["platform apps"]
    apps --> prom["Prometheus"]
    prom --> graf["Grafana"]
    headlamp["Headlamp"] --> cluster["cluster API"]
```

- `enable_gateway_tls = true` switches platform routes to HTTPS through Cilium Gateway.
- `enable_headlamp = true` adds a Kubernetes dashboard.

#### Two definitions per observability app

`enable_app_of_apps` decides which Application deploys Prometheus, Grafana and
the rest: the Terraform-rendered one in
[`observability.tf`](../../terraform/kubernetes/observability.tf), or the static
manifest under [`apps/argocd-apps`](../../terraform/kubernetes/apps/argocd-apps).
The two hold their own copies of the same Helm values and had drifted to
different memory limits and retention windows, so selecting a profile quietly
selected a different Prometheus. A contract test now holds the server sizing and
retention equal across both; when you change one, change the other.

Two sizing notes worth carrying:

- Grafana 12 needs real CPU before it answers `/api/health`. A 75m ceiling
  throttled its startup past the liveness probe and the kubelet restarted it in
  a loop. Limits are ceilings, not reservations, so it now requests 20m and caps
  at a full core.
- Grafana also fetches its preinstalled apps from grafana.com at startup. With
  no egress those are two blocking calls that run to timeout, so
  `plugins.preinstall_disabled` is set in both definitions.

### Stage 900: SSO

Stage 900 adds [Keycloak](https://www.keycloak.org/) and `oauth2-proxy`, then swaps the
gateway routes to the SSO-protected set. From here on, the platform is not
just encrypted; it is also fronted by a login flow.

```mermaid
flowchart LR
    user["user"] --> proxy["oauth2-proxy"]
    proxy --> keycloak["Keycloak"]
    proxy --> app["protected app"]
    keycloak --> id["users, groups, clients"]
```

- `enable_sso = true` enables Keycloak and the `oauth2-proxy` layer.
- `enable_argocd_oidc = true` lets Argo CD enforce the `platform-admins` and `platform-viewers` group mapping.
- `enable_external_secrets = true` adds External Secrets Operator and the `eso-demo` app, which uses the kubernetes provider.
- `platform_gateway_routes_path = "apps/platform-gateway-routes-sso"` switches the ingress routes to the protected variant.
- The earlier TLS and gateway work from stage 800 remains in place; stage 900 adds authentication on top.

#### External Secrets teaching rung

Stage 900 includes External Secrets Operator as an opt-in secrets-lifecycle
example. The GitOps path installs the `external-secrets` controller, then
applies `apps/eso-demo`:

```mermaid
flowchart LR
    source["Secret<br/>eso-demo-source"] --> store["SecretStore<br/>kubernetes provider"]
    store --> ext["ExternalSecret<br/>kubernetes-provider-demo"]
    ext --> secret["Secret<br/>eso-demo-materialized"]
```

The kubernetes provider keeps the demo self-contained without reaching for the
fake provider, which upstream marks unmaintained and warns about on every
reconcile. A plain Secret in the namespace stands in for the remote secret
manager, a least-privilege service account reads it, and ESO materializes a
normal Kubernetes Secret named `eso-demo-materialized`.

A real provider keeps the same application shape. Replace the `SecretStore`
provider block with a provider such as AWS Secrets Manager, Azure Key Vault,
Google Secret Manager, Vault, or Kubernetes, add the provider authentication
Secret or workload identity binding required by that backend, and point each
`ExternalSecret.spec.data[].remoteRef.key` at the real secret path. Workloads
continue to consume only the materialized Kubernetes Secret.

## Reset

```bash
make reset AUTO_APPROVE=1
```

`make reset` is the normal way to tear down this kind environment.

`make stop-kind` and `make start-kind` are lower-level helpers that stop or start the Docker containers backing the kind nodes. They pause and resume the cluster containers; they do not reprovision the cluster.

## Useful troubleshooting command

```bash
make preload-images STAGE=900 2>&1 | tee ../../.run/preload.log
```
