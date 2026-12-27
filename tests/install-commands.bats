#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

# check_installs REPO [FILE...]: every tracked or new file when none is named.
check_installs() {
  uv run --locked --project "${REPO_ROOT}" python "${REPO_ROOT}/tests/install_commands.py" "$@"
}

# fixture_problems FILE: what the check says about FILE, holding standard input,
# in a repo where only good/ has cooldown settings.
fixture_problems() {
  local repo="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${repo}/good" "${repo}/bare" "${repo}/$(dirname "$1")"
  printf 'min-release-age=7\n' >"${repo}/good/.npmrc"
  printf '[install]\nminimumReleaseAge = 604800\n' >"${repo}/good/bunfig.toml"
  printf '[tool.uv]\nexclude-newer = "7 days"\n' >"${repo}/good/pyproject.toml"
  cat >"${repo}/$1"
  check_installs "${repo}" "$1" | grep -v '^exception matches nothing' || true
}

@test "nothing in the repo installs a release younger than the cooldown, or unchecked" {
  run check_installs "${REPO_ROOT}"
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
}

@test "the install check covers a script the moment it is added" {
  local repo="${BATS_TEST_TMPDIR}/new"
  git init -q "${repo}"
  printf 'npm install --global left-pad@1.3.0\n' >"${repo}/anything"
  run check_installs "${repo}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"anything:1: npm needs --min-release-age=7"* ]]
}

@test "the install check reports every installer with no age limit or checksum" {
  local file line
  while IFS='|' read -r file line; do
    [ -n "$(printf '%b\n' "${line}" | fixture_problems "${file}")" ] || { echo "missed: ${file}: ${line}"; return 1; }
  done <<'CASES'
bare/run.sh|npm ci
bare/run.sh|cd bare && npm install
good/run.sh|npm install --global tool@1.2.3
good/run.sh|npm install -g tool@1.2.3
bare/run.sh|npx tool@1.2.3
bare/Dockerfile|RUN ["npm", "ci"]
bare/Dockerfile|RUN bun install --frozen-lockfile
bare/run.sh|HOME=/x bun x playwright@1.66.1 install-deps
bare/run.sh|"${BUN_BIN:-bun}" install
bare/Makefile|\t@$(NPM) ci
bare/Makefile|\t@cd bare && $(BUN) install
bare/run.sh|UV_TOOL_DIR=/x \\\\\n  uv tool install yamllint==1
bare/run.sh|uv sync --locked
bare/run.sh|uvx ruff@0.1.0 check
bare/run.sh|pip install yamllint==1
bare/run.sh|python3 -m pip install yamllint==1
bare/run.sh|pipx run yamllint==1
bare/run.sh|corepack enable
bare/run.sh|pnpm install --frozen-lockfile
bare/run.sh|yarn install
bare/run.sh|go install example.com/tool@latest
bare/run.sh|go run example.com/tool@main
bare/run.sh|cargo install tool --version 1.2.3
bare/run.sh|gem install tool -v 1.2.3
bare/run.sh|brew install tool
bare/run.sh|mise use tool@latest
bare/run.sh|mise use tool
bare/run.sh|deno run npm:tool
bare/run.sh|curl -fsSL https://example.com/tool -o tool
bare/run.sh|curl -fsSLO https://example.com/tool
bare/run.sh|curl -fsSLo tool "${URL}"
bare/run.sh|curl -w "%{http_code}" -o tool https://example.com/tool
bare/run.sh|wget https://example.com/tool -O tool
bare/run.sh|wget https://example.com/tool
bare/run.sh|curl -fsSL https://example.com/install | sudo -E bash
bare/run.sh|curl -fsSL https://example.com/t.tgz | tar -xz
bare/run.sh|bash -c "$(curl -fsSL https://example.com/install)"
bare/run.sh|bash <(curl -fsSL https://example.com/install)
bare/run.sh|curl -fsSL https://example.com/tool >tool
bare/Dockerfile|ADD https://example.com/tool /usr/local/bin/tool
.github/workflows/x.yml|      - run: npm ci --prefix bare
.devcontainer/devcontainer.json|  "postCreateCommand": "npm install -g tool@1.2.3"
CASES
}

@test "the install check accepts an age limit, a checksum and calls that keep nothing" {
  local file line problems
  while IFS='|' read -r file line; do
    problems="$(printf '%b\n' "${line}" | fixture_problems "${file}")"
    [ -z "${problems}" ] || { echo "${problems}"; return 1; }
  done <<'CASES'
good/run.sh|npm ci
bare/run.sh|cd good && npm ci
bare/run.sh|npm ci --ignore-scripts --prefix good
bare/run.sh|npm install --global --min-release-age=7 tool@1.2.3
good/run.sh|bun install --frozen-lockfile
bare/run.sh|DIR="${REPO_ROOT}/good"\n(cd "${DIR}" && bun install)
bare/run.sh|uv tool install \\\\\n  --exclude-newer "7 days" yamllint==1
good/run.sh|uv sync --locked
bare/run.sh|go run ./cmd/tool
bare/run.sh|go install example.com/tool@v1.2.3
bare/run.sh|mise use --minimum-release-age 7d tool@latest
bare/run.sh|mise use tool@1.2.3
bare/run.sh|# npm ci
bare/run.sh|command -v pnpm
bare/run.sh|curl -fsS "${URL}/healthz" >/dev/null 2>&1
bare/run.sh|curl -sS -o /dev/null -w '%{http_code}' https://localhost/
bare/run.sh|curl -fsSL https://example.com/tool -o tool\necho "${SHA256}  tool" | sha256sum -c -
CASES
}

@test "an exception that no longer matches anything is reported" {
  local repo="${BATS_TEST_TMPDIR}/empty"
  git init -q "${repo}"
  run check_installs "${repo}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"exception matches nothing: scripts/install-tool-hints.sh"* ]]
}
