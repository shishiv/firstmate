#!/usr/bin/env bash
# Behavior tests for the fork-owned family rows in bin/fm-test-run.sh
# (PORTABLE_FORK_FAMILY_ROWS): a row classifies a test upstream's family map
# leaves unclassified, so --changed and --family select it with its family and
# --jobs admits it only when that family carries a concurrency proof; upstream's
# own classification always wins, and --check-coverage refuses a row that is
# shadowed, names a missing test or an unknown family, or repeats a basename.
#
# Every case runs a copy of the runner in a fixture repository whose rows the
# case writes, so no real suite runs.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

RUNNER="$ROOT/bin/fm-test-run.sh"
TMP_ROOT=$(fm_test_tmproot fm-test-run-fork-families)

# A fixture repository with one upstream standalone member (fm-procevent), two
# fork-only test basenames, one test nobody classifies, and a stub of a bin/
# script that has a curated changed-path arm (bin/fm-spawn.sh).
make_repo() {  # <name> -> repo path
  local repo="$TMP_ROOT/$1" script
  mkdir -p "$repo/bin" "$repo/tests"
  cp "$RUNNER" "$repo/bin/fm-test-run.sh"
  cp "$ROOT/tests/git-config-helpers.sh" "$repo/tests/"
  chmod +x "$repo/bin/fm-test-run.sh"
  for script in fm-procevent.test.sh fm-zz-fork-concurrent.test.sh \
    fm-zz-fork-serial.test.sh fm-zz-unmapped.test.sh; do
    printf '#!/usr/bin/env bash\necho "ok - %s fixture"\n' "$script" >"$repo/tests/$script"
    chmod +x "$repo/tests/$script"
  done
  printf '#!/usr/bin/env bash\nexit 0\n' >"$repo/bin/fm-spawn.sh"
  printf '%s\n' "$repo"
}

# Replace the fixture runner's fork rows with the given lines.
set_rows() {  # <repo> <row>...
  local repo=$1
  shift
  python3 - "$repo/bin/fm-test-run.sh" "$@" <<'PY' || fail "could not write the fixture's fork family rows"
from pathlib import Path
import re, sys
runner = Path(sys.argv[1])
rows = "".join(row + "\n" for row in sys.argv[2:])
text, n = re.subn(r"^PORTABLE_FORK_FAMILY_ROWS='\n.*?^'$",
                  lambda _: "PORTABLE_FORK_FAMILY_ROWS='\n" + rows + "'",
                  runner.read_text(), count=1, flags=re.M | re.S)
if n != 1:
    sys.exit("fork family rows not found")
runner.write_text(text)
PY
}

run_in() {  # <repo> <runner args...> ; sets RC, OUT and ERR
  local repo=$1
  shift
  (cd "$repo" && bin/fm-test-run.sh "$@") >"$TMP_ROOT/run.out" 2>"$TMP_ROOT/run.err" && RC=0 || RC=$?
  OUT=$(cat "$TMP_ROOT/run.out")
  ERR=$(cat "$TMP_ROOT/run.err")
}

test_a_fork_row_gives_the_test_its_family() {
  local repo
  repo=$(make_repo select)
  set_rows "$repo" 'fm-zz-fork-concurrent.test.sh standalone' 'fm-zz-fork-serial.test.sh backend-dispatch'

  run_in "$repo" --list --family standalone
  expect_code 0 "$RC" "listing the standalone family"
  [ "$OUT" = $'tests/fm-procevent.test.sh\ntests/fm-zz-fork-concurrent.test.sh' ] \
    || fail "the standalone family must hold its upstream member and the fork row's test, got: $OUT"
  run_in "$repo" --list --family unclassified
  [ "$OUT" = tests/fm-zz-unmapped.test.sh ] \
    || fail "only the test with no row may stay unclassified, got: $OUT"

  git -C "$repo" init -q
  git -C "$repo" add -A
  git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -qm base
  printf '# changed\n' >>"$repo/bin/fm-spawn.sh"
  run_in "$repo" --list --changed --base HEAD
  expect_code 0 "$RC" "listing the tests a bin/fm-spawn.sh change selects"
  assert_contains "$OUT" tests/fm-zz-fork-serial.test.sh \
    "a bin/fm-spawn.sh change must select the test its fork row puts in backend-dispatch"
  assert_not_contains "$OUT" tests/fm-zz-unmapped.test.sh \
    "a bin/fm-spawn.sh change selected a test no row classifies"

  run_in "$repo" tests/fm-zz-fork-serial.test.sh
  expect_code 0 "$RC" "running the fork-classified test"
  printf '%s\n' "$OUT" | grep -Eq '^FM_TEST_BEGIN .+ tests/fm-zz-fork-serial.test.sh family=backend-dispatch expected_gate_skip=none$' \
    || fail "the run marker must carry the fork row's family: $OUT"
  pass "a fork row gives its test a family for --family, --changed and the run markers"
}

