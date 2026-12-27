#!/usr/bin/env bats
#
# sync-gitea-policies.sh and sync-gitea-repo.sh both have to end up with an
# owner, a repo and one current deploy key in Gitea before they push. Every test
# here runs the real scripts, both of them, against a scripted Gitea, and checks
# the exact requests that reach it.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export REPO_ROOT

  export FAKE_GITEA="${BATS_TEST_TMPDIR}/gitea"
  export STUB_BIN="${BATS_TEST_TMPDIR}/bin"
  export WORK_TMP="${BATS_TEST_TMPDIR}/work"
  mkdir -p "${STUB_BIN}" "${WORK_TMP}" "${BATS_TEST_TMPDIR}/source"
  printf 'content\n' >"${BATS_TEST_TMPDIR}/source/README.md"
  source "${REPO_ROOT}/kubernetes/kind/tests/render-contract-fixture.bash"
  full_render_contract >"${BATS_TEST_TMPDIR}/render-contract.json"
  write_curl_stub
  write_git_stub

  export PATH="${STUB_BIN}:${PATH}"
  export STACK_DIR="${REPO_ROOT}/terraform/kubernetes"
  export SOURCE_DIR="${BATS_TEST_TMPDIR}/source"
  export GITEA_LOCAL_ACCESS_MODE=nodeport
  export GITEA_HTTP_BASE=http://gitea.invalid
  export GITEA_SSH_HOST=gitea.invalid
  export GITEA_SSH_PORT=30022
  export GITEA_ADMIN_USERNAME=admin
  export GITEA_ADMIN_PWD=test-admin-password
  export GITEA_SSH_USERNAME=git
  export GITEA_REPO_OWNER=platform
  export GITEA_REPO_OWNER_IS_ORG=true
  export GITEA_REPO_OWNER_FALLBACK=admin
  export GITEA_REPO_NAME=demo
  export DEPLOY_KEY_TITLE=demo-key
  export DEPLOY_PUBLIC_KEY="ssh-ed25519 AAAACurrent"
  export SSH_PRIVATE_KEY_PATH="${BATS_TEST_TMPDIR}/id_ed25519"
  export ENABLE_ALERTMANAGER=false
}

# Answers from ${FAKE_GITEA}/plan, one "METHOD PATH CODE [BODY]" per line. Lines
# for the same request are used in order, and the last one repeats. A request
# with no line gets 599, so an unexpected call cannot pass unnoticed.
write_curl_stub() {
  cat >"${STUB_BIN}/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
method=GET data="" user="" write_code=0 fail_on_error=0 url=""
while (($#)); do
  case "$1" in
    -X) method="$2"; shift ;;
    -d) data="$2"; method=POST; shift ;;
    -u) user="$2"; shift ;;
    -w) write_code=1; shift ;;
    -o | -H | --connect-timeout | --max-time) shift ;;
    -fsS) fail_on_error=1 ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
path="${url#"${GITEA_HTTP_BASE}"}"
if [[ "${path}" != /api/v1/version && "${path}" != / ]]; then
  [[ "${user}" == "admin:test-admin-password" ]] || path="${path} (unauthenticated)"
  printf '%s\n' "${method} ${path}${data:+ ${data}}" >>"${FAKE_GITEA}/requests"
fi
count_file="${FAKE_GITEA}/count.${method}.${path//\//_}"
seen="$(cat "${count_file}" 2>/dev/null || echo 0)"
echo $((seen + 1)) >"${count_file}"
answer="$(awk -v m="${method}" -v p="${path}" -v n="${seen}" '
  $1 == m && $2 == p { line = $0; if (i++ == n) exit }
  END { sub(/^[^ ]+ [^ ]+ /, "", line); print line }' "${FAKE_GITEA}/plan")"
code="${answer%% *}"
code="${code:-599}"
body="${answer#"${code}"}"
if ((write_code)); then
  printf '%s' "${code}"
elif ((fail_on_error)) && ((code >= 400)); then
  exit 22
