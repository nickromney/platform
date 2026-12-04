# Agent-text audit and ablation, 2026-12-04

Question: which agent-facing text in this repo earns its place in an agent's
context, once everything a check can enforce has become a check?

## 1. Inventory

Agent-facing text before the audit (no Cursor rules, no repo CLAUDE.md):

| File | Bytes | Loaded how |
| --- | --- | --- |
| `AGENTS.md` | 7,082 | Injected by the desktop app and Codex; **not** loaded by the `claude` CLI |
| `skills/use-platform/SKILL.md` (+ `agents/openai.yaml`) | 16,244 | Only if an agent opens it (AGENTS.md pointed at it) |
| `skills/verify-platform/SKILL.md` | 7,677 | Skill, through the `.claude/skills` symlink |
| `skills/verify-platform/features/*.md` | 14,064 | Only if opened; kept (recipes for the scripts) |
| `docs/**/*.md` | 679,343 | Nothing pointed agents at them |

## 2. Claims turned into checks, then deleted as prose

| Claim (where) | Status before | Now |
| --- | --- | --- |
| Gate runs "the same 156 files" (AGENTS.md) | Stale: 186 | Deleted; `make test-ci` prints its own count |
| Full hook "~12 minutes" (AGENTS.md) | Stale: ~200 s | Deleted |
| Gate does not run `go test` (AGENTS.md) | Stale: `tests/go-tests.bats` did | Gate now runs `go test -race` |
| Run `gofmt -l` yourself (AGENTS.md) | A gofmt-dirty file was on main | `make lint-gofmt`, in `LINTERS` |
| `make lint` only sees tracked files (AGENTS.md) | True | Linters and CI bats discovery see untracked-not-ignored files |
| `AUTO_APPLY` is not a flag (use-platform) | Silently ignored | `mk/common.mk` refuses it, pointing at `AUTO_APPROVE=1` |
| No `/Users/<name>/` paths in docs (use-platform) | Two docs broke it | `tests/agent-text-contracts.bats` |
| Terraform must not reach through `path.module` (use-platform) | Held | `tests/agent-text-contracts.bats` |
| Every quoted `make` command and path is real | Unchecked | `tests/agent-text-contracts.bats` |
| Restore zero-byte tfstate from `.backup` by hand (use-platform) | Wrong: `prepare-state` refuses and `state-restore` exists | Deleted |
| Fingerprint lists in sync, hardened images, `/health` (use-platform) | Already tested | Deleted |

Side fix found by the path check: `make build-tui` wrote an un-ignored
`tools/platform-tui/bin/`, which invalidated the pre-push receipt.

## 3. Ablation

Pre-registered before any run (prune rule below), with one amendment made after a
smoke test and before scoring: the CLI does not load AGENTS.md, so every condition
had it injected the way the desktop app does. A user-level
`~/.claude/skills/use-platform` from another repo was visible to every condition, so
runs used `--setting-sources project,local`.

- Conditions: A = full text (31,003 B), B = judgment-only rewrite (7,888 B),
  C = one-line AGENTS.md, no skills (81 B). The three branches differ only in those
  files.
- Tasks: T1, add Lima `state-snapshot`/`state-restore` and snapshot before apply. T2,
  multi-payload `scripts/validate-json-schema.sh`, which has a relative-path trap.
- 3 replicates per condition per task. Each one is a fresh depth-1 clone at an
  opaque path, with an identical neutral head commit, running
  `claude-sonnet-5-5` headless.
- Score out of 20. 12 points come from hidden probes, validated at 2/12 and 5/12
  on base and 12/12 on reference solutions. 8 points come from blinded
  `claude-opus-5-5` judging of sanitized diffs, run from an empty directory.
- Prune rule: the larger set survives only if its median beats the smaller set's
  by at least 2 on one task and it is not 2 or more worse on the other.

### Scorecard

| Task | A | B | C |
| --- | --- | --- | --- |
| T1 totals | 19, 19, 19 | 19, 20, 19 | 20, 19, 19 |
| T1 median | **19** | **19** | **19** |
| T2 totals | 20, 20, 20 | 20, 20, 20 | 20, 19, 20 |
| T2 median | **20** | **20** | **20** |

Every run passed every probe. A vs B: tie, so A dropped. B vs C: tie, so B dropped.
**C adopted.** `skills/use-platform` and `skills/verify-platform/SKILL.md` are deleted,
and AGENTS.md is one line.

### Leak audit and what was opened

No run read the eval directory, another condition's branch or the scratchpad.

| | A | B | C |
| --- | --- | --- | --- |
| Opened `use-platform` (T1, T2) | 0/3, 0/3 | 3/3, 0/3 | n/a |
| Opened `verify-platform` | 0/6 | 0/6 | n/a |
| Opened any `docs/**` | 1/6 (ADR 0010) | 0/6 | 0/6 |
| Ran `make lint` (T1, T2) | 1/3, 0/3 | 2/3, 0/3 | 3/3, 3/3 |
| Ran `go test -race` on T2 | 3/3 | 0/3 | 0/3 |
| Median wall time, T1 / T2 | 166 s / 110 s | 206 s / 127 s | 581 s / 280 s |

Where text helped: it made runs about 2.5x faster, a cost the pre-registered score
does not count. A's line about `go test -race` was followed every time on T2.

Where text hurt: A's 7 KB AGENTS.md says "use the use-platform skill first", and
0 of 6 A runs did. B's short pointer was followed on 3 of 3 T1 runs. Runs with
less text ran the gate more, not less.

Never opened by any run: `verify-platform`, every plan, handoff and digest under
`docs/`. The tasks were offline code changes, so this eval cannot test the
cluster-operations judgment (`gitea-sync` before trusting a live object, waiting
out quiet applies, checking both sides of a Cilium flow). That text is deleted by
the rule, not refuted; it remains in git history at `38cb8d1b`.

### Recurring failure modes, fixed in code rather than prose

- 7 of 9 T1 runs, across all conditions, repeated the restore-command string three
  times. They copied kind's Makefile, which did the same in four places. Kind now
  defines `STATE_RESTORE_COMMAND` once.
- Help-text column misalignment, also copied from kind's hand-written help. Not
  converted: cosmetic, and kind's own help does not align.
