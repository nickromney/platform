#!/usr/bin/env bash
# Proves the running cluster works the way a person would use it: every
# Argo CD application settled, each UI reachable only through a Dex login,
# the demo app answering in dev and uat without being able to cross between
# them, and the API server honouring the two groups.
set -uo pipefail
cd "$(dirname "$0")" || exit
case "${1:-}" in -h | --help) sed -n 2,4p "$0"; exit 0 ;; esac
export KUBECONFIG=$PWD/.state/kubeconfig

host() { case $1 in *.*) printf 'https://%s.127.0.0.1.sslip.io' "$1" ;; *) printf 'https://%s.admin.127.0.0.1.sslip.io' "$1" ;; esac; }
failures=0
expect() { # description wanted actual
  if [[ $3 == "$2"* ]]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s (wanted %s, got %s)\n' "$1" "$2" "$3"; failures=$((failures + 1)); fi
}

# Throwaway credentials are read from the same file Dex reads.
password() { grep -B1 "email: $1" values/dex.yaml | sed -n 's/.*# password: //p'; }
secret=$(yq '.config.staticClients[] | select(.id == "kubernetes") | .secret' values/dex.yaml)
token() { # client-id client-secret user
  curl -sS -m 10 "$(host dex)/token" -d grant_type=password -d "client_id=$1" ${2:+-d "client_secret=$2"} \
    -d 'scope=openid email groups' --data-urlencode "username=$3" --data-urlencode "password=$(password "$3")" | jq -r '.id_token'
}

applications=$(kubectl -n argocd get applications --no-headers)
unsettled=$(grep -vc 'Synced *Healthy' <<<"${applications:-no application was listed}")
expect "every Argo CD application is Synced and Healthy" 0 "$unsettled"

# A browser-style login: follow redirects to Dex, post the form, follow back.
login() { # host path user
  local jar page
  jar=$(mktemp)
  page=$(curl -sS -m 20 -L -c "$jar" -b "$jar" -o /dev/null -w '%{url_effective}' "$(host "$1")/$2")
  curl -sS -m 30 -L -c "$jar" -b "$jar" -o /dev/null -w '%{http_code} %{url_effective}' \
    --data-urlencode "login=$3" --data-urlencode "password=$(password "$3")" "$page"
  rm -f "$jar"
}
calculate() { # environment: log in, then ask the API about a network
  local jar page
  jar=$(mktemp)
  page=$(curl -sS -m 20 -L -c "$jar" -b "$jar" -o /dev/null -w '%{url_effective}' "$(host "subnetcalc.$1")/")
  curl -sS -m 30 -L -c "$jar" -b "$jar" -o /dev/null \
    --data-urlencode "login=demo@admin.test" --data-urlencode "password=$(password demo@admin.test)" "$page"
  curl -sS -m 15 -b "$jar" -H 'Content-Type: application/json' -d '{"network":"10.0.0.0/24","mode":"Azure"}' \
    "$(host "subnetcalc.$1")/api/v1/ipv4/subnet-info" | jq -r '.network // .detail // .error // "no answer"'
  rm -f "$jar"
}
for ui in hubble prometheus kyverno grafana; do
  expect "$ui sends an anonymous visitor to Dex" "$(host dex)" \
    "$(curl -sS -m 10 -L -o /dev/null -w '%{url_effective}' "$(host $ui)/")"
  expect "$ui opens after logging in" "200 $(host $ui)" "$(login $ui '' demo@admin.test)"
done
expect "headlamp opens after logging in" "200 $(host headlamp)" "$(login headlamp 'oidc?dt=headlamp&cluster=main' demo@admin.test)"

expect "gitea answers through the gateway" 200 "$(curl -sS -m 15 -o /dev/null -w '%{http_code}' "$(host gitea)/")"
expect "gitea opens after logging in through Dex" "200 $(host gitea)" "$(login gitea user/oauth2/dex demo@admin.test)"
expect "gitea opens for the viewer too" "200 $(host gitea)" "$(login gitea user/oauth2/dex demo@viewer.test)"
expect "gitea: only the Dex admin is an administrator" "demo-admin=true demo-viewer=false" \
  "$(kubectl -n gitea exec deploy/gitea -c gitea -- gitea admin user list 2>/dev/null | awk '$2 ~ /^demo-/ {printf "%s%s=%s", sep, $2, $5; sep=" "}')"
expect "WireGuard encryption is on" Wireguard "$(kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg encrypt status 2>/dev/null | sed -n 's/^Encryption: *//p')"

# The demo app, once per environment: login, then a real answer from the API,
# which only accepts a token Dex signed.
for env in dev uat; do
  expect "subnetcalc.$env sends an anonymous visitor to Dex" "$(host dex)" \
    "$(curl -sS -m 10 -L -o /dev/null -w '%{url_effective}' "$(host subnetcalc.$env)/")"
  expect "subnetcalc.$env calculates for a logged-in user" 10.0.0.0/24 "$(calculate $env)"
