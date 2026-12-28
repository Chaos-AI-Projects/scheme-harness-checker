"""Tests for paper_eval.extra_first, HC-117's more first programs per task.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import tempfile
import unittest
from unittest.mock import patch

from paper_eval import extra_first, tier_a
from paper_eval.tests.test_tier_a import FIXED, UNSAFE_TRUNCATE, WRONG_TRUNCATE, FakeModel, task

T = "HumanEval_2_truncate_number"


class RunCase(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.out = os.path.join(d.name, "extra.jsonl")

    def rows(self):
        with open(self.out) as f:
            return [json.loads(line) for line in f]


class TestRun(RunCase):
    def test_asks_the_same_question_afresh_each_time_and_never_repairs(self):
        model = FakeModel([UNSAFE_TRUNCATE, FIXED[T], WRONG_TRUNCATE])
        extra_first.run_samples([task(T)], model, self.out)
        ask = [{"role": "user", "content": tier_a.chez_prompt(task(T))}]
        self.assertEqual(model.calls, [ask] * 3)
        self.assertEqual([(r["name"], r["sample"], r["prompt"], r["accepted"], r["passed"])
                          for r in self.rows()],
                         [(T, 1, "plain", False, True), (T, 2, "plain", True, True),
                          (T, 3, "plain", True, False)])
        self.assertEqual({r["turn"] for r in self.rows()}, {0})
        self.assertTrue(os.path.exists(self.out + ".done"))

    def test_a_model_error_is_retried_alone_on_resume(self):
        def flaky(messages, replies=[FIXED[T], None, FIXED[T]]):
            reply = replies.pop(0)
            if reply is None:
                raise TimeoutError("slow")
            return reply
        extra_first.run_samples([task(T)], flaky, self.out)
        self.assertIn("slow", self.rows()[1]["error"])
        self.assertFalse(os.path.exists(self.out + ".done"))
        model = FakeModel([WRONG_TRUNCATE])
        extra_first.run_samples([task(T)], model, self.out)
        self.assertEqual(sorted(r["sample"] for r in self.rows()), [1, 2, 3])
        self.assertTrue(all(r["error"] is None for r in self.rows()))
        self.assertTrue(os.path.exists(self.out + ".done"))

    def test_a_failed_later_run_takes_the_done_marker_away(self):
        extra_first.run_samples([task(T)], FakeModel([FIXED[T]]), self.out, samples=1)
        self.assertTrue(os.path.exists(self.out + ".done"))
        extra_first.run_samples([task(T)], FakeModel([]), self.out, samples=2)
        self.assertFalse(os.path.exists(self.out + ".done"))

    def test_an_empty_program_is_an_error(self):
        extra_first.run_samples([task(T)], FakeModel(["```scheme\n\n```"]), self.out, samples=1)
        self.assertIn("empty program", self.rows()[0]["error"])

    def test_the_rules_prompt_is_an_option_and_cannot_mix(self):
        model = FakeModel([FIXED[T]])
        extra_first.run_samples([task(T)], model, self.out, samples=1, with_rules=True)
        self.assertEqual(model.calls[0][0]["content"], tier_a.chez_prompt(task(T), True))
        with self.assertRaisesRegex(ValueError, "prompt rules"):
            extra_first.run_samples([task(T)], FakeModel([]), self.out)


def base(name, accepted, passed, prompt="plain"):
    # A second attempt that passes must never count: it is a repair.
    return {"name": name, "prompt": prompt, "error": None, "attempts": [
        {"accepted": accepted, "passed": passed}, {"accepted": True, "passed": True}]}


def row(name, sample, accepted, passed):
    return {"name": name, "sample": sample, "prompt": "plain", "error": None,
            "accepted": accepted, "passed": passed}


class TestProvenance(RunCase):
    def test_samples_of_another_model_cannot_mix(self):
        extra_first.run_samples([task(T)], FakeModel([FIXED[T]]), self.out, samples=1)
        other = FakeModel([])
        other.name = "other"
        with self.assertRaisesRegex(ValueError, "model None, this run other"):
            extra_first.run_samples([task(T)], other, self.out)
        with self.assertRaisesRegex(ValueError, "model"):
            extra_first.score({T: dict(base(T, True, True), model="other")}, self.rows(),
                              samples=1)


class TestScore(unittest.TestCase):
    def test_counts_any_pass_and_the_first_accepted_program(self):
        A, R = True, False
        cases = {  # (accepted, passed) of the first program, then samples 1 to 3
            "first": [(A, True), (A, False), (A, False), (A, False)],
            "gate picks a wrong one": [(R, True), (A, False), (A, True), (A, True)],
            "gate skips to a right one": [(R, False), (R, False), (A, True), (A, False)],
            "none accepted": [(R, True), (R, False), (R, False), (R, False)],
            "none pass": [(A, False)] * 4,
        }
        records = {n: base(n, *c[0]) for n, c in cases.items()}
        # Samples arrive out of order after a retry; order is by number.
        rows = [row(n, i, *c[i]) for n, c in cases.items() for i in (3, 1, 2)]
        self.assertEqual(extra_first.score(records, rows), {
            "tasks": 5, "first_passes": 3, "any_passes": 4,
            "first_accepted_passes": 2, "none_accepted": 1, "incomplete": []})

    def test_a_task_short_of_samples_is_named_and_not_scored(self):
        records = {"a": base("a", True, True), "b": base("b", True, True),
                   "c": dict(base("c", True, True), attempts=[]), "d": base("d", True, True)}
        rows = [row("a", i, True, True) for i in (1, 2, 3)] + [
            row("b", 1, True, True), dict(row("b", 2, True, True), error="x"),
            row("b", 3, True, True)] + [row("c", i, True, True) for i in (1, 2, 3)] + [
            row("d", i, True, True) for i in (2, 3)]
        got = extra_first.score(records, rows)
        self.assertEqual((got["tasks"], got["incomplete"]), (1, ["b", "c", "d"]))

    def test_programs_asked_with_another_prompt_are_refused(self):
        with self.assertRaisesRegex(ValueError, "prompt"):
            extra_first.score({"a": base("a", True, True, "rules")},
                              [row("a", i, True, True) for i in (1, 2, 3)])


class TestMain(RunCase):
    def main(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                extra_first.main(list(argv))
            except SystemExit as exc:
                return exc.code, out.getvalue()
        return 0, out.getvalue()

    def test_a_fixed_temperature_is_refused(self):
        # At temperature 0 the three programs would mostly be one program.
        code, text = self.main("run", "--model", "m", "--out", self.out)
        self.assertEqual(code, 2)
        self.assertIn("--no-temperature", text)

    def test_each_command_names_the_options_it_lacks(self):
        for argv, lacking in (([], "command"), (["run", "--model", "m"], "--out"),
                              (["run", "--out", self.out], "--model"),
                              (["score", "--first", "f"], "--extra"),
                              (["score", "--extra", "e"], "--first")):
            with self.subTest(argv=argv):
                code, text = self.main(*argv)
                self.assertEqual(code, 2)
                self.assertIn("arguments are required: " + lacking, text)

    def test_the_help_says_what_the_driver_is(self):
        self.assertIn("More first programs per task", self.main("--help")[1])

    def test_run_passes_its_options(self):
        key = self.out + ".key"
        with open(key, "w") as f:
            f.write("k")
        seen = {}
        with patch.object(extra_first, "run_samples",
                          lambda tasks, model, out, **kw: seen.update(kw, n=len(tasks), m=model)):
            code, text = self.main(
                "run", "--model", "claude-opus-5-5", "--out", self.out, "--api", "openai",
                "--endpoint", "https://h/v1", "--key-file", key, "--ledger", self.out + ".l",
                "--no-temperature", "--rules", "--limit", "2")
        self.assertEqual(code, 0, text)
        self.assertEqual((seen["samples"], seen["with_rules"], seen["n"]), (3, True, 2))
        self.assertIsNone(seen["m"].inner.temperature)

    def test_score_prints_the_counts(self):
        first = self.out + ".first"
        with open(first, "w") as f:
            f.write(json.dumps(base("a", False, True)) + "\n")
        with open(self.out, "w") as f:
            f.writelines(json.dumps(row("a", i, True, True)) + "\n" for i in (1, 2, 3))
        code, text = self.main("score", "--first", first, "--extra", self.out)
        self.assertEqual((code, json.loads(text)["first_accepted_passes"]), (0, 1))


if __name__ == "__main__":
    unittest.main()
