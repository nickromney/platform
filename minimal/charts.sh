#!/usr/bin/env bash
# Lists the chart rows of apps/charts.yaml as tab-separated
# name, namespace, repo, chart, version, hold reason. With --template and those five
# fields (plus any helm flags), renders that chart the way Argo CD would.
set -euo pipefail
cd "$(dirname "$0")"

case "${1:-}" in
  -h | --help)
    sed -n 2,4p "$0"
    ;;
  --template)
    name=$2 namespace=$3 repo=$4 chart=$5 version=$6
    shift 6
    # A repo without a scheme is an OCI registry, as in Argo CD.
    [[ $repo == http* ]] && source=("$chart" --repo "$repo") || source=("oci://$repo/$chart")
    helm template "$name" "${source[@]}" --version "$version" --namespace "$namespace" "$@"
    ;;
  *)
    yq '.spec.generators[0].list.elements[] | [.name, .namespace, .repo, .chart, .version, .hold // ""] | @tsv' apps/charts.yaml
    ;;
esac
