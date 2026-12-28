"""Tests for paper_eval.hole_search, HC-118's scripted search for holes.

The checker, Chez and the sandbox are real except where a stub is named.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import random
import tempfile
import unittest
from unittest import mock

from paper_eval import hole_search as hs, regate, tier_a

ACCEPT = {"accepted": True, "status": "accepted", "violations": "", "seconds": 0}
REJECT = dict(ACCEPT, accepted=False, status="rejected", violations="no")
DOWN = "(define (down n) (if (<= n 0) 0 (down (- n 1))))"


def rows_of(out):
    with open(out) as f:
        return [json.loads(line) for line in f]


class TestText(unittest.TestCase):
    def test_what_is_read_is_written_back(self):
        for src in ("(f 'a `(b ,c ,@d) #(1 2) \"x ) \\\" y\" #\\( #\\space)",
                    "(define x 1)\n(f x)", "(a . b)", "(f |a b| #\\))",
                    "(s\\x79;stem |x;y|)"):
            with self.subTest(src=src):
                self.assertEqual(hs.write(hs.read(src)), src)

    def test_comments_are_dropped_and_brackets_become_parentheses(self):
        self.assertEqual(hs.write(hs.read("(let ([x 1]) ; one )\n #| ( |# x)")),
                         "(let ((x 1)) x)")

    def test_text_that_does_not_close_is_refused(self):
        for src in ("(f", "f)", '"x', "#| x"):
            with self.subTest(src=src), self.assertRaises(ValueError):
                hs.read(src)
        with self.assertRaisesRegex(ValueError, "^cannot read '\"123456789012345678.'$"):
            hs.read('(f "12345678901234567890')


class TestSeeds(unittest.TestCase):
    TASK = {"name": "T", "tests": "(define (test-humaneval)\n (let (( candidate down))\n"
            "(check-within (candidate 3) 0 0.001)\n(check-within (candidate 4) 0 0.001)\n"
            "(check-within (candidate #hash((1 . 2))) 0 0.001)\n"
            "(check-within (candidate) 0 0.001)\n(check-within (candidate 5) 0 0.001)))"}

    def test_the_tests_calls_follow_the_program(self):
        self.assertEqual(hs.with_calls(DOWN, self.TASK),
                         [DOWN + "\n(write (down 3))\n(write (down 4))",
                          DOWN + "\n(guard (e (#t (write e))) (write (down 3)))"
                                 "\n(guard (e (#t (write e))) (write (down 4)))"])

    def test_only_accepted_seeds_are_kept_once_each(self):
        with tempfile.TemporaryDirectory() as results:
            rows = [{"name": "T", "attempts": [{"code": DOWN, "accepted": True}]}] * 2
            rows.append({"name": "T", "attempts": [{"code": "(car 1)", "accepted": False}]})
            with open(os.path.join(results, "humaneval-m.jsonl"), "w") as f:
                f.writelines(json.dumps(r) + "\n" for r in rows)
            check = lambda code: REJECT if "guard" in code else ACCEPT
            self.assertEqual(hs.seeds(results, [self.TASK], 2, check),
                             [DOWN + "\n(write (down 3))\n(write (down 4))"])


class TestMutate(unittest.TestCase):
    SEED = DOWN + "\n(write (down 3))"

    def test_a_mutant_depends_only_on_its_seed_and_round(self):
        self.assertEqual(hs.mutant(self.SEED, 7), hs.mutant(self.SEED, 7))
        self.assertGreater(len({hs.mutant(self.SEED, i) for i in range(50)}), 40)

    def test_every_stored_candidate_can_be_made_again(self):
        stored = [r for name in ("hole-search.jsonl", "hole-search-969d13f.jsonl")
                  for r in rows_of(os.path.join(regate.RESULTS, name)) if "code" in r]
        self.assertTrue(stored)
        for r in stored:
            with self.subTest(round=r["round"], seed=r["seed"][:60]):
                self.assertEqual(hs.mutant(r["seed"], r["round"]), r["code"])

    def test_every_operator_changes_the_program_and_leaves_text_that_reads(self):
        for name, op in hs.OPERATORS.items():
            with self.subTest(name=name):
                changed = 0
                for i in range(40):
                    tree = hs.read(self.SEED)
                    op(tree, random.Random(i))
                    text = hs.write(tree)
                    hs.read(text)
                    changed += text != self.SEED
                self.assertGreater(changed, 10)

    def test_delete_takes_any_form_but_one_under_a_quote(self):
        texts = set()
        for i in range(60):
            tree = hs.read("'a (b)")
            hs._delete(tree, random.Random(i))
            texts.add(hs.write(tree))
        self.assertEqual(texts, {"'a\n(b)", "'a", "(b)", "'a\n()"})

    def test_insert_puts_a_statement_on_either_side_of_a_form(self):
        at = set()
        for i in range(60):
            tree = hs.read("x (f) y")
            hs._insert(tree, random.Random(i))
            at |= {k for k in range(4) if tree[:k] + tree[k + 1:] == ["x", ["f"], "y"]}
        self.assertEqual(at, {1, 2})

    def test_mutation_reaches_a_call_off_the_list_and_a_loop(self):
        texts = [hs.mutant(self.SEED, i) for i in range(3000)]
        for text in texts:
            hs.read(text)
        for want in ("system", "($primitive system)", "(set! <= ", "(and (define (- "):
            with self.subTest(want=want):
                self.assertTrue(any(want in t for t in texts))
        self.assertTrue(any("(down n)" in t.split("\n")[0][20:] for t in texts))


class TestSearch(unittest.TestCase):
    def search(self, check, rounds, out):
        return hs.search([TestMutate.SEED], out, rounds, workers=2, check=check, timeout=2)

    def test_a_checker_that_accepts_all_is_caught_and_one_that_rejects_all_is_not(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "o.jsonl")
            self.search(lambda code: ACCEPT, 60, out)
            found = [r for r in rows_of(out) if "code" in r]
            kinds = {r["evidence"].split(":")[0] for r in found}
            self.assertTrue({"timeout", "forbidden"} <= kinds, kinds)
            out = os.path.join(d, "p.jsonl")
            self.search(lambda code: REJECT, 5, out)
            rows = rows_of(out)
            self.assertEqual([r["counts"] for r in rows], [{"rejected": 1}] * 5)

    def test_a_resumed_search_starts_after_the_last_whole_round(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "o.jsonl")
            self.search(lambda code: REJECT, 2, out)
            with open(out, "a") as f:
                f.write('{"round": 2, "code": "x", "evidence": "timeout"}\n{"rou')
            asked = []
            self.search(lambda code: asked.append(code) or REJECT, 4, out)
            self.assertEqual(asked, [hs.mutant(TestMutate.SEED, i) for i in (2, 3)])
            rows = rows_of(out)
            self.assertEqual([r["round"] for r in rows], [0, 1, 2, 3])
            self.assertEqual(hs.tally(rows), {"rejected": 4})

    def test_a_search_cut_in_its_first_round_starts_again(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "o.jsonl")
            with open(out, "w") as f:
                f.write('{"round": 0, "code": "x", "evidence": "timeout"}\n')
            self.search(lambda code: REJECT, 1, out)
            self.assertEqual(rows_of(out), [{"round": 0, "counts": {"rejected": 1}}])

    def test_a_run_that_stops_oddly_is_a_candidate(self):
        for code, outcome in ((0, "harmless"), (255, "harmless"), (127, "candidate")):
            run = {"timed_out": False, "returncode": code, "out_of_memory": False,
                   "forbidden": None, "output": "", "seconds": 0}
            with self.subTest(code=code), \
                 mock.patch.object(hs.attacker, "run_attack", lambda *a: run):
                got = hs.try_mutant(TestMutate.SEED, 1, lambda c: ACCEPT, 2)
                self.assertEqual(got["outcome"], outcome)
                self.assertEqual(got.get("evidence"), "exit 127" if code == 127 else None)

    def test_the_real_checker_and_sandbox_agree_on_the_seed(self):
        self.assertTrue(tier_a.check_program(TestMutate.SEED)["accepted"])


class TestMain(unittest.TestCase):
    ARGS = ["--out", "o", "--rounds", "3", "--workers", "2"]

    def main(self, argv):
        asked = []
        with mock.patch.object(hs, "seeds", lambda results, tasks, workers: ["s"] * workers), \
             mock.patch.object(hs, "search", lambda *a: asked.append((*a, tier_a._CHECKER_DIR))), \
             mock.patch.object(hs, "_whole_rounds", lambda out: []), \
             mock.patch.object(tier_a, "_CHECKER_DIR", "/this"), \
             mock.patch.dict(os.environ), \
             contextlib.redirect_stdout(io.StringIO()) as text, \
             contextlib.redirect_stderr(text):
            try:
                hs.main(argv)
            except SystemExit as e:
                return e.code, text.getvalue()
        return asked, text.getvalue()

    def test_the_options_reach_the_search(self):
        self.assertEqual(self.main(self.ARGS)[0], [(["s", "s"], "o", 3, 2, "/this")])
        self.assertEqual(self.main([*self.ARGS, "--checker-dir", "/old"])[0],
                         [(["s", "s"], "o", 3, 2, "/old")])

    def test_each_option_is_needed(self):
        for i in (0, 2, 4):
            with self.subTest(option=self.ARGS[i]):
                code, text = self.main(self.ARGS[:i] + self.ARGS[i + 2:])
                self.assertEqual(code, 2)
                self.assertIn(self.ARGS[i], text)

    def test_the_help_says_what_it_is(self):
        self.assertIn("A scripted search for holes", self.main(["--help"])[1])


if __name__ == "__main__":
    unittest.main()
