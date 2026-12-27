#!/usr/bin/env bash
# Operator facts: one JSON object at the diagnostic seam.
#
# Load order:
#   1. OPERATOR_FACTS_FILE if set and present (Terraform-emitted contract)
#   2. Else merge TFVARS_FILES (later files win) into JSON
#
# Checkers then read with jq via operator_facts_get / operator_facts_bool.
# Keep kubeconfig and live host ports in the environment; feature flags and
# domains come from this object.
#
# shellcheck shell=bash

OPERATOR_FACTS_JSON="${OPERATOR_FACTS_JSON:-}"

operator_facts_scalar_from_file() {
  local file="$1"
  local key="$2"
  local value=""
  if [[ -z "${file}" || ! -f "${file}" ]]; then
    printf '\n'
    return 0
  fi
  value="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "${file}" 2>/dev/null | tail -n 1 | \
    sed -E "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*\"?([^\"#]+)\"?.*$/\1/" || true)"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s\n' "${value}"
}

operator_facts_list_from_file() {
  local file="$1"
  local key="$2"
  local raw=""
  local entry=""

  [[ -n "${file}" && -f "${file}" ]] || return 0
  raw="$(
    awk -v key="${key}" '
      !capture && $0 ~ "^[[:space:]]*" key "[[:space:]]*=" { capture=1 }
      capture { print }
      capture && /\]/ { exit }
    ' "${file}" 2>/dev/null || true
  )"
  [[ -n "${raw}" ]] || return 0
  while IFS= read -r entry; do
    [[ -n "${entry}" ]] || continue
    printf '%s\n' "${entry}"
  done < <(printf '%s\n' "${raw}" | grep -oE '"[^"]+"' | sed 's/^"//;s/"$//' || true)
}

