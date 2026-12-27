"""Find every command in the repo that installs a package or downloads a release.

A command passes when nothing published in the last seven days can come in
through it: its package root or its own flags set the age limit, or it names an
exact version whose checksum is verified. Files are discovered, not listed, so a
new script, Dockerfile or Makefile is covered from its first commit.

Packages from apt and apk are out of scope: a distribution release has no
per-package age to test.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

# Prose, test fixtures and generated files run nothing.
SKIPPED_FILES = re.compile(
    r"\.(md|mdx|html|svg|d2|png|ico|lock|sum|tsv|bats|css|json5)$"
    r"|(^|/)(package-lock|npm-shrinkwrap)\.json$"
    r"|^(docs|tests/artifacts|terraform/kubernetes/apps/vendor)/"
    r"|^tests/install_commands\.py$"
)

TOOLS = ("npm", "npx", "pnpm", "yarn", "corepack", "bun", "bunx", "uv", "uvx", "pip", "pip3", "pipx")
TOOLS += ("go", "cargo", "gem", "brew", "curl", "wget", "deno")

# file, the text of the command, and why it may stay as it is. An entry that
# matches nothing is reported, so none can outlive its reason.
EXCEPTIONS: tuple[tuple[str, str, str], ...] = (
    # A permission pattern for an editor, not a command.
    (".claude/settings.local.json", '"Bash(go get *)"', "permission pattern"),
    # Homebrew has no age option. The hint is printed for a person who already
    # uses it; nothing in the repo runs it.
    ("scripts/install-tool-hints.sh", "brew install %s", "printed hint"),
    # The version is the pin in toolchain-versions.sh.
    ("scripts/install-tool-hints.sh", 'mise use %s@%s\\n\' "${mise_name}" "${pinned}"', "printed hint"),
    # The checksum command is chosen for the system.
    ("scripts/install-tool-hints.sh", "curl -fsSLO %s && echo", "printed hint"),
    ("scripts/install-tool-hints.sh", '("brew upgrade")', "help text"),
    # A log line; the command itself, on the next lines, runs in a package
    # directory that sets the limit.
    ("kubernetes/scripts/ensure-playwright-browsers.sh", "INFO running bun x", "log line"),
    # Describes what the launch step does; the step is in the same file.
    ("skills/verify-platform/scripts/control.sh", "vk_plan_line", "plan text"),
)

START = r"(?<![\w./@-])(?<!--required )(?<!command -v )"
INSTALL = re.compile(
    START + r"(?:(?P<uv>uv (?:tool (?:install|run|upgrade)|pip install|sync|add|run|lock)|uvx)"
    r"|(?P<npm>npm (?:ci|i|install|add|update|exec|x|create|init)|npx(?= (?!--(?:optional|recommended|required) )[\w@-]))"
    r"|(?P<bun>bun (?:install|i|add|update|x|create)|bunx)"
    r"|(?P<never>(?:pnpm|yarn) (?:i|install|add|dlx|exec|create|up)|corepack (?:enable|install|use|prepare)|pip3? install|(?:python[0-9.]* -m )pip install|pipx (?:install|run)|brew (?:install|upgrade|bundle))"
    r"|(?P<pinned>go (?:install|get|run)|cargo (?:install|binstall)|gem install)"
    r"|(?P<mise>mise (?:use|install|x|exec))"
    r"|(?P<deno>deno (?:install|run|x)))(?![\w-])"
)
DOWNLOAD = re.compile(START + r"(?P<tool>curl|wget)(?![\w-])(?P<rest>.*)|^\s*ADD\s+(?P<add>https?://.*)")

# Saved to a file that is kept, as opposed to /dev/null or standard output.
SAVED = re.compile(
    r"\s(?:-[a-zA-Z]*[oO]|--output(?:-dir)?|--remote-name(?:-all)?)(?=[ =\"'$])(?![ =]*(?:/dev/null|-(?:\s|$)))|\s-O(?=\s|$)(?!\s+(?:/dev/null|-(?:\s|$)))"
)
# The same, by redirecting to a named file.
REDIRECTED = re.compile(r"https?://.*\s>{1,2}\s*(?!/dev/|&|\()[\w./\"$]")
# A call to a service of this platform that reads back the HTTP status.
STATUS_ONLY = re.compile(r"\s-w\s*[\"']%\{http_code\}")


class Finding(NamedTuple):
    path: str
    line: int
    command: str
    reason: str


def logical_lines(text: str) -> list[tuple[int, str]]:
    """Commands with their continuation lines joined and comment lines dropped."""
    lines: list[tuple[int, str]] = []
    start, held = 0, ""
    for number, raw in enumerate(text.splitlines(), 1):
        if re.match(r"\s*(#|//|\*)", raw):
            continue
        start = start if held else number
        held += raw
        if raw.endswith("\\"):
            held = held[:-1] + " "
            continue
        lines.append((start, held))
        held = ""
    return lines + ([(start, held)] if held else [])


def path_variables(text: str) -> dict[str, str]:
    """Variables this file sets to a path under the repo root, as that path."""
    set_here = re.findall(
        r"^\s*(?:readonly |local |export )?(\w+)=\"?(?:\$\{\w+:-)?\$\{REPO_ROOT\}/([\w./-]+)\}?\"?$", text, re.MULTILINE
    )
    return {name: path for name, path in set_here if sum(other == name for other, _ in set_here) == 1}


def plain_words(line: str, variables: dict[str, str]) -> str:
    """The line as words: argument lists lose their quotes, $(BUN) becomes bun."""

    def tool_name(match: re.Match[str]) -> str:
        name = re.sub(r"_(bin|cmd|command|exe)$", "", match.group(1).lower())
        return name if name in TOOLS else match.group(0)

    line = re.sub(r"^\s*[@+-]+", " ", line)  # a Makefile recipe's prefix
    for name, value in variables.items():
        line = line.replace("${" + name + "}", value)
    line = re.sub(r"\$[({]([A-Za-z_]+)(?::-[^}]*)?[)}]", tool_name, line)
    line = re.sub(r"\$([A-Za-z_]+)\b", tool_name, line)
    return re.sub(r"[\"'\[\], \t]+", " ", line)


def package_root(repo: Path, path: str, words: str, before: int, option: str) -> Path:
    """The directory a package manager would take its settings from."""
    explicit = re.search(option + r"[ =]([^ ;&|)]+)", words)
    moved = re.findall(r"\bcd ([^ ;&|)]+)", words[:before])
    named = explicit.group(1) if explicit else (moved[-1] if moved else "")
    # The repo root and the usual names for it.
    named = re.sub(r"^\$\{?\(?(REPO_ROOT|ROOT_DIR|HOOKS_REPO_ROOT|CURDIR)\)?\}?/?", "", named)
    for base in (repo, (repo / path).parent):
        if named and "$" not in named and (base / named).is_dir():
            return base / named
    return repo if explicit else (repo / path).parent


def settings_say(root: Path, repo: Path, name: str, wanted: str) -> bool:
    """Whether the nearest settings file at or above root has the age limit."""
    for directory in (root, *root.parents):
        settings = directory / name
        if settings.is_file():
            return re.search(wanted, settings.read_text(encoding="utf-8"), re.MULTILINE) is not None
        if directory == repo:
            return False
    return False


def uv_problem(repo: Path, path: str, words: str, match: re.Match[str]) -> str:
    if re.search(r"--exclude-newer[ =]7 days", words):
        return ""
    if re.match(r"uv (sync|add|run|lock)", match.group(0)):
        root = package_root(repo, path, words, match.start(), "--project")
        if settings_say(root, repo, "pyproject.toml", r'^exclude-newer = "7 days"$'):
            return ""
    return 'uv needs --exclude-newer "7 days", or a pyproject.toml that sets it'


def npm_problem(repo: Path, path: str, words: str, match: re.Match[str]) -> str:
    if re.search(r"--min-release-age[ =]7\b", words):
        return ""
    # A global install does not read the .npmrc of any package.
    if not re.search(r" (--global|-g)\b", words):
        root = package_root(repo, path, words, match.start(), "--prefix")
        if settings_say(root, repo, ".npmrc", r"^min-release-age=7$"):
            return ""
    return "npm needs --min-release-age=7, or a package .npmrc that sets it"


def bun_problem(repo: Path, path: str, words: str, match: re.Match[str]) -> str:
    limit = r"^minimumReleaseAge = 604800$"
    if settings_say(package_root(repo, path, words, match.start(), "--cwd"), repo, "bunfig.toml", limit):
        return ""
    # Outside a package, bun reads the .bunfig.toml of its home directory.
    home = re.search(r"\bHOME= ?\$\{(\w+)\}", words[: match.start()])
    if home:
        writes = r"minimumReleaseAge = 604800\\n' >\"\$\{" + home.group(1) + r"\}/\.bunfig\.toml\""
        if re.search(writes, (repo / path).read_text(encoding="utf-8")):
            return ""
    return "bun needs a bunfig.toml with minimumReleaseAge = 604800"


def pinned_problem(repo: Path, path: str, words: str, match: re.Match[str]) -> str:
    rest = words[match.end() :]
    if match.group(0) == "go run" and "@" not in rest.split(";")[0].split("&&")[0]:
        return ""  # code of this repo
    if match.group(0).startswith("go ") and re.match(r"( -[\w=./]+)* [\w./-]+@v\d+\.\d+\.\d+\b", rest):
        return ""  # Go checks every module version against its checksum database
    return "needs an exact version and a verified checksum"


def mise_problem(repo: Path, path: str, words: str, match: re.Match[str]) -> str:
    if re.search(r"--minimum-release-age[ =]7d\b", words):
        return ""
    # A pin in this repo moved only after the cooldown. "mise install" on its own
    # reads the pins in mise.toml.
    versions = re.findall(r" [\w:/.%$(){}-]+@(\S+)", words[match.end() :])
    if (versions or match.group(0) != "mise use") and all(
        re.match(r"v?\d|\$\{\w+_VERSION\}", version) for version in versions
    ):
        return ""
    return "mise needs an exact version or --minimum-release-age 7d"


def install_problem(repo: Path, path: str, words: str, match: re.Match[str]) -> str:
    checks = {"uv": uv_problem, "npm": npm_problem, "bun": bun_problem, "mise": mise_problem, "pinned": pinned_problem}
    kind = match.lastgroup or ""
    if kind in checks:
        return checks[kind](repo, path, words, match)
    if kind == "deno" and not re.search(r"\b(npm|jsr):|https?://", words[match.end() :]):
        return ""
    return f"{match.group(0)} has no age limit this repo can set"


def download_problem(line: str, following: str) -> str:
    """A file taken from the network, or piped to a shell, needs a checksum."""
    match = DOWNLOAD.search(line)
    if not match:
        return ""
    rest = match.group("add") or match.group("rest")
    saved = (
        SAVED.search(rest)
        or REDIRECTED.search(rest)
        or (match.group("tool") == "wget" and not re.search(r"\s-\w*O", rest) and "https://" in rest)
    )
    kept = saved and not (STATUS_ONLY.search(rest) and "https://" not in rest)
    run = re.search(r"\|\s*(?:sudo\s+(?:-\w+\s+)*)?(?:ba|z|da)?sh\b|\|\s*(?:sudo\s+)?tar\b", rest) or re.search(
        r"\b(?:ba|z|da)?sh\b[^|;]*[<$]\(\s*(?:curl|wget)\b", line
    )
    if not (kept or run or match.group("add")):
        return ""
    if re.search(r"sha256|shasum -a 256|--checksum=", rest + following, re.IGNORECASE):
        return ""
    return "a download needs its checksum verified before use"


def file_findings(repo: Path, path: str) -> list[Finding]:
    try:
        text = (repo / path).read_text(encoding="utf-8")
    except (UnicodeDecodeError, FileNotFoundError, IsADirectoryError):
        return []
    found: list[Finding] = []
    lines = logical_lines(text)
    variables = path_variables(text)
    for index, (number, line) in enumerate(lines):
        words = plain_words(line, variables)
        reasons = {install_problem(repo, path, words, match) for match in INSTALL.finditer(words)}
        # The checksum has to be tested in the lines right after the download.
        reasons.add(download_problem(line, "\n".join(text for _, text in lines[index + 1 : index + 12])))
        found.extend(Finding(path, number, line.strip(), reason) for reason in sorted(reasons - {""}))
    return found


def discovered_files(repo: Path) -> list[str]:
    listed = subprocess.run(
        ["git", "-C", str(repo), "ls-files", "--cached", "--others", "--exclude-standard"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.splitlines()
    return [path for path in listed if not SKIPPED_FILES.search(path)]


def findings(repo: Path, paths: list[str]) -> list[str]:
    problems: list[str] = []
    used: set[tuple[str, str, str]] = set()
    for path in paths:
        for finding in file_findings(repo, path):
            allowed = [entry for entry in EXCEPTIONS if entry[0] == path and entry[1] in finding.command]
            used.update(allowed)
            if not allowed:
                problems.append(f"{path}:{finding.line}: {finding.reason}: {finding.command[:160]}")
    problems += [
        f"exception matches nothing: {path}: {text}" for path, text, _ in EXCEPTIONS if (path, text, _) not in used
    ]
    return problems


def main(arguments: list[str]) -> int:
    repo = Path(arguments[0])
    problems = findings(repo, arguments[1:] or discovered_files(repo))
    print("\n".join(problems))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
