#!/usr/bin/env bash
# shellcheck shell=bash
#
# Puts an owner, a repo and one current deploy key in place in Gitea, ready for a
# push. Source it, then call create_repo_if_missing and ensure_deploy_key.
#
# The caller provides fail(), the scratch directory name in tmp, and:
#   GITEA_HTTP_BASE  GITEA_ADMIN_USERNAME  GITEA_ADMIN_PWD
#   GITEA_REPO_OWNER  GITEA_REPO_OWNER_IS_ORG  GITEA_REPO_OWNER_FALLBACK
#   GITEA_REPO_NAME  DEPLOY_KEY_TITLE  DEPLOY_PUBLIC_KEY

is_true() {
  case "${1}" in
    true|TRUE|1|yes|YES|y|Y) return 0 ;;
    *) return 1 ;;
  esac
}

cleanup_tmp() {
  local d="${tmp:-}"
  if [[ -n "$d" && -d "$d" ]]; then
    rm -rf "$d"
  fi
  tmp=""
  return 0
}

wait_for_gitea() {
  local code
  for i in {1..120}; do
    code="$(curl -sS -o /dev/null -w "%{http_code}" --connect-timeout 2 --max-time 5 \
      "${GITEA_HTTP_BASE}/api/v1/version" 2>/dev/null || echo 000)"
    if [[ "${code}" =~ ^[234][0-9][0-9]$ ]]; then
      return 0
    fi
    echo "Waiting for Gitea API... ($i/120)" >&2
    sleep 2
  done
  fail "Gitea API not reachable at ${GITEA_HTTP_BASE}"
}

repo_exists_for_owner() {
  local owner="$1"
  local code
  code=$(curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    "${GITEA_HTTP_BASE}/api/v1/repos/${owner}/${GITEA_REPO_NAME}" || echo 000)
  [[ "$code" == "200" ]]
}

ensure_org_exists() {
  if ! is_true "${GITEA_REPO_OWNER_IS_ORG}"; then
    return 0
  fi

  local code payload
  code=$(curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    "${GITEA_HTTP_BASE}/api/v1/orgs/${GITEA_REPO_OWNER}" || echo 000)

  if [[ "${code}" == "200" ]]; then
    return 0
  fi

  payload=$(cat <<EOF
{"username":"${GITEA_REPO_OWNER}"}
EOF
)

  echo "Gitea org '${GITEA_REPO_OWNER}' is missing; creating it before syncing repos" >&2
  code=$(curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    -H "Content-Type: application/json" \
    -d "${payload}" \
    "${GITEA_HTTP_BASE}/api/v1/orgs" || echo 000)

  if [[ "${code}" != "201" && "${code}" != "409" && "${code}" != "422" ]]; then
    fail "create org '${GITEA_REPO_OWNER}' returned HTTP ${code}"
  fi

  code=$(curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    "${GITEA_HTTP_BASE}/api/v1/orgs/${GITEA_REPO_OWNER}" || echo 000)
  [[ "${code}" == "200" ]] || fail "organization '${GITEA_REPO_OWNER}' is still unavailable after create attempt (HTTP ${code})"
}

transfer_repo_if_needed() {
  if ! is_true "${GITEA_REPO_OWNER_IS_ORG}"; then
    return 0
  fi

  if [[ -z "${GITEA_REPO_OWNER_FALLBACK}" ]]; then
    return 0
  fi

  if repo_exists_for_owner "${GITEA_REPO_OWNER}"; then
    return 0
  fi

  if ! repo_exists_for_owner "${GITEA_REPO_OWNER_FALLBACK}"; then
    return 0
  fi

  local payload code
  payload=$(cat <<EOF
{"new_owner":"${GITEA_REPO_OWNER}"}
EOF
)

  code=$(curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    -H "Content-Type: application/json" \
    -d "${payload}" \
    "${GITEA_HTTP_BASE}/api/v1/repos/${GITEA_REPO_OWNER_FALLBACK}/${GITEA_REPO_NAME}/transfer" || echo 000)

  if [[ "${code}" != "202" && "${code}" != "201" && "${code}" != "409" ]]; then
    fail "Transfer repo returned HTTP $code"
  fi
}

create_repo_if_missing() {
  if repo_exists_for_owner "${GITEA_REPO_OWNER}"; then
    return 0
  fi

  ensure_org_exists

  transfer_repo_if_needed
  if repo_exists_for_owner "${GITEA_REPO_OWNER}"; then
    return 0
  fi

  local payload code
  payload=$(cat <<EOF
{"name":"${GITEA_REPO_NAME}","private":true,"auto_init":false,"default_branch":"main"}
EOF
)

  local create_url
  if is_true "${GITEA_REPO_OWNER_IS_ORG}"; then
    create_url="${GITEA_HTTP_BASE}/api/v1/orgs/${GITEA_REPO_OWNER}/repos"
  else
    create_url="${GITEA_HTTP_BASE}/api/v1/user/repos"
  fi

  code=$(curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    -H "Content-Type: application/json" \
    -d "${payload}" \
    "${create_url}" || echo 000)

  if [[ "$code" != "201" && "$code" != "409" ]]; then
    fail "Create repo returned HTTP $code"
  fi
}

