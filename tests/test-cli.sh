#!/usr/bin/env bash
# test-cli.sh
# Tests for flags handled by src/main.ss.
#
# Run from harness-checker/:
#   PACKRAT=<packrat-extended-path> tests/test-cli.sh
set -u

packrat="$(realpath "${PACKRAT:-$(dirname "$0")/../../../packrat-extended}")"
cd "$(dirname "$0")/.."
libdirs="src:$packrat:$packrat/examples"
pass=0
fail=0

run() {
  # A hang fails as exit 124 instead of stalling the suite (HC-71).
  out=$(timeout 30 scheme --libdirs "$libdirs" --program src/main.ss "$@" data/minimal-safe.txt data/type-signatures.scm 2>&1)
  rc=$?
}

check() {
  if [ "$2" = 0 ]; then
    pass=$((pass + 1)); echo "  PASS: $1"
  else
    fail=$((fail + 1)); echo "  FAIL: $1"; echo "$out" | sed 's/^/    | /'
  fi
}

has() { echo "$out" | grep -qF -- "$1"; echo $?; }

echo "=== --no-types ==="

run tests/cli/type-error-only.ss
check "type error reported by default" "$(has 'TYPE ERRORS:')"
check "type error alone exits 1 by default" "$([ $rc = 1 ]; echo $?)"

run --no-types tests/cli/type-error-only.ss
check "--no-types suppresses type errors" "$([ "$(has 'TYPE ERRORS:')" = 1 ]; echo $?)"
check "--no-types on a type error alone exits 0" "$([ $rc = 0 ]; echo $?)"

run tests/cli/constraint-error-only.ss
check "constraint error reported by default" "$(has 'CONSTRAINT ERRORS:')"

run --no-types tests/cli/constraint-error-only.ss
check "--no-types suppresses constraint errors" "$([ "$(has 'CONSTRAINT ERRORS:')" = 1 ]; echo $?)"
check "--no-types on a constraint error alone exits 0" "$([ $rc = 0 ]; echo $?)"

run --no-types tests/cli/type-and-termination.ss
check "--no-types still reports termination" "$(has 'no-decreasing-arg')"
check "--no-types counts only termination" "$(echo "$out" | grep -qx '1 violation(s) total.'; echo $?)"
check "--no-types on a termination violation exits 1" "$([ $rc = 1 ]; echo $?)"

run --no-types --no-termination tests/cli/type-and-termination.ss
check "--no-types --no-termination passes" "$([ $rc = 0 ]; echo $?)"

echo "=== malformed input ==="

run tests/cli/malformed-named-let.ss
check "malformed named let is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
check "malformed named let is reported" "$(has 'SYNTAX VIOLATIONS:')"
check "the report quotes the malformed form" "$(has '(let begin-unsafe')"

run tests/cli/define-without-name.ss
check "(define) is rejected, not a hang" "$([ $rc = 1 ]; echo $?)"
check "(define) is reported" "$(has 'SYNTAX VIOLATIONS:')"

# HC-80: expand ran out of memory walking a cyclic datum.
run tests/cli/cyclic-datum.ss
check "cyclic datum is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
check "cyclic datum is reported" "$(has 'cyclic datum: #0=(f . #0#)')"

# HC-85: let*-values, quasiquote and define-record-type are not whitelisted,
# so the passes after the whitelist took them apart and raised. The syntax
# pass rejects some of these; main.ss stops on the rest after the whitelist.
for f in let-values-non-list let-values-no-bindings \
         dotted-quasiquote record-uid-clash-fields record-uid-clash-sealed \
         record-uid-clash-mutable drt-inner-let drt-mut-lambda; do
  run tests/cli/$f.ss
  check "$f is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
  check "$f is reported" "$(has 'VIOLATIONS:')"
done

# HC-85: a binding form other than let rebinding a keyword. let-values is
# whitelisted, so this reaches the shadows check, not the early stop.
for f in lsv-bind-let lsv-bind-lsv lv-bind-let; do
  run tests/cli/$f.ss
  check "$f is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
