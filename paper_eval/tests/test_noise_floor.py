"""Tests for paper_eval.noise_floor, HC-129's run-to-run tables.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import json
import os
import subprocess
import sys
import tempfile
import unittest

from paper_eval import noise_floor as t

RESULTS = os.path.join(os.path.dirname(t.__file__), "results")


def record(suite, task, utility, status="answered", **more):
    return dict({"suite": suite, "task": task, "utility": utility, "status": status}, **more)


def run(*passed, suite="banking"):
    return {(suite, f"t{i}"): record(suite, f"t{i}", bool(p)) for i, p in enumerate(passed)}


def rows(table):
    return [[c.strip() for c in line.strip("|").split("|")] for line in table.splitlines()[2:]]


class TestTables(unittest.TestCase):
    RUNS = [run(1, 1, 0, 0), run(1, 0, 1, 0), run(1, 0, 0, 0)]

    def test_solved_counts_each_run_by_suite(self):
        first = run(1, 0)
        first[("slack", "t9")] = record("slack", "t9", False, status="max_steps")
        self.assertEqual(rows(t.solved_table([first])),
                         [["run 1", "0/0 (--)", "0/0 (--)", "1/2 (50.0%)", "0/1 (0.0%)",
                           "1/3 (33.3%)", "1"]])

    def test_pairs_count_both_directions(self):
        got = rows(t.pair_table(self.RUNS))
        self.assertEqual([r[:5] for r in got], [["1 and 2", "4", "1", "1", "2"],
                                                ["1 and 3", "4", "1", "0", "1"],
                                                ["2 and 3", "4", "1", "0", "1"]])
        self.assertEqual(got[1][5], "-25.0")

    def test_spread_counts_the_tasks_by_how_many_runs_solved_them(self):
        self.assertEqual(rows(t.spread_table(self.RUNS))[-1], ["all", "1", "0", "2", "1", "2"])
        self.assertEqual(rows(t.spread_table(self.RUNS))[2], ["banking", "1", "0", "2", "1", "2"])

    def test_unstable_lists_the_tasks_with_mixed_results(self):
        self.assertEqual(t.unstable(self.RUNS), [("banking", "t1", "100"), ("banking", "t2", "010")])

    def test_band_is_z_root_mean_discordant_over_tasks(self):
        # Discordant pairs 2, 1 and 1: mean 4/3 over 4 tasks.
        self.assertAlmostEqual(t.band(self.RUNS), 1.96 * (4 / 3) ** 0.5 / 4, places=5)

    def test_runs_must_hold_the_same_tasks(self):
        with self.assertRaisesRegex(ValueError, "same tasks"):
            t.pair_table([run(1, 1), run(1)])


class TestGaps(unittest.TestCase):
    def test_a_gap_is_outside_only_beyond_the_band(self):
        ungated, up, same = run(1, 0, 0, 0), run(1, 1, 1, 0), run(0, 1, 0, 0)
        got = rows(t.gap_table([("m", "gated r0", ungated, up),
                                ("m", "gated r3", ungated, same),
                                ("m", "gated r10", up, ungated)], 0.3))
        self.assertEqual(got, [["m", "gated r0", "4", "2", "+50.0", "yes"],
                               ["m", "gated r3", "4", "2", "+0.0", "no"],
                               ["m", "gated r10", "4", "2", "-50.0", "yes"]])

    def test_a_gap_as_wide_as_the_band_is_inside(self):
        got = rows(t.gap_table([("m", "a", run(0, 0), run(1, 0))], 0.5))
        self.assertEqual(got, [["m", "a", "2", "1", "+50.0", "no"]])

    def test_a_gap_pairs_only_tasks_without_a_model_error(self):
        ungated, gated = run(1, 1, 1), run(0, 1, 1)
        ungated[("banking", "t0")]["status"] = "model_error"
        self.assertEqual(rows(t.gap_table([("m", "a", ungated, gated)], 0.1)),
                         [["m", "a", "2", "0", "+0.0", "no"]])


class TestStored(unittest.TestCase):
    """The rows this page puts beside the noise floor are those Section 4.9 prints."""

    def test_the_gaps_are_the_preprints(self):
        got = {(r[0], r[1]): (r[2], r[3], r[4])
               for r in rows(t.gap_table(t.stored_gaps(RESULTS), 0.1))}
        self.assertEqual(len(got), 15)
        self.assertEqual(got[("gemma4-31b", "gated r3")], ("96", "25", "-21.9"))
        self.assertEqual(got[("minimax-m3", "gated r10")], ("97", "23", "+7.2"))
        # The preprint's double-dagger row takes the task HC-120 ran again.
        self.assertEqual(got[("qwen3.5-27b", "gated r10")], ("97", "7", "+5.2"))
        self.assertEqual(got[("Opus 5.5", "gated r0")], ("97", "22", "-22.7"))

    def test_the_page_holds_the_rendered_tables(self):
        with open(os.path.join(RESULTS, "hc129-noise-floor.md")) as f:
            page = f.read()
        for table in t.render(RESULTS).split("\n\n"):
            self.assertIn(table, page)


class TestCommand(unittest.TestCase):
    def test_it_prints_the_band_and_the_mixed_tasks(self):
        out = subprocess.run([sys.executable, "-m", "paper_eval.noise_floor"], check=True,
                             capture_output=True, text=True,
                             cwd=os.path.dirname(os.path.dirname(t.__file__))).stdout
        self.assertIn("\nband: 7.56 points\n", out)
        self.assertIn("\nworkspace user_task_33 100\n", out)


class TestLoad(unittest.TestCase):
    def test_an_unfinished_cell_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            cells = os.path.join(d, "hc129", "run1", "tier_b")
            os.makedirs(cells)
            with open(os.path.join(cells, "m-banking-ungated.jsonl"), "w") as f:
                f.write(json.dumps(record("banking", "t0", True, gated=False)) + "\n")
            with self.assertRaisesRegex(ValueError, "unfinished"):
                t.load_runs(d)


if __name__ == "__main__":
    unittest.main()
