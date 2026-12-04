MAKEFLAGS += --no-builtin-rules
.SUFFIXES:

.DEFAULT_GOAL ?= help

# Recipes in this file and in every Makefile that includes it are Bash, not
# POSIX sh: they use `set -o pipefail`, arrays, and `$${!name}`. That has to be
# stated with `:=`, never `?=`. GNU make always has a SHELL defined, so `?=`
# never fires and silently leaves recipes running under `/bin/sh`. On Arch,
# `/bin/sh` is Bash and nothing breaks; on Debian and Ubuntu it is dash, which
# aborts on `set -o pipefail` before the recipe can report anything. That is
# what made check-platform-env fail on the CI runner with no error message
# while passing on the workstation. See section 13 of
# docs/plans/omarchy-portability-followups.md.
SHELL := /bin/bash

# AUTO_APPROVE=1 is the non-interactive flag. AUTO_APPLY reads as if it should
# work and is silently ignored, which leaves an agent waiting on a prompt it
# cannot see, so refuse it outright rather than documenting it in prose.
ifneq ($(filter command line environment,$(origin AUTO_APPLY)),)
$(error AUTO_APPLY is not a flag in this repo. Use AUTO_APPROVE=1 for non-interactive runs)
endif

MAKE_HELP_WIDTH ?= 24
MAKE_KNOWN_GOALS ?=
MAKE_INTERNAL_GOALS ?= check-platform-env-file check-platform-env variant-contract-print __platform_noop __platform_make_surface_noop
MAKE_UNKNOWN_GOAL_GUARD_DEFER_GOALS ?=
MAKE_SUGGEST_SCRIPT ?=

ifneq ($(strip $(MAKE_KNOWN_GOALS)),)
UNKNOWN_MAKE_GOALS := $(filter-out $(MAKE_KNOWN_GOALS) $(MAKE_INTERNAL_GOALS),$(MAKECMDGOALS))
UNKNOWN_MAKE_GOAL_GUARD_DEFER_ACTIVE := $(filter $(MAKE_UNKNOWN_GOAL_GUARD_DEFER_GOALS),$(MAKECMDGOALS))
ifneq ($(strip $(UNKNOWN_MAKE_GOALS)),)
ifeq ($(strip $(UNKNOWN_MAKE_GOAL_GUARD_DEFER_ACTIVE)),)
$(error Unknown make goal '$(firstword $(UNKNOWN_MAKE_GOALS))'. Run 'make help' for valid targets.)
endif
endif
endif

ifeq ($(USE_COMMON_HELP),1)
.PHONY: help
help:
	@tab=$$(printf '\t'); \
	known_goals="$(strip $(MAKE_KNOWN_GOALS))"; \
	awk -v known_goals="$$known_goals" 'BEGIN { FS = ":.*## "; section = "Targets"; count = 0; split(known_goals, known, /[[:space:]]+/); for (i in known) allowed[known[i]] = 1; } \
	function remember_section(name) { \
		if (!(name in seen_section)) { \
			seen_section[name] = ++count; \
		} \
	} \
	/^##@/ { \
		section = substr($$0, 5); \
		remember_section(section); \
		next; \
	} \
	/^[%A-Za-z0-9][%A-Za-z0-9_.-]*:.*## / { \
		target = $$1; \
		sub(/:.*/, "", target); \
		if (known_goals != "" && !(target in allowed)) { next; } \
		remember_section(section); \
		printf "%s\t%s\t%s\t%s\n", seen_section[section], section, $$1, $$2; \
	}' $(MAKEFILE_LIST) \
	| LC_ALL=C sort -t "$$tab" -k1,1n -k3,3 \
	| awk -F "$$tab" 'BEGIN { width = $(MAKE_HELP_WIDTH); current = "" } \
	{ \
		if ($$2 != current) { \
			if (current != "") { \
				printf "\n"; \
			} \
			current = $$2; \
			print current ":"; \
		} \
		printf "  %-" width "s %s\n", $$3, $$4; \
	}'
endif

