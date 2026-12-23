#!/usr/bin/env bash
# shellcheck shell=bash
#
# Reads the version a pin selector names. The caller sets TOOLCHAIN_VERSIONS_FILE
# and DEVCONTAINER_DOCKERFILE. Selectors:
#   NAME_VERSION   a NAME="${NAME:-value}" default in the versions file
#   ARKADE:<tool>  a "tool=value" entry in the versions file
#   IMAGE:<image>  the tag on the Dockerfile's COPY --from=<image>:<tag>
# Prints nothing when the pin is absent.

toolchain_pin_value() {
  local pin="$1"

  case "${pin}" in
    ARKADE:*)
      awk -v tool="${pin#ARKADE:}" '
        $0 ~ "^[[:space:]]+\"" tool "=" {
          value=$0
          gsub(/^[[:space:]]*"|"$/, "", value)
          sub(/^[^=]+=/, "", value)
          print value
          exit
        }
      ' "${TOOLCHAIN_VERSIONS_FILE}"
      ;;
    IMAGE:*)
      awk -v prefix="--from=${pin#IMAGE:}:" '
        $1 == "COPY" && index($2, prefix) == 1 {
          print substr($2, length(prefix) + 1)
          exit
        }
      ' "${DEVCONTAINER_DOCKERFILE}"
      ;;
    *)
      sed -nE "s/^${pin}=\"\\\$\\{${pin}:-([^\"]+)\\}\".*/\\1/p" "${TOOLCHAIN_VERSIONS_FILE}" | head -n 1
      ;;
  esac
}
