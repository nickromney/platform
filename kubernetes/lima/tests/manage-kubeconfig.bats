#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  export HELPER="${REPO_ROOT}/terraform/kubernetes/scripts/manage-kubeconfig.sh"
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${TEST_BIN}"
  export PATH="${TEST_BIN}:${PATH}"
}

@test "delete-context removes the resolved cluster and user behind a repo context" {
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  cat >"${kubeconfig}" <<'YAML'
apiVersion: v1
kind: Config
preferences: {}
clusters:
- cluster:
    server: https://127.0.0.1:6443
  name: default
contexts:
- context:
    cluster: default
    user: default
  name: limavm-k3s
current-context: limavm-k3s
users:
- name: default
  user:
    token: test
YAML

  run "${HELPER}" delete-context "${kubeconfig}" "limavm-k3s" "limavm-k3s" "limavm-k3s" 0

  [ "${status}" -eq 0 ]
  [[ -f "${kubeconfig}" ]]
  run env KUBECONFIG="${kubeconfig}" kubectl config view --raw -o jsonpath='{range .contexts[*]}{.name}{"\n"}{end}'
  [ "${status}" -eq 0 ]
  [[ -z "${output}" ]]
  run env KUBECONFIG="${kubeconfig}" kubectl config view --raw -o jsonpath='{.current-context}'
  [ "${status}" -eq 0 ]
  [[ -z "${output}" ]]
  run env KUBECONFIG="${kubeconfig}" kubectl config view --raw -o jsonpath='{.clusters[*].name}'
  [ "${status}" -eq 0 ]
  [[ -z "${output}" ]]
  run env KUBECONFIG="${kubeconfig}" kubectl config view --raw -o jsonpath='{.users[*].name}'
  [ "${status}" -eq 0 ]
  [[ -z "${output}" ]]
}

@test "prepare-for-reset deletes an invalid repo-owned singleton kubeconfig without creating a backup when auto-approved" {
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  cat >"${kubeconfig}" <<'YAML'
apiVersion: v1
clusters:
- cluster:
    server: https://127.0.0.1:6443
  name: default
contexts: null
current-context: limavm-k3s
kind: Config
users:
- name: default
  user:
    token: test
YAML

  run env KUBECONFIG_RESET_AUTO_APPROVE=1 "${HELPER}" prepare-for-reset "${kubeconfig}"

  [ "${status}" -eq 0 ]
  [[ ! -e "${kubeconfig}" ]]
  run find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name 'config.broken.*'
  [ "${status}" -eq 0 ]
  [[ -z "${output}" ]]
}

@test "prepare-for-reset still backs up invalid non-repo kubeconfigs" {
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  cat >"${kubeconfig}" <<'YAML'
apiVersion: v1
clusters:
- cluster:
    server: https://10.0.0.5:6443
  name: prod
contexts: null
current-context: prod-cluster
kind: Config
users:
- name: prod
  user:
    token: test
YAML

  run "${HELPER}" prepare-for-reset "${kubeconfig}"

  [ "${status}" -eq 0 ]
  [[ ! -e "${kubeconfig}" ]]
  run find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name 'config.broken.*'
  [ "${status}" -eq 0 ]
  [[ -n "${output}" ]]
}

@test "merge normalizes repo-owned default cluster and user refs" {
  source_kubeconfig="${BATS_TEST_TMPDIR}/source"
  target_kubeconfig="${BATS_TEST_TMPDIR}/target"
  cat >"${source_kubeconfig}" <<'YAML'
apiVersion: v1
kind: Config
preferences: {}
clusters:
- cluster:
    server: https://127.0.0.1:6443
  name: default
contexts:
- context:
    cluster: default
    user: default
  name: limavm-k3s
current-context: limavm-k3s
users:
- name: default
  user:
    token: test
YAML
  cat >"${target_kubeconfig}" <<'YAML'
apiVersion: v1
kind: Config
preferences: {}
clusters:
- cluster:
    server: https://10.0.0.5:6443
  name: prod
contexts:
- context:
    cluster: prod
    user: prod
  name: prod
current-context: prod
users:
- name: prod
  user:
    token: prod
YAML

  run "${HELPER}" merge "${source_kubeconfig}" "${target_kubeconfig}" "limavm-k3s"

  [ "${status}" -eq 0 ]
  run env KUBECONFIG="${target_kubeconfig}" kubectl config view --raw -o jsonpath='{range .contexts[*]}{.name}{"\t"}{.context.cluster}{"\t"}{.context.user}{"\n"}{end}'
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'limavm-k3s\tlimavm-k3s-cluster\tlimavm-k3s-user'* ]]
  [[ "${output}" == *$'prod\tprod\tprod'* ]]
}

