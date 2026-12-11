# ADR 0011: Run the full gate locally, verified by a receipt, and take CI off pull requests

- Status: Accepted
- Recorded: 2026-08-19

## Context

The full gate is `make lint && make test-ci`: about 90 seconds of lint plus
~12 minutes of 156 Bats files. Where it runs has been decided twice before, and
both decisions were right for their moment and wrong later.

**It cannot live in `pre-push`.** git opens the SSH connection to the remote
*before* running the hook, so a twelve-minute hook outlives it: the gate passes
and the push then dies with "Connection to github.com closed by remote host". A
gate that prevents the operation it guards is not a gate. That is why pre-push
ran only `make lint` plus an 8-file host-portable subset.

**"CI will catch it" stopped being an acceptable answer.** With an 8-file local
subset against 156 in CI, a clean push carried almost no evidence. PR #206
pushed green locally and went red on GitHub with four failures — three of them
tests asserting on files a refactor had emptied, exactly the cross-cutting
breakage a subset cannot see.

The obvious response is to lean harder on GitHub. That got worse, not better:
the same job spent over six minutes inside `apt-get update` when the Azure
mirror stalled and the run fell back to `archive.ubuntu.com`, and every push to
an open PR queued another full remote run. The feedback loop had moved somewhere
we do not control and cannot make faster.

There is also a prior lesson not to undo. CI was once `workflow_dispatch`-only,
and failing tests survived on `main` unnoticed
(`docs/plans/omarchy-portability-followups.md`). Whatever changes, `main` must
stay watched.

## Decision

Run the full gate locally, and prove it ran with a receipt.

- `make test-ci`, on success, stamps `.run/ci-receipt.json` with a fingerprint
  of the exact working tree it verified.
- `pre-push` runs `make lint` (~90 seconds, well inside the SSH budget) and then
  *verifies* that receipt against the tree being pushed. Match: passes in
  milliseconds. Stale or missing: refuses, and names the command to run.
- `PLATFORM_LOCAL_CI_FULL=1` still runs the whole suite inside the push, for
  anyone who wants it and accepts the timeout risk.

Note: `ci.yml` and `version-audit.yml` have been removed. Their checks run
locally: Bash 3.2 via `make lint-bash32` (part of `make lint`) and the version
guards via `make check-version`.

The fingerprint is a **git tree hash of the working tree's content**, built by
staging into a throwaway index (`GIT_INDEX_FILE`) so the real index is untouched.
Two requirements pull against each other and only a content hash satisfies both:

- It must be sensitive to uncommitted and untracked-but-not-ignored edits, or a
  receipt keeps passing while work piles up underneath it — the precise way
  "I ran the tests" becomes untrue.
- It must be **invariant across `git commit`**. The normal sequence is run the
  gate, commit, push. Committing changes `HEAD` and empties `git diff HEAD`
  while changing no file at all, so a fingerprint built from either would
  invalidate itself at the commit and demand a second twelve-minute run for a
  tree the gate had already verified. The first draft of this had that bug.

The receipt file is excluded from its own fingerprint explicitly, so the design
does not silently depend on `.run/` staying in `.gitignore`.

A receipt is valid because the tree still matches, **not** because it is recent.
There is no expiry: an hour-old receipt on an unchanged tree is exactly as good
as a fresh one, and a receipt from thirty seconds ago is worthless if a file
changed after it.

### Environments

A macOS host gate cannot see Linux-only breakage — Bash 3.2 vs 5, BSD vs GNU
`sed`/`awk`/`grep`, case-insensitive filesystems — and with CI off pull requests
nothing else looks before merge. So a receipt records *which environments*
passed for that tree, not merely that something did.

`make test-ci` records `host`. `make test-ci-linux` re-runs the same suite
inside the devcontainer and records `linux`. Stamping merges into an existing
receipt when the fingerprint matches, and starts over when it does not: a Linux
pass for yesterday's tree proves nothing about today's.

`PLATFORM_GATE_ENVIRONMENTS` (default `host`) is what pre-push insists on.
`host,linux` makes every push carry both, at roughly double the gate time; the
default keeps the fast path and leaves the Linux run for changes that touch
shell or platform behaviour.

The devcontainer run deliberately does **not** write the shared receipt. It
stamps a throwaway one inside `/tmp`, and the host stamps `linux` only after the
container run passes — otherwise a host/container fingerprint disagreement over
bind-mount file modes or ownership would reset the receipt and silently discard
the host result.

### The devcontainer is not a clean room, and the gate has to say so

Its `containerEnv` rewires `KUBECONFIG_PATH` and the registry host alias so the
container can drive the *host's* kind cluster and registry. Run as-is, the gate
measures that wiring rather than Linux: kind reports
`push_host=host.docker.internal`, and lima reports the **kind** kubeconfig,
because `KUBECONFIG_PATH` is set globally to a kind-specific value. So
`run-ci-linux.sh` unsets that wiring, in a plain shell — `bash -lc` re-sources
the profile and puts it straight back.

That global `KUBECONFIG_PATH` is worth fixing in `devcontainer.json` on its own
merits: `KIND_KUBECONFIG_PATH` already exists for the kind-specific value, and
setting the generic one makes every other variant misreport inside the
devcontainer.

