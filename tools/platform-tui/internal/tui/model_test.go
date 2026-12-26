package tui

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/muesli/termenv"
	workflowcore "github.com/nickromney/platform/tools/platform-workflow-core"
)

func newModel(t *testing.T, cfg Config) Model {
	t.Helper()
	m, err := New(cfg)
	if err != nil {
		t.Fatalf("new model: %v", err)
	}
	return m
}

func key(s string) tea.KeyMsg {
	if s == "enter" {
		return tea.KeyMsg{Type: tea.KeyEnter}
	}
	if s == "esc" {
		return tea.KeyMsg{Type: tea.KeyEsc}
	}
	if s == "ctrl+c" {
		return tea.KeyMsg{Type: tea.KeyCtrlC}
	}
	return tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(s)}
}

func choose(m Model, t *testing.T, label string) Model {
	t.Helper()
	next, _ := selectLabel(m, t, label)
	return next
}

func selectLabel(m Model, t *testing.T, label string) (Model, tea.Cmd) {
	t.Helper()
	for i, item := range m.items() {
		if item.Label == label {
			m.cursor = i
			selected, cmd := m.Update(key("enter"))
			return selected.(Model), cmd
		}
	}
	t.Fatalf("option %q not found in %v", label, m.items())
	return m, nil
}

func writeExecutable(t *testing.T, path string, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", filepath.Dir(path), err)
	}
	if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func drainRun(m Model, cmd tea.Cmd, t *testing.T) Model {
	t.Helper()
	for i := 0; i < 20 && cmd != nil; i++ {
		next, nextCmd := m.Update(runMsgFromCmd(cmd, t))
		m = next.(Model)
		cmd = nextCmd
		if !m.running {
			return m
		}
	}
	t.Fatalf("run did not finish; view: %q", m.View())
	return m
}

func runMsgFromCmd(cmd tea.Cmd, t *testing.T) tea.Msg {
	t.Helper()
	msg := cmd()
	if batch, ok := msg.(tea.BatchMsg); ok {
		if len(batch) == 0 {
			return nil
		}
		return batch[0]()
	}
	return msg
}

func TestQQuitsImmediately(t *testing.T) {
	m := newModel(t, Config{})
	_, cmd := m.Update(key("q"))
	if cmd == nil {
		t.Fatalf("expected quit command")
	}
	if _, ok := cmd().(tea.QuitMsg); !ok {
		t.Fatalf("expected tea.QuitMsg, got %T", cmd())
	}
}

func TestWorkflowOptionsPreferRenderedCoreOverStaticFile(t *testing.T) {
	repoRoot := t.TempDir()
	staticOptions := filepath.Join(repoRoot, "kubernetes", "workflow", "options.json")
	if err := os.MkdirAll(filepath.Dir(staticOptions), 0o755); err != nil {
		t.Fatalf("mkdir workflow options dir: %v", err)
	}
	if err := os.WriteFile(staticOptions, []byte(`{
  "variants": [{"id": "kind", "path": "kubernetes/kind", "label": "stale static kind"}],
  "stages": [{"id": "100", "label": "cluster"}],
  "action_metadata": [{"id": "plan", "label": "plan"}],
  "apps": ["sentiment"]
}`), 0o644); err != nil {
		t.Fatalf("write static options: %v", err)
	}

	workflowScript := filepath.Join(repoRoot, "workflow.sh")
	writeExecutable(t, workflowScript, `#!/usr/bin/env bash
set -euo pipefail
cat <<'JSON'
{
  "variants": [{"id": "kind", "path": "kubernetes/kind", "label": "rendered kind"}],
  "stages": [{"id": "100", "label": "cluster"}],
  "action_metadata": [{"id": "plan", "label": "plan"}],
  "apps": ["sentiment"]
}
JSON
`)

	m := newModel(t, Config{RepoRoot: repoRoot, WorkflowScript: workflowScript})
	if got := m.options.Variants[0].Label; got != "rendered kind" {
		t.Fatalf("expected rendered workflow options, got %q", got)
	}
}

