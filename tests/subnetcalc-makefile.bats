#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

@test "subnetcalc make help exposes the Go-only workflows" {
  run make -C "${REPO_ROOT}/apps/subnetcalc" help

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"app-test"* ]]
  [[ "${output}" == *"app-run-backend"* ]]
  [[ "${output}" == *"app-run-frontend"* ]]
  [[ "${output}" == *"compose-smoke"* ]]
  [[ "${output}" != *"frontend-react"* ]]
  [[ "${output}" != *"api-fastapi"* ]]
  [[ "${output}" != *"bruno"* ]]
}

@test "subnetcalc update is a no-op for the Go-only wrapper" {
  # --no-print-directory because the absence assertions below are substring
  # matches and `make -C` prints "Entering directory '<abspath>'". The path is
  # the operator's, so the test was asserting something about their home
  # directory: "bun" is a substring of "ubuntu", so this failed for any user
  # named ubuntu -- which is exactly what a CI-like Linux VM gives you.
  #
  # Same shape as the apps/ps case in app-layout-consistency.bats, and the
  # fourth instance of section 1's Entering-directory bug.
  run make -n --no-print-directory -C "${REPO_ROOT}/apps/subnetcalc" update

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Go-only app; no package-manager locks to update"* ]]
  [[ "${output}" != *"bun"* ]]
  [[ "${output}" != *"uv lock"* ]]
}

@test "subnetcalc direct compose stack uses only the Go runtime services" {
  run make -n -C "${REPO_ROOT}/apps/subnetcalc" up-direct

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"make --no-print-directory -C app build-linux"* ]]
  [[ "${output}" == *"up -d --build subnetcalc-backend subnetcalc-frontend"* ]]

  run bash -lc "cd '${REPO_ROOT}' && \
    grep -qE '^  subnetcalc-backend:$' apps/subnetcalc/compose.yml && \
    grep -qE '^  subnetcalc-frontend:$' apps/subnetcalc/compose.yml && \
    ! grep -qE '^  (api-fastapi|frontend-react|frontend-typescript-vite|frontend-python-flask|frontend-html-static|easyauth-router)' apps/subnetcalc/compose.yml"

  [ "${status}" -eq 0 ]
}

@test "subnetcalc wrapper defaults the platform env file when run from its own folder" {
  run make -pRrq -C "${REPO_ROOT}/apps/subnetcalc" -f Makefile -f /dev/stdin __platform_noop <<'MAKE'
.PHONY: __platform_noop
__platform_noop:
MAKE

  [ "${status}" -le 1 ]
  [[ "${output}" == *'PLATFORM_ENV_FILE = $(REPO_ROOT)/.env'* ]]

  run make -n -C "${REPO_ROOT}/apps/subnetcalc" up-direct

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"env_file=\"${REPO_ROOT}/.env\""* ]]
  [[ "${output}" != *'env_file=""'* ]]
}

@test "subnetcalc compose teardown covers the sign-in profile and the services in none" {
  run make -n -C "${REPO_ROOT}/apps/subnetcalc" down

  [ "${status}" -eq 0 ]
  # A profile adds its services to those without one; naming it narrows nothing.
  [[ "${output}" == *"--profile sso down --remove-orphans"* ]]
}
