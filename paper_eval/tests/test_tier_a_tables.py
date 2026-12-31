"""Tests for paper_eval.tier_a_tables, HC-75's Tier A scoring tables.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import tempfile
import unittest

from paper_eval import tier_a_tables as t


def attempt(status, passed, violations=None, seconds=0.5, turn=0):
    return {"turn": turn, "accepted": status == "accepted", "check_status": status,
            "violations": "" if status == "accepted" else (violations or "x"),
            "check_seconds": seconds, "passed": passed}


def task(name, *attempts, error=None):
    return {"name": name, "attempts": [dict(a, turn=i) for i, a in enumerate(attempts)],
            "error": error}


WL = "WHITELIST VIOLATIONS:\n  - make-hashtable (unbound)\n1 violation(s) total."
TERM = "TERMINATION VIOLATIONS:\n  - loop\n1 violation(s) total."
BOTH = "WHITELIST VIOLATIONS:\n  - f\nTERMINATION VIOLATIONS:\n  - g\n2 violation(s) total."


class TestOutcome(unittest.TestCase):
    def test_accepted_and_passed_at_turn_zero_passes_everything(self):
        o = t.outcome(task("T", attempt("accepted", True)))
        self.assertEqual((o["ungated"], o["gated0"], o["gated3"], o["repairs"]),
                         (True, True, True, 0))

    def test_rejected_but_passing_turn_zero_counts_ungated_only(self):
        o = t.outcome(task("T", attempt("rejected", True, WL), attempt("rejected", True, WL),
                           attempt("rejected", False, WL), attempt("rejected", True, WL)))
        self.assertEqual((o["ungated"], o["gated0"], o["gated3"], o["repairs"]),
                         (True, False, False, None))

    def test_repair_that_is_accepted_and_passes_counts_gated3(self):
        o = t.outcome(task("T", attempt("rejected", False, WL), attempt("accepted", True)))
        self.assertEqual((o["ungated"], o["gated0"], o["gated3"], o["repairs"]),
                         (False, False, True, 1))

    def test_accepted_but_failing_is_not_a_pass_yet_still_costs_its_repairs(self):
        o = t.outcome(task("T", attempt("rejected", True, WL), attempt("rejected", True, WL),
                           attempt("accepted", False)))
        self.assertEqual((o["ungated"], o["gated0"], o["gated3"], o["repairs"]),
                         (True, False, False, 2))

    def test_model_error_with_no_attempts_fails_everything(self):
        o = t.outcome(task("T", error="TimeoutError: timed out"))
        self.assertEqual((o["ungated"], o["gated0"], o["gated3"], o["repairs"]),
                         (False, False, False, None))
        self.assertEqual(o["error"], "TimeoutError: timed out")

    def test_model_error_mid_repair_keeps_turn_zero_and_fails_gated3(self):
        o = t.outcome(task("T", attempt("rejected", True, WL), error="TimeoutError: timed out"))
        self.assertEqual((o["ungated"], o["gated0"], o["gated3"]), (True, False, False))


class TestLastRowPerTask(unittest.TestCase):
    def test_a_later_row_for_the_same_task_replaces_the_earlier(self):
        rows = [task("A", error="TimeoutError: timed out"), task("B", attempt("accepted", True)),
                task("A", attempt("accepted", True))]
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "humaneval-m.jsonl")
            with open(path, "w") as f:
                f.write("\n".join(json.dumps(r) for r in rows) + "\n")
            got = t.load(path)
        self.assertEqual([r["name"] for r in got], ["A", "B"])
        self.assertIsNone(got[0]["error"])


class TestMcNemar(unittest.TestCase):
    def test_no_discordant_pairs_is_p_one(self):
        self.assertEqual(t.mcnemar_p(0, 0), 1.0)

    def test_exact_two_sided_binomial(self):
        # n=10, k<=1: (1 + 10) / 1024, doubled.
        self.assertAlmostEqual(t.mcnemar_p(1, 9), 22 / 1024)
        self.assertAlmostEqual(t.mcnemar_p(9, 1), 22 / 1024)

    def test_balanced_split_is_capped_at_one(self):
        self.assertEqual(t.mcnemar_p(3, 3), 1.0)

    def test_p_below_a_thousandth_prints_as_a_bound(self):
        self.assertEqual(t.format_p(0.0004), "<0.001")
        self.assertEqual(t.format_p(0.001), "0.001")
        self.assertEqual(t.format_p(0.7539), "0.754")


class TestPairedCI(unittest.TestCase):
    def test_agresti_min_interval_around_the_raw_gap(self):
        # 100 pairs: 10 ungated-only, 30 gated-only. Raw gap +0.20.
        gap, lo, hi = t.paired_gap(n=100, ungated_only=10, gated_only=30)
        self.assertAlmostEqual(gap, 0.20)
        # Adjusted: b'=10.5, c'=30.5, N'=102, d'=20/102,
        # var=(41 - (20)**2/102)/102**2.
        d = 20 / 102
        se = ((41 - 400 / 102) ** 0.5) / 102
        self.assertAlmostEqual(lo, d - 1.96 * se)
        self.assertAlmostEqual(hi, d + 1.96 * se)

    def test_no_discordant_pairs_still_has_width(self):
        gap, lo, hi = t.paired_gap(n=50, ungated_only=0, gated_only=0)
        self.assertEqual(gap, 0.0)
        self.assertLess(lo, 0.0)
        self.assertGreater(hi, 0.0)


class TestKinds(unittest.TestCase):
    def test_each_header_maps_to_a_short_name_in_fixed_order(self):
        self.assertEqual(t.kinds(BOTH), "allowlist + termination")
        self.assertEqual(t.kinds("TYPE ERRORS:\n  - x\nCONSTRAINT ERRORS:\n  - y"),
                         "type + constraint")

    def test_text_with_no_header_is_unclassified(self):
        self.assertEqual(t.kinds("something odd"), "unclassified")


class TestPercentile(unittest.TestCase):
    def test_nearest_rank(self):
        xs = list(range(1, 21))
        self.assertEqual(t.percentile(xs, 50), 10)
        self.assertEqual(t.percentile(xs, 95), 19)
        self.assertEqual(t.percentile(list(range(1, 22)), 95), 20)
        self.assertEqual(t.percentile([3.0, 1.0], 50), 1.0)
        self.assertEqual(t.percentile([7.0], 95), 7.0)
        # Rank exactly 101: a divisor off by one lands on 100.
        self.assertEqual(t.percentile(list(range(1, 203)), 50), 101)


MODELS = {
    "m1": [task("A", attempt("accepted", True)),
           task("B", attempt("rejected", True, WL), attempt("accepted", True)),
           task("C", attempt("rejected", False, TERM), attempt("rejected", True, BOTH),
                attempt("error", False, "Exception in read: eof"), attempt("rejected", False, TERM)),
           task("D", error="TimeoutError: timed out")],
    "m2": [task("A", attempt("rejected", False, WL), attempt("accepted", True, seconds=2.0))],
}


class TestTables(unittest.TestCase):
    def test_success_table_one_row_per_model_then_all(self):
        lines = t.success_table(MODELS).splitlines()
        self.assertEqual(lines[0], "| model | tasks | ungated pass@1 | gated@0 | gated@3"
                                   " | model errors |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- | --- | --- |")
        self.assertEqual(lines[2], "| m1 | 4 | 2/4 (50.0%) | 1/4 (25.0%) | 2/4 (50.0%) | 1 |")
        self.assertEqual(lines[3], "| m2 | 1 | 0/1 (0.0%) | 0/1 (0.0%) | 1/1 (100.0%) | 0 |")
        self.assertEqual(lines[4], "| all | 5 | 2/5 (40.0%) | 1/5 (20.0%) | 3/5 (60.0%) | 1 |")
        self.assertEqual(len(lines), 5)

    def test_all_leaves_out_a_run_its_rerun_replaced(self):
        # HC-98: OrcaRouter Opus keeps its row, but the all row counts only the direct rerun
        models = {"anthropic-claude-opus-5.5": MODELS["m1"],
                  "claude-opus-5-5-direct": MODELS["m2"], "m2": MODELS["m2"]}
        lines = t.success_table(models).splitlines()
        self.assertEqual(lines[2], "| anthropic-claude-opus-5.5 | 4 | 2/4 (50.0%) | 1/4 (25.0%)"
                                   " | 2/4 (50.0%) | 1 |")
        self.assertEqual(lines[-1], "| all | 2 | 0/2 (0.0%) | 0/2 (0.0%) | 2/2 (100.0%) | 0 |")

    def test_all_leaves_out_a_resumed_run_its_rerun_replaced(self):
        models = {"anthropic-claude-opus-5.5-r10": MODELS["m1"],
                  "claude-opus-5-5-direct-r10": MODELS["m2"]}
        self.assertEqual([label for label, _ in t._labelled(models)][-1], "all")
        self.assertEqual(t._labelled(models)[-1][1], MODELS["m2"])

    def test_bucket_only_a_replaced_run_hit_counts_zero_under_all(self):
        # m1's two false rejects belong to the run the all row leaves out
        models = {"anthropic-claude-opus-5.5": MODELS["m1"], "claude-opus-5-5-direct": MODELS["m2"]}
        lines = t.bucket_table(models).splitlines()
        self.assertEqual(lines[0], "| violation kinds | anthropic-claude-opus-5.5"
                                   " | claude-opus-5-5-direct | all |")
        self.assertIn("| allowlist | 1 | 0 | 0 |", lines)
        self.assertIn("| allowlist + termination | 1 | 0 | 0 |", lines)

    def test_bucket_only_a_replaced_run_hit_sorts_after_a_counted_one(self):
        models = {"anthropic-claude-opus-5.5": [task("A", attempt("rejected", True, TERM),
                                                     attempt("accepted", True))],
                  "claude-opus-5-5-direct": [task("A", attempt("rejected", True, WL),
                                                  attempt("accepted", True))]}
        lines = t.bucket_table(models).splitlines()
        self.assertEqual(lines[2:], ["| allowlist | 0 | 1 | 1 |", "| termination | 1 | 0 | 0 |"])

    def test_all_keeps_a_run_whose_rerun_is_absent(self):
        models = {"anthropic-claude-opus-5.5": MODELS["m1"], "m2": MODELS["m2"]}
        self.assertEqual(t._labelled(models)[-1][1], MODELS["m1"] + MODELS["m2"])

    def test_gap_table_pairs_each_gate_with_ungated(self):
        lines = t.gap_table(MODELS).splitlines()
        self.assertEqual(lines[0], "| model | comparison | ungated only | gated only"
                                   " | gap (pp) | 95% CI (pp) | McNemar p |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- | --- | --- | --- |")
        # m1 gated@0: B ungated-only, no gated-only; gap -25.0.
        self.assertTrue(lines[2].startswith("| m1 | gated@0 | 1 | 0 | -25.0 | ["), lines[2])
        self.assertTrue(lines[2].endswith("| 1.000 |"), lines[2])
        # m1 gated@3: no discordant pairs.
        self.assertTrue(lines[3].startswith("| m1 | gated@3 | 0 | 0 | +0.0 | ["), lines[3])
        self.assertTrue(lines[5].startswith("| m2 | gated@3 | 0 | 1 | +100.0 | ["), lines[5])
        self.assertEqual(len(lines), 6)

    def test_false_reject_table_counts_passing_programs_over_every_attempt(self):
        lines = t.false_reject_table(MODELS).splitlines()
        self.assertEqual(lines[0], "| model | passing programs | accepted | false reject"
                                   " | turn-0 false reject | passed but check errored"
                                   " | passed but check timed out |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- | --- | --- | --- |")
        # m1 passing: A0, B0, B1, C1. Rejected: B0, C1. Turn 0 passing: A0, B0.
        self.assertEqual(lines[2], "| m1 | 4 | 2 | 2/4 (50.0%) | 1/2 (50.0%) | 0 | 0 |")
        self.assertEqual(lines[3], "| m2 | 1 | 1 | 0/1 (0.0%) | 0/0 (--) | 0 | 0 |")
        self.assertEqual(lines[4], "| all | 5 | 3 | 2/5 (40.0%) | 1/2 (50.0%) | 0 | 0 |")

    def test_checker_error_on_a_passing_program_is_its_own_column(self):
        rows = {"m": [task("A", attempt("error", True, "Exception in read: eof"),
                           attempt("timeout", True, "checker timed out"))]}
        lines = t.false_reject_table(rows).splitlines()
        self.assertEqual(lines[2], "| m | 2 | 0 | 0/2 (0.0%) | 0/1 (0.0%) | 1 | 1 |")

    def test_verdict_table_counts_errors_on_programs_that_failed(self):
        # HC-135: an unreadable program never passes its tests, so a table over passing
        # programs shows 0 errors however many checks errored.
        lines = t.verdict_table(MODELS).splitlines()
        self.assertEqual(lines[0], "| model | checks | accepted | rejected | unreadable program"
                                   " | other checker error | checker timeout"
                                   " | repairs after an error or timeout"
                                   " | never accepted, last check errored or timed out"
                                   " | never accepted, every check errored or timed out |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        self.assertEqual(lines[2], "| m1 | 7 | 2 | 4 | 1 | 0 | 0 | 1/4 (25.0%) | 0/1 (0.0%)"
                                   " | 0/1 (0.0%) |")
        self.assertEqual(lines[3], "| m2 | 2 | 1 | 1 | 0 | 0 | 0 | 0/1 (0.0%) | 0/0 (--)"
                                   " | 0/0 (--) |")
        self.assertEqual(lines[4], "| all | 9 | 3 | 5 | 1 | 0 | 0 | 1/5 (20.0%) | 0/1 (0.0%)"
                                   " | 0/1 (0.0%) |")
        self.assertEqual(len(lines), 5)

    def test_verdict_table_splits_reader_errors_from_other_errors_and_timeouts(self):
        read, header = "Exception in read: eof", "READER ERROR:\n  - eof"
        crash = "WHITELIST VIOLATIONS:\n  - f\nException in filter: loop is not a proper list"
        rows = {"m": [
            # never accepted, every check without a verdict, last a timeout
            task("A", attempt("error", False, read), attempt("error", False, header),
                 attempt("error", False, crash), attempt("timeout", False, "checker timed out")),
            # never accepted, last errored, but one check gave a verdict
            task("B", attempt("rejected", False, WL), attempt("error", False, read)),
            # never accepted, an error that is not the last check
            task("C", attempt("error", False, read), attempt("rejected", False, WL)),
            # a task ended by a model error is not a never-accepted task
            task("D", attempt("error", False, read), error="TimeoutError: x"),
            task("E", attempt("error", False, read), attempt("accepted", True))]}
        # Repairs: A 3, B 1, C 1, E 1. After an error: A 3, C 1, E 1.
        self.assertEqual(t.verdict_table(rows).splitlines()[2],
                         "| m | 11 | 1 | 2 | 6 | 1 | 1 | 5/6 (83.3%) | 2/3 (66.7%) | 1/3 (33.3%) |")

    def test_no_note_says_every_repair_got_violations(self):
        # HC-135: a repair after an errored check was prompted with the error's text
        success = next(note for title, _, note in t.SECTIONS if title == "Task success")
        self.assertIn("the checker's report, or its error text when the check errored", success)
        self.assertIn("that checker's report or error text", t.REGATE_NOTE)

    def test_bucket_table_partitions_false_rejects_by_kind_combination(self):
        lines = t.bucket_table(MODELS).splitlines()
        self.assertEqual(lines[0], "| violation kinds | m1 | m2 | all |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- |")
        self.assertEqual(lines[2:], ["| allowlist | 1 | 0 | 1 |",
                                     "| allowlist + termination | 1 | 0 | 1 |"])

    def test_a_panel_row_follows_all_only_when_all_holds_more_than_the_panel(self):
        one = [task("A", attempt("accepted", True))]
        panel = {m: one for m in t.PANEL}
        self.assertEqual([label for label, _ in t._labelled(panel)], [*sorted(t.PANEL), "all"])
        rows = dict(t._labelled({**panel, "z": one}))
        self.assertEqual((len(rows["all"]), len(rows["preprint panel"])), (6, 5))
        rows = dict(t._labelled({**panel, "anthropic-claude-opus-5.5": one}))
        self.assertNotIn("preprint panel", rows)
        self.assertNotIn("preprint panel", dict(t._labelled({m: one for m in t.PANEL_R10})))

    def test_main_names_the_panel_only_when_its_row_is_there(self):
        for extra in ([], ["z"]):
            with tempfile.TemporaryDirectory() as d:
                for m in [*t.PANEL, *extra]:
                    with open(os.path.join(d, f"humaneval-{m}.jsonl"), "w") as f:
                        f.write(json.dumps(task("A", attempt("accepted", True))) + "\n")
                out = os.path.join(d, "t.md")
                t.main(["--results", d, "--out", out])
                with open(out) as f:
                    text = f.read()
            self.assertEqual(text.startswith("The preprint panel row pools the five runs"),
                             bool(extra))
            self.assertEqual("| preprint panel | 5 | 5/5 (100.0%)" in text, bool(extra))

    def test_repair_table_counts_turns_to_acceptance(self):
        lines = t.repair_table(MODELS).splitlines()
        self.assertEqual(lines[0], "| model | accepted at 0 | 1 | 2 | 3 | never accepted"
                                   " | model error | mean repairs when accepted | repairs per task |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        self.assertEqual(lines[2], "| m1 | 1 | 1 | 0 | 0 | 1 | 1 | 0.50 | 1.00 |")
        self.assertEqual(lines[3], "| m2 | 0 | 1 | 0 | 0 | 0 | 0 | 1.00 | 1.00 |")

    def test_repairs_per_task_counts_the_repairs_of_tasks_never_accepted(self):
        # HC-135: a mean over accepted tasks alone made the model with the most lost tasks
        # look cheap. A: 1 repair, accepted. B: 3, never accepted. C: 1, then a model error.
        # D: a model error before any program, so 0 and not -1.
        rows = {"m": [task("A", attempt("rejected", True, WL), attempt("accepted", True)),
                      task("B", *[attempt("rejected", False, WL)] * 4),
                      task("C", *[attempt("rejected", False, WL)] * 2, error="TimeoutError: x"),
                      task("D", error="TimeoutError: x")]}
        self.assertEqual(t.repair_table(rows).splitlines()[2],
                         "| m | 0 | 1 | 0 | 0 | 1 | 2 | 1.00 | 1.25 |")

    def test_model_errors_and_never_accepted_are_separate_columns(self):
        rows = {"m": [task("A", error="TimeoutError: timed out"),
                      task("B", attempt("rejected", True, WL), error="TimeoutError: timed out"),
                      task("C", attempt("rejected", True, WL))]}
        self.assertEqual(t.repair_table(rows).splitlines()[2],
                         "| m | 0 | 0 | 0 | 0 | 1 | 2 | -- | 0.00 |")

    def test_latency_table_reports_p50_p95_seconds(self):
        lines = t.latency_table(MODELS).splitlines()
        self.assertEqual(lines[0], "| model | checks | p50 (s) | p95 (s) |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- |")
        self.assertEqual(lines[2], "| m1 | 7 | 0.50 | 0.50 |")
        self.assertEqual(lines[3], "| m2 | 2 | 0.50 | 2.00 |")
        self.assertEqual(lines[4], "| all | 9 | 0.50 | 2.00 |")

    def test_latency_p95_is_the_nineteenth_of_twenty(self):
        secs = iter(range(1, 21))
        rows = {"m": [task(n, *(attempt("rejected", False, WL, seconds=next(secs))
                                for _ in range(4))) for n in "ABCDE"]}
        self.assertEqual(t.latency_table(rows).splitlines()[2], "| m | 20 | 10.00 | 19.00 |")

    def test_counts_over_a_thousand_carry_a_comma(self):
        rows = {"m": [task(str(i), attempt("accepted", True)) for i in range(1000)]}
        self.assertEqual(t.latency_table(rows).splitlines()[2], "| m | 1,000 | 0.50 | 0.50 |")
        self.assertTrue(t.false_reject_table(rows).splitlines()[2].startswith(
            "| m | 1,000 | 1,000 |"))
        self.assertTrue(t.success_table(rows).splitlines()[2].startswith("| m | 1,000 |"))

    def test_error_list_names_each_errored_task(self):
        self.assertEqual(t.error_list(MODELS),
                         "- m1, TimeoutError: timed out (1): D")

    def test_error_list_when_none(self):
        self.assertEqual(t.error_list({"m": [task("A", attempt("accepted", True))]}),
                         "No model errors.")


class TestCommittedTables(unittest.TestCase):
    def test_every_section_of_the_committed_file_is_what_the_code_writes_now(self):
        # HC-135: a note edited after the last regeneration left the committed file stale.
        results = os.path.join(os.path.dirname(t.__file__), "results")
        with open(os.path.join(results, "tier-a-tables.md")) as f:
            committed = f.read()

        def load(names):
            return {m: t.load(os.path.join(results, f"humaneval-{m}.jsonl")) for m in names}

        models = load([*t.PANEL, "anthropic-claude-opus-5.5", "qwen-qwen3.5-27b"])
        resumed = {m: t.mark_reasked(rows, models[t.RESUMED.sub("", m)])
                   for m, rows in load(t.RESUMED_HOSTS).items()}
        for sections, runs in ((t.SECTIONS, models), (t.curve_sections(resumed), resumed)):
            for title, fn, note in sections:
                with self.subTest(title=title):
                    self.assertIn(f"\n\n{fn(runs)}\n\n{note}\n", committed)
        self.assertIn(t.REGATE_NOTE, committed)


class TestRegate(unittest.TestCase):
    TSV = ("file\ttask\tturn\trun-time\tre-gated\tflipped by\tpassed\n"
           "humaneval-m1.jsonl\tT1\t0\trejected\taccepted\tHC-1 abc\tP\n"
           "prompted-m2.jsonl\tT3\tescape\terror\trejected\tHC-2 def\t-\n"
           "humaneval-m1.jsonl\tT2\t2\taccepted\trejected\tHC-2 def\tF\n"
           "humaneval-m2.jsonl\tT4\t1\trejected\taccepted\tHC-1 abc\tF\n")

    def write(self, d):
        path = os.path.join(d, t.REGATE)
        with open(path, "w") as f:
            f.write(self.TSV)
        return path

    def test_one_row_per_changed_verdict_then_counts_by_direction(self):
        # T3 precedes T2, so a tie in count must fall back to the direction's name.
        with tempfile.TemporaryDirectory() as d:
            text = t.regate_table(t.load_regate(self.write(d)))
        self.assertIn("| prompted-m2.jsonl | T3 | escape | error | rejected | HC-2 def | - |", text)
        self.assertIn("| humaneval-m1.jsonl | T2 | 2 | accepted | rejected | HC-2 def | F |", text)
        self.assertIn("4 verdicts differ: rejected -> accepted 2, accepted -> rejected 1,"
                      " error -> rejected 1.", text)

    def test_main_renders_the_regate_section_only_when_the_list_exists(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "humaneval-m1.jsonl"), "w") as f:
                f.write("\n".join(json.dumps(r) for r in MODELS["m1"]) + "\n")
            out = os.path.join(d, "out.md")
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                self.assertNotIn("## Re-gated at the current checker", f.read())
            self.write(d)
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertIn("## Re-gated at the current checker\n", text)
        self.assertIn("run-time verdicts", text)

    def test_note_names_the_checker_the_committed_list_was_computed_at(self):
        # HC-99: the list was recomputed at cdacc07 (HC-94), the last checker change.
        # A note naming an older commit tells a reader the list predates fixes it covers.
        committed = os.path.join(os.path.dirname(t.__file__), "results", t.REGATE)
        fixes = {r["flipped by"].split()[-1] for r in t.load_regate(committed)}
        self.assertIn("cdacc07", fixes)
        self.assertIn("checker at commit cdacc07", t.REGATE_NOTE)
        self.assertNotIn("7bd614f", t.REGATE_NOTE)


def rejected_then(k, *rest):
    """k rejections, then the given attempts."""
    return [attempt("rejected", True, WL) for _ in range(k)] + list(rest)


RESUMED = {
    "m1-r10": [task("A", attempt("accepted", True)),
               task("B", *rejected_then(4, attempt("accepted", True))),
               task("C", *rejected_then(7, attempt("accepted", False))),
               task("D", *rejected_then(11)),
               task("E", attempt("accepted", False))],
}


class TestCurve(unittest.TestCase):
    def test_within_counts_an_accept_only_inside_the_repair_budget(self):
        b = task("B", *rejected_then(4, attempt("accepted", True)))
        self.assertEqual(t.within(b, 3), (False, False))
        self.assertEqual(t.within(b, 4), (True, True))
        self.assertEqual(t.within(b, 5), (True, True))

    def test_within_accepted_but_failing_is_accepted_not_solved(self):
        self.assertEqual(t.within(task("E", attempt("accepted", False)), 0), (True, False))

    def test_curve_table_accept_and_solve_at_r3_r5_r10(self):
        lines = t.curve_table(RESUMED).splitlines()
        self.assertEqual(lines[0], "| model | tasks | accepted r3 | accepted r5 | accepted r10"
                                   " | solved r3 | solved r5 | solved r10"
                                   " | re-asked after a model error |")
        self.assertEqual(lines[1], "| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        self.assertEqual(lines[2], "| m1-r10 | 5 | 2/5 (40.0%) | 3/5 (60.0%) | 4/5 (80.0%)"
                                   " | 1/5 (20.0%) | 2/5 (40.0%) | 2/5 (40.0%) | 0 |")

    def test_curve_table_counts_tasks_re_asked_after_a_model_error(self):
        records = [dict(r, reasked=r["name"] in "CD") for r in RESUMED["m1-r10"]]
        line = t.curve_table({"m1-r10": records}).splitlines()[2]
        self.assertTrue(line.endswith(" | 2 |"), line)

    def test_curve_gap_pairs_solved_at_r10_with_ungated(self):
        lines = t.curve_gap_table(RESUMED).splitlines()
        self.assertEqual(lines[0], "| model | comparison | ungated only | gated only | gap (pp)"
                                   " | 95% CI (pp) | McNemar p |")
        # ungated: A, B, C, D pass turn 0; solved r10: A, B
        self.assertTrue(lines[2].startswith("| m1-r10 | gated@10 | 2 | 0 | -40.0 |"), lines[2])
        self.assertEqual(lines[1], "| --- | --- | --- | --- | --- | --- | --- |")

    def test_curve_gap_counts_ungated_only_apart_from_solved_by_both(self):
        # A, B solved by both arms; C ungated only
        lines = t.curve_gap_table({"m": RESUMED["m1-r10"][:3]}).splitlines()
        self.assertTrue(lines[2].startswith("| m | gated@10 | 1 | 0 | -33.3 |"), lines[2])

    def test_repair_table_widens_to_the_longest_repair_run(self):
        lines = t.repair_table(RESUMED).splitlines()
        self.assertEqual(lines[0], "| model | accepted at 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7"
                                   " | never accepted | model error | mean repairs when accepted"
                                   " | repairs per task |")
        self.assertEqual(lines[2], "| m1-r10 | 2 | 0 | 0 | 0 | 1 | 0 | 0 | 1 | 1 | 0 | 2.75 | 4.20 |")

    def test_main_keeps_resumed_files_out_of_the_r3_tables(self):
        with tempfile.TemporaryDirectory() as d:
            for model, rows in {**MODELS, **RESUMED}.items():
                with open(os.path.join(d, f"humaneval-{model}.jsonl"), "w") as f:
                    f.write("\n".join(json.dumps(r) for r in rows) + "\n")
            out = os.path.join(d, "out.md")
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        before, more = text.split("## More repairs\n")
        self.assertNotIn("m1-r10", before.split("No .done marker")[0])
        self.assertIn("| m1-r10 | 5 | 2/5 (40.0%)", more)
        # m1's gated@3 run of D ended in a model error, so the r10 run asked D again
        self.assertIn("| 2/5 (40.0%) | 1 |\n", more)
        self.assertIn("| m1-r10 | gated@10 |", more)
        self.assertIn("## Checker verdicts at r10\n", more)
        self.assertIn("## Repair turns at r10\n", more)
        # Tier A records carry no model field, so only the note can name the hosts (HC-97)
        # and a file the notes do not know must say so rather than borrow another file's host
        self.assertIn(" table below counts them. Tier A records carry no model field, so the files"
                      " cannot show where a run was served. No host is written down for m1-r10.\n",
                      more)
        self.assertNotIn("OrcaRouter", more)
        self.assertIn("has a new turn 0, run where that file's later rounds ran, so its ungated"
                      " outcome is the new one.", more)
        self.assertNotIn("| m2 |", more)

    def test_host_note_names_each_resumed_file_by_its_own_host(self):
        note = t.host_note({"minimax-m3-cloud-r10": [], "gemma4-31b-cloud-r10": []})
        gemma, minimax = note.split(". In minimax-m3-cloud-r10, ")
        self.assertTrue(gemma.startswith("In gemma4-31b-cloud-r10, "), gemma)
        self.assertIn("rounds 4 to 10 ran through its second instance on port 11435", gemma)
        self.assertNotIn("OrcaRouter", gemma)
        self.assertIn("rounds 4 to 10 and every re-asked turn ran on OrcaRouter", minimax)
        self.assertTrue(minimax.endswith("num_ctx 32768."), minimax)

    def test_host_note_names_the_opus_and_nemotron_hosts(self):
        # HC-97: Opus left OrcaRouter for Anthropic's own API after round 3, and Nemotron
        # moved between the host's two Ollama instances; neither may borrow another's host
        note = t.host_note({"anthropic-claude-opus-5.5-r10": [], "nemotron-3-ultra-cloud-r10": []})
        opus, nemotron = note.split(". In nemotron-3-ultra-cloud-r10, ")
        self.assertTrue(opus.startswith("In anthropic-claude-opus-5.5-r10, "), opus)
        self.assertIn("rounds 0 to 3 ran on OrcaRouter as anthropic/claude-opus-5.5", opus)
        self.assertIn("rounds 4 to 10 ran on Anthropic's own API as claude-opus-5-5", opus)
        self.assertIn("no temperature", opus)
        self.assertNotIn("Ollama", opus)
        self.assertIn("rounds 4 to 10 ran through its second instance on port 11435", nemotron)
        self.assertNotIn("OrcaRouter", nemotron)
        self.assertNotIn("No host is written down", note)

    def test_host_note_names_the_direct_opus_host(self):
        # HC-98: the rerun on Chaos's key ran every round on Anthropic's own API
        note = t.host_note({"claude-opus-5-5-direct-r10": []})
        self.assertTrue(note.startswith("In claude-opus-5-5-direct-r10, "), note)
        self.assertIn("every round ran on Anthropic's own API as claude-opus-5-5", note)
        self.assertIn("no temperature", note)
        self.assertNotIn("OrcaRouter", note)
        self.assertNotIn("No host is written down", note)

    def test_host_note_names_the_hosted_qwen_host(self):
        # HC-97: the local qwen3.5:latest arm was dropped, and qwen/qwen3.5-27b on
        # OrcaRouter ran every round in its place
        note = t.host_note({"qwen-qwen3.5-27b-r10": []})
        self.assertTrue(note.startswith("In qwen-qwen3.5-27b-r10, "), note)
        self.assertIn("every round ran on OrcaRouter as qwen/qwen3.5-27b", note)
        self.assertIn("stands in for the local qwen3.5:latest", note)
        self.assertNotIn("No host is written down", note)

    def test_host_note_lists_only_the_files_present(self):
        note = t.host_note({"minimax-m3-cloud-r10": [], "zz-r10": [], "aa-r10": []})
        self.assertNotIn("gemma", note)
        self.assertTrue(note.startswith("In minimax-m3-cloud-r10, "), note)
        self.assertTrue(note.endswith(" No host is written down for aa-r10, zz-r10."), note)

    def test_main_omits_the_section_with_no_resumed_files(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "humaneval-m2.jsonl"), "w") as f:
                f.write(json.dumps(MODELS["m2"][0]) + "\n")
            out = os.path.join(d, "out.md")
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                self.assertNotIn("More repairs", f.read())


class TestMain(unittest.TestCase):
    def test_out_is_required(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            t.main([])

    def test_help_describes_the_module_by_its_first_docstring_line(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            t.main(["--help"])
        self.assertIn("Tier A scoring tables for the HC-50 checker evaluation", out.getvalue())

    def test_says_which_run_the_all_rows_leave_out(self):
        with tempfile.TemporaryDirectory() as d:
            for model in ("anthropic-claude-opus-5.5", "claude-opus-5-5-direct", "m2"):
                with open(os.path.join(d, f"humaneval-{model}.jsonl"), "w") as f:
                    f.write("\n".join(json.dumps(r) for r in MODELS["m2"]) + "\n")
            out = os.path.join(d, "out.md")
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertTrue(text.startswith("The all rows leave out anthropic-claude-opus-5.5,"), text[:200])

    def test_no_note_when_nothing_is_left_out(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "humaneval-m2.jsonl"), "w") as f:
                f.write("\n".join(json.dumps(r) for r in MODELS["m2"]) + "\n")
            out = os.path.join(d, "out.md")
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertTrue(text.startswith("## Task success"), text[:100])

    def test_writes_every_section_and_flags_unfinished_files(self):
        with tempfile.TemporaryDirectory() as d:
            for model, rows in MODELS.items():
                with open(os.path.join(d, f"humaneval-{model}.jsonl"), "w") as f:
                    f.write("\n".join(json.dumps(r) for r in rows) + "\n")
            open(os.path.join(d, "humaneval-m2.jsonl.done"), "w").close()
            out = os.path.join(d, "out.md")
            t.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        for heading in ["## Task success", "## Gated vs ungated, paired per task", "## False rejects",
                        "## False-reject buckets", "## Checker verdicts", "## Repair turns",
                        "## Checker latency",
                        "## Model errors"]:
            self.assertIn(heading + "\n", text)
        self.assertIn("| m1 | 4 | 2/4 (50.0%)", text)
        self.assertIn("No .done marker, so a task ended in a model error or the run is unfinished:"
                      " humaneval-m1.jsonl.", text)
        self.assertIn("Agresti-Min", text)
        self.assertIn("up to four attempts", text)
        self.assertIn("Ungated pass@1 still counts a turn 0 that ran before the error.", text)


if __name__ == "__main__":
    unittest.main()