.PHONY: check-platform-env-file
check-platform-env-file:
	@set -euo pipefail; \
	env_file="$(strip $(PLATFORM_ENV_FILE))"; \
	template_file="$(strip $(PLATFORM_ENV_TEMPLATE))"; \
	if [ -z "$$env_file" ]; then \
		echo "PLATFORM_ENV_FILE is not set" >&2; \
		exit 1; \
	fi; \
	if [ ! -f "$$env_file" ]; then \
		echo "Missing platform env file: $$env_file" >&2; \
		if [ -n "$$template_file" ] && [ -f "$$template_file" ]; then \
			echo "Copy $$template_file to $$env_file and fill in the required values." >&2; \
		else \
			echo "Create $$env_file before running this target." >&2; \
		fi; \
		exit 1; \
	fi

.PHONY: check-platform-env
check-platform-env: check-platform-env-file
	@set -euo pipefail; \
	required_vars="$(strip $(PLATFORM_REQUIRED_ENV_VARS))"; \
	env_file="$(strip $(PLATFORM_ENV_FILE))"; \
	template_file="$(strip $(PLATFORM_ENV_TEMPLATE))"; \
	if [ -z "$$required_vars" ]; then \
		exit 0; \
	fi; \
	missing=(); \
	for name in $$required_vars; do \
		value="$${!name-}"; \
		if [ -z "$$value" ]; then \
			missing+=("$$name"); \
		fi; \
	done; \
	if [ $${#missing[@]} -gt 0 ]; then \
		echo "Missing required platform secrets in $$env_file: $${missing[*]}" >&2; \
		if [ -n "$$template_file" ] && [ -f "$$template_file" ]; then \
			echo "Use $$template_file as the template." >&2; \
		fi; \
		exit 1; \
	fi

VARIANT_CONTRACT_ID ?= $(STACK_RUNTIME_SCOPE)
VARIANT_CONTRACT_PATH ?= kubernetes/$(VARIANT_CONTRACT_ID)
VARIANT_CONTRACT_REGISTRY_RUNTIME_HOST ?= $(if $(KIND_LOCAL_IMAGE_CACHE_HOST),$(KIND_LOCAL_IMAGE_CACHE_HOST),$(LOCAL_IMAGE_CACHE_HOST))
VARIANT_CONTRACT_REGISTRY_PUSH_HOST ?= $(if $(KIND_LOCAL_IMAGE_CACHE_PUSH_HOST),$(KIND_LOCAL_IMAGE_CACHE_PUSH_HOST),$(LOCAL_IMAGE_CACHE_PUSH_HOST))
VARIANT_CONTRACT_REGISTRY_SCHEME ?= $(if $(LOCAL_IMAGE_CACHE_SCHEME),$(LOCAL_IMAGE_CACHE_SCHEME),http)

.PHONY: variant-contract-print
variant-contract-print:
	@jq -n \
		--arg id "$(VARIANT_CONTRACT_ID)" \
		--arg path "$(VARIANT_CONTRACT_PATH)" \
		--arg state_file "$(abspath $(STATE_FILE))" \
		--arg state_lock_file "$(abspath $(STATE_LOCK_FILE))" \
		--arg kubeconfig_path "$(KUBECONFIG_PATH)" \
		--arg kubeconfig_context "$(KUBECONFIG_CONTEXT)" \
		--arg registry_runtime_host "$(VARIANT_CONTRACT_REGISTRY_RUNTIME_HOST)" \
		--arg registry_push_host "$(VARIANT_CONTRACT_REGISTRY_PUSH_HOST)" \
		--arg registry_scheme "$(VARIANT_CONTRACT_REGISTRY_SCHEME)" \
		'{id: $$id, path: $$path, state: {state_file: $$state_file, state_lock_file: $$state_lock_file}, cluster_access: {kubeconfig_path: $$kubeconfig_path, kubeconfig_context: $$kubeconfig_context}, registry: {runtime_host: $$registry_runtime_host, push_host: $$registry_push_host, scheme: $$registry_scheme}}'

.DEFAULT:
	@set -euo pipefail; \
	echo "Unknown make goal '$@'." >&2; \
	if [ -n "$(strip $(MAKE_SUGGEST_SCRIPT))" ] && [ -x "$(MAKE_SUGGEST_SCRIPT)" ] && [ -n "$(strip $(MAKE_KNOWN_GOALS))" ]; then \
		suggestion="$$( "$(MAKE_SUGGEST_SCRIPT)" --goal "$@" $(foreach goal,$(MAKE_KNOWN_GOALS),--candidate "$(goal)") --execute )"; \
		if [ -n "$$suggestion" ]; then \
			echo "$$suggestion" >&2; \
		fi; \
	fi; \
	echo "Run 'make help' for valid targets." >&2; \
	exit 2
