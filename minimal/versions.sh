#!/usr/bin/env bash
# Shows every pinned chart beside the newest stable release upstream.
# With --write, updates apps/charts.yaml and the Makefile in place; review
# the diff, then run `make check` and `make push`.
# Not covered: the kind node image and the Gateway API release in the Makefile.
set -euo pipefail
cd "$(dirname "$0")"

write=false
case "${1:-}" in
  -h | --help)
    sed -n 2,5p "$0"
    exit 0
    ;;
  --write) write=true ;;
esac

latest() { # repo chart
  if [[ $1 == http* ]]; then
    helm show chart "$2" --repo "$1" 2>/dev/null | yq '.version'
  else
    # An OCI registry: helm cannot pick the newest tag, so ask the registry
    # for its tags and take the highest plain x.y.z one.
    local registry=${1%%/*} path=${1#*/}/$2 bearer
    bearer=$(curl -fsS -m 15 "https://$registry/token?scope=repository:$path:pull" | jq -r '.token')
    curl -fsS -m 15 -H "Authorization: Bearer $bearer" "https://$registry/v2/$path/tags/list?n=1000" |
      jq -r '.tags[]' | grep -E '^v?[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1
  fi
}

report() { # name current newest
  local note=""
  [[ $2 == "$3" ]] || note="  <- newer"
  printf '%-24s %-10s %-10s%s\n' "$1" "$2" "$3" "$note"
}

printf '%-24s %-10s %-10s\n' CHART PINNED NEWEST
bash charts.sh | while IFS=$'\t' read -r name _ repo chart version hold; do
  newest=$(latest "$repo" "$chart")
  report "$name" "$version" "$newest"
  [[ -z $hold ]] || printf '  held: %s\n' "$hold"
  if $write && [[ -z $hold && $newest != "$version" ]]; then
    NAME=$name OLD=$version NEW=$newest perl -pi -e \
      's/version: \Q$ENV{OLD}\E\}/version: $ENV{NEW}}/ if /\{name: \Q$ENV{NAME}\E,/' apps/charts.yaml
  fi
done

# The two charts installed before Argo CD exists are pinned in the Makefile.
while read -r variable repo chart; do
  version=$(sed -n "s/^$variable *:= *//p" Makefile)
  newest=$(latest "$repo" "$chart")
  report "$chart (Makefile)" "$version" "$newest"
  if $write && [[ $newest != "$version" ]]; then
    VAR=$variable NEW=$newest perl -pi -e 's/^(\Q$ENV{VAR}\E\s*:= ).*/$1$ENV{NEW}/' Makefile
  fi
done <<'PINS'
CILIUM https://helm.cilium.io cilium
ARGOCD_CHART https://argoproj.github.io/argo-helm argo-cd
PINS