@test "merge repairs an existing stale repo-owned context instead of preserving default refs" {
  source_kubeconfig="${BATS_TEST_TMPDIR}/source"
  target_kubeconfig="${BATS_TEST_TMPDIR}/target"
  cat >"${source_kubeconfig}" <<'YAML'
apiVersion: v1
kind: Config
preferences: {}
clusters:
- cluster:
    server: https://127.0.0.1:6443
  name: default
contexts:
- context:
    cluster: default
    user: default
  name: limavm-k3s
current-context: limavm-k3s
users:
- name: default
  user:
    token: fresh
YAML
  cat >"${target_kubeconfig}" <<'YAML'
apiVersion: v1
kind: Config
preferences: {}
clusters:
- cluster:
    server: https://127.0.0.1:6443
  name: default
contexts:
- context:
    cluster: default
    user: default
  name: limavm-k3s
current-context: limavm-k3s
users:
- name: default
  user:
    token: stale
YAML

  run "${HELPER}" merge "${source_kubeconfig}" "${target_kubeconfig}" "limavm-k3s"

  [ "${status}" -eq 0 ]
  run env KUBECONFIG="${target_kubeconfig}" kubectl config view --raw -o jsonpath='{range .contexts[*]}{.name}{"\t"}{.context.cluster}{"\t"}{.context.user}{"\n"}{end}'
  [ "${status}" -eq 0 ]
  [[ "${output}" == $'limavm-k3s\tlimavm-k3s-cluster\tlimavm-k3s-user' ]]
  run env KUBECONFIG="${target_kubeconfig}" kubectl config view --raw -o jsonpath='{.clusters[*].name}'
  [ "${status}" -eq 0 ]
  [[ "${output}" == "limavm-k3s-cluster" ]]
  run env KUBECONFIG="${target_kubeconfig}" kubectl config view --raw -o jsonpath='{.users[*].name}'
  [ "${status}" -eq 0 ]
  [[ "${output}" == "limavm-k3s-user" ]]
}

@test "lint delegates to kubie when available" {
  cat >"${TEST_BIN}/kubie" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "A context name 'kind-kind-local' appears more than once"
EOF
  chmod +x "${TEST_BIN}/kubie"

  run "${HELPER}" lint

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"appears more than once"* ]]
}

# A kubeconfig with one good context, for work this repo knows nothing about.
write_work_kubeconfig() {
  cat >"$1" <<YAML
apiVersion: v1
kind: Config
clusters:
- cluster:
    server: https://10.0.0.5:6443
  name: work
contexts:
- context:
    cluster: work
    user: work
  name: work
current-context: $2
users:
- name: work
  user:
    token: work-token
YAML
}

@test "a current-context that names nothing does not cost the other contexts" {
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  write_work_kubeconfig "${kubeconfig}" deleted-earlier
  cp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"

  run "${HELPER}" ensure-valid "${kubeconfig}"
  [ "${status}" -eq 0 ]
  cmp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"

  run env KUBECONFIG_RESET_AUTO_APPROVE=1 "${HELPER}" prepare-for-reset "${kubeconfig}"
  [ "${status}" -eq 0 ]
  cmp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"
}

@test "a kubeconfig that cannot be read stays where it is" {
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  write_work_kubeconfig "${kubeconfig}" kind-kind-local
  printf '  bad: [unclosed\n' >>"${kubeconfig}"
  cp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"

  run env KUBECONFIG_RESET_AUTO_APPROVE=1 "${HELPER}" prepare-for-reset "${kubeconfig}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"it was left as it is"* ]]
  cmp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"

  run "${HELPER}" delete-context "${kubeconfig}" kind-kind-local kind-kind-local kind-kind-local 1
  [ "${status}" -eq 0 ]
  cmp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"
}

@test "delete-context keeps a file that still holds somebody's cluster or user" {
  local kind
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  for kind in cluster user; do
    write_work_kubeconfig "${kubeconfig}" work
    KUBECONFIG="${kubeconfig}" kubectl config delete-context work
    KUBECONFIG="${kubeconfig}" kubectl config unset current-context
    KUBECONFIG="${kubeconfig}" kubectl config "delete-${kind}" work

    run "${HELPER}" delete-context "${kubeconfig}" kind-kind-local kind-kind-local kind-kind-local 1
    [ "${status}" -eq 0 ]
    [ -f "${kubeconfig}" ]
  done

  KUBECONFIG="${kubeconfig}" kubectl config delete-cluster work
  run "${HELPER}" delete-context "${kubeconfig}" kind-kind-local kind-kind-local kind-kind-local 1
  [ ! -e "${kubeconfig}" ]
}

@test "prepare-for-reset backs up a context-less kubeconfig that holds several users" {
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  cat >"${kubeconfig}" <<'YAML'
apiVersion: v1
kind: Config
clusters: []
contexts: null
current-context: kind-kind-local
users:
- name: kind-kind-local
  user:
    token: lab
- name: work
  user:
    token: work
YAML

  run env KUBECONFIG_RESET_AUTO_APPROVE=1 "${HELPER}" prepare-for-reset "${kubeconfig}"

  [ "${status}" -eq 0 ]
  run find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name 'config.broken.*'
  [ -n "${output}" ]
}

