#!/usr/bin/env bash
set -euo pipefail

fail() { echo "sync-gitea-repo: $*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../../../scripts/lib/shell-cli.sh"

usage() {
  cat <<EOF
Usage: ${0##*/} [--dry-run] [--execute]

Synchronize the configured repository into Gitea.

$(shell_cli_standard_options)
EOF
}

shell_cli_handle_standard_no_args usage \
  "would sync SOURCE_DIR into Gitea if needed" \
  "$@"

: "${STACK_DIR:?STACK_DIR is required}"
: "${SOURCE_DIR:?SOURCE_DIR is required (host path to the repo content)}"
: "${GITEA_ADMIN_USERNAME:?GITEA_ADMIN_USERNAME is required}"
: "${GITEA_ADMIN_PWD:?GITEA_ADMIN_PWD is required}"
: "${GITEA_SSH_USERNAME:?GITEA_SSH_USERNAME is required (typically git)}"
: "${GITEA_REPO_OWNER:?GITEA_REPO_OWNER is required}"
: "${GITEA_REPO_NAME:?GITEA_REPO_NAME is required}"
: "${DEPLOY_KEY_TITLE:?DEPLOY_KEY_TITLE is required}"
: "${DEPLOY_PUBLIC_KEY:?DEPLOY_PUBLIC_KEY is required}"
: "${SSH_PRIVATE_KEY_PATH:?SSH_PRIVATE_KEY_PATH is required}"

GITEA_REPO_OWNER_IS_ORG="${GITEA_REPO_OWNER_IS_ORG:-false}"
GITEA_REPO_OWNER_FALLBACK="${GITEA_REPO_OWNER_FALLBACK:-}"

command -v curl >/dev/null 2>&1 || fail "curl not found"
command -v git >/dev/null 2>&1 || fail "git not found"

[[ -d "${SOURCE_DIR}" ]] || fail "SOURCE_DIR does not exist: ${SOURCE_DIR}"

# shellcheck source=/dev/null
source "${STACK_DIR}/scripts/gitea-local-access.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/gitea-repo-lib.sh"

tmp=""
cleanup() {
  local d="${tmp:-}"
  gitea_local_access_cleanup || true
  if [[ -n "$d" && -d "$d" ]]; then
    rm -rf "$d"
  fi
  return 0
}
trap cleanup EXIT

refresh_gitea_git_access() {
  gitea_local_access_reset both
  : "${GITEA_HTTP_BASE:?GITEA_HTTP_BASE is required after local access setup}"
  : "${GITEA_SSH_HOST:?GITEA_SSH_HOST is required after local access setup}"
  : "${GITEA_SSH_PORT:?GITEA_SSH_PORT is required after local access setup}"
  wait_for_gitea
}

seed_repo() {
  cleanup_tmp || true
  tmp=$(mktemp -d)

  mkdir -p "${tmp}/repo"
  if command -v rsync >/dev/null 2>&1; then
    rsync -a \
      --exclude '.git' \
      --exclude '.DS_Store' \
      --exclude 'node_modules' \
      --exclude '.venv' \
      --exclude '__pycache__' \
      --exclude '.run' \
      --exclude '.pytest_cache' \
      --exclude '.ruff_cache' \
      "${SOURCE_DIR}/" "${tmp}/repo/"
  else
    cp -R "${SOURCE_DIR}/." "${tmp}/repo/"
  fi

  pushd "${tmp}/repo" >/dev/null
  git init -q
  git config user.email "kind-demo@local"
  git config user.name "kind-demo"
  git config commit.gpgsign false
  git add -A

  if git diff --cached --quiet; then
    git commit -q --allow-empty -m "sync ${GITEA_REPO_NAME}"
  else
    git commit -q -m "sync ${GITEA_REPO_NAME}"
  fi

  git branch -M main

  local pushed="false"
  for i in {1..20}; do
    local remote_url ssh_cmd
    refresh_gitea_git_access
    remote_url="ssh://${GITEA_SSH_USERNAME}@${GITEA_SSH_HOST}:${GITEA_SSH_PORT}/${GITEA_REPO_OWNER}/${GITEA_REPO_NAME}.git"
    ssh_cmd="ssh -i ${SSH_PRIVATE_KEY_PATH} -p ${GITEA_SSH_PORT} -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
    if git remote get-url origin >/dev/null 2>&1; then
      git remote set-url origin "${remote_url}"
    else
      git remote add origin "${remote_url}"
    fi
    if GIT_SSH_COMMAND="$ssh_cmd" git push -q --force origin main; then
      pushed="true"
      break
    fi
    echo "git push failed, retrying... ($i/20)" >&2
    sleep 3
  done

  popd >/dev/null
  if [[ "$pushed" != "true" ]]; then
    echo "git push failed after retries" >&2
    return 1
  fi

  return 0
}

gitea_local_access_setup both
: "${GITEA_HTTP_BASE:?GITEA_HTTP_BASE is required after local access setup}"
: "${GITEA_SSH_HOST:?GITEA_SSH_HOST is required after local access setup}"
: "${GITEA_SSH_PORT:?GITEA_SSH_PORT is required after local access setup}"

wait_for_gitea
create_repo_if_missing
ensure_deploy_key

if ! seed_repo; then
  fail "git push failed"
fi

echo "Synced ${GITEA_REPO_OWNER}/${GITEA_REPO_NAME} from ${SOURCE_DIR}"