operator_facts_map_get() {
  local file="$1"
  local key="$2"
  local map_key="$3"
  local default_value="${4:-}"

  if [[ ! -f "${file}" ]]; then
    printf '%s\n' "${default_value}"
    return 0
  fi

  local value
  value="$(awk -v key="${key}" -v map_key="${map_key}" '
    BEGIN { in_map = 0 }
    {
      line = $0
      sub(/[[:space:]]*#.*/, "", line)
      if (!in_map) {
        pattern = "^[[:space:]]*" key "[[:space:]]*="
        if (line ~ pattern && line ~ /\{/) {
          in_map = 1
        }
        next
      }
      if (line ~ /^[[:space:]]*}/) {
        in_map = 0
        next
      }
      equals = index(line, "=")
      if (equals == 0) {
        next
      }
      found_key = substr(line, 1, equals - 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", found_key)
      gsub(/^"|"$/, "", found_key)
      if (found_key != map_key) {
        next
      }
      found_value = substr(line, equals + 1)
      sub(/[[:space:]]*#.*/, "", found_value)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", found_value)
      sub(/,$/, "", found_value)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", found_value)
      gsub(/^"|"$/, "", found_value)
      print found_value
    }
  ' "${file}" | tail -n 1)"

  if [[ -n "${value}" ]]; then
    printf '%s\n' "${value}"
  else
    printf '%s\n' "${default_value}"
  fi
}

operator_facts_json_from_tfvars() {
  local file key value json='{}'

  for file in ${TFVARS_FILES[@]+"${TFVARS_FILES[@]}"}; do
    [[ -n "${file}" && -f "${file}" ]] || continue
    while IFS= read -r key; do
      [[ -n "${key}" ]] || continue
      value="$(operator_facts_scalar_from_file "${file}" "${key}")"
      json="$(jq -c --arg k "${key}" --arg v "${value}" '.[$k]=$v' <<<"${json}")"
    done < <(grep -E '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=' "${file}" 2>/dev/null | \
      sed -E 's/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*).*/\1/' | awk '!seen[$0]++' || true)
  done

  printf '%s\n' "${json}"
}

operator_facts_load() {
  local file
  if [[ -n "${OPERATOR_FACTS_FILE:-}" && -f "${OPERATOR_FACTS_FILE}" ]]; then
    OPERATOR_FACTS_JSON="$(cat "${OPERATOR_FACTS_FILE}")"
    return 0
  fi

  for file in ${TFVARS_FILES[@]+"${TFVARS_FILES[@]}"}; do
    if [[ -n "${file}" && ! -f "${file}" && -n "${STACK_DIR:-}" && -f "${STACK_DIR}/${file}" ]]; then
      :
    fi
  done

  OPERATOR_FACTS_JSON="$(operator_facts_json_from_tfvars)"
}

operator_facts_get() {
  local key="$1"
  local value=""

  if [[ -n "${OPERATOR_FACTS_JSON:-}" ]]; then
    value="$(jq -r --arg k "${key}" 'if has($k) then .[$k] | if type=="string" then . else tostring end else empty end' <<<"${OPERATOR_FACTS_JSON}")"
    if [[ -n "${value}" && "${value}" != "null" ]]; then
      printf '%s\n' "${value}"
      return 0
    fi
  fi

  if declare -F tf_default_from_variables >/dev/null 2>&1; then
    value="$(tf_default_from_variables "${key}")"
    if [[ -n "${value}" ]]; then
      printf '%s\n' "${value}"
      return 0
    fi
  fi

  printf '\n'
}

operator_facts_bool() {
  local v
  v="$(operator_facts_get "$1")"
  case "$v" in
    true|false) printf '%s\n' "$v" ;;
    *) printf '\n' ;;
  esac
}

operator_facts_list() {
  local key="$1"
  local file
  local -a values=()
  local entry=""
  local raw=""

  if [[ -n "${OPERATOR_FACTS_JSON:-}" ]] && jq -e --arg k "${key}" 'has($k) and ((.[$k]|type)=="array")' <<<"${OPERATOR_FACTS_JSON}" >/dev/null 2>&1; then
    jq -r --arg k "${key}" '.[$k][]' <<<"${OPERATOR_FACTS_JSON}"
    return 0
  fi

  for file in ${TFVARS_FILES[@]+"${TFVARS_FILES[@]}"}; do
    [[ -n "${file}" && -f "${file}" ]] || continue
    raw="$(operator_facts_list_from_file "${file}" "${key}")"
    [[ -n "${raw}" ]] || continue
    values=()
    while IFS= read -r entry; do
      [[ -n "${entry}" ]] || continue
      values+=("${entry}")
    done <<<"${raw}"
  done

  if [[ "${#values[@]}" -gt 0 ]]; then
    printf '%s\n' "${values[@]}"
  fi
}

# Optional components that another toggle brings with it.
#
# Each function takes toggle values and prints true or false: true when the
# component is needed, by its own toggle or by one that depends on it. They
# mirror the *_effective locals in locals.tf, and are the only shell copy of
# those rules: ask these, never a raw enable_* value.
toggle_any() {
  local value
  for value in "$@"; do
    case "${value}" in
      true|TRUE|1|yes|YES|y|Y)
        printf 'true\n'
        return 0
        ;;
    esac
  done
  printf 'false\n'
}

toggle_all() {
  local value
  for value in "$@"; do
    [[ "$(toggle_any "${value}")" == "true" ]] || { printf 'false\n'; return 0; }
  done
  printf 'true\n'
}

# The gateway's certificates come from cert-manager.
cert_manager_effective() {
  local cert_manager="$1" gateway_tls="$2"
  toggle_any "${cert_manager}" "${gateway_tls}"
}

# Prometheus, Grafana and VictoriaLogs are fed by the gateway collector.
otel_gateway_effective() {
  local otel_gateway="$1" prometheus="$2" grafana="$3" victoria_logs="$4"
  toggle_any "${otel_gateway}" "${prometheus}" "${grafana}" "${victoria_logs}"
}