@test "prepare-for-reset touches nothing when kubectl itself does not run" {
  kubeconfig="${BATS_TEST_TMPDIR}/config"
  write_work_kubeconfig "${kubeconfig}" work
  printf '#!/usr/bin/env bash\nexit 1\n' >"${TEST_BIN}/kubectl"
  chmod +x "${TEST_BIN}/kubectl"
  cp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"

  run env KUBECONFIG_RESET_AUTO_APPROVE=1 "${HELPER}" prepare-for-reset "${kubeconfig}"

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"kubectl does not run"* ]]
  cmp "${kubeconfig}" "${BATS_TEST_TMPDIR}/before"
}

@test "merge writes through a linked kubeconfig and keeps the link" {
  write_work_kubeconfig "${BATS_TEST_TMPDIR}/real" work
  sed 's/work/kind-kind-local/g' "${BATS_TEST_TMPDIR}/real" >"${BATS_TEST_TMPDIR}/source"
  ln -s real "${BATS_TEST_TMPDIR}/config"

  run "${HELPER}" merge "${BATS_TEST_TMPDIR}/source" "${BATS_TEST_TMPDIR}/config" kind-kind-local

  [ "${status}" -eq 0 ]
  [ -L "${BATS_TEST_TMPDIR}/config" ]
  run env KUBECONFIG="${BATS_TEST_TMPDIR}/real" kubectl config get-contexts -o name
  [ "${output}" = $'kind-kind-local\nwork' ]
}

@test "a merge that fails leaves the target alone and no copies of the credentials behind" {
  mkdir -p "${BATS_TEST_TMPDIR}/tmp"
  write_work_kubeconfig "${BATS_TEST_TMPDIR}/source" work
  write_work_kubeconfig "${BATS_TEST_TMPDIR}/config" work
  printf '  bad: [unclosed\n' >>"${BATS_TEST_TMPDIR}/config"
  cp "${BATS_TEST_TMPDIR}/config" "${BATS_TEST_TMPDIR}/before"

  run env TMPDIR="${BATS_TEST_TMPDIR}/tmp" "${HELPER}" merge "${BATS_TEST_TMPDIR}/source" "${BATS_TEST_TMPDIR}/config" work

  [ "${status}" -ne 0 ]
  cmp "${BATS_TEST_TMPDIR}/config" "${BATS_TEST_TMPDIR}/before"
  run ls -A "${BATS_TEST_TMPDIR}/tmp"
  [ -z "${output}" ]
}

@test "a merge stopped halfway leaves no copies of the credentials behind" {
  local real_kubectl step
  real_kubectl="$(command -v kubectl)"
  mkdir -p "${BATS_TEST_TMPDIR}/tmp"
  write_work_kubeconfig "${BATS_TEST_TMPDIR}/config" work
  # A repo context with k3s's default names, so that every step runs.
  sed -e 's/: work$/: default/' -e 's/^  name: default$/  name: kind-kind-local/' "${BATS_TEST_TMPDIR}/config" |
    awk '/^clusters:/{c=1} /^contexts:/{c=0} c&&/name:/{sub(/kind-kind-local/,"default")} {print}' >"${BATS_TEST_TMPDIR}/source"

  # Stopped at the read of the source and at the merge itself.
  for step in --minify --flatten; do
    printf '#!/usr/bin/env bash\n[[ "$*" != *"%s"* ]] || { ls -ld "%s"/*; kill -TERM "$PPID"; sleep 1; }\nexec "%s" "$@"\n' \
      "${step}" "${BATS_TEST_TMPDIR}/tmp" "${real_kubectl}" >"${TEST_BIN}/kubectl"
    chmod +x "${TEST_BIN}/kubectl"

    run env TMPDIR="${BATS_TEST_TMPDIR}/tmp" "${HELPER}" merge "${BATS_TEST_TMPDIR}/source" "${BATS_TEST_TMPDIR}/config" kind-kind-local
    [ "${status}" -ne 0 ]
    run ls -A "${BATS_TEST_TMPDIR}/tmp"
    [ -z "${output}" ]
  done

  # Stopped while the names are changed, which used a file of its own.
  rm -f "${TEST_BIN}/kubectl"
  printf '#!/usr/bin/env bash\n[[ "$*" != *old_cluster* ]] || { kill -TERM "$PPID"; sleep 1; }\nexec "%s" "$@"\n' \
    "$(command -v awk)" >"${TEST_BIN}/awk"
  chmod +x "${TEST_BIN}/awk"
  run env TMPDIR="${BATS_TEST_TMPDIR}/tmp" "${HELPER}" merge "${BATS_TEST_TMPDIR}/source" "${BATS_TEST_TMPDIR}/config" kind-kind-local
  [ "${status}" -ne 0 ]
  run ls -A "${BATS_TEST_TMPDIR}/tmp"
  [ -z "${output}" ]
}
