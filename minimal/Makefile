# A kind cluster whose whole platform is delivered by Argo CD from this repo.
#   make up        create the cluster and hand over to Argo CD (safe to repeat)
#   make images    build the demo apps and record their tags (part of up)
#   make push      publish the working tree to the cluster
#   make status    show every Argo CD application
#   make check     prove the YAML is well formed and every chart renders
#   make smoke     log in to every UI and the API server as the demo users
#   make e2e       the same users in a real browser: log in, then use each UI
#   make versions  show charts with a newer release (bash versions.sh --write updates)
#   make down      delete the cluster; the image cache is kept
SHELL := /bin/bash

CLUSTER      := platform-min
NODE_IMAGE   ?= kindest/node:v1.36.4@sha256:099e049362a1526b2db71494e1947aae99bd16290d7c895f2b7ea312e3cbfaed
CILIUM       := 1.20.6
ARGOCD_CHART := 10.20.14
GATEWAY_API  := v1.6.1
# Keep equal to the agentgateway row in apps/charts.yaml.
AGENTGATEWAY := v2.2.1
# Every registry the platform pulls images from. Each gets a pull-through
# cache container that outlives the cluster, so a second `make up` pulls
# nothing from the internet.
REGISTRIES   := docker.io quay.io ghcr.io registry.k8s.io reg.kyverno.io docker.gitea.com cr.agentgateway.dev ecr-public.aws.com

# The cluster gets its own kubeconfig; ~/.kube/config is left alone.
export KUBECONFIG := $(CURDIR)/.state/kubeconfig

# The demo apps under ../apps, each built into one image.
APPS         := subnetcalc

.PHONY: up images push status check smoke e2e versions down cache-down
up: images push
	cp "$$(mkcert -CAROOT)/rootCA.pem" .state/ca.pem
	set -e; for r in $(REGISTRIES); do \
	  upstream=$$r; [ $$r != docker.io ] || upstream=registry-1.docker.io; \
	  mkdir -p .state/certs.d/$$r; \
	  printf 'server = "https://%s"\n[host."http://kind-cache-%s:5000"]\n  capabilities = ["pull", "resolve"]\n' \
	    $$upstream $$r > .state/certs.d/$$r/hosts.toml; \
	done
	# dhi.io needs a login, so the cluster pulls its images from the local
	# registry, where `make images` has copied them.
	mkdir -p .state/certs.d/dhi.io
	printf 'server = "https://dhi.io"\n[host."http://kind-registry:5000"]\n  capabilities = ["pull", "resolve"]\n' > .state/certs.d/dhi.io/hosts.toml
	mkdir -p .state/certs.d/kind-registry:5000
	printf '[host."http://kind-registry:5000"]\n' > .state/certs.d/kind-registry:5000/hosts.toml
	kind get clusters 2>/dev/null | grep -qx $(CLUSTER) || kind create cluster --config kind.yaml --image $(NODE_IMAGE)
	set -e; for r in $(REGISTRIES); do \
	  upstream=$$r; [ $$r != docker.io ] || upstream=registry-1.docker.io; \
	  docker inspect kind-cache-$$r >/dev/null 2>&1 || docker run --detach --restart=always \
	    --name kind-cache-$$r --network kind --volume kind-cache-$$r:/var/lib/registry \
	    --env REGISTRY_PROXY_REMOTEURL=https://$$upstream registry:3 >/dev/null; \
	done
	docker network connect kind kind-registry 2>/dev/null || true
	kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/$(GATEWAY_API)/experimental-install.yaml
	# Kubernetes 1.37 refuses two agentgateway CRDs because their duration
	# strings declare no length, which makes the validation rules look too
	# costly. The chart cannot be told to add one, so it is added here.
	bash charts.sh --template agentgateway-crds agentgateway-system ghcr.io/kgateway-dev/charts agentgateway-crds $(AGENTGATEWAY) \
	  | yq '(.. | select(tag == "!!map") | select(.type == "string") | select(.maxLength == null) | select(."x-kubernetes-validations"[]?.rule | contains("(h|m|s|ms)){1,4}$$"))).maxLength = 28' \
	  | kubectl apply --server-side -f -
	helm upgrade --install cilium cilium --repo https://helm.cilium.io --version $(CILIUM) \
	  --namespace kube-system --values bootstrap/cilium-values.yaml --wait
	kubectl create namespace cert-manager --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n cert-manager create secret tls mkcert-ca-key-pair \
	  --cert "$$(mkcert -CAROOT)/rootCA.pem" --key "$$(mkcert -CAROOT)/rootCA-key.pem" \
	  --dry-run=client -o yaml | kubectl apply -f -
	helm upgrade --install argocd argo-cd --repo https://argoproj.github.io/argo-helm --version $(ARGOCD_CHART) \
	  --namespace argocd --create-namespace --values bootstrap/argocd-values.yaml
	kubectl apply -f bootstrap/git-server.yaml
	# Argo CD retries a failed first read only after two minutes, so the repo
	# and Argo CD itself must be ready before the root application exists.
	kubectl -n argocd rollout status --timeout=180s deployment/git deployment/argocd-repo-server statefulset/argocd-application-controller
	kubectl apply -f bootstrap/root.yaml

