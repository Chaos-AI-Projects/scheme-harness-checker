"""Tests for paper_eval.spend, HC-117's token meter and spending stop.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import argparse
import contextlib
import http.client
import io
import json
import os
import tempfile
import unittest
import urllib.error
import urllib.request
from unittest.mock import patch

from paper_eval import spend, tier_a

HI = [{"role": "user", "content": "hi"}]


class Stub:
    """A model whose calls each give a (reply or exception, usage) pair."""

    name = "claude-opus-5-5"

    def __init__(self, *script):
        self.script = list(script)
        self.last_usage = None
        self.calls = 0

    def __call__(self, messages):
        self.calls += 1
        reply, self.last_usage = self.script.pop(0)
        if isinstance(reply, Exception):
            raise reply
        return reply


def usage(tin, tout):
    return {"prompt_tokens": tin, "completion_tokens": tout}


class LedgerCase(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.path = os.path.join(d.name, "ledger.jsonl")

    def rows(self):
        with open(self.path) as f:
            return [json.loads(line) for line in f]

    def meter(self, model, **kw):
        kw.setdefault("price", (4, 20))
        return spend.Metered(model, spend.Ledger(self.path), cell="c", **kw)


class TestMetered(LedgerCase):
    def test_each_call_appends_its_tokens_and_price(self):
        model = self.meter(Stub(("a", usage(1000, 500)), ("b", usage(2000, 0))))
        self.assertEqual([model(HI), model(HI)], ["a", "b"])
        rows = self.rows()
        self.assertEqual([(r["model"], r["cell"], r["tokens_in"], r["tokens_out"],
                           r["estimated"]) for r in rows],
                         [("claude-opus-5-5", "c", 1000, 500, False),
                          ("claude-opus-5-5", "c", 2000, 0, False)])
        self.assertAlmostEqual(rows[0]["usd"], 0.014)
        self.assertAlmostEqual(spend.Ledger(self.path).total(), 0.022)

    def test_last_usage_and_name_show_through(self):
        model = self.meter(Stub(("a", usage(7, 8))))
        model(HI)
        self.assertEqual(model.last_usage, usage(7, 8))
        self.assertEqual(model.name, "claude-opus-5-5")

    def test_a_billed_reply_that_raises_is_recorded_and_still_raises(self):
        model = self.meter(Stub((tier_a.ModelReplyError("cut off"), usage(10, 32768))))
        with self.assertRaises(tier_a.ModelReplyError):
            model(HI)
        self.assertEqual(self.rows()[0]["tokens_out"], 32768)
        self.assertIn("cut off", self.rows()[0]["error"])

    def test_a_call_the_server_refused_costs_nothing(self):
        for exc in (tier_a.NotAnswered("HTTP 429: slow down"),
                    urllib.error.URLError("connection refused")):
            with self.subTest(exc=exc):
                model = self.meter(Stub((exc, None)))
                with self.assertRaises(type(exc)):
                    model(HI)
                self.assertEqual(self.rows()[-1]["usd"], 0)
                self.assertFalse(self.rows()[-1]["estimated"])

    def test_a_call_that_may_be_billed_unseen_is_charged_its_ceiling(self):
        # A timeout after the request was sent may still be billed, and a
        # reply without usage was. Charging nothing would let spend run on.
        for script in ((TimeoutError("read"), None),
                       (http.client.IncompleteRead(b""), None), ("a", None),
                       ("a", {"prompt_tokens": 9, "completion_tokens": None}),
                       ("a", {"completion_tokens": 9}),
                       (tier_a.ModelReplyError("cut off"), None)):
            with self.subTest(script=script):
                model = self.meter(Stub(script))
                with contextlib.suppress(TimeoutError, http.client.IncompleteRead,
                                         tier_a.ModelReplyError):
                    model([{"role": "user", "content": "x" * 300}])
                row = self.rows()[-1]
                self.assertTrue(row["estimated"])
                self.assertEqual((row["tokens_in"], row["tokens_out"]),
                                 (150, tier_a.NUM_CTX))

    def test_no_call_is_made_once_the_ledger_reaches_the_hard_stop(self):
        inner = Stub(("a", usage(0, 50000)), ("b", usage(0, 1)))
        model = self.meter(inner, hard_stop=1.0)
        model(HI)  # $1.00 exactly
        with self.assertRaises(spend.SpendStop) as cm:
            model(HI)
        self.assertEqual(inner.calls, 1)
        self.assertIn("1.00", str(cm.exception))

    def test_another_lanes_spend_stops_this_one(self):
        inner = Stub(("a", usage(1, 1)))
        model = self.meter(inner, hard_stop=1.0)
        self.meter(Stub(("z", usage(0, 60000))))(HI)
        with self.assertRaises(spend.SpendStop):
            model(HI)
        self.assertEqual(inner.calls, 0)

    def test_the_stop_is_not_swallowed_as_a_task_error(self):
        # solve_task records any Exception and moves to the next task.
        self.assertFalse(issubclass(spend.SpendStop, Exception))
        task = {"name": "T", "prompt": "(define (f x)", "tests": ""}
        model = self.meter(Stub(), hard_stop=0)
        with self.assertRaises(spend.SpendStop):
            tier_a.solve_task(task, model)


class TestLedger(LedgerCase):
    def test_a_missing_ledger_is_an_empty_one(self):
        self.assertEqual(spend.Ledger(self.path).total(), 0)

    def test_an_unreadable_row_raises(self):
        for row in ('{"usd": 1', '{"model": "m"}'):
            with self.subTest(row=row):
                with open(self.path, "w") as f:
                    f.write(row + "\n")
                with self.assertRaises((ValueError, KeyError)):
                    spend.Ledger(self.path).total()

    def test_a_cell_starts_below_the_start_stop_and_not_at_it(self):
        ledger = spend.Ledger(self.path)
        ledger.append({"usd": 39.0})
        ledger.start_cell(39.1)
        ledger.append({"usd": 0.1})
        with self.assertRaises(spend.SpendStop):
            ledger.start_cell(39.1)


class TestArgs(LedgerCase):
    def setUp(self):
        super().setUp()
        self.key = os.path.join(os.path.dirname(self.path), "key")
        with open(self.key, "w") as f:
            f.write("sk-1\n")

    def build(self, *argv, openai=True):
        p = argparse.ArgumentParser()
        p.add_argument("--model", required=True)
        p.add_argument("--out", required=True)
        spend.add_model_args(p)
        base = ["--out", "/r/tier-a-opus.jsonl"]
        if openai:
            base += ["--api", "openai", "--endpoint", "https://h/v1", "--key-file", self.key]
        with contextlib.redirect_stderr(io.StringIO()) as err:
            try:
                return spend.model_from_args(p, p.parse_args([*base, *argv]))
            except SystemExit as exc:
                exc.stderr = err.getvalue()
                raise

    def refuse(self, *argv, **kw):
        with self.assertRaises(SystemExit) as cm:
            self.build(*argv, **kw)
        return cm.exception

    def test_defaults_are_the_plans_limits(self):
        model = self.build("--model", "claude-opus-5-5", "--ledger", self.path)
        self.assertEqual((spend.START_STOP, spend.HARD_STOP), (39.10, 45.0))
        self.assertEqual(model.hard_stop, 45.0)
        self.assertEqual(model.price, (4, 20))
        self.assertEqual(model.cell, "tier-a-opus.jsonl")
        self.assertEqual(model.inner.key, "sk-1")

    def test_limits_price_and_cell_are_options(self):
        model = self.build("--model", "x/new", "--ledger", self.path, "--price", "1.5", "6",
                           "--hard-stop", "3", "--cell", "pilot")
        self.assertEqual((model.hard_stop, model.price, model.cell), (3, (1.5, 6), "pilot"))

    def test_the_panels_models_have_prices(self):
        for name, price in {"claude-opus-5-5": (4, 20), "anthropic/claude-opus-5.5": (4, 20),
                            "openai/gpt-6.2-sol": (2, 10), "minimax/minimax-m3": (0.30, 1.20),
                            "deepseek/deepseek-v4-flash": (0.22, 0.66)}.items():
            with self.subTest(name=name):
                self.assertEqual(self.build("--model", name, "--ledger", self.path).price, price)

    def test_a_paid_run_needs_a_ledger_and_a_known_price(self):
        self.assertIn("--ledger", self.refuse("--model", "claude-opus-5-5").stderr)
        self.assertIn("--price", self.refuse("--model", "x/new", "--ledger", self.path).stderr)

    def test_a_paid_run_needs_an_endpoint_and_a_key(self):
        for given in (["--endpoint", "https://h/v1"], ["--key-file", self.key]):
            with self.subTest(given=given):
                exc = self.refuse("--model", "claude-opus-5-5", "--ledger", self.path,
                                  "--api", "openai", *given, openai=False)
                self.assertIn("needs --endpoint and --key-file", exc.stderr)

    def test_no_cell_starts_past_the_start_stop(self):
        spend.Ledger(self.path).append({"usd": 5})
        argv = ["--model", "claude-opus-5-5", "--ledger", self.path]
        self.assertIsInstance(self.refuse(*argv, "--start-stop", "5"), spend.SpendStop)
        self.assertIsInstance(self.build(*argv, "--start-stop", "5.01"), spend.Metered)

    def test_a_local_model_is_free_and_metered_when_a_ledger_is_named(self):
        bare = self.build("--model", "qwen", openai=False)
        self.assertIsInstance(bare, tier_a.OllamaModel)
        metered = self.build("--model", "qwen", "--ledger", self.path, openai=False)
        body = {"message": {"content": "(x)"}, "done_reason": "stop",
                "prompt_eval_count": 12, "eval_count": 34}
        with patch.object(urllib.request, "urlopen",
                          lambda req, timeout: io.BytesIO(json.dumps(body).encode())):
            metered(HI)
        row = self.rows()[0]
        self.assertEqual((row["tokens_in"], row["tokens_out"], row["usd"]), (12, 34, 0))
        del body["prompt_eval_count"], body["eval_count"]
        with patch.object(urllib.request, "urlopen",
                          lambda req, timeout: io.BytesIO(json.dumps(body).encode())):
            metered(HI)
        row = self.rows()[1]
        self.assertEqual((row["tokens_in"], row["tokens_out"]), (0, 0))

    def test_a_local_call_that_times_out_is_not_priced_by_the_call_before(self):
        model = tier_a.OllamaModel("qwen")
        self.assertIsNone(model.last_usage)
        body = {"message": {"content": "(x)"}, "prompt_eval_count": 12, "eval_count": 34}
        answers = [io.BytesIO(json.dumps(body).encode()), TimeoutError("read")]

        def urlopen(req, timeout):
            answer = answers.pop(0)
            if isinstance(answer, Exception):
                raise answer
            return answer
        with patch.object(urllib.request, "urlopen", urlopen):
            model(HI)
            self.assertEqual(model.last_usage, usage(12, 34))
            with self.assertRaises(TimeoutError):
                model(HI)
        self.assertIsNone(model.last_usage)


if __name__ == "__main__":
    unittest.main()