func TestWorkflowOptionsUseTheFileWhenTheScriptFails(t *testing.T) {
	root, err := filepath.Abs(filepath.Join("..", "..", "..", ".."))
	if err != nil {
		t.Fatalf("resolve repo root: %v", err)
	}
	want, err := workflowcore.LoadOptions(root)
	if err != nil {
		t.Fatalf("load workflow contract: %v", err)
	}

	// Neither directory is the repository, so the file is found from the
	// configured root or by walking up from the working directory.
	for name, cfg := range map[string]Config{
		"configured root":   {RepoRoot: root, WorkflowScript: "/usr/bin/false"},
		"working directory": {RepoRoot: t.TempDir(), WorkflowScript: "/usr/bin/false"},
	} {
		if m := newModel(t, cfg); !reflect.DeepEqual(m.options, want) {
			t.Errorf("%s: options differ from the contract", name)
		}
	}
}

func TestNewReportsWhyTheOptionsCannotBeLoaded(t *testing.T) {
	repoRoot := t.TempDir()
	t.Chdir(repoRoot)
	cfg := Config{RepoRoot: repoRoot, WorkflowScript: filepath.Join(repoRoot, "workflow.sh")}

	if _, err := New(cfg); err == nil || !strings.Contains(err.Error(), "workflow.sh") {
		t.Fatalf("want an error naming the workflow script, got %v", err)
	}

	writeExecutable(t, cfg.WorkflowScript, "#!/bin/sh\necho 'jq not found' >&2\nexit 1\n")
	if _, err := New(cfg); err == nil || !strings.Contains(err.Error(), "jq not found") {
		t.Fatalf("want what the workflow script printed, got %v", err)
	}

	optionsFile := filepath.Join(repoRoot, "kubernetes", "workflow", "options.json")
	writeExecutable(t, optionsFile, `{"variants": []}`)
	if _, err := New(cfg); err == nil || !strings.Contains(err.Error(), optionsFile) {
		t.Fatalf("want an error naming %s, got %v", optionsFile, err)
	}
}

func TestEscBacksOutOneScreen(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	if m.screen != screenStage {
		t.Fatalf("expected stage screen, got %v", m.screen)
	}

	next, _ := m.Update(key("esc"))
	m = next.(Model)
	if m.screen != screenTarget {
		t.Fatalf("expected variant screen after esc, got %v", m.screen)
	}
}

func TestStatusPreviewRunsStatusScript(t *testing.T) {
	dir := t.TempDir()
	statusScript := filepath.Join(dir, "status.sh")
	workflowScript := filepath.Join(dir, "workflow.sh")
	writeExecutable(t, statusScript, `#!/usr/bin/env bash
set -euo pipefail
printf 'status-ok %s\n' "$*"
`)
	writeExecutable(t, workflowScript, `#!/usr/bin/env bash
set -euo pipefail
printf 'workflow-should-not-run %s\n' "$*" >&2
exit 1
`)

	m := newModel(t, Config{WorkflowScript: workflowScript, StatusScript: statusScript})
	m = choose(m, t, "Status")
	if m.screen != screenPreview {
		t.Fatalf("expected status preview screen, got %v", m.screen)
	}
	if m.previewCommand != "make status" {
		t.Fatalf("expected make status preview, got %q", m.previewCommand)
	}

	next, cmd := selectLabel(m, t, "Execute")
	m = next
	if cmd == nil {
		t.Fatalf("expected status execute command")
	}
	m = drainRun(m, cmd, t)

	view := m.View()
	if !containsString(view, "status-ok --execute --output text") {
		t.Fatalf("expected status script output, got %q", view)
	}
	if containsString(view, "workflow-should-not-run") {
		t.Fatalf("status execute invoked the workflow script: %q", view)
	}
}

func TestStatusPreviewEscReturnsToTarget(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "Status")
	if m.screen != screenPreview {
		t.Fatalf("expected status preview screen, got %v", m.screen)
	}

	next, _ := m.Update(key("esc"))
	m = next.(Model)
	if m.screen != screenTarget {
		t.Fatalf("expected esc from status preview to return to target screen, got %v", m.screen)
	}
	if m.statusOnly {
		t.Fatalf("expected statusOnly to clear after backing out of status preview")
	}
}

func TestResetBuildsCommandWithoutStageOrAppToggles(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "Reset variant")

	if m.screen != screenPreview {
		t.Fatalf("expected preview screen, got %v", m.screen)
	}
	wantPreview := []string{"preview", "--execute", "--output", "json", "--variant", "kind", "--stage", "100", "--action", "reset", "--auto-approve"}
	if !reflect.DeepEqual(m.workflowArgs("preview"), wantPreview) {
		t.Fatalf("preview args\nwant %#v\n got %#v", wantPreview, m.workflowArgs("preview"))
	}
	wantApply := []string{"apply", "--execute", "--variant", "kind", "--stage", "100", "--action", "reset", "--auto-approve"}
	if !reflect.DeepEqual(m.workflowArgs("apply"), wantApply) {
		t.Fatalf("apply args\nwant %#v\n got %#v", wantApply, m.workflowArgs("apply"))
	}
}