test_a_fork_row_rides_only_a_proven_family_concurrency() {
  local repo
  repo=$(make_repo jobs)
  set_rows "$repo" 'fm-zz-fork-concurrent.test.sh standalone' 'fm-zz-fork-serial.test.sh backend-dispatch'

  run_in "$repo" --jobs 2 tests/fm-procevent.test.sh tests/fm-zz-fork-concurrent.test.sh
  expect_code 0 "$RC" "a fork row in the proven standalone family must be admitted under --jobs: $ERR"
  assert_contains "$OUT" 'FM_TEST_SUMMARY total=2 failed=0' "the admitted concurrent run did not report both scripts green"

  run_in "$repo" --jobs 2 tests/fm-procevent.test.sh tests/fm-zz-fork-serial.test.sh
  expect_code 2 "$RC" "a fork row in backend-dispatch, which has no concurrency proof, must be refused under --jobs"
  assert_contains "$ERR" fm-zz-fork-serial.test.sh "the --jobs refusal did not name the unproven script"
  pass "a fork row is admitted under --jobs only in a family with a concurrency proof"
}

test_coverage_refuses_a_row_that_no_longer_does_its_job() {
  local repo
  repo=$(make_repo guard)
  set_rows "$repo" 'fm-zz-fork-concurrent.test.sh standalone'
  run_in "$repo" --check-coverage
  assert_not_contains "$ERR" 'fork family row' "a valid fork row was refused: $ERR"
  assert_not_contains "$ERR" 'upstream now classifies' "a valid fork row was reported as shadowed: $ERR"

  set_rows "$repo" 'fm-procevent.test.sh backend-dispatch'
  run_in "$repo" --check-coverage
  expect_code 1 "$RC" "a row upstream's map shadows"
  assert_contains "$ERR" 'upstream now classifies fm-procevent.test.sh as standalone; delete its fork family row (backend-dispatch)' \
    "the refusal must name upstream's family and the dead row's"

  set_rows "$repo" 'fm-zz-gone.test.sh standalone'
  run_in "$repo" --check-coverage
  expect_code 1 "$RC" "a row for a deleted test"
  assert_contains "$ERR" 'names tests/fm-zz-gone.test.sh, which does not exist' "the refusal must name the missing test"

  set_rows "$repo" 'fm-zz-unmapped.test.sh no-such-family'
  run_in "$repo" --check-coverage
  expect_code 1 "$RC" "a row naming an unknown family"
  assert_contains "$ERR" "names 'no-such-family', which is not a known family" "the refusal must name the unknown family"

  set_rows "$repo" 'fm-zz-unmapped.test.sh unclassified'
  run_in "$repo" --check-coverage
  expect_code 1 "$RC" "a row naming unclassified"
  assert_contains "$ERR" "names 'unclassified', which is not a known family" "a row may not name the catch-all"

  set_rows "$repo" 'fm-zz-unmapped.test.sh standalone' 'fm-zz-unmapped.test.sh backend-dispatch'
  run_in "$repo" --check-coverage
  expect_code 1 "$RC" "two rows for one test"
  assert_contains "$ERR" 'name fm-zz-unmapped.test.sh twice' "the refusal must name the repeated test"

  set_rows "$repo" 'fm-zz-unmapped.test.sh standalone extra'
  run_in "$repo" --check-coverage
  expect_code 1 "$RC" "a row with a third field"
  assert_contains "$ERR" "is not '<basename> <family>'" "the refusal must name the row shape"
  pass "--check-coverage refuses a shadowed, orphaned, unknown-family, repeated or malformed fork row"
}

test_a_fork_row_gives_the_test_its_family
test_a_fork_row_rides_only_a_proven_family_concurrency
test_coverage_refuses_a_row_that_no_longer_does_its_job
