// HC-68: programs that kill the ten LOOSER survivors of BR-94's sampled mutation run (seed 94, rev
// 4f1b93c). Each survivor made the checker accept a program the real checker refuses, so each test
// pins one refusal. The comment above each names the mutant it kills.

import { test } from "node:test";
import assert from "node:assert/strict";
import { checkTypeScript } from "../src/check.ts";
import { readAll } from "../src/sexp.ts";
import { checkTermination } from "../src/termination/check.ts";
import type { TerminationKind } from "../src/termination/violation.ts";
import type { ViolationKind } from "../src/violation.ts";

function assertTsRefused(code: string, kind: ViolationKind): void {
  const kinds = checkTypeScript(code, { toolDeclarations: "" }).violations.map((v) => v.kind);
  assert.ok(kinds.includes(kind), `expected ${kind}, got ${JSON.stringify(kinds)}`);
}

function assertIrRefused(src: string, kind: TerminationKind): void {
  const kinds = checkTermination(readAll(src), null, { numbers: "double" }).map((v) => v.kind);
  assert.ok(kinds.includes(kind), `expected ${kind}, got ${JSON.stringify(kinds)}`);
}

// sct.ts graphKey a[0] -> a[1]: graphs differing only in an arc's source would share a key, so the
// closure could keep one and drop the other.
test("size-change graphs differing only in an arc source stay distinct", () => {
  assertTsRefused(`function f(x: number, y: number): number {
  if (!Number.isSafeInteger(x)) return 0;
  if (!Number.isSafeInteger(y)) return 0;
  if (x <= 0) return 0;
  if (y <= 0) return 0;
  if (x < y) return f(y, y - 1);
  return f(x - 1, x);
}
f(2, 3);`, "no-decreasing-arg");
});

// guards.ts `not` && -> ||: any one-argument `not` would pass as a lower-stop test.
test("a negated test that bounds nothing from below is no guard", () => {
  assertTsRefused(`function f(n: number): number {
  if (!Number.isSafeInteger(n)) return 0;
  if (n > 5) return 0;
  return f(n - 1);
}
f(0);`, "no-decreasing-arg");
});

// check.ts safeSymbol || -> &&: a parameter is not a variable declaration, so its default value
// must not make it a safe index.
test("a defaulted parameter is not a safe computed index", () => {
  assertTsRefused(`function get(xs: number[], k: number = 0): number { return xs[k]; }
get([1, 2], 1);`, "computed-access");
});

// cfa.ts quasiquote depth + 1 -> + 2: the unquote at depth 2 inside two quasiquotes evaluates f.
test("a function escaping through a nested quasiquote unquote is tracked", () => {
  assertIrRefused("(define (f) ((cadr (cadr (cadr (cadr (cadr `(a `(b ,(c ,f))))))))))", "no-decreasing-arg");
});

// alpharename.ts quasiquote depth + 1 -> + 2 and -> - 1: renaming must reach the inner unquote, so
// the letrec* h it names is the local one, not the top-level h.
test("alpha renaming reaches an unquote inside a nested quasiquote", () => {
  assertIrRefused(
    "(define (h) 0) (define (g) (letrec* ((h (lambda () ((cadr (cadr (cadr (cadr (cadr `(a `(b ,(c ,h)))))))))))) (h)))", "no-decreasing-arg");
});

// alpharename.ts suffix(0) -> suffix(1): renaming must keep the first element of a quasiquoted
// list, or `(,f) loses its reference to f.
test("renaming keeps the first element of a quasiquoted list", () => {
  assertIrRefused("(define (f) ((car `(,f))))", "no-decreasing-arg");
});

// cfaprogram.ts fold-right elementOf(i + 2) -> (i - 2): the folder's later arguments are elements of
// the lists after the initial value.
test("fold-right passes list elements to the folder's later arguments", () => {
  assertIrRefused(
    "(define (f n) (if (pair? n) (fold-right g n (list n) (list n) (list n) (list n)) 0)) (define (g a b c d acc) (f d))", "no-decreasing-arg");
});

// mutualrec.ts test !== null && -> ||: a cond with no else falls through when its last test is
// false, and that counts as a base case only when the test is a negated base-case test.
test("an unrelated cond test is not a mutual-recursion base case", () => {
  assertIrRefused("(define (f l) (cond ((pair? l) (g (cdr l))) ((string? l) 0))) (define (g l) (f l))", "no-base-case");
});

// namedlet.ts === S.lambda -> !==: a named let in a top-level define is a loop like any other.
test("a looping named let in a top-level value define is refused", () => {
  assertIrRefused("(define v (let loop ((i 0)) (loop i)))", "no-decreasing-arg");
});