images:
	bash images.sh $(APPS)

# Publishes the working tree as it stands, committed or not, as a snapshot
# commit that never lands on a branch. The cluster's repo fetches it; nothing
# is pushed, so the repository's pre-push gate is not involved.
push:
	mkdir -p .state
	[ -d .state/repo.git ] || git init --quiet --bare --initial-branch=main .state/repo.git
	set -euo pipefail; export GIT_INDEX_FILE="$(CURDIR)/.state/index"; \
	  root=$$(git rev-parse --show-toplevel); \
	  git read-tree HEAD; \
	  git -C "$$root" add --all; \
	  git update-ref refs/snapshots/minimal "$$(git commit-tree "$$(git write-tree)" -m "working tree snapshot")"; \
	  git -C .state/repo.git fetch --quiet --force "$$root" refs/snapshots/minimal:refs/heads/main

status:
	kubectl -n argocd get applications

# Needs no cluster. yamllint catches malformed YAML and duplicate keys; helm
# renders every chart row with its values; kustomize builds what Argo CD would;
# kyverno runs each policy against the example resources beside it.
check:
	yamllint --strict --config-data '{extends: default, rules: {document-start: disable, truthy: disable, line-length: disable, comments: disable, braces: disable, brackets: disable, indentation: {indent-sequences: whatever}}}' \
	  kind.yaml apps bootstrap values manifests workloads
	mkdir -p .state && : > .state/rendered.yaml
	set -o pipefail; bash charts.sh | while IFS=$$'\t' read -r name namespace repo chart version _; do \
	  files=(); for f in values/$$chart.yaml values/$$name.yaml; do [ ! -f $$f ] || files+=(--values $$f); done; \
	  bash charts.sh --template "$$name" "$$namespace" "$$repo" "$$chart" "$$version" "$${files[@]}" >> .state/rendered.yaml \
	    && echo "ok    $$name" || { echo "FAIL  $$name"; exit 1; }; \
	done
	helm template argocd argo-cd --repo https://argoproj.github.io/argo-helm --version $(ARGOCD_CHART) \
	  --values bootstrap/argocd-values.yaml >> .state/rendered.yaml
	kubectl kustomize manifests/dev >> .state/rendered.yaml
	# The hardened images rendered must be exactly the ones `make images` copies.
	diff <(grep -hoE 'dhi\.io/[A-Za-z0-9._/-]+:[A-Za-z0-9._-]+' .state/rendered.yaml | sort -u) <(grep -v '^#' images/hardened.txt) \
	  && echo "ok    images/hardened.txt"
	set -e; for d in manifests/*/; do \
	  if [ -f $$d/kustomization.yaml ]; then kubectl kustomize $$d >/dev/null; \
	  else bad=$$(yq 'select((has("apiVersion") and has("kind")) | not) | filename' $$d*.yaml); \
	    [ -z "$$bad" ] || { echo "FAIL  $$bad"; exit 1; }; fi; \
	  echo "ok    $$d"; \
	done

	set -o pipefail; kyverno test manifests/kyverno-policies | grep 'Test Summary'

smoke:
	bash smoke.sh

# Playwright reuses its browser download from ~/Library/Caches/ms-playwright;
# on a fresh machine run `cd e2e && bunx playwright install chromium` once.
e2e:
	cd e2e && bun install --frozen-lockfile && bunx playwright test

versions:
	bash versions.sh

down:
	kind delete cluster --name $(CLUSTER)

# Other projects also call their registry kind-registry: it is the name in kind's
# own guide. Ours is the one that keeps its images in the volume of that name.
cache-down:
	@docker info >/dev/null || { echo "FAIL Docker does not answer; nothing was removed"; exit 1; }
	rc=0; for r in $(addprefix kind-cache-,$(REGISTRIES)) kind-registry; do \
	  if docker inspect $$r >/dev/null 2>&1; then \
	    docker inspect --format '{{range .Mounts}}{{println .Name}}{{end}}' $$r | grep -qx $$r \
	      || { echo "SKIP  container $$r is not from here"; continue; }; \
	    docker rm --force --volumes $$r || rc=1; \
	  fi; \
	  ! docker volume inspect $$r >/dev/null 2>&1 || docker volume rm $$r || rc=1; \
	done; exit $$rc
