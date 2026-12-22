package main

import (
	"errors"
	"fmt"
	"os"
	"regexp"
	"strings"
)

type oidcConfig struct {
	issuer    string
	clientID  string
	caPath    string
	host      string
	gatewayIP string
}

var (
	oidcLine              = regexp.MustCompile(`^\s*-\s*--oidc-(issuer-url|client-id|username-claim|username-prefix|groups-claim|groups-prefix|ca-file)=`)
	serviceClusterIPRange = regexp.MustCompile(`^\s*-\s*--service-cluster-ip-range=`)
	topLevelSpecKey       = regexp.MustCompile(`^  [A-Za-z0-9_-]+:`)
	hostNetwork           = regexp.MustCompile(`^  hostNetwork:\s*(true|false)\s*$`)
	hostnameLine          = regexp.MustCompile(`^\s*-\s+([^"'\s]+)\s*$`)
	managedSSOHostname    = regexp.MustCompile(`^(dex|keycloak)\.`)
)

func main() {
	if len(os.Args) != 8 {
		fmt.Fprintln(os.Stderr, "usage: render-kind-apiserver-oidc-manifest <source-path> <rendered-path> <issuer-url> <client-id> <ca-path> <dex-host> <gateway-ip>")
		os.Exit(2)
	}
	config := oidcConfig{issuer: os.Args[3], clientID: os.Args[4], caPath: os.Args[5], host: os.Args[6], gatewayIP: os.Args[7]}
	if err := renderFile(os.Args[1], os.Args[2], config); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func renderFile(sourcePath, renderedPath string, config oidcConfig) error {
	data, err := os.ReadFile(sourcePath)
	if err != nil {
		return fmt.Errorf("read manifest: %w", err)
	}
	rendered, err := render(strings.Split(strings.TrimRight(string(data), "\n"), "\n"), config)
	if err != nil {
		return err
	}
	if err := os.WriteFile(renderedPath, []byte(strings.Join(rendered, "\n")+"\n"), 0o644); err != nil {
		return fmt.Errorf("write manifest: %w", err)
	}
	return nil
}

// render points the kube-apiserver at the OIDC issuer. Anything an earlier
// render added is dropped first, so rendering twice is the same as once.
func render(source []string, config oidcConfig) ([]string, error) {
	rendered := make([]string, 0, len(source)+12)
	insertedOIDC := false
	seenHostNetwork := false

	for index := 0; index < len(source); index++ {
		line := source[index]
		switch {
		case oidcLine.MatchString(line):
		case line == "  hostAliases:":
			end := blockEnd(source, index+1)
			if !managedAliases(source[index+1:end], config.host) {
				return nil, fmt.Errorf("unexpected existing kube-apiserver hostAliases block unrelated to %s; refusing to rewrite manifest automatically", config.host)
			}
			index = end - 1
		case serviceClusterIPRange.MatchString(line):
			rendered = append(append(rendered, line), config.arguments()...)
			insertedOIDC = true
		case hostNetwork.MatchString(line):
			if !seenHostNetwork {
				rendered = append(append(rendered, config.hostAliases()...), line)
			}
			seenHostNetwork = true
		default:
			rendered = append(rendered, line)
		}
	}

	if !insertedOIDC {
		return nil, errors.New("failed to locate --service-cluster-ip-range= anchor while rendering kube-apiserver manifest")
	}
	if !seenHostNetwork {
		return nil, errors.New("failed to locate hostNetwork stanza while rendering kube-apiserver manifest")
	}
	return rendered, nil
}

func (c oidcConfig) arguments() []string {
	return []string{
		"    - --oidc-issuer-url=" + c.issuer,
		"    - --oidc-client-id=" + c.clientID,
		"    - --oidc-username-claim=email",
		"    - --oidc-username-prefix=-",
		"    - --oidc-groups-claim=groups",
		"    - --oidc-groups-prefix=-",
		"    - --oidc-ca-file=" + c.caPath,
	}
}

func (c oidcConfig) hostAliases() []string {
	return []string{
		"  hostAliases:",
		fmt.Sprintf("  - ip: %q", c.gatewayIP),
		"    hostnames:",
		"    - " + c.host,
	}
}

func blockEnd(source []string, index int) int {
	for index < len(source) && !topLevelSpecKey.MatchString(source[index]) {
		index++
	}
	return index
}

// managedAliases reports whether every hostname in a hostAliases block is one
// this command, or an earlier SSO setup, put there.
func managedAliases(block []string, oidcHost string) bool {
	for _, line := range block {
		match := hostnameLine.FindStringSubmatch(line)
		if match != nil && match[1] != oidcHost && !managedSSOHostname.MatchString(match[1]) {
			return false
		}
	}
	return true
}
