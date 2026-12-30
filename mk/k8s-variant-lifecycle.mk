# What the last apply of this variant reached; see guard-lower-stage.sh.
APPLIED_STAGE_FILE = $(STACK_RUNTIME_DIR)/applied-stage
GUARD_LOWER_STAGE := $(abspath $(K8S_SCRIPTS_DIR)/guard-lower-stage.sh)
CHECK_LOWER_STAGE = "$(GUARD_LOWER_STAGE)" --execute --action check --record-file "$(APPLIED_STAGE_FILE)" --facts-file "$(OPERATOR_FACTS_FILE)" --state-file "$(TG_STATE_PATH)" --stage "$(STAGE)" --auto-approve "$(AUTO_APPROVE)"
RECORD_STAGE = "$(GUARD_LOWER_STAGE)" --execute --action record --record-file "$(APPLIED_STAGE_FILE)" --stage "$(STAGE)"

# Remove the state of one variant. Its folder goes only when it is one of this
# repo's own; a STATE_FILE kept elsewhere loses that file and its companions,
# never the folder it happens to be in.
define remove_local_state
state_file="$(STATE_FILE)"; \
	state_dir="$$(cd "$$(dirname "$$state_file")" 2>/dev/null && pwd -P || true)"; \
	run_root="$$(cd "$(STACK_DIR)/../.run" 2>/dev/null && pwd -P || true)"; \
	if [ -n "$$run_root" ] && [ "$${state_dir#"$$run_root"/}" != "$$state_dir" ]; then \
		rm -rf "$$state_dir"; \
	else \
		rm -f "$$state_file" "$$state_file.backup" "$(STATE_LOCK_FILE)"; \
	fi; \
	rm -rf "$(STACK_DIR)/.terraform" "$(STACK_DIR)/.terragrunt-cache"; \
	rm -rf "$(STACK_RUNTIME_DIR)"
endef

.PHONY: state-reset
state-reset:
	@set -euo pipefail; \
	lock_file="$(STATE_LOCK_FILE)"; \
	if [ ! -e "$$lock_file" ]; then \
		echo "OK   No Terraform/OpenTofu state lock found: $$lock_file"; \
		exit 0; \
	fi; \
	echo "This will remove the Terraform/OpenTofu state lock only:"; \
	echo "  - $$lock_file"; \
	if command -v jq >/dev/null 2>&1; then \
		lock_summary="$$(jq -r '[.Operation,.Who,.Created] | map(select(. != null and . != "")) | join("; ")' "$$lock_file" 2>/dev/null || true)"; \
		if [ -n "$$lock_summary" ]; then echo "Lock: $$lock_summary"; fi; \
	fi; \
	if [ "$(AUTO_APPROVE)" != "1" ]; then \
		if [ ! -t 0 ]; then echo "ABORTED: state reset requires AUTO_APPROVE=1 in non-interactive mode. No state files were changed."; exit 2; fi; \
		printf "Proceed with Terraform/OpenTofu state lock removal? [y/N] "; read -r confirm; \
		if [ "$$confirm" != "y" ] && [ "$$confirm" != "Y" ]; then echo "ABORTED: state reset cancelled by user. No state files were changed."; exit 0; fi; \
	fi; \
	rm -f "$$lock_file"; \
	echo "OK   Removed Terraform/OpenTofu state lock: $$lock_file"

# Adapters keep a variant preamble (kind refreshes the split kubeconfig; lima
# may open the API tunnel) and set KUBECONFIG_STACK_LABEL.
KUBECONFIG_STACK_LABEL ?= kubeconfig
define check_kubeconfig_body
default_kubeconfig="$(DEFAULT_KUBECONFIG_PATH)"; \
	"$(KUBECONFIG_HELPER)" --execute --action ensure-valid --kubeconfig "$$default_kubeconfig"; \
	default_count=$$("$(KUBECONFIG_HELPER)" --execute --action count-contexts --kubeconfig "$$default_kubeconfig"); \
	default_current=$$(kubectl --kubeconfig "$$default_kubeconfig" config current-context 2>/dev/null || true); \
	[ -n "$$default_current" ] || default_current="<none>"; \
	echo "OK   default kubeconfig: $$default_kubeconfig ($$default_count context(s), current=$$default_current)"; \
	"$(KUBECONFIG_HELPER)" --execute --action ensure-valid --kubeconfig "$(KUBECONFIG_PATH)"; \
	stack_count=$$("$(KUBECONFIG_HELPER)" --execute --action count-contexts --kubeconfig "$(KUBECONFIG_PATH)"); \
	stack_current=$$(kubectl --kubeconfig "$(KUBECONFIG_PATH)" config current-context 2>/dev/null || true); \
	[ -n "$$stack_current" ] || stack_current="<none>"; \
	echo "OK   $(KUBECONFIG_STACK_LABEL): $(KUBECONFIG_PATH) ($$stack_count context(s), current=$$stack_current)"; \
	kubie_lint_output="$$("$(KUBECONFIG_HELPER)" --execute --action lint || true)"; \
	if [ -n "$$kubie_lint_output" ]; then \
		echo "WARN kubie lint:"; \
		printf '%s\n' "$$kubie_lint_output" | sed 's/^/  /'; \
	elif command -v kubie >/dev/null 2>&1; then \
		echo "OK   kubie lint"; \
	fi
endef

CONFLICTING_CLUSTER_CHECK ?=
.PHONY: check-conflicting-clusters-stopped
check-conflicting-clusters-stopped:
	@$(MAKE) $(CONFLICTING_CLUSTER_CHECK)

GITEA_SYNC_KUBECONFIG_TARGET ?= check-kubeconfig
GITEA_SYNC_ASSERT_TARGET ?=
GITEA_LOCAL_ACCESS_MODE_DEFAULT ?= port-forward
# A tfvars file whose image refs replace those of the last apply. Always passed,
# empty or not, and taken only from a Makefile, so a value exported for another
# cluster does not reach this one.
ifneq ($(origin GITEA_SYNC_IMAGE_TFVARS),file)
GITEA_SYNC_IMAGE_TFVARS :=
endif
.PHONY: gitea-sync
gitea-sync: workflow-validate-stage
	@set -euo pipefail; \
	$(MAKE) check-platform-env; \
	$(MAKE) $(GITEA_SYNC_KUBECONFIG_TARGET) >/dev/null; \
	$(MAKE) $(GITEA_SYNC_ASSERT_TARGET) >/dev/null; \
	stack_path="$(abspath $(STACK_DIR))"; \
	script="$$stack_path/scripts/sync-gitea.sh"; \
	if [ ! -x "$$script" ]; then echo "Missing $$script"; exit 1; fi; \
	mode_flag="--execute"; \
	if [ "$(DRY_RUN)" = "1" ]; then mode_flag="--dry-run"; fi; \
	GITEA_LOCAL_ACCESS_MODE="$${GITEA_LOCAL_ACCESS_MODE:-$(GITEA_LOCAL_ACCESS_MODE_DEFAULT)}" \
	GITEA_SYNC_TARGET_TFVARS_FILE="$(GITEA_SYNC_IMAGE_TFVARS)" \
	STACK_DIR="$$stack_path" \
	KUBECONFIG="$(KUBECONFIG_PATH)" \
	KUBECONFIG_CONTEXT="$(KUBECONFIG_CONTEXT)" \
	"$$script" --target "$(STACK_RUNTIME_SCOPE)" "$$mode_flag"