func TestStateResetBuildsCommandWithoutStageOrAppToggles(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "Terraform state reset")

	if m.screen != screenPreview {
		t.Fatalf("expected preview screen, got %v", m.screen)
	}
	wantPreview := []string{"preview", "--execute", "--output", "json", "--variant", "kind", "--stage", "100", "--action", "state-reset", "--auto-approve"}
	if !reflect.DeepEqual(m.workflowArgs("preview"), wantPreview) {
		t.Fatalf("preview args\nwant %#v\n got %#v", wantPreview, m.workflowArgs("preview"))
	}
	wantApply := []string{"apply", "--execute", "--variant", "kind", "--stage", "100", "--action", "state-reset", "--auto-approve"}
	if !reflect.DeepEqual(m.workflowArgs("apply"), wantApply) {
		t.Fatalf("apply args\nwant %#v\n got %#v", wantApply, m.workflowArgs("apply"))
	}

	next, _ := m.Update(key("esc"))
	m = next.(Model)
	if m.screen != screenStage {
		t.Fatalf("expected esc from state reset preview to return to stage screen, got %v", m.screen)
	}
}

func TestLocalIDPStageIsNotExposed(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	if hasLabel(m.items(), "950 local-idp") {
		t.Fatalf("kind must not expose removed local IDP stage")
	}

	m = newModel(t, Config{})
	m = choose(m, t, "lima")
	if hasLabel(m.items(), "950 local-idp") {
		t.Fatalf("lima must not expose removed local IDP stage")
	}
}

func TestStageScreenSupportsDirectShortcuts(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")

	next, _ := m.Update(key("7"))
	m = next.(Model)
	if m.screen != screenAction || m.stage != "700" {
		t.Fatalf("expected 7 shortcut to select stage 700, got screen=%v stage=%q", m.screen, m.stage)
	}

	m = newModel(t, Config{})
	m = choose(m, t, "kind")
	next, _ = m.Update(key("0"))
	m = next.(Model)
	if m.screen != screenStage || m.stage != "" {
		t.Fatalf("expected 0 shortcut to be ignored, got screen=%v stage=%q", m.screen, m.stage)
	}

	m = newModel(t, Config{})
	m = choose(m, t, "lima")
	next, _ = m.Update(key("0"))
	m = next.(Model)
	if m.screen != screenStage || m.stage != "" {
		t.Fatalf("expected 0 shortcut to be ignored outside kind, got screen=%v stage=%q", m.screen, m.stage)
	}
}

func TestStageScreenSupportsResetShortcuts(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")

	next, cmd := m.Update(key("r"))
	m = next.(Model)
	if m.screen != screenPreview || m.action != "reset" || cmd == nil {
		t.Fatalf("expected r shortcut to preview reset, screen=%v action=%q cmd=%v", m.screen, m.action, cmd)
	}

	m = newModel(t, Config{})
	m = choose(m, t, "kind")
	next, cmd = m.Update(key("t"))
	m = next.(Model)
	if m.screen != screenPreview || m.action != "state-reset" || cmd == nil {
		t.Fatalf("expected t shortcut to preview state reset, screen=%v action=%q cmd=%v", m.screen, m.action, cmd)
	}
}

func TestApplyGetsAutoApproveAndPlanDoesNot(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "apply")
	m = choose(m, t, "sentiment disabled")
	m = choose(m, t, "subnetcalc enabled (default: enabled)")
	if got := m.workflowArgs("preview"); !contains(got, "--auto-approve") {
		t.Fatalf("apply preview should include auto approve: %#v", got)
	}

	m = newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment disabled")
	m = choose(m, t, "subnetcalc enabled (default: enabled)")
	if got := m.workflowArgs("preview"); contains(got, "--auto-approve") {
		t.Fatalf("plan preview should not include auto approve: %#v", got)
	}
}

