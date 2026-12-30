##@ Run
.PHONY: down
# APP_COMPOSE_DOWN_ARGS names every profile and overlay that an up target uses.
down: app-common-compose-prereqs ## Stop the compose stack
	@$(APP_COMPOSE_ENV) $(COMPOSE_CMD) $(APP_COMPOSE_DOWN_ARGS) down
