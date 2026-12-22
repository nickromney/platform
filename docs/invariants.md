# Invariants

Rules the code relies on but did not state, and what happened when each was
checked. "Proved" means a Z3 proof in [`tests/proofs/`](../tests/proofs/) over
every input the model allows, or a check of every case in a finite domain. The Z3
proofs cover a model of the code, and the tests named beside them tie the model
to the code. "Tested" means examples only.

## Refuted, then fixed

| Rule | Counterexample | Now held by |
|---|---|---|
| The complexity gate counts every branch | An apostrophe in a comment hid the rest of the function; an inner `}` ended it; `1 << 2` hid the rest of the file. 91 functions were over the limit by the old count, 113 by the new one | `tests/shell-functions.bats` |
| Different cache keys use different files | `a/b` and `a:b` shared one, so the second was served the first's body | `tests/http-fetch.bats` |
| `http_temp_file VAR` assigns `VAR` | A caller variable named `path` stayed empty | `tests/http-fetch.bats` |
| `parallel_map_lines` prints only this run's output | On macOS, empty input printed a file left by an earlier run | `tests/parallel.bats` |
| Each line reaches its own callback | A callback that read stdin took the remaining lines | `tests/parallel.bats` |
| A port with a listener is reported as in use | With `ss` and no `lsof`, a `0.0.0.0` listener was missed for a `127.0.0.1` bind | `tests/host-port-listeners.bats` |
| Version clauses follow PEP 440 and Terraform | `2.0` passed `>=1.2,<2`; `!=` rejected every version | `tests/check-provider-version.bats`, `check-version.bats` |
| An older pre-release is not "current" | `0.62b0` was current when `0.62b1` was out | `check-version.bats` |
| Usable addresses fit in the subnet | A `/30` in Azure or AWS mode had 18446744073709551615. It is now an error | `subnet-ipv4.smt2`, `server_test.go` |
| An IPv4 network has an IPv4 prefix | `::ffff:10.0.0.0/104` was IPv4 with 0 addresses. It is now rejected | `server_test.go` |
| A workflow run ends when its command does | A line over 64 KiB blocked the command forever, past its timeout | `run_test.go` |
| The same selection gives the same command line | Extra presets and settings came out in random order | `args_test.go` |
| Policy generation cleans up after itself | Runs with no usable flow left temp files behind | one work directory, always removed |
| A missing option value is named | `mutation-test.sh --script` failed on an unbound variable | `tests/mutation-runner.bats` |

## Proved

| Rule | Proof |
|---|---|
| The usable range lies inside the subnet and its size is the reported count | `subnet-ipv4.smt2` |
| Two CIDR blocks overlap exactly when one holds the other's network address | `cidr-overlap.smt2` |
| `semver_sort_key` orders versions field by field | `semver-key.smt2` |
| `parallel_map_lines` never runs more than `max_jobs` | `parallel-bound.smt2` |
| The shorter `dependency_update_status` answers as the longer one did, when a stable release exists | `dependency-status.smt2` |

Cache file names need no solver. `%` is escaped before `/` and `@`, so every `%`
in a name starts an escape and each half can be decoded. The only bare `@` is the
separator. A name therefore gives back its prefix and key.

## Preconditions

These are true only while callers keep to them:

- Version fields stay below 2^53, and there are at most six.
- Cache keys do not differ only in case, on a case-insensitive disk.
- `HTTP_FETCH_CACHE_DIR` is set before `http_cached_output` is called.
- `run_with_timeout` gets a positive number of seconds. For 0, coreutils waits
  forever and the shell fallback stops at once.
- `sort_semver` breaks ties by text, so `b9` sorts above `b10`.
