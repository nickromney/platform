#!/usr/bin/env bash
# Copies the hardened images to the local registry, then builds each demo
# app and records its image tag in git.
#
# The tag is a hash of the app's source, so unchanged source is not rebuilt
# and does not roll out again, and changed source gets a new tag that Argo CD
# deploys once `make push` publishes the kustomization this script edits.
#
# Images go to a registry container that outlives the cluster. From the host
# it is localhost:5001; from inside the cluster it is kind-registry:5000.
set -euo pipefail
cd "$(dirname "$0")"

docker inspect kind-registry >/dev/null 2>&1 || docker run --detach --restart=always \
  --name kind-registry --publish 127.0.0.1:5001:5000 --volume kind-registry:/var/lib/registry registry:3 >/dev/null

# Hardened images are copied registry to registry, all architectures at once.
grep -v '^#' images/hardened.txt | while read -r image; do
  path=${image#dhi.io/}
  curl -fsS -o /dev/null -H 'Accept: application/vnd.oci.image.index.v1+json' \
    "http://localhost:5001/v2/${path%:*}/manifests/${path#*:}" 2>/dev/null && continue
  docker buildx imagetools create --tag "localhost:5001/$path" "$image" >/dev/null 2>&1 \
    || { echo "FAIL  could not copy $image; run: docker login dhi.io" >&2; exit 1; }
  echo "ok    $path copied"
done

for app in "$@"; do
  tag=$(git ls-files -co --exclude-standard "../apps/$app/app" ../apps/shared images/Dockerfile \
    | LC_ALL=C sort | xargs shasum | shasum | cut -c1-12)
  if curl -fsS -o /dev/null "http://localhost:5001/v2/$app/manifests/$tag" 2>/dev/null; then
    echo "ok    $app:$tag already built"
  else
    docker build --quiet --build-arg APP="$app" --file images/Dockerfile --tag "localhost:5001/$app:$tag" ../apps >/dev/null
    docker push --quiet "localhost:5001/$app:$tag" >/dev/null
    echo "ok    $app:$tag built and pushed"
  fi
  IMAGE=$app TAG=$tag yq --inplace '(.images[] | select(.name == strenv(IMAGE))).newTag = strenv(TAG)' "workloads/$app/kustomization.yaml"
done