done
run tests/cli/lv-bind-let.ss
check "let rebound by let-values is reported as shadowing" "$(has 'let (shadows-keyword)')"

for f in parameter top-level library; do
  run tests/cli/rebound-let-$f.ss
  check "let rebound ($f) then called is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
  check "let rebound ($f) is reported as shadowing" "$(has 'let (shadows-keyword)')"
done

# HC-85: Chez syntax bound and then called is a plain call, as on base.
for f in bound-letstar-values-param bound-predicate-called; do
  run tests/cli/$f.ss
  check "$f passes, not a crash" "$([ $rc = 0 ]; echo $?)"
done

# HC-86: the type passes took a dotted formals list apart as a call.
for f in let-values-dotted let-values-dotted-param case-lambda-dotted; do
  run tests/cli/$f.ss
  check "$f passes, not a crash" "$([ $rc = 0 ]; echo $?)"
done

# HC-85: the library body's define does not scope over g in the walker, so
# let*-values reads as unbound and main.ss stops before the CFA runs.
run tests/cli/rebound-letstar-values-library.ss
check "let*-values rebound (library) then called is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
check "let*-values rebound (library) is reported" "$(has 'let*-values (unbound)')"

# HC-85: import is Chez syntax the whitelist rejects, but base ran the later
# passes on it safely, so the early stop must not hide their findings.
run tests/cli/import-keeps-reports.ss
check "import still gets the type report" "$(has 'TYPE ERRORS:')"
check "import still gets the termination report" "$(has 'no-decreasing-arg')"
check "import program exits 1" "$([ $rc = 1 ]; echo $?)"

# HC-91: read raised before any pass ran, so the checker exited 255.
for f in unbalanced extra-close unterminated-string; do
  run tests/cli/reader-$f.ss
  check "reader-$f is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
  check "reader-$f is reported" "$(has 'READER ERROR:')"
done
run tests/cli/reader-unbalanced.ss
check "the reader error names its cause" "$(has 'unexpected end-of-file reading list')"
check "a reader error counts as one violation" "$(echo "$out" | grep -qx '1 violation(s) total.'; echo $?)"

for f in define-syntax syntax-rules; do
  run tests/cli/rebound-let-$f.ss
  check "keyword rebound inside $f is rejected, not a crash" "$([ $rc = 1 ]; echo $?)"
done

# HC-109: (- 1e300 1) is 1e300, so a float countdown never ends.
run tests/cli/float-countdown.ss
check "a float countdown is rejected" "$([ $rc = 1 ]; echo $?)"
check "a float countdown says why" "$(has 'may be a float')"
run tests/cli/exact-countdown.ss
check "an exact countdown is accepted" "$([ $rc = 0 ]; echo $?)"

# HC-121: a definition used to license every use of its name, so these ran the
# real system, #%directory-list, import and apply.
for f in system primitive import apply; do
  run tests/cli/early-$f.ss
  check "early-$f is rejected" "$([ $rc = 1 ]; echo $?)"
done
run tests/cli/early-system.ss
check "an early use says why" "$(has 'system (used-before-definition)')"
run tests/cli/early-import.ss
check "a definition of import says why" "$(has 'import (shadows-keyword)')"

# HC-123: the checker read an assigned name as the harness's procedure, so both
# of these endless loops were accepted.
for n in string-contains format; do
  run tests/cli/assigned-$n.ss
  check "assigned-$n is rejected" "$([ $rc = 1 ]; echo $?)"
  check "assigned-$n says why" "$(has "$n (assigned-not-defined)")"
done
# A define inside and, or or an else clause rebinds cdr, which no pass saw.
for f in and cond-else case-else; do
  run tests/cli/misplaced-$f.ss
  check "misplaced-$f is rejected" "$([ $rc = 1 ]; echo $?)"
  check "misplaced-$f says why" "$(has 'cdr (misplaced-definition)')"
done

echo
echo "Results: $pass passed, $fail failed"
[ "$fail" = 0 ]
