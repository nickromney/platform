#!/usr/bin/env bats
#
# The proofs behind docs/invariants.md. Each file asserts the negation of an
# invariant, so `unsat` means no counterexample exists. subnet-ipv4 first checks
# the rule the code used to have, which must be refuted (`sat`): a proof that
# could not fail would prove nothing.

setup() {
  source "$(git -C "$(dirname "${BATS_TEST_FILENAME}")" rev-parse --show-toplevel)/tests/test_helper.bash"
  setup_repo_root
  command -v z3 >/dev/null 2>&1 || skip "z3 is not installed"
}

prove() {
  run z3 -T:30 "${REPO_ROOT}/tests/proofs/$1.smt2"
  [ "${status}" -eq 0 ]
  [ "${output}" = "$2" ]
}

@test "subnet usable range stays inside the subnet, and did not before the size guard" {
  prove subnet-ipv4 $'sat\nunsat'
}

@test "CIDR overlap test matches shared addresses" { prove cidr-overlap unsat; }

@test "semver sort key orders versions field by field" { prove semver-key unsat; }

@test "simplified dependency status gives the original answers" { prove dependency-status unsat; }

@test "parallel map never exceeds its job limit" { prove parallel-bound unsat; }