func TestAppTogglesOnlyAppearForAppStages(t *testing.T) {
	for _, stage := range []string{
		"100 cluster",
		"200 cilium",
		"300 hubble",
		"400 argocd",
		"500 gitea",
		"600 policies",
	} {
		m := newModel(t, Config{})
		m = choose(m, t, "kind")
		m = choose(m, t, stage)
		next, cmd := selectLabel(m, t, "apply")
		m = next
		if m.screen != screenPreview {
			t.Fatalf("%s should skip app toggles and go to preview, got screen %v", stage, m.screen)
		}
		if cmd == nil {
			t.Fatalf("%s apply should load preview immediately", stage)
		}
		if hasLabel(m.items(), "sentiment enabled (default: enabled)") || hasLabel(m.items(), "sentiment enabled") {
			t.Fatalf("%s should not expose sentiment toggles, got %#v", stage, m.items())
		}
	}

	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "apply")
	if m.screen != screenSentiment {
		t.Fatalf("stage 700 should still offer app toggles, got screen %v", m.screen)
	}
	if !hasLabel(m.items(), "sentiment enabled (default: enabled)") {
		t.Fatalf("stage 700 should expose sentiment toggle, got %#v", m.items())
	}
}

func TestViewHasSingleHeaderAndFooterHints(t *testing.T) {
	m := newModel(t, Config{})
	view := m.View()
	if count := stringCount(view, "Platform TUI"); count != 1 {
		t.Fatalf("expected one header, got %d in %q", count, view)
	}
	if !containsString(view, "Choose a variant, stage, optional presets, action, and app toggles.") {
		t.Fatalf("expected variant-oriented subtitle, got %q", view)
	}
	if !containsString(view, "q quit") || !containsString(view, "esc back") {
		t.Fatalf("expected footer hints, got %q", view)
	}
}

func TestPresetBundleAddsWorkflowArgs(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "900 sso")
	m = choose(m, t, "Preset bundle")
	m = choose(m, t, "IDP demo")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment enabled (default: enabled)")
	m = choose(m, t, "subnetcalc enabled (default: enabled)")

	idpDemo := guidedSurfaceProfiles(t)["IDP demo"]
	if idpDemo == nil {
		t.Fatal(`contract has no "IDP demo" guided surface profile`)
	}
	resourceProfile := idpDemo["resource_profile"]

	got := m.workflowArgs("preview")
	want := []string{"--preset"}
	for key, value := range idpDemo {
		want = append(want, strings.ReplaceAll(key, "_", "-")+"="+value)
	}
	for _, w := range want {
		if !contains(got, w) {
			t.Fatalf("preview args missing %q: %#v", w, got)
		}
	}
	if !containsString(m.breadcrumb(), "resource="+resourceProfile) {
		t.Fatalf("expected preset breadcrumb with resource=%s, got %q", resourceProfile, m.breadcrumb())
	}
}

// guidedSurfaceProfiles reads the preset bundles from the workflow contract
// rather than restating them here. The previous version of this test hardcoded
// both sides of a parity check, so when the IDP demo bundle moved from
// local-idp-12gb to local-idp-16gb (#135 added the 16GB profile) the test went
// stale and stayed red -- invisible, because nothing in the gate runs the Go
// tests under tools/. Deriving the expectation from the contract means the next
// bundle change updates this test automatically or fails loudly.
func guidedSurfaceProfiles(t *testing.T) map[string]map[string]string {
	t.Helper()

	// internal/tui -> internal -> platform-tui -> tools -> repo
	root, err := filepath.Abs(filepath.Join("..", "..", "..", ".."))
	if err != nil {
		t.Fatalf("resolve repo root: %v", err)
	}
	data, err := os.ReadFile(filepath.Join(root, "kubernetes", "workflow", "options.json"))
	if err != nil {
		t.Fatalf("read workflow contract: %v", err)
	}

	var contract struct {
		GuidedSurfaceProfiles []struct {
			Label   string            `json:"label"`
			Presets map[string]string `json:"presets"`
		} `json:"guided_surface_profiles"`
	}
	if err := json.Unmarshal(data, &contract); err != nil {
		t.Fatalf("parse workflow contract: %v", err)
	}

	out := map[string]map[string]string{}
	for _, p := range contract.GuidedSurfaceProfiles {
		if len(p.Presets) == 0 {
			continue // stage-defaults carries no overlay
		}
		out[p.Label] = p.Presets
	}
	if len(out) == 0 {
		t.Fatal("no guided surface profiles with presets found in the contract")
	}
	return out
}

