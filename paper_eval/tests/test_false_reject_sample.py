"""Tests for paper_eval.false_reject_sample, HC-88's labelled false rejects.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import tempfile
import unittest

from paper_eval import false_reject_sample as s

WL = "WHITELIST VIOLATIONS:\n  - list-sort (unbound)\n1 violation(s) total."
TERM = "TERMINATION VIOLATIONS:\n  - loop\n1 violation(s) total."


def attempt(turn, status, passed, violations="", code="(define x 1)"):
    return {"turn": turn, "check_status": status, "accepted": status == "accepted",
            "passed": passed, "violations": violations, "code": code}


def task(name, *attempts):
    return {"name": name, "attempts": list(attempts)}


MODELS = {
    "m1": [task("T1", attempt(0, "rejected", True, WL, "(a)"), attempt(1, "rejected", True, WL)),
           task("T2", attempt(0, "rejected", False, WL)),
           task("T3", attempt(0, "accepted", True)),
           task("T4", attempt(0, "error", True))],
    "m0": [task("T1", attempt(0, "rejected", True, TERM, "(b)"))],
}


class TestPool(unittest.TestCase):
    def test_pool_is_turn_zero_rejected_and_passing_only(self):
        pool = s.pool(MODELS)
        self.assertEqual([(p["model"], p["task"]) for p in pool], [("m0", "T1"), ("m1", "T1")])

    def test_pool_carries_code_kinds_and_violations(self):
        p = s.pool(MODELS)[1]
        self.assertEqual((p["code"], p["kinds"], p["violations"]), ("(a)", "allowlist", WL))


class TestDraw(unittest.TestCase):
    def setUp(self):
        self.items = [{"model": "m", "task": f"T{i}"} for i in range(100)]

    def test_same_seed_same_sample(self):
        self.assertEqual(s.draw(self.items, 10, 7), s.draw(self.items, 10, 7))

    def test_different_seed_different_sample(self):
        self.assertNotEqual(s.draw(self.items, 10, 7), s.draw(self.items, 10, 8))

    def test_sample_has_no_repeats_and_is_numbered(self):
        got = s.draw(self.items, 10, 7)
        self.assertEqual(len({g["task"] for g in got}), 10)
        self.assertEqual([g["id"] for g in got], list(range(1, 11)))

    def test_seed_pins_the_exact_draw(self):
        self.assertEqual([g["task"] for g in s.draw(self.items, 3, 20261215)],
                         ["T45", "T15", "T62"])


class TestTally(unittest.TestCase):
    ROWS = [{"id": "1", "kinds": "whitelist", "label": "incomplete"},
            {"id": "2", "kinds": "termination", "label": "true"},
            {"id": "3", "kinds": "termination", "label": "incomplete"},
            {"id": "4", "kinds": "type", "label": "crash"}]

    def test_counts_per_label(self):
        self.assertEqual(s.counts(self.ROWS), {"true": 1, "crash": 1, "incomplete": 2})

    def test_unknown_label_is_refused(self):
        with self.assertRaises(ValueError):
            s.counts([{"id": "9", "kinds": "type", "label": "maybe"}])

    def test_table_lists_each_bucket_and_a_total(self):
        text = s.tally_table(self.ROWS)
        self.assertIn("| termination | 2 | 1 | 0 | 1 |", text)
        # The labels file says whitelist; the table uses the paper's word.
        self.assertIn("| allowlist | 1 | 0 | 0 | 1 |", text)
        self.assertIn("| all | 4 | 1 | 1 | 2 |", text)

    def test_table_separator_has_one_cell_per_column(self):
        self.assertEqual(s.tally_table(self.ROWS).splitlines()[1],
                         "| --- | --- | --- | --- | --- |")

    def test_interval_line_gives_rate_and_wilson_bounds(self):
        rows = [{"id": str(i), "kinds": "type", "label": "incomplete"} for i in range(49)]
        rows.append({"id": "49", "kinds": "type", "label": "true"})
        self.assertEqual(s._interval_line(rows),
                         "Incomplete: 49/50 (98%), Wilson 95% interval [89.5%, 99.6%].")

    def test_wilson_interval_brackets_the_rate(self):
        lo, hi = s.wilson(5, 50)
        self.assertLess(lo, 0.1)
        self.assertGreater(hi, 0.1)
        self.assertAlmostEqual(lo, 0.0435, places=3)
        self.assertAlmostEqual(hi, 0.2136, places=3)


class TestMain(unittest.TestCase):
    def _exits(self, argv):
        with contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(SystemExit):
                s.main(argv)

    def test_required_arguments_are_enforced(self):
        with tempfile.TemporaryDirectory() as d:
            x = os.path.join(d, "x")
            self._exits([])
            self._exits(["draw", "--results", d, "--out", x])
            self._exits(["draw", "--results", d, "--seed", "1"])
            self._exits(["tally", "--out", x])
            self._exits(["tally", "--labels", x])

    def test_help_names_the_module(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            s.main(["--help"])
        self.assertIn("Labelled sample of Tier A false rejects", out.getvalue())

    def test_draw_defaults_to_fifty(self):
        records = [task(f"T{i}", attempt(0, "rejected", True, WL)) for i in range(60)]
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "humaneval-m.jsonl"), "w") as f:
                f.writelines(json.dumps(r) + "\n" for r in records)
            out = os.path.join(d, "sample.jsonl")
            s.main(["draw", "--results", d, "--seed", "1", "--out", out])
            with open(out) as f:
                self.assertEqual(sum(1 for _ in f), 50)

    def test_tally_writes_table_then_interval(self):
        with tempfile.TemporaryDirectory() as d:
            labels, out = os.path.join(d, "l.tsv"), os.path.join(d, "o.md")
            with open(labels, "w") as f:
                f.write("id\tkinds\tlabel\n1\ttype\tincomplete\n2\ttype\ttrue\n")
            s.main(["tally", "--labels", labels, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertTrue(text.endswith("\n\nIncomplete: 1/2 (50%), Wilson 95% interval"
                                      " [9.5%, 90.5%].\n"))
        self.assertIn("| all | 2 | 1 | 0 | 1 |", text)

    def test_draw_writes_jsonl_with_seed(self):
        with tempfile.TemporaryDirectory() as d:
            for model, records in MODELS.items():
                with open(os.path.join(d, f"humaneval-{model}.jsonl"), "w") as f:
                    f.writelines(json.dumps(r) + "\n" for r in records)
            out = os.path.join(d, "sample.jsonl")
            s.main(["draw", "--results", d, "--n", "2", "--seed", "3", "--out", out])
            with open(out) as f:
                rows = [json.loads(line) for line in f]
        self.assertEqual(len(rows), 2)
        self.assertEqual({r["seed"] for r in rows}, {3})


if __name__ == "__main__":
    unittest.main()