else
  printf '%s\n' "${body# }"
fi
STUB
  chmod +x "${STUB_BIN}/curl"
}

write_git_stub() {
  cat >"${STUB_BIN}/git" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == push && "${PUSH_FAILS:-0}" == 1 ]] && exit 1
[[ "$1" == push ]] && echo pushed >>"${FAKE_GITEA}/pushes"
[[ "$1" == diff ]] && exit 1
exit 0
STUB
  chmod +x "${STUB_BIN}/git"
}

# Runs the policies or repo sync from its own entrypoint. Rendering the policies
# tree is covered elsewhere and is slow, so it is replaced by one file. sleep
# moves the script's clock on without waiting.
run_sync() {
  rm -rf "${FAKE_GITEA}"
  mkdir -p "${FAKE_GITEA}"
  : >"${FAKE_GITEA}/requests"
  printf '%s\n' "GET /api/v1/version ${VERSION_CODE:-200}" "${PLAN}" >"${FAKE_GITEA}/plan"

  run env PUSH_FAILS="${PUSH_FAILS:-0}" TMPDIR="${WORK_TMP}" bash -c '
    sleep() { SECONDS=$((SECONDS + ${SLEEP_SECONDS_ELAPSED:-$1})); echo "$1" >>"${FAKE_GITEA}/sleeps"; }
    export -f sleep
    if [[ "$1" == repo ]]; then
      exec bash "${STACK_DIR}/scripts/sync-gitea-repo.sh" --execute
    fi
    export GITOPS_RENDER_CONTRACT_FILE="$2"
    source "${STACK_DIR}/scripts/sync-gitea-policies.sh"
    render_repo() { mkdir -p "$1/repo"; echo x >"$1/repo/file"; printf "%s\n" "$1/repo"; }
    main
  ' _ "$1" "${BATS_TEST_TMPDIR}/render-contract.json"
}

show_run() {
  printf '%s\n' "sync: ${sync}" "status: ${status}" "output: ${output}" "requests:" >&2
  cat "${FAKE_GITEA}/requests" >&2
}

assert_synced() {
  [ "${status}" -eq 0 ] && [ -s "${FAKE_GITEA}/pushes" ] || { show_run; return 1; }
}

# The message is prefixed with the name of the script that failed.
assert_failed_with() {
  [ "${status}" -eq 1 ] && [ ! -e "${FAKE_GITEA}/pushes" ] &&
    grep -Fqx "sync-gitea-${sync}: $1" <<<"${output}" || { show_run; return 1; }
}

assert_requests() {
  diff -u - "${FAKE_GITEA}/requests" >&2 || { show_run; return 1; }
}

@test "an existing repo gets a deploy key and nothing else" {
  PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 201'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
REQUESTS
  done
}

@test "the deploy key is sent as valid JSON without its comment or newline" {
  # Terraform's public_key_openssh ends in a newline.
  export DEPLOY_PUBLIC_KEY=$'ssh-ed25519 AAAACurrent comment\n'
  PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 201'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
REQUESTS
  done
}

@test "a missing org is created before the repo" {
  PLAN='GET /api/v1/repos/platform/demo 404
GET /api/v1/repos/admin/demo 404
GET /api/v1/orgs/platform 404
GET /api/v1/orgs/platform 200
POST /api/v1/orgs 201
POST /api/v1/orgs/platform/repos 201
POST /api/v1/repos/platform/demo/keys 201'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
GET /api/v1/orgs/platform
POST /api/v1/orgs {"username":"platform"}
GET /api/v1/orgs/platform
GET /api/v1/repos/platform/demo
GET /api/v1/repos/admin/demo
GET /api/v1/repos/platform/demo
POST /api/v1/orgs/platform/repos {"name":"demo","private":true,"auto_init":false,"default_branch":"main"}
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
REQUESTS
  done
}