// NOTE ON WHAT THIS DOES NOT DO. The model loads the same contract this test
// reads, so this cannot detect contract drift -- both sides move together.
// Verified by drifting options.json and watching it still pass. What it does
// assert is that selecting a bundle in the TUI actually applies that bundle's
// presets to the outgoing args, which is real behaviour and was worth keeping
// from the test this replaced.
func TestPresetBundleSelectionAppliesContractPresets(t *testing.T) {
	for label, presets := range guidedSurfaceProfiles(t) {
		t.Run(label, func(t *testing.T) {
			m := newModel(t, Config{})
			m = choose(m, t, "kind")
			m = choose(m, t, "900 sso")
			m = choose(m, t, "Preset bundle")
			m = choose(m, t, label)
			m = choose(m, t, "plan")
			m = choose(m, t, appDefaultLabel("sentiment", m.appDefault("sentiment")))
			m = choose(m, t, appDefaultLabel("subnetcalc", m.appDefault("subnetcalc")))

			got := m.workflowArgs("preview")
			for key, value := range presets {
				// contract uses snake_case keys; the CLI flag uses kebab-case
				want := strings.ReplaceAll(key, "_", "-") + "=" + value
				if !contains(got, want) {
					t.Fatalf("%s: args missing %q (contract says %s=%s): %#v", label, want, key, value, got)
				}
			}
		})
	}
}

func appDefaultLabel(app string, enabled bool) string {
	if enabled {
		return app + " enabled (default: enabled)"
	}
	return app + " disabled (default: disabled)"
}

func TestDetailedPresetAndCustomOverridesFoldBackFromBrowserUI(t *testing.T) {
	m := newModel(t, Config{})
	m.variant = "lima"
	m.stage = "900"
	m.action = "plan"
	m.presetNetworkProfile = "default-cni"
	m.presetIdentityStack = "keycloak"
	m.customWorkerCount = "2"
	m.customNodeImage = "kindest/node:v1.34.0"

	got := m.workflowArgs("preview")
	for _, want := range []string{
		"network-profile=default-cni",
		"identity-stack=keycloak",
		"worker_count=2",
		"node_image=kindest/node:v1.34.0",
	} {
		if !contains(got, want) {
			t.Fatalf("preview args missing %q: %#v", want, got)
		}
	}
}

func TestViewShowsInlineStageAndAppToggleHints(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	if !containsString(m.View(), "1 selects 100 cluster") {
		t.Fatalf("expected selected stage shortcut hint, got %q", m.View())
	}

	m.cursor = 6
	if !containsString(m.View(), "app toggles start here") {
		t.Fatalf("expected stage 700 app toggle hint, got %q", m.View())
	}

	m = newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "600 policies")
	m.cursor = indexOfLabel(m.items(), "apply")
	if !containsString(m.View(), "skips app toggles") {
		t.Fatalf("expected early-stage action hint explaining hidden app toggles, got %q", m.View())
	}
	if containsString(m.View(), "kind 950") {
		t.Fatalf("stage/action hints must not mention removed 950 stage, got %q", m.View())
	}

	m = newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m.cursor = indexOfLabel(m.items(), "apply")
	if !containsString(m.View(), "can include app toggle overrides") {
		t.Fatalf("expected contained-stage action hint, got %q", m.View())
	}
}

func TestIntermediateScreensHaveExplicitBackAndQuit(t *testing.T) {
	m := newModel(t, Config{})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment enabled (default: enabled)")

	if m.screen != screenSubnetcalc {
		t.Fatalf("expected subnetcalc screen, got %v", m.screen)
	}
	if !hasLabel(m.items(), "Back") {
		t.Fatalf("expected explicit Back item on subnetcalc screen, got %#v", m.items())
	}
	if !hasLabel(m.items(), "Quit") {
		t.Fatalf("expected explicit Quit item on subnetcalc screen, got %#v", m.items())
	}

	m = choose(m, t, "Back")
	if m.screen != screenSentiment {
		t.Fatalf("expected Back item to move to sentiment screen, got %v", m.screen)
	}

	_, cmd := selectLabel(m, t, "Quit")
	if cmd == nil {
		t.Fatalf("expected Quit item to return command")
	}
	if _, ok := cmd().(tea.QuitMsg); !ok {
		t.Fatalf("expected Quit item to return tea.QuitMsg, got %T", cmd())
	}
}

