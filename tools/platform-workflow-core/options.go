package workflowcore

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

// Options is the workflow contract in kubernetes/workflow/options.json. It holds
// every field that either guided surface reads, so a field cannot reach one
// surface and be dropped by the other.
type Options struct {
	Variants              []VariantOption        `json:"variants"`
	Stages                []StageOption          `json:"stages"`
	ActionMetadata        []ActionOption         `json:"action_metadata"`
	Apps                  []string               `json:"apps"`
	PresetGroups          []PresetGroup          `json:"preset_groups"`
	Presets               []PresetOption         `json:"presets"`
	GuidedSurfaceProfiles []GuidedSurfaceProfile `json:"guided_surface_profiles"`
	UIRules               UIRules                `json:"ui_rules"`
	// Raw is the whole document, including fields no Go code reads.
	Raw map[string]any `json:"-"`
}

type VariantOption struct {
	ID          string `json:"id"`
	Path        string `json:"path"`
	Label       string `json:"label"`
	GuidedLabel string `json:"guided_label"`
}

type StageOption struct {
	ID         string `json:"id"`
	Label      string `json:"label"`
	Shortcut   string `json:"shortcut"`
	AppToggles bool   `json:"app_toggles"`
	GuidedHint string `json:"guided_hint"`
}

type ActionOption struct {
	ID                 string `json:"id"`
	Label              string `json:"label"`
	UsesAutoApprove    bool   `json:"uses_auto_approve"`
	SupportsAppToggles bool   `json:"supports_app_toggles"`
}

type PresetGroup struct {
	ID string `json:"id"`
}

type PresetOption struct {
	Group   string         `json:"group"`
	ID      string         `json:"id"`
	Overlay map[string]any `json:"overlay"`
}

type GuidedSurfaceProfile struct {
	ID      string            `json:"id"`
	Label   string            `json:"label"`
	Variant string            `json:"variant"`
	Stage   string            `json:"stage"`
	Presets map[string]string `json:"presets"`
}

type UIRules struct {
	GuidedProfileOrder     []string            `json:"guided_profile_order"`
	AppToggleActions       []string            `json:"app_toggle_actions"`
	AppToggleHiddenHint    string              `json:"app_toggle_hidden_hint"`
	AppToggleAvailableHint string              `json:"app_toggle_available_hint"`
	NextApplyStages        map[string][]string `json:"next_apply_stages_by_stage"`
}

// LoadOptions reads the contract from the repository at repoRoot.
func LoadOptions(repoRoot string) (Options, error) {
	path := filepath.Join(repoRoot, "kubernetes", "workflow", "options.json")
	data, err := os.ReadFile(path)
	if err != nil {
		return Options{}, err
	}
	options, err := ParseOptions(data)
	if err != nil {
		return Options{}, fmt.Errorf("%s: %w", path, err)
	}
	return options, nil
}

// ParseOptions reads the contract from JSON, either the file itself or the
// rendered copy that platform-workflow.sh options prints.
func ParseOptions(data []byte) (Options, error) {
	var options Options
	if err := json.Unmarshal(data, &options); err != nil {
		return Options{}, err
	}
	if err := json.Unmarshal(data, &options.Raw); err != nil {
		return Options{}, err
	}
	if len(options.Variants) == 0 || len(options.Stages) == 0 || len(options.ActionMetadata) == 0 || len(options.Apps) == 0 {
		return Options{}, errors.New("workflow options need variants, stages, action_metadata and apps")
	}
	return options, nil
}
