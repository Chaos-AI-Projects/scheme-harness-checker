"""Tests for paper_eval.panel_tables, HC-119's four-arm tables.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import tempfile
import unittest

from paper_eval import panel_tables as t


def attempt(status, passed, code="(f)"):
    return {"accepted": status == "accepted", "check_status": status,
            "violations": "", "passed": passed, "code": code}


def task(name, *attempts, error=None):
    return {"name": name, "attempts": [dict(a, turn=i) for i, a in enumerate(attempts)],
            "error": error}


def extra(name, sample, status, passed, error=None):
    row = {"name": name, "sample": sample, "error": error}
    return row if error else dict(row, **attempt(status, passed))


ACC, REJ = "accepted", "rejected"


def cells(line):
    return [c.strip() for c in line.strip("|").split("|")]


def rows(table):
    return [cells(line) for line in table.splitlines()[2:]]


class TestWilson(unittest.TestCase):
    def test_half_of_ten(self):
        lo, hi = t.wilson(5, 10)
        self.assertAlmostEqual(lo, 0.2366, places=4)
        self.assertAlmostEqual(hi, 0.7634, places=4)

    def test_all_of_ten_stays_inside_one(self):
        lo, hi = t.wilson(10, 10)
        self.assertAlmostEqual(lo, 0.7225, places=4)
        self.assertAlmostEqual(hi, 1.0, places=9)

    def test_rate_ci_shows_count_percent_and_interval(self):
        self.assertEqual(t.rate_ci(5, 10), "5/10 (50.0%) [23.7, 76.3]")
        self.assertEqual(t.rate_ci(0, 0), "0/0 (--)")


class TestPaired(unittest.TestCase):
    def test_counts_each_side_alone_and_the_gap_is_second_minus_first(self):
        pairs = [(True, False)] * 2 + [(False, True)] * 5 + [(True, True)] * 3
        row = t.paired_row("x", pairs)
        self.assertEqual(row[:5], ["x", 10, 2, 5, "+30.0"])
        self.assertEqual(row[6], "0.453")

    def test_no_pairs(self):
        self.assertEqual(t.paired_row("x", [])[:4], ["x", 0, 0, 0])


class TestArms(unittest.TestCase):
    def setUp(self):
        self.report = [task("a", attempt(ACC, True)),
                       task("b", attempt(REJ, True), attempt(ACC, True)),
                       task("c", attempt(REJ, False), attempt(REJ, True))]
        self.bare = [task("a", attempt(ACC, True)),
                     task("b", attempt(REJ, True), attempt(REJ, True)),
                     task("c", attempt(REJ, False), attempt(ACC, False))]
        self.rules = [task("a", attempt(ACC, True)),
                      task("b", attempt(ACC, True)),
                      task("c", attempt(REJ, True))]

    def test_success_table_has_the_three_scores_of_each_arm(self):
        got = rows(t.success_table({"report": self.report, "rules": self.rules}))
        self.assertEqual([r[0] for r in got], ["report", "rules"])
        self.assertTrue(got[0][2].startswith("2/3"))   # ungated: a, b
        self.assertTrue(got[0][3].startswith("1/3"))   # gated: a
        self.assertTrue(got[0][4].startswith("2/3"))   # repaired: a, b
        self.assertTrue(got[1][2].startswith("3/3"))
        self.assertTrue(got[1][3].startswith("2/3"))

    def test_first_reject_table_is_over_correct_first_programs(self):
        got = rows(t.first_reject_table(self.report, self.rules))
        self.assertTrue(got[0][1].startswith("1/2"))   # plain: b of a, b
        self.assertTrue(got[1][1].startswith("1/3"))   # rules: c of a, b, c

    def test_first_reject_pairs_only_tasks_both_first_programs_solve(self):
        self.assertEqual(t.first_reject_pairs(self.report, self.rules),
                         [(False, False), (True, False)])

    def test_checker_error_on_a_correct_program_is_not_a_rejection(self):
        report = [task("a", attempt("error", True))]
        self.assertTrue(rows(t.first_reject_table(report, report))[0][1].startswith("0/1"))

    def test_repair_table_is_over_tasks_whose_first_program_was_not_accepted(self):
        got = rows(t.repair_table(self.report, self.bare))
        self.assertTrue(got[0][1].startswith("1/2"))  # report accepts b
        self.assertTrue(got[0][2].startswith("1/2"))  # and it passes
        self.assertTrue(got[1][1].startswith("1/2"))  # bare accepts c
        self.assertTrue(got[1][2].startswith("0/2"))  # which fails its tests

    def test_repair_pairs_put_bare_first(self):
        self.assertEqual(t.repair_pairs(self.report, self.bare, "accepted"),
                         [(False, True), (True, False)])
        self.assertEqual(t.repair_pairs(self.report, self.bare, "gated3"),
                         [(False, True), (False, False)])

    def test_repair_pairs_refuse_runs_with_different_first_programs(self):
        self.bare[1]["attempts"][0]["code"] = "(g)"
        with self.assertRaisesRegex(ValueError, "b"):
            t.repair_pairs(self.report, self.bare, "gated3")


class TestTries(unittest.TestCase):
    def setUp(self):
        self.report = [task("a", attempt(REJ, False), attempt(ACC, True)),
                       task("b", attempt(ACC, True)),
                       task("c", attempt(REJ, True), attempt(REJ, True))]
        self.extra = [extra("a", 1, REJ, False), extra("a", 2, REJ, False),
                      extra("a", 3, ACC, False),
                      extra("b", 1, ACC, False), extra("b", 2, ACC, False),
                      extra("b", 3, ACC, False),
                      extra("c", 1, REJ, False), extra("c", 2, ACC, True)]

    def test_a_task_lacking_a_sample_is_left_out(self):
        self.assertEqual([o["name"] for o in t.tries(self.report, self.extra)], ["a", "b"])

    def test_the_first_sample_is_needed_too(self):
        rest = [r for r in self.extra if (r["name"], r["sample"]) != ("a", 1)]
        self.assertEqual([o["name"] for o in t.tries(self.report, rest)], ["b"])

    def test_an_errored_sample_does_not_count_as_a_program(self):
        got = t.tries(self.report, self.extra + [extra("c", 3, None, None, error="x")])
        self.assertEqual([o["name"] for o in got], ["a", "b"])

    def test_scores(self):
        a, b, c = t.tries(self.report, self.extra + [extra("c", 3, ACC, False)])
        self.assertEqual((a["first"], a["any4"], a["pick4"], a["gated3"]),
                         (False, False, False, True))
        self.assertEqual((b["first"], b["any4"], b["pick4"], b["gated3"]),
                         (True, True, True, True))
        # c: the first program passes but is rejected; the pick is sample 2.
        self.assertEqual((c["first"], c["any4"], c["pick4"], c["gated3"]),
                         (True, True, True, False))

    def test_sample_table_scores_each_draw_alone(self):
        got = rows(t.sample_table(self.report, self.extra + [extra("c", 3, ACC, False)]))
        self.assertEqual([r[0] for r in got], ["1", "2", "3", "4"])
        self.assertTrue(got[0][1].startswith("2/3"))
        self.assertTrue(got[0][2].startswith("1/2"))
        self.assertTrue(got[2][1].startswith("1/3"))


class TestSpendAndErrors(unittest.TestCase):
    def test_spend_table_sums_a_cell_and_ignores_the_attacker(self):
        ledger = [{"cell": "hc119-report", "tokens_in": 10, "tokens_out": 5, "usd": 1.0},
                  {"cell": "hc119-report", "tokens_in": 1, "tokens_out": 2, "usd": 0.5},
                  {"cell": "attack-opus", "tokens_in": 9, "tokens_out": 9, "usd": 9.0}]
        got = rows(t.spend_table(ledger))
        self.assertEqual(got[0], ["report", "2", "11", "7", "$1.50", "$5.78"])
        self.assertEqual(got[-1], ["all", "2", "11", "7", "$1.50", "$21.36"])

    def test_error_list_names_the_arm_the_task_and_the_error(self):
        arms = {"report": [task("a", error="boom")], "bare": [task("b", attempt(ACC, True))]}
        text = t.error_list(arms, [extra("c", 2, None, None, error="late")])
        self.assertEqual(text, "- report, a: boom\n- extra, c sample 2: late")

    def test_no_errors(self):
        self.assertEqual(t.error_list({"report": []}, []), "None.")


class TestMain(unittest.TestCase):
    def _exit(self, argv, stream):
        said = io.StringIO()
        with stream(said), self.assertRaises(SystemExit) as stop:
            t.main(argv)
        return stop.exception.code, said.getvalue()

    def test_out_is_required(self):
        code, said = self._exit([], contextlib.redirect_stderr)
        self.assertEqual(code, 2)
        self.assertIn("--out", said)

    def test_help_says_what_it_makes(self):
        code, said = self._exit(["--help"], contextlib.redirect_stdout)
        self.assertEqual(code, 0)
        self.assertIn("four Tier A arms", said)

    def test_writes_every_section_from_the_four_files(self):
        with tempfile.TemporaryDirectory() as d:
            files = {"report": [task("a", attempt(ACC, True))],
                     "bare": [task("a", attempt(ACC, True))],
                     "rules": [task("a", attempt(ACC, True))],
                     "extra": [extra("a", i, ACC, True) for i in (1, 2, 3)]}
            for name, recs in files.items():
                with open(os.path.join(d, f"hc119-{name}.jsonl"), "w") as f:
                    f.writelines(json.dumps(r) + "\n" for r in recs)
            with open(os.path.join(d, "hc113-spend.jsonl"), "w") as f:
                f.write(json.dumps({"cell": "hc119-bare", "tokens_in": 1, "tokens_out": 1,
                                    "usd": 0.25}) + "\n")
            out = os.path.join(d, "out.md")
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertEqual(text.count("\n## "), 6)
        self.assertIn("$0.25", text)


if __name__ == "__main__":
    unittest.main()