@test "an org that cannot be created or read back stops the sync" {
  for sync in policies repo; do
    PLAN='GET /api/v1/repos/platform/demo 404
GET /api/v1/orgs/platform 404
POST /api/v1/orgs 500'
    run_sync "${sync}"
    assert_failed_with "create org 'platform' returned HTTP 500"

    PLAN='GET /api/v1/repos/platform/demo 404
GET /api/v1/orgs/platform 404
POST /api/v1/orgs 422'
    run_sync "${sync}"
    assert_failed_with "organization 'platform' is still unavailable after create attempt (HTTP 404)"
  done
}

@test "a repo under the fallback owner is transferred, not recreated" {
  PLAN='GET /api/v1/repos/platform/demo 404
GET /api/v1/repos/platform/demo 404
GET /api/v1/repos/platform/demo 200
GET /api/v1/repos/admin/demo 200
GET /api/v1/orgs/platform 200
POST /api/v1/repos/admin/demo/transfer 202
POST /api/v1/repos/platform/demo/keys 201'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
GET /api/v1/orgs/platform
GET /api/v1/repos/platform/demo
GET /api/v1/repos/admin/demo
POST /api/v1/repos/admin/demo/transfer {"new_owner":"platform"}
GET /api/v1/repos/platform/demo
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
REQUESTS
  done
}

@test "a rejected transfer stops the sync" {
  PLAN='GET /api/v1/repos/platform/demo 404
GET /api/v1/repos/admin/demo 200
GET /api/v1/orgs/platform 200
POST /api/v1/repos/admin/demo/transfer 403'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_failed_with "Transfer repo returned HTTP 403"
  done
}

@test "without a fallback owner no transfer is attempted" {
  export GITEA_REPO_OWNER_FALLBACK=""
  PLAN='GET /api/v1/repos/platform/demo 404
GET /api/v1/orgs/platform 200
POST /api/v1/orgs/platform/repos 409
POST /api/v1/repos/platform/demo/keys 201'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
GET /api/v1/orgs/platform
GET /api/v1/repos/platform/demo
POST /api/v1/orgs/platform/repos {"name":"demo","private":true,"auto_init":false,"default_branch":"main"}
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
REQUESTS
  done
}

@test "a user owner gets a user repo, with no org or transfer calls" {
  export GITEA_REPO_OWNER_IS_ORG=no
  PLAN='GET /api/v1/repos/platform/demo 404
POST /api/v1/user/repos 201
POST /api/v1/repos/platform/demo/keys 201'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
GET /api/v1/repos/platform/demo
POST /api/v1/user/repos {"name":"demo","private":true,"auto_init":false,"default_branch":"main"}
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
REQUESTS
  done
}

@test "a rejected repo create stops the sync" {
  export GITEA_REPO_OWNER_IS_ORG=false
  PLAN='GET /api/v1/repos/platform/demo 404
POST /api/v1/user/repos 500'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_failed_with "Create repo returned HTTP 500"
  done
}

@test "a deploy key that is already current is left alone" {
  # Gitea appends a comment to the key it stores, so only type and body count.
  PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 422
GET /api/v1/repos/platform/demo/keys 200 [{"id":7,"title":"demo-key","key":"ssh-ed25519 AAAACurrent comment","read_only":false}]'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
GET /api/v1/repos/platform/demo/keys
REQUESTS
  done
}