deploy_keys_url() {
  printf '%s/api/v1/repos/%s/%s/keys' "${GITEA_HTTP_BASE}" "${GITEA_REPO_OWNER}" "${GITEA_REPO_NAME}"
}

deploy_public_key_identity() {
  local key_type key_body rest
  read -r key_type key_body rest <<<"${DEPLOY_PUBLIC_KEY}"
  [[ -n "${key_type}" && -n "${key_body}" ]] || return 1
  printf '%s %s\n' "${key_type}" "${key_body}"
}

list_repo_deploy_keys() {
  curl -fsS \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    "$(deploy_keys_url)"
}

repo_has_current_deploy_key() {
  local keys_json="$1"
  local key_identity
  key_identity="$(deploy_public_key_identity)" || fail "DEPLOY_PUBLIC_KEY is not a valid SSH public key"

  jq -e --arg title "${DEPLOY_KEY_TITLE}" --arg key "${key_identity}" '
    [.[] | select(
      .title == $title
      and ((.key // "" | split(" ")[0:2] | join(" ")) == $key)
      and (.read_only == false)
    )] | length > 0
  ' <<<"${keys_json}" >/dev/null
}

repo_deploy_key_id_by_title() {
  local keys_json="$1"
  jq -er --arg title "${DEPLOY_KEY_TITLE}" '.[] | select(.title == $title) | .id' <<<"${keys_json}" | head -n 1
}

delete_repo_deploy_key() {
  local key_id="$1"
  local code
  code=$(curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    -X DELETE \
    "$(deploy_keys_url)/${key_id}" || echo 000)

  if [[ "${code}" != "204" && "${code}" != "404" ]]; then
    fail "Delete stale deploy key returned HTTP ${code}"
  fi
}

post_repo_deploy_key() {
  local key_identity payload
  key_identity="$(deploy_public_key_identity)" || fail "DEPLOY_PUBLIC_KEY is not a valid SSH public key"
  payload=$(cat <<EOF
{"title":"${DEPLOY_KEY_TITLE}","key":"${key_identity}","read_only":false}
EOF
)

  curl -sS -o /dev/null -w "%{http_code}" \
    -u "${GITEA_ADMIN_USERNAME}:${GITEA_ADMIN_PWD}" \
    -H "Content-Type: application/json" \
    -d "${payload}" \
    "$(deploy_keys_url)" || echo 000
}

ensure_deploy_key() {
  command -v jq >/dev/null 2>&1 || fail "jq not found"

  local code keys_json key_id attempt
  for attempt in 1 2 3 4 5; do
    code="$(post_repo_deploy_key)"

    if [[ "${code}" == "201" ]]; then
      return 0
    fi

    if [[ "${code}" != "422" && "${code}" != "409" ]]; then
      fail "Add deploy key returned HTTP ${code}"
    fi

    keys_json="$(list_repo_deploy_keys)" || fail "Add deploy key returned HTTP ${code}; could not list deploy keys"
    if repo_has_current_deploy_key "${keys_json}"; then
      return 0
    fi

    key_id="$(repo_deploy_key_id_by_title "${keys_json}" || true)"
    if [[ -n "${key_id}" ]]; then
      echo "Replacing stale Gitea deploy key '${DEPLOY_KEY_TITLE}' for ${GITEA_REPO_OWNER}/${GITEA_REPO_NAME}" >&2
      delete_repo_deploy_key "${key_id}"

      code="$(post_repo_deploy_key)"
      if [[ "${code}" == "201" ]]; then
        keys_json="$(list_repo_deploy_keys)" || fail "Could not list deploy keys after replacing stale key"
        repo_has_current_deploy_key "${keys_json}" && return 0
      fi
      if [[ "${code}" != "422" && "${code}" != "409" ]]; then
        fail "Add deploy key returned HTTP ${code} after replacing stale key"
      fi
    fi

    if [[ "${attempt}" == "5" ]]; then
      fail "Add deploy key returned HTTP ${code}, but the current key is not attached to ${GITEA_REPO_OWNER}/${GITEA_REPO_NAME}"
    fi

    echo "Gitea deploy key '${DEPLOY_KEY_TITLE}' was not attached after HTTP ${code}; retrying... (${attempt}/5)" >&2
    sleep 2
  done
}
