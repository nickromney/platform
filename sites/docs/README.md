# Platform Docs

Local Nextra documentation site for this repository.

## Run Locally

```bash
bun install
bun run dev
```

Then open <http://localhost:3000>.

## Production-Local Search

Nextra's local search index is built during the production build. You do not
need a global `next` binary; use the project scripts so Bun resolves
`node_modules/.bin/next` for you.

```bash
bun install
bun run build
bun run serve
```

Or run the build and production server in one command:

```bash
bun run local
```

Then open <http://localhost:3000>. The Next.js production server command is
`next start`; there is no `next run` command.

## Validation

```bash
bun run test:docs
bun run lint:content
bun run typecheck
bun run build
```

`bun run check:refs` is part of `test:docs`. It reads every page and fails when a
page names a repo path, Make target, or internal link that does not exist, or a
minimal version pin that no longer matches `minimal/`.

It reads the forms the pages use: fenced and indented blocks, inline code, `<code>`
and `<pre>`, and shell text with quotes, subshells, `bash -c`, `eval`, and `find
-exec`. No page uses the forms below, and it does not read them. Write a command
another way, or teach the check first:

- commands in the body of a here-document
- `make -C "${REPO_ROOT}/..."`, and flags of a script called as `"${REPO_ROOT}/..."`
  (the path itself is checked)
- commands behind `mise exec --`, `op run --`, `docker exec`, or `noglob`, and
  `npm --prefix DIR run`
- scripts in a YAML `run:` line or a component's attribute (`make -C DIR TARGET` is
  found anywhere)
- PowerShell
- the value of `APP=`

It can also report something correct: `bun run --cwd DIR`, a date written
`2026.12.27`, a Kubernetes name such as `pods/web-0`, a version of the reader's own
Docker or macOS, or a comment that names a removed target. Reword the line.

## Visual Assets

D2 source lives under `diagrams/d2/`. Rendered SVGs live under
`public/diagrams/` and are generated from the source files.

```bash
mise x d2@0.7.1 -- bun run media:d2
mise x d2@0.7.1 -- bun run check:d2
```

The scripts refuse any other D2 version, because a different release changes the
layout of every diagram.

Do not commit generated video outputs or one-off screenshots. Add animation
only when it explains something that static D2 diagrams cannot.

The site is intentionally local for now. Cloudflare publication can be added
later once the docs shape settles.