func TestPreviewCommandIsStyled(t *testing.T) {
	lipgloss.SetColorProfile(termenv.ANSI256)
	t.Cleanup(func() {
		lipgloss.SetColorProfile(termenv.Ascii)
	})

	m := newModel(t, Config{})
	m.screen = screenPreview
	m.previewCommand = "make -C kubernetes/kind 100 plan"

	line := lineContaining(m.View(), "Command: make -C kubernetes/kind 100 plan")
	if line == "" {
		t.Fatalf("expected command line in view, got %q", m.View())
	}
	if !containsString(line, "\x1b[1m") && !containsString(line, "\x1b[1;") {
		t.Fatalf("expected command line to be bold, got %q", line)
	}
	if !containsString(line, "38;5;") {
		t.Fatalf("expected command line to have a foreground colour, got %q", line)
	}
}

func TestPreviewFailureShowsCommandOutput(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
echo "kind-local exists, but terraform state lock remains" >&2
echo "Lock: OperationTypeApply; tester; now" >&2
exit 2
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment enabled (default: enabled)")

	next, cmd := m.Update(key("enter"))
	m = next.(Model)
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	next, _ = m.Update(cmd())
	m = next.(Model)

	view := m.View()
	if containsString(view, "exit status 2\n\n➜ Execute") {
		t.Fatalf("view only showed exit status: %q", view)
	}
	if !containsString(view, "Preview failed") {
		t.Fatalf("expected preview failure label, got %q", view)
	}
	if !containsString(view, "kind-local exists, but terraform state lock remains") {
		t.Fatalf("expected underlying stderr in view, got %q", view)
	}
	if !containsString(view, "Lock: OperationTypeApply; tester; now") {
		t.Fatalf("expected lock details in view, got %q", view)
	}
}

func TestRunFailureShowsCommandOutput(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  preview)
    printf '{"command":"make -C kubernetes/kind 100 plan"}\n'
    ;;
  apply)
    echo "kind-local exists, but terraform state lock remains" >&2
    echo "Lock: OperationTypeApply; tester; now" >&2
    exit 2
    ;;
esac
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment enabled (default: enabled)")

	next, cmd := m.Update(key("enter"))
	m = next.(Model)
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	next, _ = m.Update(cmd())
	m = next.(Model)
	if m.previewCommand != "make -C kubernetes/kind 100 plan" {
		t.Fatalf("expected preview command, got %q", m.previewCommand)
	}

	next, cmd = m.Update(key("enter"))
	m = next.(Model)
	if cmd == nil {
		t.Fatalf("expected run command")
	}
	m = drainRun(m, cmd, t)

	view := m.View()
	if containsString(view, "exit status 2\n\n➜ Execute") {
		t.Fatalf("view only showed exit status: %q", view)
	}
	if !containsString(view, "Execution failed") {
		t.Fatalf("expected run failure label, got %q", view)
	}
	if !containsString(view, "kind-local exists, but terraform state lock remains") {
		t.Fatalf("expected underlying stderr in view, got %q", view)
	}
	if !containsString(view, "Lock: OperationTypeApply; tester; now") {
		t.Fatalf("expected lock details in view, got %q", view)
	}
}

func TestRunOutputViewportScrollsAndFollows(t *testing.T) {
	m := newModel(t, Config{})
	m.screen = screenPreview
	m.Update(tea.WindowSizeMsg{Width: 90, Height: 24})
	m.autoFollow = true

	var cmd tea.Cmd
	for i := 1; i <= 40; i++ {
		next, nextCmd := m.Update(runOutputMsg{Text: "line"})
		m = next.(Model)
		cmd = nextCmd
	}
	if cmd == nil {
		t.Fatalf("expected wait command after output chunk")
	}
	if !m.outputViewport.AtBottom() {
		t.Fatalf("expected viewport to follow output bottom")
	}

	before := m.outputViewport.YOffset
	next, _ := m.Update(key("pgup"))
	m = next.(Model)
	if !m.outputViewport.AtTop() && m.outputViewport.YOffset >= before {
		t.Fatalf("expected pgup to scroll output up, before=%d after=%d", before, m.outputViewport.YOffset)
	}
	if m.autoFollow {
		t.Fatalf("expected manual scroll up to disable auto-follow")
	}

	offset := m.outputViewport.YOffset
	next, _ = m.Update(runOutputMsg{Text: "new bottom line"})
	m = next.(Model)
	if m.outputViewport.YOffset != offset {
		t.Fatalf("expected viewport to stay put while auto-follow is disabled")
	}

	next, _ = m.Update(key("end"))
	m = next.(Model)
	if !m.outputViewport.AtBottom() {
		t.Fatalf("expected end to jump to bottom")
	}
	if !m.autoFollow {
		t.Fatalf("expected end to re-enable auto-follow")
	}
	if !containsString(m.View(), "pgup/pgdn scroll") {
		t.Fatalf("expected scroll help in preview output view, got %q", m.View())
	}
}

