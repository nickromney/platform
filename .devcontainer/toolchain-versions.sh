#!/usr/bin/env bash

DEVCONTAINER_DOCKER_FEATURE_REF="${DEVCONTAINER_DOCKER_FEATURE_REF:-ghcr.io/devcontainers/features/docker-outside-of-docker:1.11.0}"
DEVCONTAINER_DOCKER_CLI_VERSION="${DEVCONTAINER_DOCKER_CLI_VERSION:-29.10.2}"
DEVCONTAINER_DOCKER_BUILDX_VERSION="${DEVCONTAINER_DOCKER_BUILDX_VERSION:-0.39.1}"
DEVCONTAINER_DOCKER_COMPOSE_CHANNEL="${DEVCONTAINER_DOCKER_COMPOSE_CHANNEL:-v2}"
DEVCONTAINER_NODE_FEATURE_REF="${DEVCONTAINER_NODE_FEATURE_REF:-ghcr.io/devcontainers/features/node:1.7.1}"
DEVCONTAINER_NODE_VERSION="${DEVCONTAINER_NODE_VERSION:-24.24.0}"
DEVCONTAINER_NODE_PNPM_VERSION="${DEVCONTAINER_NODE_PNPM_VERSION:-none}"
DEVCONTAINER_NODE_NVM_VERSION="${DEVCONTAINER_NODE_NVM_VERSION:-0.42.0}"

# After changing a version here, run refresh-toolchain-checksums.sh --execute.
ARKADE_VERSION="${ARKADE_VERSION:-0.12.3}"
# CI only: the devcontainer takes bats from apt. Not BATS_VERSION, which bats
# itself exports, so a run inside a test would pick up the wrong version.
CI_BATS_VERSION="${CI_BATS_VERSION:-1.13.0}"
BUN_VERSION="${BUN_VERSION:-bun-v1.5.0}"
KYVERNO_VERSION="${KYVERNO_VERSION:-v1.19.2}"
LEFTHOOK_VERSION="${LEFTHOOK_VERSION:-v2.3.3}"
# The linter itself was the only lint tool here with no pinned version, in any
# environment: brew on macOS, apt in the devcontainer, and whatever
# ubuntu-latest happened to ship in CI. That is how PR #201 passed locally on
# 0.11.0 and failed CI on 0.9.0 with 449 SC2317 findings -- a check 0.9.0 emits
# and later versions do not.
#
# Note the wording above: a comment starting with the word "shellcheck" right
# after the hash is parsed as a DIRECTIVE, not prose, and fails with SC1073.
# This comment said exactly that and broke the file it documents.
SHELLCHECK_VERSION="${SHELLCHECK_VERSION:-v0.11.0}"
LIMA_VERSION="${LIMA_VERSION:-v2.3.1}"
MKCERT_VERSION="${MKCERT_VERSION:-v1.4.4}"
OPENTOFU_VERSION="${OPENTOFU_VERSION:-1.13.12}"
# Pinned because CI installs it from the GitHub release rather than apt:
# ripgrep is the one tool ten gated Bats files need that the ubuntu-latest
# image does not ship, and reaching for apt to get it made every CI run pay
# for apt-get update -- over six minutes when the Azure mirror stalls.
# Tags are bare, with no leading v.
RIPGREP_VERSION="${RIPGREP_VERSION:-16.0.0}"
# Pinned because the devcontainer used to take it from apt (1.33.0) while CI
# installed 1.38.0. Go needs no pin here: install-toolchain.sh reads the `go`
# directive the modules already declare, the same source tests/ci-workflow.bats
# holds CI's setup-go version to.
YAMLLINT_VERSION="${YAMLLINT_VERSION:-1.38.0}"
# Go's source of truth is the `go` directive every module declares, not an
# upstream release feed -- so this is not in toolchain-sources.tsv and
# update-versions does not move it. It is restated here only because the image
# build sees .devcontainer/ and nothing else, so install-toolchain.sh cannot
# read go.mod. tests/devcontainer-toolchain-surface.bats holds the two equal.
GO_VERSION="${GO_VERSION:-1.26.12}"
STARSHIP_VERSION="${STARSHIP_VERSION:-v1.28.1}"
STEP_VERSION="${STEP_VERSION:-v0.31.1}"
VIM_SENSIBLE_REF="${VIM_SENSIBLE_REF:-0ce2d843d6f588bb0c8c7eec6449171615dc56d9}"

# Host lint/format toolchain. These are resolved per platform by
# scripts/install-tool-hints.sh (mise/brew/pacman/...), not by this
# devcontainer, so they need explicit pins to land the whole
# support matrix (macOS, Ubuntu, Arch, and the cloud VM host) on the same
# cooldown-cleared version rather than "@latest". ruff and deno resolve their
# newest cooldown-eligible release through the github source in
# toolchain-sources.tsv; biome and markdownlint-cli2 are audit-only there
# because biome tags carry an "@biomejs/biome@" prefix and markdownlint-cli2
# ships on npm, neither of which the github release resolver understands.
RUFF_VERSION="${RUFF_VERSION:-0.17.8}"
DENO_VERSION="${DENO_VERSION:-v2.9.9}"
BIOME_VERSION="${BIOME_VERSION:-2.6.11}"
MARKDOWNLINT_CLI2_VERSION="${MARKDOWNLINT_CLI2_VERSION:-0.25.0}"

# Tools arkade also carries, which scripts/install-tool-hints.sh suggests on a
# host. The devcontainer downloads them itself, to check them first.
# shellcheck disable=SC2034 # sourced by install/check scripts that consume the version matrix
DEVCONTAINER_ARKADE_TOOLS=(
  "cilium=v0.20.3"
  "helm=v4.3.3"
  "hubble=v1.20.5"
  "jq=jq-1.8.2"
  "k3sup=0.13.14"
  "kind=v0.33.0"
  "kubectl=v1.38.0"
  "kubie=v0.28.1"
  "kubectx=v0.11.0"
  "terragrunt=v1.2.4"
  "yq=v4.55.1"
)