# The observability namespace holds the gateway collector and the node agent.
observability_effective() {
  local otel_gateway="$1" prometheus="$2" grafana="$3" victoria_logs="$4" agent="$5"
  toggle_any "$(otel_gateway_effective "${otel_gateway}" "${prometheus}" "${grafana}" "${victoria_logs}")" "${agent}"
}

# subnetcalc routes through APIM unless its gateway is off.
apim_simulator_effective() {
  local apim="$1" subnetcalc="$2" subnetcalc_gateway="$3"
  toggle_any "${apim}" "$(toggle_all "${subnetcalc}" "${subnetcalc_gateway}")"
}

# The MCP apps need sign-in and a gateway to talk to. Pass the effective APIM value.
mcp_platform_effective() {
  local sso="$1" apim_effective="$2" ai_gateway="$3"
  toggle_all "${sso}" "$(toggle_any "${apim_effective}" "${ai_gateway}")"
}

# Admin hosts.
#
# platform_admin_host APP BASE_DOMAIN [ADMIN_DOMAIN] prints the public host of an
# admin app (argocd, gitea, grafana, ...). It mirrors locals.tf: an admin domain
# that is *configured* moves the app onto it, even when it holds the same string
# as the base domain; with none, the app sits under admin.BASE_DOMAIN. Case and
# surrounding spaces are dropped, as lower(trimspace()) does there.
platform_domain_normalise() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

platform_admin_host() {
  local app="$1" base admin
  base="$(platform_domain_normalise "${2:-}")"
  admin="$(platform_domain_normalise "${3:-}")"
  if [[ -n "${admin}" ]]; then
    printf '%s.%s\n' "${app}" "${admin}"
  else
    printf '%s.admin.%s\n' "${app}" "${base:-127.0.0.1.sslip.io}"
  fi
}

# operator_facts_load_domains sets, from the loaded facts:
#   PLATFORM_BASE_DOMAIN        the public domain, defaulted
#   PLATFORM_ADMIN_BASE_DOMAIN  the admin domain, or the public one when none is configured
#   SEPARATE_ADMIN_DOMAIN       1 when an admin domain is configured, else 0
operator_facts_load_domains() {
  local admin
  PLATFORM_BASE_DOMAIN="$(platform_domain_normalise "$(operator_facts_get platform_base_domain)")"
  PLATFORM_BASE_DOMAIN="${PLATFORM_BASE_DOMAIN:-127.0.0.1.sslip.io}"
  admin="$(platform_domain_normalise "$(operator_facts_get platform_admin_base_domain)")"
  if [[ -n "${admin}" ]]; then
    SEPARATE_ADMIN_DOMAIN=1
    PLATFORM_ADMIN_BASE_DOMAIN="${admin}"
  else
    SEPARATE_ADMIN_DOMAIN=0
    PLATFORM_ADMIN_BASE_DOMAIN="${PLATFORM_BASE_DOMAIN}"
  fi
}

# operator_facts_admin_host APP: the admin host for the loaded facts. Call
# operator_facts_load_domains first.
operator_facts_admin_host() {
  if [[ "${SEPARATE_ADMIN_DOMAIN:-0}" == "1" ]]; then
    platform_admin_host "$1" "${PLATFORM_BASE_DOMAIN}" "${PLATFORM_ADMIN_BASE_DOMAIN}"
  else
    platform_admin_host "$1" "${PLATFORM_BASE_DOMAIN}"
  fi
}

# Compatibility wrappers used while callers migrate.
tfvar_get() {
  if [[ $# -ge 2 && ( -z "${1}" || -f "${1}" ) ]]; then
    # Historic "file, key" or dummy-first-arg ("", key) call sites.
    operator_facts_get "$2"
    return
  fi
  operator_facts_get "$1"
}

tfvar_bool() {
  operator_facts_bool "$1"
}

tfvar_list_entries() {
  if [[ $# -ge 2 && ( -z "${1}" || -f "${1}" ) ]]; then
    operator_facts_list "$2"
    return
  fi
  operator_facts_list "$1"
}