func TestSuccessfulRunMovesFocusToBack(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  preview)
    printf '{"command":"make -C kubernetes/kind reset AUTO_APPROVE=1"}\n'
    ;;
  apply)
    echo "OK   Deleted kind-local"
    echo "OK   Done"
    ;;
esac
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	next, cmd := selectLabel(m, t, "Reset variant")
	m = next
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	nextModel, _ := m.Update(cmd())
	m = nextModel.(Model)

	next, cmd = selectLabel(m, t, "Execute")
	m = next
	if cmd == nil {
		t.Fatalf("expected run command")
	}
	m = drainRun(m, cmd, t)

	items := m.items()
	if got := items[m.cursor].Label; got != "Back" {
		t.Fatalf("expected focus to move to Back after successful reset, got %q in view %q", got, m.View())
	}
	if !containsString(m.View(), "OK   Done") {
		t.Fatalf("expected successful run output to remain visible, got %q", m.View())
	}
}

func TestSuccessfulApplyOffersOpinionatedNextStages(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  preview)
    printf '{"command":"preview %s %s"}\n' "$6" "$8"
    ;;
  apply)
    echo "OK   stage complete"
    ;;
esac
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	m = choose(m, t, "500 gitea")
	next, cmd := selectLabel(m, t, "apply")
	m = next
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	nextModel, _ := m.Update(cmd())
	m = nextModel.(Model)

	next, cmd = selectLabel(m, t, "Execute")
	m = next
	m = drainRun(m, cmd, t)

	for _, label := range []string{"policies apply", "sso apply"} {
		if !hasLabel(m.items(), label) {
			t.Fatalf("expected next option %q after successful 500 apply, got %#v", label, m.items())
		}
	}
	if got := m.items()[m.cursor].Label; got != "Back" {
		t.Fatalf("expected Back to keep focus after success, got %q", got)
	}

	next, cmd = selectLabel(m, t, "sso apply")
	m = next
	if cmd == nil {
		t.Fatalf("expected next option to load preview")
	}
	if m.stage != "900" || m.action != "apply" {
		t.Fatalf("expected next option to prepare 900 apply, got stage=%q action=%q", m.stage, m.action)
	}
	if m.runOutput == "" {
		t.Fatalf("expected next option to keep prior output visible")
	}
	if m.runSucceeded {
		t.Fatalf("expected next option to clear success state")
	}
}

func TestSuccessful600ApplyOffersIntermediateAndJumpStages(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  preview)
    printf '{"command":"preview %s %s"}\n' "$6" "$8"
    ;;
  apply)
    echo "OK   stage complete"
    ;;
esac
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	m = choose(m, t, "600 policies")
	next, cmd := selectLabel(m, t, "apply")
	m = next
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	nextModel, _ := m.Update(cmd())
	m = nextModel.(Model)

	next, cmd = selectLabel(m, t, "Execute")
	m = next
	m = drainRun(m, cmd, t)

	for _, label := range []string{"app-repos apply", "observability apply", "sso apply"} {
		if !hasLabel(m.items(), label) {
			t.Fatalf("expected next option %q after successful 600 apply, got %#v", label, m.items())
		}
	}
}

func TestRunShowsImmediateRunningState(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  preview)
    printf '{"command":"make -C kubernetes/kind 100 plan"}\n'
    ;;
  apply)
    sleep 5
    ;;
esac
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment enabled (default: enabled)")

	next, cmd := selectLabel(m, t, "subnetcalc enabled (default: enabled)")
	m = next
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	nextModel, _ := m.Update(cmd())
	m = nextModel.(Model)

	nextModel, cmd = m.Update(key("enter"))
	m = nextModel.(Model)
	if cmd == nil {
		t.Fatalf("expected run command")
	}
	if !m.running {
		t.Fatalf("expected model to enter running state before command finishes")
	}
	if !containsString(m.View(), "Running workflow") {
		t.Fatalf("expected immediate running feedback, got %q", m.View())
	}
	if !containsString(m.View(), "Elapsed: 0s") {
		t.Fatalf("expected elapsed time in running feedback, got %q", m.View())
	}
	if !containsString(m.View(), "Executing: make -C kubernetes/kind 100 plan") {
		t.Fatalf("expected exact command identity in running feedback, got %q", m.View())
	}

	msg := cmd()
	batch, ok := msg.(tea.BatchMsg)
	if !ok || len(batch) < 2 {
		t.Fatalf("expected run command batch, got %T %#v", msg, msg)
	}
	done := make(chan tea.Msg, 1)
	go func() {
		done <- batch[0]()
	}()
	select {
	case <-done:
		t.Fatalf("run command returned before long-running workflow completed")
	case <-time.After(100 * time.Millisecond):
	}
}

