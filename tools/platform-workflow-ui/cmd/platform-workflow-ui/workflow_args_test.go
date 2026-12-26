package main

import (
	"bufio"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"testing"

	workflowcore "github.com/nickromney/platform/tools/platform-workflow-core"
)

// The workflow core takes a positional subcommand and a separate --action flag.
// The two vocabularies are disjoint apart from "apply", so passing an action
// where a subcommand belongs fails for every action except that one. This is
// the contract the browser UI got wrong: preview built its args with the
// literal "preview", but the run path passed selection.Action through.
//
// coreSubcommands is parsed from the core rather than hardcoded, so that adding
// a subcommand there cannot silently invalidate these tests.
func coreSubcommands(t *testing.T) []string {
	t.Helper()

	script := filepath.Join(repoRootForTest(t), "scripts", "platform-workflow.sh")
	file, err := os.Open(script)
	if err != nil {
		t.Fatalf("open workflow core: %v", err)
	}
	defer file.Close()

	// Matches the case arm listing the accepted subcommands, e.g.
	//   options|preview|apply|save-profile) ;;
	arm := regexp.MustCompile(`^\s*([a-z|-]*apply[a-z|-]*)\)\s*;;`)
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		if m := arm.FindStringSubmatch(scanner.Text()); m != nil {
			return strings.Split(m[1], "|")
		}
	}
	t.Fatalf("could not find the subcommand case arm in %s", script)
	return nil
}

func repoRootForTest(t *testing.T) string {
	t.Helper()
	// cmd/platform-workflow-ui -> tools/platform-workflow-ui -> tools -> repo
	root, err := filepath.Abs(filepath.Join("..", "..", "..", ".."))
	if err != nil {
		t.Fatalf("resolve repo root: %v", err)
	}
	return root
}

// These drive the RUN PATH as jobStore.start builds it, not workflowArgs in
// isolation. An earlier version of this test called workflowArgs directly with
// the right constant and passed against the broken code, because the defect was
// never in workflowArgs -- it was in what the caller handed it.
func TestRunSubcommandIsAcceptedByTheCoreForEveryAction(t *testing.T) {
	accepted := coreSubcommands(t)
	acceptedSet := make(map[string]bool, len(accepted))
	for _, s := range accepted {
		acceptedSet[s] = true
	}

	// Every action the UI can present, including the one that collides.
	actions := []string{"plan", "apply", "status", "show-urls", "check-health", "check-security", "check-rbac", "readiness"}

	for _, action := range actions {
		t.Run(action, func(t *testing.T) {
			selection := workflowSelection{Variant: "kubernetes/kind", Stage: "100", Action: action}

			store := &jobStore{jobs: map[string]*workflowJob{}}
			job := store.start(repoRootForTest(t), selection, "", &historyStore{})

			// argv[0] is the script path; argv[1] is the positional subcommand.
			if len(job.Command) < 2 {
				t.Fatalf("command too short: %v", job.Command)
			}
			sub := job.Command[1]
			if !acceptedSet[sub] {
				t.Fatalf("subcommand %q is not accepted by the workflow core (accepts %v); the core dies with \"Unknown subcommand\"", sub, accepted)
			}
		})
	}
}

func TestActionTravelsAsAFlagNotAsTheSubcommand(t *testing.T) {
	selection := workflowSelection{Variant: "kubernetes/kind", Stage: "100", Action: "plan"}

	store := &jobStore{jobs: map[string]*workflowJob{}}
	job := store.start(repoRootForTest(t), selection, "", &historyStore{})
	args := job.Command

	if args[1] == "plan" {
		t.Fatal("action leaked into the subcommand position")
	}

	var sawActionFlag bool
	for i, a := range args {
		if a == "--action" && i+1 < len(args) && args[i+1] == "plan" {
			sawActionFlag = true
		}
	}
	if !sawActionFlag {
		t.Fatalf("expected --action plan in %v", args)
	}
}

// The page, the API and the command line all describe the same contract.
func TestTheBrowserUIServesTheWholeContract(t *testing.T) {
	root := repoRootForTest(t)
	options, err := workflowcore.LoadOptions(root)
	if err != nil {
		t.Fatalf("load workflow contract: %v", err)
	}
	app := &server{repoRoot: root, options: options}

	response := httptest.NewRecorder()
	app.apiOptions(response, nil)
	var served, onDisk any
	if err := json.Unmarshal(response.Body.Bytes(), &served); err != nil {
		t.Fatalf("parse /api/options: %v", err)
	}
	data, err := os.ReadFile(filepath.Join(root, "kubernetes", "workflow", "options.json"))
	if err != nil {
		t.Fatalf("read workflow contract: %v", err)
	}
	if err := json.Unmarshal(data, &onDisk); err != nil {
		t.Fatalf("parse workflow contract: %v", err)
	}
	if !reflect.DeepEqual(served, onDisk) {
		t.Error("/api/options differs from options.json")
	}

	page := app.page()
	for _, stage := range options.Stages {
		if !strings.Contains(page, `<option value="`+stage.ID+`"`) {
			t.Errorf("the page does not offer stage %s", stage.ID)
		}
		selection := workflowSelection{Stage: stage.ID, Action: "plan", Apps: map[string]string{"sentiment": "off"}}
		args := workflowArgs(options, selection, runSubcommand, "--execute")
		if got := slices.Contains(args, "sentiment=off"); got != stage.AppToggles {
			t.Errorf("stage %s: app toggle sent = %v, but the contract says %v", stage.ID, got, stage.AppToggles)
		}
	}
}

func TestPreviewAndRunAgreeOnEverythingButTheSubcommand(t *testing.T) {
	selection := workflowSelection{Variant: "kubernetes/kind", Stage: "700", Action: "plan"}

	preview := workflowArgs(workflowcore.Options{}, selection, previewSubcommand, "--execute")
	run := workflowArgs(workflowcore.Options{}, selection, runSubcommand, "--execute")

	if len(preview) != len(run) {
		t.Fatalf("preview and run args differ in length: %v vs %v", preview, run)
	}
	for i := range preview {
		if i == 0 {
			continue // the subcommand is the one intended difference
		}
		if preview[i] != run[i] {
			t.Fatalf("preview and run diverge at index %d: %q vs %q", i, preview[i], run[i])
		}
	}
}
