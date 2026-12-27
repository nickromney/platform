package workflowcore

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func loadContract(t *testing.T) Options {
	t.Helper()
	options, err := LoadOptions(filepath.Join("..", ".."))
	if err != nil {
		t.Fatalf("load workflow contract: %v", err)
	}
	return options
}

// assertFilled fails for every field that is empty throughout the contract. A
// mistyped JSON tag, or a field renamed in options.json, shows up here.
func assertFilled(t *testing.T, name string, values reflect.Value) {
	t.Helper()
	element := values.Type().Elem()
	for i := range element.NumField() {
		filled := false
		for j := range values.Len() {
			filled = filled || !values.Index(j).Field(i).IsZero()
		}
		if !filled {
			t.Errorf("%s.%s is empty in every entry of options.json", name, element.Field(i).Name)
		}
	}
}

func TestLoadOptionsReadsEveryFieldOfTheContract(t *testing.T) {
	options := loadContract(t)

	assertFilled(t, "Options", reflect.ValueOf([]Options{options}))
	assertFilled(t, "VariantOption", reflect.ValueOf(options.Variants))
	assertFilled(t, "StageOption", reflect.ValueOf(options.Stages))
	assertFilled(t, "ActionOption", reflect.ValueOf(options.ActionMetadata))
	assertFilled(t, "PresetGroup", reflect.ValueOf(options.PresetGroups))
	assertFilled(t, "PresetOption", reflect.ValueOf(options.Presets))
	assertFilled(t, "UIRules", reflect.ValueOf([]UIRules{options.UIRules}))
}

func TestAppTogglesStartAtStage700(t *testing.T) {
	options := loadContract(t)

	if got, want := AppToggleStages(options), []string{"700", "800", "900"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("app toggle stages: want %v, got %v", want, got)
	}
	if HasAppToggles(options, "600") || !HasAppToggles(options, "700") {
		t.Fatal("HasAppToggles disagrees with AppToggleStages")
	}
	// The rule has one home, so one edit is enough to change it.
	if _, ok := options.Raw["ui_rules"].(map[string]any)["app_toggle_stages"]; ok {
		t.Fatal("options.json states the app toggle stages in ui_rules as well as in stages[].app_toggles")
	}
}

func TestLoadOptionsNamesTheFileItCannotUse(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "kubernetes", "workflow", "options.json")
	if _, err := LoadOptions(root); !os.IsNotExist(err) {
		t.Fatalf("want a not-exist error, got %v", err)
	}

	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	for _, content := range []string{`{`, `{}`, `{"variants": [{}], "stages": [{}], "action_metadata": [{}]}`} {
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
		if _, err := LoadOptions(root); err == nil || !strings.Contains(err.Error(), path) {
			t.Errorf("content %s: want an error naming %s, got %v", content, path, err)
		}
	}
}
