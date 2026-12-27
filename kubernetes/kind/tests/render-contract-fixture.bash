#!/usr/bin/env bash
# full_render_contract [CHANGES]: a render contract with every key Terraform
# writes, as JSON. Each value is the renderer's own fallback or, for a host, the
# one the default domains give; CHANGES is a JSON object laid over them.
full_render_contract() {
  local changes="${1:-}"
  [ -n "${changes}" ] || changes='{}'
  if [ ! -f "${BATS_FILE_TMPDIR}/render-contract.json" ]; then
    env -i PATH="${PATH}" HOME="${HOME}" STACK_DIR="${REPO_ROOT}/terraform/kubernetes" bash --norc -c '
      source "$1"
      while IFS="|" read -r type name key _; do
        printf "%s\t%s\t%s\n" "${type}" "${key}" "${!name-}"
      done < <(render_gitops_render_inputs; render_external_image_inputs)
    ' _ "${REPO_ROOT}/terraform/kubernetes/scripts/sync-gitea-policies.sh" </dev/null |
      jq -Rn '
        reduce (inputs | split("\t")) as [$type, $key, $value] ({schema_version: 2, target: "kind", cluster_name: "kind-local"};
          .[$key] = if $type == "bool" then $value == "true" else $value end)
        # What the renderer makes of an unset admin domain is not what was configured.
        | .platform_admin_base_domain = ""
      ' >"${BATS_FILE_TMPDIR}/render-contract.json.$$"
    mv "${BATS_FILE_TMPDIR}/render-contract.json.$$" "${BATS_FILE_TMPDIR}/render-contract.json"
  fi
  jq -c --argjson changes "${changes}" '. + $changes' "${BATS_FILE_TMPDIR}/render-contract.json"
}
