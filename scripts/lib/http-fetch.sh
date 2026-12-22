#!/usr/bin/env bash
# shellcheck shell=bash

# Print the value, or assign it when a variable name is given. The locals here
# carry a prefix because `printf -v path` inside a function that has its own
# `path` assigns the local one and leaves the caller's untouched.
_http_emit() {
  if [ -n "$1" ]; then
    printf -v "$1" '%s' "$2"
  else
    printf '%s\n' "$2"
  fi
}

# _http_temp file|dir [var]: through platform_mktemp_* when the caller has it.
_http_temp() {
  local _http_kind="$1" _http_var="${2:-}" _http_path=""

  if [ -n "${_http_var}" ] && declare -F "platform_mktemp_${_http_kind}" >/dev/null; then
    "platform_mktemp_${_http_kind}" "${_http_var}"
    return
  fi

  case "${_http_kind}" in
    dir) _http_path="$(mktemp -d)" || return ;;
    *) _http_path="$(mktemp)" || return ;;
  esac
  _http_emit "${_http_var}" "${_http_path}"
}

http_temp_file() { _http_temp file "$@"; }
http_temp_dir() { _http_temp dir "$@"; }

http_fetch() {
  local max_time="${HTTP_FETCH_MAX_TIME_SECONDS:-15}"
  local connect_timeout="${HTTP_FETCH_CONNECT_TIMEOUT_SECONDS:-5}"

  curl \
    --connect-timeout "${connect_timeout}" \
    --max-time "${max_time}" \
    --retry 0 \
    "$@"
}

# Only the shell that calls this keeps the directory it creates. Prime
# HTTP_FETCH_CACHE_DIR before using http_cached_output, which looks the
# directory up in a subshell: unprimed, every call gets a new, empty cache.
http_cache_dir_ensure() {
  [ -d "${HTTP_FETCH_CACHE_DIR:-}" ] || http_temp_dir HTTP_FETCH_CACHE_DIR
  _http_emit "${1:-}" "${HTTP_FETCH_CACHE_DIR}"
}

# Two different (prefix, key) pairs never share a file. `%` is escaped first, so
# every `%` in the name starts an escape and the encoding can be undone; `@` is
# escaped too, so the one bare `@` is the separator. Keys that differ only in
# case still collide on a case-insensitive filesystem.
http_cache_file_for_key() {
  local cache_dir=""

  http_cache_dir_ensure cache_dir
  printf '%s/%s@%s\n' "${cache_dir}" "$(_http_escape "$1")" "$(_http_escape "$2")"
}

_http_escape() {
  printf '%s' "$1" | sed -e 's/%/%25/g' -e 's/@/%40/g' -e 's,/,%2F,g'
}

http_cached_output() {
  local prefix="$1"
  local key="$2"
  local cache_file tmp_file
  shift 2

  cache_file="$(http_cache_file_for_key "${prefix}" "${key}")"
  if [ -f "${cache_file}" ]; then
    cat "${cache_file}"
    return 0
  fi

  http_temp_file tmp_file
  if "$@" >"${tmp_file}"; then
    mv "${tmp_file}" "${cache_file}"
    cat "${cache_file}"
    return 0
  fi

  rm -f "${tmp_file}"
  return 1
}

http_status_code() {
  local url="$1"
  shift

  http_fetch -sS -o /dev/null -w "%{http_code}" "$@" "${url}"
}
