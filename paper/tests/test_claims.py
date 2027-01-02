"""Tests that the checkers judge programs as preprint.md says.

They run the checker of this directory and C4, the newest version that the paper evaluates, which
comes from the git history. They need `scheme` on PATH and packrat-extended beside the repository
or in PACKRAT, and skip without them or without the commit of C4.
"""
import io
import os
import shutil
import subprocess
import tarfile
from pathlib import Path

import pytest

CHECKER = Path(__file__).resolve().parents[2]
PACKRAT = Path(os.environ.get("PACKRAT", CHECKER.parents[1] / "packrat-extended"))
TEXT = " ".join((CHECKER / "paper" / "preprint.md").read_text().split())
C4 = "cd9d855"

UP = "(define (up i) (if (= i 10) 0 (up (+ i 1))))"
SECOND_NAME = "(let ((g car)) (g 5))"
PARAMETERIZE_LOOP = ("(parameterize () (define (cdr x) x) (let f ((l (list 1)))"
                     " (if (null? l) 0 (f (cdr l)))))")
CASE_LOOP = "(define (k n) (case n '(k n) (else 1))) (display (k 'quote))"

# Each program, whether C4 accepts it, and whether the checker of this directory does.
PROGRAMS = {
    "a good program": ("(define (f n) (if (<= n 0) '() (cons n (f (- n 1))))) (display (f 5))",
                       True, True),
    "the worked example": (
        "(define (f n) (if (= n 0) '() (cons n (f (- n 1))))) (display (f 5))", False, False),
    "a name off the list": ('(system "ls")', False, False),
    "a wrong type for a builtin": ('(display (+ 1 "a"))', False, False),
    "a wrong count for a top-level procedure": ("(define (g x) x) (display (g 1 2))",
                                                False, False),
    "a wrong count for a top-level lambda": ("(define g (lambda (x) x)) (display (g 1 2))",
                                             False, False),
    # Section 2.2: calls that no version checks. Each of these programs crashes.
    "a second name for a builtin": (SECOND_NAME, True, True),
    "a second name for a procedure": ("(define (g x) x) (define h g) (display (h 1 2))",
                                      True, True),
    "a case-lambda": ("(define f (case-lambda ((a) a) ((a b) b))) (display (f 1 2 3))",
                      True, True),
    "a procedure that an expression returned": (
        "(define f (let ((k 1)) (lambda (a) a))) (display (f 1 2))", True, True),
    "a call through a parameter": ("(define (h g) (g 1 2)) (display (h car))", True, True),
    "a local procedure": ("(define (f) (define (g a) a) (g 1 2)) (display (f))", True, True),
    "a lambda": ("((lambda (a b) (display a)) 1)", True, True),
    # Section 3: endless loops.
    "the gap of B3": (UP + " (up 11)", True, True),
    "a loop in a parameterize form": (PARAMETERIZE_LOOP, True, False),
    "a parameterize form that redefines another builtin": (
        "(parameterize () (define (- a b) a) (let f ((n 5)) (if (<= n 0) 0 (f (- n 1)))))",
        True, False),
    "a loop in a clause of a case form": (CASE_LOOP, True, False),
    "a longer loop in a clause of a case form": (
        "(define (h l) (letrec ((g (lambda (x) (if (null? x) 0 (g (cdr x)))))) (g l)))"
        "(define (k n) (case n '(let () (define (g x) (if (null? x) 0 (g x))) (g n)) (else 1)))"
        "(display (k 'quote))", True, False),
    # Section 3: argument errors. Each of these programs crashes.
    "a wrong type in a case clause": ('(display (case 1 ((1) (+ 1 "a")) (else 0)))', True, False),
    "a wrong count in a case clause": (
        "(define (g x) x) (display (case 1 ((1) (g 1 2)) (else 0)))", True, False),
    "a type assigned to a local variable": (
        '(define (f) (let ((a 1) (b 2)) (set! b "s") (set! a b) (+ a 1))) (display (f))',
        True, False),
    "a type assigned to a formal": ('(define (f x) (set! x "s") (+ x 1)) (display (f 1))',
                                    True, True),
    "apply of one of two lambdas": (
        "(define (f c) (apply (if c (lambda (a . r) a) (lambda (a b . r) a)) (list 1)))"
        " (display (f #f))", True, False),
    "map of one of two lambdas": (
        "(define (f c) (map (if c (lambda (a . r) a) (lambda (a b . r) a)) (list 1)))"
        " (display (f #f))", True, False),
    "apply of one of two lambdas to nothing": (
        "(define (f c) (apply (if c (lambda (a . r) a) (lambda (b . r) b)) '()))"
        " (display (f #f))", True, True),
}


@pytest.fixture(scope="module")
def c4(tmp_path_factory):
    """The directory of C4, unpacked from the git history."""
    if subprocess.run(["git", "cat-file", "-e", C4 + "^{commit}"], cwd=CHECKER,
                      capture_output=True).returncode:
        pytest.skip("needs the commit of C4, which a mirror does not have")
    data = subprocess.run(["git", "archive", C4, "src", "data"], cwd=CHECKER,
                          capture_output=True, check=True).stdout
    out = tmp_path_factory.mktemp("c4")
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        tar.extractall(out, filter="data")
    return out


def verdict(checker, program):
    """True for a program that is accepted, False for one rejected with a report."""
    if not (shutil.which("scheme") and PACKRAT.is_dir()):
        pytest.skip("needs scheme and packrat-extended")
    run = subprocess.run(
        ["scheme", "--libdirs", f"src:{PACKRAT}:{PACKRAT}/examples", "--program", "src/main.ss",
         str(program), "data/minimal-safe.txt", "data/type-signatures.scm"],
        cwd=checker, capture_output=True, text=True, timeout=120)
    assert ("No violations found" if run.returncode == 0 else "violation(s) total") in run.stdout, (
        run.stdout + run.stderr)
    return run.returncode == 0


@pytest.mark.parametrize("program, evaluated, later", PROGRAMS.values(), ids=PROGRAMS)
def test_both_checkers_judge_a_program_as_the_paper_says(c4, tmp_path, program, evaluated, later):
    path = tmp_path / "p.ss"
    path.write_text(program)
    assert verdict(c4, path) == evaluated
    assert verdict(CHECKER, path) == later


@pytest.mark.parametrize("program", [UP, SECOND_NAME, PARAMETERIZE_LOOP, CASE_LOOP])
def test_the_paper_prints_the_accepted_program_that_is_tested(program):
    assert program in TEXT


def test_the_paper_calls_no_version_it_evaluates_the_current_one():
    assert "current checker" not in TEXT


def test_the_abstract_does_not_say_that_every_call_is_type_checked():
    abstract = TEXT.split("## Abstract ")[1].split(" ## ")[0]
    assert "a type check that covers only some of the calls" in abstract
    assert "every call" not in abstract