done
# The hardened images have no shell, so these checks run from a throwaway pod
# carrying the dev router's labels, which is all the network policy looks at.
kubectl -n dev delete pod smoke-router --ignore-not-found --wait >/dev/null
kubectl -n dev run smoke-router --image=alpine:3.22 --restart=Never \
  --labels=app.kubernetes.io/name=subnetcalc-router,app=subnetcalc,tier=gateway,project=kindlocal,team=dolphin \
  --command -- sleep 300 >/dev/null
kubectl -n dev wait --for=condition=Ready pod/smoke-router --timeout=90s >/dev/null
within() { kubectl -n dev exec smoke-router -- wget -q -T 5 -O /dev/null "$@" 2>&1; }
reaches() { within "$1" >/dev/null && echo reached || echo blocked; }
expect "subnetcalc API refuses a call with no token" 401 \
  "$(within --post-data '{}' http://subnetcalc-api:8080/api/v1/ipv4/validate | grep -o 401 | head -1)"
# Environments are isolated: dev's router reaches its own API, not uat's.
expect "dev router reaches the dev API" reached "$(reaches http://subnetcalc-api.dev.svc:8080/api/v1/health)"
expect "dev router cannot reach the uat API" blocked "$(reaches http://subnetcalc-api.uat.svc:8080/api/v1/health)"
expect "dev router cannot reach the uat UI" blocked "$(reaches http://subnetcalc-ui.uat.svc:8080/)"
kubectl -n dev delete pod smoke-router --wait=false >/dev/null

argocd_token=$(token argocd '' demo@admin.test)
expect "argocd refuses an anonymous API call" 401 \
  "$(curl -sS -m 15 -o /dev/null -w '%{http_code}' "$(host argocd)/api/v1/applications")"
expect "argocd accepts a Dex token" 200 \
  "$(curl -sS -m 15 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $argocd_token" "$(host argocd)/api/v1/applications")"

server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
as() { # user, then kubectl arguments
  local user=$1
  shift
  kubectl --kubeconfig /dev/null --server "$server" --insecure-skip-tls-verify \
    --token "$(token kubernetes "$secret" "$user")" "$@" 2>&1 | tail -1
}
expect "kubectl: an admin may delete nodes" yes "$(as demo@admin.test auth can-i delete nodes)"
expect "kubectl: a viewer may list pods" yes "$(as demo@viewer.test auth can-i list pods -A)"
expect "kubectl: a viewer may not delete pods" no "$(as demo@viewer.test auth can-i delete pods -A)"

# External Secrets: each environment asks the platform vault for a key and
# gets it, without anyone in that environment being able to read the vault.
# The API cannot start without the key, so a ready API has it.
vault_key=$(kubectl -n vault get secret subnetcalc -o jsonpath='{.data.api-key}')
for env in dev uat; do
  expect "$env received the vault's key" "${vault_key:-missing}" "$(kubectl -n $env get secret subnetcalc-vault -o jsonpath='{.data.api-key}' 2>&1)"
  expect "the $env API started with it" "subnetcalc-vault 1" \
    "$(kubectl -n $env get deploy subnetcalc-api -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="UPSTREAM_API_KEY")].valueFrom.secretKeyRef.name} {.status.readyReplicas}')"
done
expect "a dev workload cannot read the vault" no "$(kubectl auth can-i get secret/subnetcalc -n vault --as system:serviceaccount:dev:default)"
expect "the viewer cannot read the vault" no "$(as demo@viewer.test auth can-i get secret/subnetcalc -n vault)"

# Network policy: a pod that no policy mentions by name gets the baseline and
# nothing more, so it can resolve names but not reach other workloads.
kubectl -n gitea delete pod smoke-probe --ignore-not-found --wait >/dev/null
kubectl -n gitea run smoke-probe --image=alpine:3.22 --restart=Never --command -- sleep 300 >/dev/null
kubectl -n gitea wait --for=condition=Ready pod/smoke-probe --timeout=90s >/dev/null
# A probe that never started is blocked from everything and proves nothing.
expect "the stray pod runs" up "$(kubectl -n gitea exec smoke-probe -- true 2>&1 && echo up)"
reach() { kubectl -n gitea exec smoke-probe -- wget -q -T 5 -O /dev/null "$1" >/dev/null 2>&1 && echo reached || echo blocked; }
expect "a stray pod cannot read Prometheus" blocked "$(reach http://prometheus-server.observability.svc.cluster.local/-/ready)"
expect "a stray pod cannot call Argo CD" blocked "$(reach http://argocd-server.argocd.svc.cluster.local/healthz)"
expect "a stray pod cannot reach the internet" blocked "$(reach https://example.com/)"
kubectl -n gitea delete pod smoke-probe --wait=false >/dev/null

exit $((failures > 0))
