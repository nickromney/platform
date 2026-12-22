package main

import (
	"slices"
	"testing"
)

var testConfig = oidcConfig{issuer: "https://dex.test/dex", clientID: "headlamp", caPath: "/ca.crt", host: "dex.test", gatewayIP: "10.0.0.1"}

func manifest(extra ...string) []string {
	return append([]string{
		"spec:", "  containers:", "  - command:", "    - kube-apiserver",
		"    - --service-cluster-ip-range=10.96.0.0/16", "    - --oidc-issuer-url=https://old.test",
		"  hostNetwork: true", "  priority: 1",
	}, extra...)
}

func TestRenderTwiceIsRenderOnce(t *testing.T) {
	for _, source := range [][]string{
		manifest(),
		manifest("  hostNetwork: true"),
		manifest("  hostAliases:", "  - ip: \"10.9.9.9\"", "    hostnames:", "    - keycloak.old.test", "  volumes:"),
	} {
		once, err := render(source, testConfig)
		if err != nil {
			t.Fatal(err)
		}
		twice, err := render(once, testConfig)
		if err != nil {
			t.Fatal(err)
		}
		if !slices.Equal(once, twice) {
			t.Fatalf("second render differs\n once %q\ntwice %q", once, twice)
		}
		if slices.Contains(once, "    - --oidc-issuer-url=https://old.test") || !slices.Contains(once, "    - dex.test") {
			t.Fatalf("stale issuer kept or alias missing: %q", once)
		}
	}
}

func TestRenderRefusesWhatItDoesNotOwn(t *testing.T) {
	for name, source := range map[string][]string{
		"foreign alias":  manifest("  hostAliases:", "  - ip: \"1.1.1.1\"", "    hostnames:", "    - db.internal"),
		"no range flag":  {"spec:", "  hostNetwork: true"},
		"no hostNetwork": {"    - --service-cluster-ip-range=10.96.0.0/16"},
	} {
		if got, err := render(source, testConfig); err == nil {
			t.Errorf("%s: want an error, got %q", name, got)
		}
	}
}
