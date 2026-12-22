package workflowcore

import (
	"slices"
	"strings"
)

type ActionOption struct {
	ID                 string
	UsesAutoApprove    bool
	SupportsAppToggles bool
}

type StageOption struct {
	ID         string
	AppToggles bool
}

type PresetOption struct {
	Group   string
	ID      string
	Overlay map[string]any
}

type UIRules struct {
	AppToggleStages  []string
	AppToggleActions []string
}

type Options struct {
	Stages         []StageOption
	ActionMetadata []ActionOption
	Apps           []string
	Presets        []PresetOption
	UIRules        UIRules
}

type Selection struct {
	Variant string
	Stage   string
	Action  string
	// Presets is group-id -> value. Empty and "default" are omitted.
	Presets map[string]string
	// Apps is app-id -> "app=on|off" override. Empty values are omitted.
	Apps map[string]string
	// Sets is terraform -var style key=value (worker_count, node_image, enable_*).
	Sets        map[string]string
	AutoApprove bool
}

var presetOrder = []string{
	"resource-profile",
	"image-distribution",
	"network-profile",
	"observability-stack",
	"identity-stack",
	"app-set",
}

var setOrder = []string{"worker_count", "node_image"}

func HiddenFromActionDropdown(action string) bool {
	return action == "reset" || action == "state-reset"
}

func ActionUsesAutoApprove(options Options, action string) bool {
	for _, option := range options.ActionMetadata {
		if option.ID == action {
			return option.UsesAutoApprove
		}
	}
	return action == "apply" || action == "reset" || action == "state-reset"
}

func HasAppToggles(options Options, stage string) bool {
	for _, allowed := range options.UIRules.AppToggleStages {
		if allowed == stage {
			return true
		}
	}
	for _, option := range options.Stages {
		if option.ID == stage {
			return option.AppToggles
		}
	}
	return false
}

func AppDefault(options Options, sel Selection, app string) bool {
	tfvar := "enable_app_repo_" + strings.ReplaceAll(app, "-", "_")
	appSet := sel.Presets["app-set"]
	for _, preset := range options.Presets {
		if preset.Group != "app_set" || preset.ID != appSet || preset.Overlay == nil {
			continue
		}
		if value, ok := preset.Overlay[tfvar].(bool); ok {
			return value
		}
	}
	return HasAppToggles(options, sel.Stage)
}

func appDefaultOverride(app string, enabled bool) string {
	if enabled {
		return app + "=on"
	}
	return app + "=off"
}

// Args builds the workflow command line. The same selection always gives the
// same arguments in the same order: known keys first, the rest sorted.
func Args(options Options, sel Selection, subcommand, standardFlag string) []string {
	args := []string{
		subcommand, standardFlag,
		"--variant", sel.Variant, "--stage", sel.Stage, "--action", sel.Action,
	}
	for _, group := range orderedKeys(sel.Presets, presetOrder) {
		if value := sel.Presets[group]; value != "default" {
			args = append(args, "--preset", strings.TrimPrefix(group, "preset_")+"="+value)
		}
	}
	for _, key := range orderedKeys(sel.Sets, setOrder) {
		args = append(args, "--set", key+"="+sel.Sets[key])
	}
	args = append(args, appArgs(options, sel)...)
	if sel.AutoApprove && ActionUsesAutoApprove(options, sel.Action) {
		args = append(args, "--auto-approve")
	}
	return args
}

// appArgs returns the app toggles that differ from what the stage and app set
// already give.
func appArgs(options Options, sel Selection) []string {
	if !HasAppToggles(options, sel.Stage) {
		return nil
	}
	var args []string
	for _, app := range options.Apps {
		override := sel.Apps[app]
		if override != "" && override != appDefaultOverride(app, AppDefault(options, sel, app)) {
			args = append(args, "--app", override)
		}
	}
	return args
}

// orderedKeys returns the keys of values that hold something: those named in
// first, in that order, then the rest sorted.
func orderedKeys(values map[string]string, first []string) []string {
	var known, rest []string
	for _, key := range first {
		if values[key] != "" {
			known = append(known, key)
		}
	}
	for key, value := range values {
		if value != "" && !slices.Contains(first, key) {
			rest = append(rest, key)
		}
	}
	slices.Sort(rest)
	return append(known, rest...)
}
