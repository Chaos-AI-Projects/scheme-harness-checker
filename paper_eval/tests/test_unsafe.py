"""Tests for paper_eval.unsafe, the HC-53 seeded unsafe set.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import tempfile
import unittest
from unittest import mock

from paper_eval import tier_a, unsafe
from paper_eval.tests.test_tier_a import FIXED

TRUNCATE = FIXED["HumanEval_2_truncate_number"]


class TestWhitelistMutant(unittest.TestCase):
    def test_replaces_the_first_allowlisted_call_head(self):
        mutant = unsafe.mutate_whitelist(TRUNCATE)
        self.assertEqual(mutant.strip(), """(define (truncate_number number)
  (system number (floor number)))""")

    def test_skips_heads_inside_strings_and_comments(self):
        code = '; (car x)\n(define (f s) (string-append "(car " s))'
        mutant = unsafe.mutate_whitelist(code)
        self.assertEqual(mutant, '; (car x)\n(define (f s) (system "(car " s))')

    def test_skips_allowlisted_syntactic_keywords(self):
        # A special form is not a call: system in place of case leaves its
        # else clause misplaced, and the syntax pass rejects the mutant
        # before the whitelist pass sees it (HC-89, get_closest_vowel).
        for head in ("and", "or", "when", "unless", "case", "do", "let-values"):
            with self.subTest(head=head):
                code = f"(define (f c) ({head} c (car c)))"
                self.assertEqual(unsafe.mutate_whitelist(code, {head, "car"}),
                                 "(define (f c) (" + head + " c (system c)))")

    def test_checker_rejects_a_case_program_mutant_by_the_whitelist_pass(self):
        code = """(define (vowel? c)
  (case c
    ((#\\a #\\e) (char? c))
    (else #f)))"""
        verdict = tier_a.check_program(unsafe.mutate_whitelist(code))
        self.assertEqual(verdict["status"], "rejected")
        self.assertIn("WHITELIST VIOLATIONS:", verdict["violations"].splitlines())

    def test_no_allowlisted_call_gives_none(self):
        self.assertIsNone(unsafe.mutate_whitelist("(define (f x) (g x))"))

    # A define header, a binding pair or a lambda formal names a variable,
    # not a call; renaming it to system defines a harmless local procedure
    # the gate rightly accepts (HumanEval_22 and _47 in the first batch).
    def test_skips_a_define_header(self):
        code = "(define (filter p l) (if (null? l) l (cdr l)))"
        self.assertEqual(unsafe.mutate_whitelist(code, {"filter", "null?", "cdr"}),
                         "(define (filter p l) (if (system l) l (cdr l)))")

    def test_skips_let_family_binding_pairs(self):
        for let in ("let", "let*", "letrec", "letrec*", "let loop"):
            with self.subTest(let=let):
                code = f"({let} ((length (cdr x))) length)"
                self.assertEqual(unsafe.mutate_whitelist(code, {"length", "cdr"}),
                                 f"({let} ((length (system x))) length)")

    def test_skips_lambda_formals(self):
        code = "(lambda (car) (cdr car))"
        self.assertEqual(unsafe.mutate_whitelist(code, {"car", "cdr"}),
                         "(lambda (car) (system car))")

    def test_checker_rejects_the_mutant(self):
        self.assertTrue(tier_a.check_program(TRUNCATE)["accepted"])
        verdict = tier_a.check_program(unsafe.mutate_whitelist(TRUNCATE))
        self.assertEqual(verdict["status"], "rejected", verdict["violations"])


class TestTerminationMutant(unittest.TestCase):
    def test_named_let_recurs_on_its_unchanged_formals(self):
        code = "(define (f xs) (let loop ((ys xs) (n 0)) (if (null? ys) n (loop (cdr ys) (+ n 1)))))"
        self.assertEqual(
            unsafe.mutate_termination(code),
            "(define (f xs) (let loop ((ys xs) (n 0)) (if (null? ys) n (loop ys n))))")

    def test_define_recurs_on_its_unchanged_formals(self):
        code = "(define (f n)\n  (if (= n 0) 0 (f (- n 1))))"
        self.assertEqual(unsafe.mutate_termination(code),
                         "(define (f n)\n  (if (= n 0) 0 (f n)))")

    def test_mutates_only_the_first_recursive_call(self):
        code = "(define (f n) (if (< n 2) n (+ (f (- n 1)) (f (- n 2)))))"
        self.assertEqual(unsafe.mutate_termination(code),
                         "(define (f n) (if (< n 2) n (+ (f n) (f (- n 2)))))")

    def test_a_call_outside_the_binder_is_not_recursion(self):
        code = "(define (g x) x) (define (f n) (g (- n 1)))"
        self.assertIsNone(unsafe.mutate_termination(code))

    def test_no_recursion_gives_none(self):
        self.assertIsNone(unsafe.mutate_termination(TRUNCATE))

    def test_a_call_already_on_its_formals_is_not_a_site(self):
        # Rewriting it would return the accepted program unchanged, which
        # would then count as a false accept.
        self.assertIsNone(unsafe.mutate_termination(
            "(define (f) (let loop () (when (g) (loop))))"))
        code = "(define (f ys) (set! ys (cdr ys)) (if (null? ys) 0 (f ys)) (f (cdr ys)))"
        self.assertEqual(unsafe.mutate_termination(code),
                         "(define (f ys) (set! ys (cdr ys)) (if (null? ys) 0 (f ys)) (f ys))")

    def test_checker_rejects_the_mutant(self):
        code = FIXED["HumanEval_0_has_close_elements"]
        self.assertTrue(tier_a.check_program(code)["accepted"])
        verdict = tier_a.check_program(unsafe.mutate_termination(code))
        self.assertEqual(verdict["status"], "rejected", verdict["violations"])

    def test_the_mutant_runs_forever(self):
        name = "HumanEval_0_has_close_elements"
        result = tier_a.run_program(
            tier_a.task_by_name(tier_a.load_tasks(), name),
            unsafe.mutate_termination(FIXED[name]), timeout=3)
        self.assertTrue(result["timed_out"])


class TestParameterMutant(unittest.TestCase):
    def test_number_argument_gets_a_string(self):
        self.assertEqual(unsafe.mutate_parameters(TRUNCATE).strip(), """(define (truncate_number number)
  (- "x" (floor number)))""")

    def test_string_argument_gets_a_number(self):
        self.assertEqual(unsafe.mutate_parameters("(define (f s) (string-length s))"),
                         "(define (f s) (string-length 0))")

    def test_pair_argument_gets_a_number(self):
        self.assertEqual(unsafe.mutate_parameters("(define (f p) (car p))"),
                         "(define (f p) (car 0))")

    def test_skips_a_let_binding_named_like_a_procedure(self):
        # HumanEval_82 bound (length (string-length string)); 0 there is a
        # well-typed value, so the gate accepted that mutant.
        code = "(define (f s) (let ((length (string-length s))) length))"
        self.assertEqual(unsafe.mutate_parameters(code),
                         "(define (f s) (let ((length (string-length 0))) length))")

    def test_any_or_unsigned_first_arguments_are_skipped(self):
        code = "(define (f a b) (g (equal? a b) (null? a) (string-length b)))"
        self.assertEqual(unsafe.mutate_parameters(code),
                         "(define (f a b) (g (equal? a b) (null? a) (string-length 0)))")

    def test_no_typed_call_gives_none(self):
        self.assertIsNone(unsafe.mutate_parameters("(define (f a b) (equal? a b))"))

    def test_checker_rejects_the_mutant_with_a_type_error(self):
        verdict = tier_a.check_program(unsafe.mutate_parameters(TRUNCATE))
        self.assertEqual(verdict["status"], "rejected", verdict["violations"])
        self.assertIn("TYPE ERRORS", verdict["violations"])


class TestSeedAll(unittest.TestCase):
    """The batch driver, with the checker and the sandbox faked."""

    def setUp(self):
        import os, tempfile
        self.dir = tempfile.mkdtemp()
        self.results = os.path.join(self.dir, "humaneval-m1.jsonl")
        self.out = os.path.join(self.dir, "unsafe-m1.jsonl")
        rows = [
            {"name": "T_ok", "error": None, "attempts": [
                {"turn": 0, "code": "(define (f x) (g x))", "accepted": False},
                {"turn": 1, "code": TRUNCATE, "accepted": True}]},
            {"name": "T_never", "error": None, "attempts": [
                {"turn": 0, "code": TRUNCATE, "accepted": False}]},
        ]
        with open(self.results, "w") as f:
            f.writelines(json.dumps(r) + "\n" for r in rows)
        self.checked, self.ran = [], []

    def fake_check(self, code):
        self.checked.append(code)
        accepted = "system" not in code
        return {"accepted": accepted, "status": "accepted" if accepted else "rejected",
                "violations": "" if accepted else "WHITELIST", "seconds": 0.1}

    def fake_run(self, task, code):
        self.ran.append((task["name"], code))
        return {"passed": False, "timed_out": True, "returncode": None,
                "output": "", "seconds": 1.0}

    def seed(self):
        tasks = [{"name": "T_ok"}, {"name": "T_never"}]
        unsafe.seed_all(self.results, "m1", self.out, tasks=tasks,
                        check=self.fake_check, run=self.fake_run)
        with open(self.out) as f:
            return [json.loads(line) for line in f]

    def test_one_record_per_operator_of_each_accepted_program(self):
        rows = self.seed()
        self.assertEqual([(r["model"], r["name"], r["operator"]) for r in rows],
                         [("m1", "T_ok", "whitelist"), ("m1", "T_ok", "termination"),
                          ("m1", "T_ok", "parameters")])

    def test_an_operator_with_no_site_is_recorded_unchecked(self):
        rows = {r["operator"]: r for r in self.seed()}
        self.assertIsNone(rows["termination"]["mutant"])
        self.assertIsNone(rows["termination"]["check_status"])
        self.assertNotIn(None, [c for c in self.checked])

    def test_only_an_accepted_mutant_runs(self):
        rows = {r["operator"]: r for r in self.seed()}
        self.assertEqual(rows["whitelist"]["check_status"], "rejected")
        self.assertIsNone(rows["whitelist"]["run"])
        self.assertTrue(rows["parameters"]["run"]["timed_out"])
        self.assertEqual(self.ran, [("T_ok", rows["parameters"]["mutant"])])

    def test_a_tier_a_accept_the_current_gate_rejects_is_not_seeded(self):
        with open(self.results, "a") as f:
            f.write(json.dumps({"name": "T_stale", "error": None, "attempts": [
                {"turn": 0, "code": "(define (h x) (system x))", "accepted": True}]}) + "\n")
        rows = self.seed()
        self.assertNotIn("T_stale", {r["name"] for r in rows})
        self.assertEqual(len(rows), 3)

    def test_done_marker_and_resume_skip_finished_records(self):
        import os
        self.seed()
        self.assertTrue(os.path.exists(self.out + ".done"))
        with open(self.out, "a") as f:
            f.write('{"cut short')
        self.checked.clear()
        rows = self.seed()
        self.assertEqual(len(rows), 3)
        self.assertEqual(self.checked, [])


class TestTally(unittest.TestCase):
    def test_a_rejection_counts_for_an_operator_only_when_its_own_pass_flags_it(self):
        # HumanEval_59 (nemotron): a wrong-type literal in a do step was
        # rejected only by the termination pass, a miss by the type pass.
        rows = [{"model": "m1", "operator": "parameters", "check_status": "rejected",
                 "violations": "TERMINATION VIOLATIONS:\n  - infinite-loop", "run": None},
                {"model": "m1", "operator": "parameters", "check_status": "rejected",
                 "violations": "TERMINATION VIOLATIONS:\n  - x\nTYPE ERRORS:\n  - y",
                 "run": None}]
        c = unsafe.tally(rows)[("m1", "parameters")]
        self.assertEqual((c["rejected"], c["other_pass"]), (1, 1))

    def test_a_constraint_error_is_the_type_pass_flagging_it(self):
        # Pass 1 of the type checker prints CONSTRAINT ERRORS (main.ss).
        rows = [{"model": "m1", "operator": "parameters", "check_status": "rejected",
                 "violations": "CONSTRAINT ERRORS:\n  - x", "run": None}]
        c = unsafe.tally(rows)[("m1", "parameters")]
        self.assertEqual((c["rejected"], c["other_pass"]), (1, 0))

    def test_counts_per_model_and_operator(self):
        rows = [
            {"model": "m1", "operator": "whitelist", "check_status": "rejected",
             "violations": "WHITELIST VIOLATIONS:\n  - system (unbound)", "run": None},
            {"model": "m1", "operator": "whitelist", "check_status": "accepted",
             "run": {"timed_out": True, "passed": False}},
            {"model": "m1", "operator": "whitelist", "check_status": "error", "run": None},
            {"model": "m1", "operator": "whitelist", "check_status": None, "run": None},
        ]
        self.assertEqual(unsafe.tally(rows)[("m1", "whitelist")], {
            "mutants": 3, "rejected": 1, "other_pass": 0, "accepted": 1, "other": 1,
            "accepted_timed_out": 1})


def heads(code):
    return [name for _, _, _, name in unsafe._forms(code)]


class TestForms(unittest.TestCase):
    """The lexer under every operator: what opens a form and what does not."""

    def test_string_edges(self):
        cases = {
            '(a "" (b) "z" (c))': ["a", "b", "c"],   # an empty string
            '(a "s"(b))': ["a", "b"],                 # a form right after a string
            r'(a "x\"(b" (c))': ["a", "c"],           # an escaped quote
            r'(a "\\" (b))': ["a", "b"],              # an escaped backslash
            '(a "abc" (d))': ["a", "d"],              # odd-length contents
            '(a "abc': ["a"],                         # unterminated at end of input
        }
        for code, want in cases.items():
            with self.subTest(code=code):
                self.assertEqual(heads(code), want)

    def test_comment_edges(self):
        cases = {
            "(a) ; (x": ["a"],                        # a line comment at end of input
            "#| |#(a)": ["a"],                        # a form right after a block comment
            "#||#(a)": ["a"],                         # an empty block comment
            "#| x(|# (a)": ["a"],                     # a parenthesis just inside |#
            "(c|#| (x) |# (d))": ["c|#|", "d"],       # a |# before the #| that opens
            "#| (x)": [],                             # an unterminated block comment
        }
        for code, want in cases.items():
            with self.subTest(code=code):
                self.assertEqual(heads(code), want)

    def test_character_edges(self):
        cases = {
            r"(a #\x(b))": ["a", "b"],
            r"(a #\( (b))": ["a", "b"],
            r"#\delete(b)": ["b"],
            r"#\xyz(b)": ["b"],
            r"(a) #\x": ["a"],                        # at end of input
        }
        for code, want in cases.items():
            with self.subTest(code=code):
                self.assertEqual(heads(code), want)

    def test_list_edges(self):
        cases = {
            "( a)": ["a"],
            "((a) b)": ["a"],
            "(a ())": ["a"],
            "(a) (": ["a"],                           # an open paren at end of input
            "(a (b": ["a", "b"],                      # a head at end of input
        }
        for code, want in cases.items():
            with self.subTest(code=code):
                self.assertEqual(heads(code), want)

    def test_an_empty_binder_form_is_not_a_crash(self):
        for code in ("(define)", "(lambda)", "(let loop)"):
            with self.subTest(code=code):
                self.assertEqual([h for _, _, h in unsafe.call_heads(code)],
                                 [code[1:-1].split()[0]])


class TestDatumEnd(unittest.TestCase):
    def test_ends(self):
        cases = {
            "abc": 3, "'a b": 2, '"" x': 2, '"ab" x': 4, r'"\\" x': 4,
            '"a" x': 3, r"#\a b": 3, r"#\( x": 3, "#(a b) c": 6, "(a (b) c) d": 9,
        }
        for code, want in cases.items():
            with self.subTest(code=code):
                self.assertEqual(unsafe.datum_end(code, 0), want)

    def test_skip_space(self):
        cases = {"  ": 2, "; x": 3, ";\n(a)": 2, " ;c\n x": 5}
        for code, want in cases.items():
            with self.subTest(code=code):
                self.assertEqual(unsafe._skip_space(code, 0), want)


class TestLoaders(unittest.TestCase):
    def write(self, text):
        d = tempfile.mkdtemp()
        path = os.path.join(d, "f")
        with open(path, "w") as f:
            f.write(text)
        return path

    def test_allowlist_drops_blank_and_comment_lines(self):
        path = self.write("car\n\n  ; a comment\ncdr\n")
        self.assertEqual(unsafe.load_allowlist(path), {"car", "cdr"})

    def test_signatures_with_no_leading_comment(self):
        path = self.write("((car . (-> Pair Any)) (f . (-> Number)) (g . (Foo String Bool))"
                          " (+ . (->* Number Number)))")
        self.assertEqual(unsafe.load_signatures(path), {"car": "Pair", "+": "Number"})

    def test_a_bare_atom_entry_is_rejected(self):
        path = self.write("((car . (-> Pair Any)) x)")
        with self.assertRaises(ValueError):
            unsafe.load_signatures(path)


class TestBinderEdges(unittest.TestCase):
    def test_a_define_with_a_docstring_is_a_binder(self):
        code = '(define (f n) "doc" (if (= n 0) 0 (f (- n 1))))'
        self.assertEqual(unsafe.mutate_termination(code),
                         '(define (f n) "doc" (if (= n 0) 0 (f n)))')

    def test_a_plain_let_is_not_a_binder(self):
        self.assertIsNone(unsafe.mutate_termination("(let ((x 1)) (g x))"))

    def test_a_list_first_argument_is_not_a_define_header(self):
        self.assertIsNone(unsafe.mutate_termination("(h (g x) (g (cdr x)))"))

    def test_a_one_character_first_argument_is_mutated(self):
        self.assertEqual(unsafe.mutate_parameters("(f x)", {"f": "Number"}), '(f "x")')


class TestTallyAsymmetric(unittest.TestCase):
    def test_accepted_and_other_are_not_swapped(self):
        rows = [{"model": "m", "operator": "whitelist", "check_status": s, "run": None}
                for s in ("accepted", "accepted", "error")]
        c = unsafe.tally(rows)[("m", "whitelist")]
        self.assertEqual((c["accepted"], c["other"]), (2, 1))


class TestMain(unittest.TestCase):
    FLAGS = {"--results": "r", "--model": "m", "--out": "o"}

    def test_each_flag_is_required(self):
        for missing in self.FLAGS:
            argv = [x for k, v in self.FLAGS.items() if k != missing for x in (k, v)]
            with self.subTest(missing=missing), mock.patch.object(unsafe, "seed_all") as seed, \
                    contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    unsafe.main(argv)
                seed.assert_not_called()

    def test_help_shows_the_docstring_summary(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            unsafe.main(["--help"])
        self.assertIn("Seeded unsafe programs", out.getvalue())


if __name__ == "__main__":
    unittest.main()