@test "a stale or read-only deploy key is replaced" {
  for sync in policies repo; do
    for stale in '"key":"ssh-ed25519 AAAAOld","read_only":false' '"key":"ssh-ed25519 AAAACurrent","read_only":true'; do
      PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 422
POST /api/v1/repos/platform/demo/keys 201
DELETE /api/v1/repos/platform/demo/keys/7 204
GET /api/v1/repos/platform/demo/keys 200 [{"id":7,"title":"demo-key",'"${stale}"'}]
GET /api/v1/repos/platform/demo/keys 200 [{"id":8,"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}]'
      run_sync "${sync}"
      assert_synced
      assert_requests <<'REQUESTS'
GET /api/v1/repos/platform/demo
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
GET /api/v1/repos/platform/demo/keys
DELETE /api/v1/repos/platform/demo/keys/7
POST /api/v1/repos/platform/demo/keys {"title":"demo-key","key":"ssh-ed25519 AAAACurrent","read_only":false}
GET /api/v1/repos/platform/demo/keys
REQUESTS
    done
  done
}

@test "deploy key errors stop the sync" {
  for sync in policies repo; do
    PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 403'
    run_sync "${sync}"
    assert_failed_with "Add deploy key returned HTTP 403"

    PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 422
GET /api/v1/repos/platform/demo/keys 500'
    run_sync "${sync}"
    assert_failed_with "Add deploy key returned HTTP 422; could not list deploy keys"

    PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 422
DELETE /api/v1/repos/platform/demo/keys/7 500
GET /api/v1/repos/platform/demo/keys 200 [{"id":7,"title":"demo-key","key":"ssh-ed25519 AAAAOld","read_only":false}]'
    run_sync "${sync}"
    assert_failed_with "Delete stale deploy key returned HTTP 500"
  done
}

@test "a deploy key that never attaches is tried five times" {
  # 422 with no key of that title: the same key is attached under another name.
  PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 422
GET /api/v1/repos/platform/demo/keys 200 []'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_failed_with "Add deploy key returned HTTP 422, but the current key is not attached to platform/demo"
    [ "$(grep -c '^POST' "${FAKE_GITEA}/requests")" -eq 5 ]
    [ "$(grep -c '^2$' "${FAKE_GITEA}/sleeps")" -eq 4 ]
  done
}

@test "an unusable public key stops the sync" {
  export DEPLOY_PUBLIC_KEY="not-a-key"
  PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 422
GET /api/v1/repos/platform/demo/keys 200 []'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_failed_with "DEPLOY_PUBLIC_KEY is not a valid SSH public key"
  done
}

@test "an unreachable Gitea stops the sync before any change" {
  VERSION_CODE=000
  export SLEEP_SECONDS_ELAPSED=60
  PLAN='GET / 000'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_failed_with "Gitea API not reachable at http://gitea.invalid after 240s"
    assert_requests </dev/null
  done
}

@test "the scratch checkout is removed whether or not the push works" {
  PLAN='GET /api/v1/repos/platform/demo 200
POST /api/v1/repos/platform/demo/keys 201'

  for sync in policies repo; do
    run_sync "${sync}"
    assert_synced
    [ -z "$(ls -A "${WORK_TMP}")" ]

    PUSH_FAILS=1 run_sync "${sync}"
    assert_failed_with "git push failed"
    [ -z "$(ls -A "${WORK_TMP}")" ]
  done
}

@test "Terraform runs a Gitea script again when a library it sources changes" {
  # A null_resource replaces itself only when a trigger changes, so a resource
  # that hashes a script has to hash what that script sources too.
  local lib script checked=0
  for lib in gitea-local-access.sh gitea-repo-lib.sh; do
    while IFS= read -r script; do
      run awk -v script="scripts/${script}\")" -v lib="scripts/${lib}\")" '
        function check() {
          if (index(block, script)) { found++; if (!index(block, lib)) print name " does not hash the library" }
          block = ""
        }
        /^resource / { check(); name = $3 }
        /filesha256\(/ { block = block $0 }
        END { check(); print "resources " found + 0 }
      ' "${STACK_DIR}/gitops.tf" "${STACK_DIR}/gitea.tf"
      [ "${#lines[@]}" -eq 1 ] || { echo "${script} sources ${lib}: ${output}" >&2; return 1; }
      checked=$((checked + ${output#resources }))
    done < <(cd "${STACK_DIR}/scripts" && grep -lE "^ *source .*/${lib}\"" -- *.sh)
  done
  # promote, org, policies, two app repos and two image waits use the access
  # library; policies and the two app repos use the repo library.
  [ "${checked}" -eq 10 ]
}
