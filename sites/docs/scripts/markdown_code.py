"""Print the code, headings and prose of MDX pages as JSON, found by a CommonMark parser.

markdown-it-py does the parsing. MDX adds three things that CommonMark would
misread, and they are blanked first, line for line, so numbers still match the
file: import and export lines, {/* comments */}, and lines that hold only JSX
tags. What is between two tags is then parsed as the Markdown it is.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

from markdown_it import MarkdownIt
from markdown_it.token import Token

JSX_LINE = re.compile(r"^\s*(?:</?[A-Za-z][\w.]*(?:\s[^<>]*)?/?>\s*)+$")
COMMENT = re.compile(r"\{/\*(.*?)\*/\}", re.DOTALL)
DIRECTIVE = re.compile(r"^\s*docs-check:\s*(\w+)=(\S+)\s*$")
FENCE = re.compile(r"^[ \t>]*(?:[-*+]|\d+[.)])?[ \t]*(`{3,}|~{3,})")
HTML_CODE = re.compile(r"<(code|pre)\b[^>]*>(.*?)</\1>", re.DOTALL)


def blank(text: str) -> str:
    return re.sub(r"[^\n]", "", text)


def without_mdx(text: str) -> tuple[str, dict[str, str]]:
    """The page as CommonMark, and its docs-check directives."""
    directives: dict[str, str] = {}

    def comment(match: re.Match[str]) -> str:
        directive = DIRECTIVE.match(match.group(1))
        if directive:
            directives[directive.group(1)] = directive.group(2)
        return blank(match.group(0))

    text = COMMENT.sub(comment, text)
    text = re.sub(r"\A---\n.*?\n---\n", lambda match: blank(match.group(0)), text, count=1, flags=re.DOTALL)
    lines, closing = [], ""
    for line in text.split("\n"):
        # A tag in a code block is text of that block.
        fence = FENCE.match(line)
        if closing:
            closing = (
                "" if fence and fence.group(1).startswith(closing) and line.strip(" \t>") == fence.group(1) else closing
            )
        elif fence:
            closing = fence.group(1)
        elif JSX_LINE.match(line) and "<code" not in line and "<pre" not in line:
            # The tag goes; an attribute's text stays, for the link checks.
            line = " ".join(re.findall(r'\bhref="[^"]*"', line))
        elif re.match(r"(import|export)\s.*(['\"];?|[({;])$", line):
            line = ""
        lines.append(line)
    return "\n".join(lines), directives


def inline_code(token: Token, first_line: int) -> list[dict[str, object]]:
    found, line = [], first_line
    for child in token.children or []:
        if child.type == "code_inline":
            found.append({"line": line, "text": child.content})
        elif child.type in ("softbreak", "hardbreak"):
            line += 1
    return found


def html_code(content: str, first_line: int) -> list[dict[str, object]]:
    return [
        {
            "line": first_line + content[: match.start(2)].count("\n"),
            "text": re.sub(r"<[^>]+>|\{`|`\}", "", match.group(2)),
        }
        for match in HTML_CODE.finditer(content)
    ]


def read_page(path: str) -> dict[str, object]:
    text, directives = without_mdx(Path(path).read_text(encoding="utf-8"))
    blocks: list[dict[str, object]] = []
    codes: list[dict[str, object]] = []
    headings: list[dict[str, object]] = []
    prose = dict(enumerate(text.split("\n"), 1))
    previous = None
    for token in MarkdownIt("commonmark").enable("table").parse(text):
        start, end = token.map or (0, 0)
        if token.type in ("fence", "code_block"):
            fenced = token.type == "fence"
            language = token.info.split()[0].lower() if token.info.strip() else ""
            blocks.append({"language": language, "line": start + (2 if fenced else 1), "text": token.content})
            for line in range(start + 1, end + 1):
                prose.pop(line, None)
        elif token.type == "html_block":
            codes += html_code(token.content, start + 1)
        elif token.type == "inline":
            codes += inline_code(token, start + 1) + html_code(token.content, start + 1)
            if previous and previous.type == "heading_open":
                headings.append({"line": start + 1, "level": int(previous.tag[1:]), "text": token.content})
        previous = token
    return {
        "directives": directives,
        "blocks": blocks,
        "codes": codes,
        "headings": headings,
        "prose": [{"line": line, "text": words} for line, words in sorted(prose.items()) if words.strip()],
    }


if __name__ == "__main__":
    json.dump({path: read_page(path) for path in sys.argv[1:]}, sys.stdout)