### Known residue

Fixing the container toolchain took the devcontainer run from 25 failures to 5.
`make test-ci-linux` therefore does **not** pass yet, and
`PLATFORM_GATE_ENVIRONMENTS` stays `host` by default until it does. What remains
is environment difference, not Linux-only defects:

| test | why |
| --- | --- |
| `configure-k3s-apiserver-oidc` mkcert skip | asserts mkcert is *absent*; the devcontainer installs it |
| `kubernetes-sso-runner` Playwright wiring | pins the Docker bridge IP `172.17.0.1`, which differs under docker-outside-of-docker |
| `makefile` root lint delegation | `make lint` needs markdownlint-cli2, biome and deno, which CI installs and the devcontainer does not |
| `opentofu-tier` fast tier | provider plugin init inside the container |
| `variant-contracts` Makefile defaults | kind's `push_host` is legitimately the host alias in a container |

Each wants either a container-aware assertion or the missing tool installed, and
each is separable.

GitHub CI was first cut back to `main` and on-demand runs, as the evidence
local runs could not produce. It has since been removed altogether (see the
note above): the only workflow left is release publishing, and the Bash 3.2 and
version checks that the remote job carried run locally.

## Consequences

- The feedback loop is local and does not queue behind GitHub.
- The full 156 files now gate every push, where 8 did before. Coverage went up,
  not down, even though remote CI runs less.
- **You must run `make test-ci` yourself before pushing.** The hook tells you
  when the receipt is stale rather than silently running twelve minutes.
- A PR carries no automated remote evidence. Reviewers must not read "no
  checks" as "not tested"; the receipt is the evidence, and it is local.
- With no remote job behind it, the receipt gate is the only control.
  `tests/ci-workflow.bats` asserts that it is still wired and that release
  publishing is the only workflow, so neither can change quietly.
- There is no macOS job any more. Bash 3.2 compatibility is checked by
  `make lint-bash32` on every push instead of by a remote runner.
- Receipts live in `.run/`, which is gitignored, so they are per-checkout and
  never shared. A receipt says nothing about anyone else's tree.

## Evidence

- [scripts/ci-receipt.sh](../../scripts/ci-receipt.sh)
- [scripts/hooks/run-local-ci.sh](../../scripts/hooks/run-local-ci.sh)
- `.github/workflows/ci.yml` (removed; see the note above)
- [tests/ci-workflow.bats](../../tests/ci-workflow.bats)
- [docs/plans/HANDOFF-20260819.md](../plans/HANDOFF-20260819.md)
- Related: [ADR 0010](./0010-share-variant-lifecycle-and-workflow-core.md), whose
  refactor produced the CI failure that motivated this

## Verified by

- `make test-ci` stamps on success and pre-push verifies through lefthook: `tests/ci-workflow.bats` — "dropping pull_request leaves the local receipt gate enforcing the full suite"; "local Lefthook gate owns all verification and GitHub retains only release publishing"
- The fingerprint follows content, so it survives a commit and not an edit: `tests/ci-workflow.bats` — "the gate receipt survives committing but not editing"; "an untracked file invalidates the receipt and an ignored one does not"; "the gate receipt leaves the real index alone"
- The receipt is excluded from its own fingerprint explicitly: `tests/ci-workflow.bats` — "the receipt is excluded from its own fingerprint without help from .gitignore"; "a receipt kept outside the repository still stamps and verifies"
- The suite's own tests cannot stamp the operator's receipt: `tests/makefile.bats` — "root test-ci delegates to the explicit hermetic Bats subset"
- The text names no workflow that is gone as if it ran: `tests/adr-claims.bats` — "ADR 0011: the text does not tell anyone to run or keep a workflow that no longer exists"
- A receipt has no expiry: `tests/ci-workflow.bats` — "a receipt has no expiry, only a tree to match"
- Environments accumulate for one tree and reset for another: `tests/ci-workflow.bats` — "the receipt accumulates environments for one tree and resets for another"; "stamping the same tree for the same environment again succeeds and records it once"; "the devcontainer gate does not write the shared receipt itself"
- Pre-push runs lint, then refuses a stale or missing receipt and names the command; `PLATFORM_LOCAL_CI_FULL=1` runs the suite instead: `tests/git-hooks.bats` — "pre-push runs lint, then passes only while the receipt covers the tree"; "pre-push fails on lint even when the receipt covers the tree"; "PLATFORM_LOCAL_CI_FULL=1 runs the suite in the hook and needs no receipt"; "PLATFORM_LOCAL_CI_FULL=1 fails when the suite fails, and skips the suite when lint fails"; and `tests/ci-workflow.bats` — "with no receipt, verify refuses and names the command to run"
- The gate cannot be skipped or re-entered: `tests/git-hooks.bats` — "pre-push local CI wrapper refuses skip without running make"; "pre-push local CI wrapper refuses recursion before running make"
- Not mechanically checked: that you ran `make test-ci` on the tree you meant to. The receipt proves a pass for a tree; it cannot prove the pass was not interrupted and re-stamped by hand, since the receipt is a local file.
