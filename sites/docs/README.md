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
