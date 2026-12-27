#!/usr/bin/env bats

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
}

# compare_tables CONTRACTS README: compares the variable tables in two pages with
# the usage text and the code of the scripts they name.
compare_tables() {
  run uv run --locked --project "${REPO_ROOT}" python - "${REPO_ROOT}" "$1" "$2" <<'PY'
import re
import subprocess
import sys
from pathlib import Path

repo, contracts, readme = map(Path, sys.argv[1:])
problems = []


def table(page, header):
    """The cells of each row of the table that starts with HEADER."""
    lines = page.read_text().split("\n")
    rows = []
    for line in lines[lines.index(header) + 2 :]:
        if not line.startswith("|"):
            break
        rows.append([cell.strip() for cell in line.strip("|").split("|")])
    return rows


def scripts():
    listed = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "*.sh"], cwd=repo, capture_output=True, text=True, check=True)
    return {Path(name).name: repo / name for name in listed.stdout.split()}


by_name = scripts()


def code_of(path):
    """A script and the files it sources from its own directory, without comments."""
    text = path.read_text()
    for name in re.findall(r"^source .*?([\w-]+\.sh)\"?$", text, re.M):
        if name in by_name and name != path.name:
            text += by_name[name].read_text()
    return re.sub(r"^\s*#.*$", "", text, flags=re.M)


def in_usage(path):
    usage = re.search(r"^Environment:\n(.*?)\n(?:\n|EOF)", path.read_text(), re.M | re.S)
    return set(re.findall(r"^  ([A-Z][A-Z_]+[A-Z])(?:=\S+)?(?: |$)", usage.group(1), re.M)) if usage else set()


documented = {}
defaults = {}
for name, default, read_by, _ in table(contracts, "| Variable | Default | Read by | Meaning |"):
    name = name.strip("`")
    defaults[name] = default
    for script in re.findall(r"`([^`]+)`", read_by):
        if script not in by_name:
            problems.append(f"there is no script {script}")
            continue
        documented.setdefault(script, set()).add(name)
        code = code_of(by_name[script])
        found = set(re.findall(rf"\$\{{{name}:?-([^}}]*)\}}", code))
        if not re.search(rf"\$\{{?{name}\b", code):
            problems.append(f"{script} does not read {name}")
        elif default == "none" and any(re.fullmatch(r"[\w./:-]+", value) for value in found):
            problems.append(f"{script} has a default for {name}: {sorted(found)}")
        elif default != "none" and found != {default.strip("`")}:
            problems.append(f"the default of {name} in {script} is {sorted(found)}, not {default}")

for script, names in documented.items():
    for name in sorted(in_usage(by_name[script]) ^ names):
        problems.append(f"{script}: only one of its usage text and the table has {name}")

for name, default, _ in table(readme, "| Variable | Default | Meaning |"):
    if defaults.get(name.strip("`")) != default:
        problems.append(f"the two pages differ on {name}")

print("\n".join(problems) or f"{len(defaults)} variables match")
sys.exit(bool(problems))
PY
}

@test "the variable tables in the docs match what the scripts read" {
  compare_tables "${REPO_ROOT}/sites/docs/content/reference/contracts.mdx" "${REPO_ROOT}/kubernetes/kind/README.md"
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
}

@test "a variable table that is wrong is reported" {
  local contracts="${BATS_TEST_TMPDIR}/contracts.mdx" readme="${BATS_TEST_TMPDIR}/README.md"
  sed -e 's/| `600` |/| `180` |/' \
    -e '/^| `PRELOAD_ALLOW_MISSING`/d' \
    -e 's/^| `KUBECONFIG_CONTEXT`/| `KUBECONFIG_CONTEXTS`/' \
    "${REPO_ROOT}/sites/docs/content/reference/contracts.mdx" >"${contracts}"
  cp "${REPO_ROOT}/kubernetes/kind/README.md" "${readme}"

  compare_tables "${contracts}" "${readme}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"the default of PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS in preload-images.sh is ['600'], not"* ]]
  [[ "${output}" == *"preload-images.sh: only one of its usage text and the table has PRELOAD_ALLOW_MISSING"* ]]
  [[ "${output}" == *"sync-gitea.sh does not read KUBECONFIG_CONTEXTS"* ]]
  [[ "${output}" == *"the two pages differ on \`PRELOAD_DOCKER_PULL_TIMEOUT_SECONDS\`"* ]]
}

@test "every other variable table in the docs has a check of its own" {
  local page name values makefile="${REPO_ROOT}/kubernetes/lima/Makefile" checked=0
  # content/reference/minimal.mdx lists versions, which check-repo-references.mjs compares.
  while IFS= read -r page; do
    case "${page}" in
      kubernetes/kind/README.md|sites/docs/content/reference/contracts.mdx) ;;
      sites/docs/content/reference/minimal.mdx|sites/docs/content/tutorials/lima-walkthrough.mdx) ;;
      *) echo "nothing checks the variable table in ${page}"; return 1 ;;
    esac
  done < <(git -C "${REPO_ROOT}" grep -lE '^\| *(Variable|Environment variable|Setting) *\|' -- '*.md' '*.mdx')

  # The helper modes, with the values the Lima Makefile accepts.
  while IFS='|' read -r _ name values _; do
    name="$(tr -d '` ' <<<"${name}")"
    grep -Eq "^${name} \\?= " "${makefile}" || { echo "the Lima Makefile has no ${name}"; return 1; }
    grep -Fq "\$(filter \$(${name}),\$(VALID_HELPER_MODES))" "${makefile}" || { echo "${name} is not a helper mode"; return 1; }
    [ "$(tr -d '`,' <<<"${values}" | xargs)" = "$(sed -nE 's/^VALID_HELPER_MODES *:?= *//p' "${makefile}" | xargs)" ] || { echo "${name}: ${values}"; return 1; }
    checked=$((checked + 1))
  done < <(sed -n '/^| Variable | Values | Meaning |$/,/^$/p' "${REPO_ROOT}/sites/docs/content/tutorials/lima-walkthrough.mdx" | grep '^| `')
  [ "${checked}" -eq 3 ]
}

@test "the changelog has an unreleased section" {
  grep -Fxq '## [Unreleased]' "${REPO_ROOT}/CHANGELOG.md"
}