func TestElapsedTickRefreshesRunningView(t *testing.T) {
	started := time.Date(2026, 5, 2, 12, 0, 0, 0, time.UTC)
	m := newModel(t, Config{})
	m.screen = screenPreview
	m.previewCommand = "make -C kubernetes/kind 900 apply"
	m.running = true
	m.runStartedAt = started
	m.now = started

	next, cmd := m.Update(elapsedTickMsg(started.Add(65 * time.Second)))
	m = next.(Model)
	if cmd == nil {
		t.Fatalf("expected running tick to schedule another tick")
	}
	if !containsString(m.View(), "Elapsed: 1m05s") {
		t.Fatalf("expected elapsed time to refresh, got %q", m.View())
	}
}

func TestRunOutputDoesNotLeakWhenBackingOutOfPreview(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  preview)
    printf '{"command":"make -C kubernetes/kind 100 plan"}\n'
    ;;
  apply)
    echo "Target: kind (kubernetes/kind)"
    echo "kind-local exists, but terraform state lock remains" >&2
    exit 2
    ;;
esac
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	m = choose(m, t, "700 app repos")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment enabled (default: enabled)")

	next, cmd := m.Update(key("enter"))
	m = next.(Model)
	next, _ = m.Update(cmd())
	m = next.(Model)

	next, cmd = m.Update(key("enter"))
	m = next.(Model)
	m = drainRun(m, cmd, t)
	if !containsString(m.View(), "kind-local exists, but terraform state lock remains") {
		t.Fatalf("expected failed run output before backing out, got %q", m.View())
	}

	next, _ = m.Update(key("esc"))
	m = next.(Model)
	if m.screen != screenSubnetcalc {
		t.Fatalf("expected subnetcalc screen after backing out, got %v", m.screen)
	}
	view := m.View()
	if containsString(view, "kind-local exists, but terraform state lock remains") {
		t.Fatalf("run output leaked into prior screen: %q", view)
	}
	if containsString(view, "Target: kind (kubernetes/kind)") {
		t.Fatalf("run output leaked into prior screen: %q", view)
	}
}

func TestRunOutputSurvivesChoosingAnotherStage(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "workflow.sh")
	if err := os.WriteFile(script, []byte(`#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  preview)
    stage="600"
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --stage) stage="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    printf '{"command":"make -C kubernetes/kind %s plan"}\n' "$stage"
    ;;
  apply)
    echo "PLAN OUTPUT FROM STAGE 600"
    ;;
esac
`), 0o755); err != nil {
		t.Fatalf("write workflow stub: %v", err)
	}

	m := newModel(t, Config{WorkflowScript: script})
	m = choose(m, t, "kind")
	m = choose(m, t, "600 policies")
	next, cmd := selectLabel(m, t, "plan")
	m = next
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	nextModel, _ := m.Update(cmd())
	m = nextModel.(Model)

	next, cmd = selectLabel(m, t, "Execute")
	m = next
	m = drainRun(m, cmd, t)
	if !containsString(m.View(), "PLAN OUTPUT FROM STAGE 600") {
		t.Fatalf("expected stage 600 output before changing selection, got %q", m.View())
	}

	nextModel, _ = m.Update(key("esc"))
	m = nextModel.(Model)
	nextModel, _ = m.Update(key("esc"))
	m = nextModel.(Model)
	m = choose(m, t, "900 sso")
	m = choose(m, t, "plan")
	m = choose(m, t, "sentiment enabled (default: enabled)")
	next, cmd = selectLabel(m, t, "subnetcalc enabled (default: enabled)")
	m = next
	if cmd == nil {
		t.Fatalf("expected preview command")
	}
	nextModel, _ = m.Update(cmd())
	m = nextModel.(Model)

	view := m.View()
	if !containsString(view, "make -C kubernetes/kind 900 plan") {
		t.Fatalf("expected new stage 900 preview, got %q", view)
	}
	if !containsString(view, "PLAN OUTPUT FROM STAGE 600") {
		t.Fatalf("expected previous output to remain available after changing stage, got %q", view)
	}
}
