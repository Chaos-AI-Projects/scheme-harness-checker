"""Tests for the LongMemEval_S pilot runner.

The end-to-end test plays a tiny synthetic history through main.ss against
embed-server.py, the fake model server. Nothing here reaches the network or
needs the real dataset.

Run: python3 -m unittest discover -s scheme-agent/compare
"""
import hashlib
import http.server
import json
import os
import shutil
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import compare  # noqa: E402
import longmemeval as lme  # noqa: E402
from test_compare import LIBDIRS, start_fake_model  # noqa: E402


def item(qid, qtype, sessions=None, answer="blue", question="What colour?"):
    sessions = sessions if sessions is not None else [
        [{"role": "user", "content": "hi"}, {"role": "assistant", "content": "hello"}]]
    return {"question_id": qid, "question_type": qtype, "question": question,
            "answer": answer, "question_date": "2023/05/30 (Tue) 10:00",
            "haystack_dates": ["2023/05/%02d (Sat) 09:00" % (i + 1) for i in range(len(sessions))],
            "haystack_session_ids": ["s%d" % i for i in range(len(sessions))],
            "answer_session_ids": [],
            "haystack_sessions": sessions}


def long_item(qid, count, evidence):
    """A question over `count` sessions; the indices in evidence hold the answer."""
    q = item(qid, "multi-session", sessions=[[{"role": "user", "content": "chat %d" % i}]
                                             for i in range(count)])
    q["answer_session_ids"] = ["s%d" % i for i in evidence]
    return q


DATA = [
    item("a1", "single-session-user"),
    item("a2", "single-session-user"),
    item("b1_abs", "multi-session"),
    item("b2", "multi-session"),
    item("c1", "temporal-reasoning"),
    item("d1", "knowledge-update"),
    item("e1", "single-session-preference"),
    item("f1", "single-session-assistant"),
    item("f2_abs", "single-session-assistant"),
]


class SelectTest(unittest.TestCase):
    def test_first_non_abstention_question_of_each_type_plus_first_abstention(self):
        ids = [q["question_id"] for q in lme.select(DATA)]
        self.assertEqual(ids, ["a1", "f1", "e1", "b2", "c1", "d1", "b1_abs"])

    def test_types_come_out_in_a_fixed_order_whatever_the_file_order(self):
        ids = [q["question_id"] for q in lme.select(list(reversed(DATA)))]
        self.assertEqual(ids, ["a2", "f1", "e1", "b2", "c1", "d1", "f2_abs"])

    def test_a_type_missing_from_the_data_is_skipped(self):
        ids = [q["question_id"] for q in lme.select(DATA[:2])]
        self.assertEqual(ids, ["a1"])

    def test_every_benchmark_type_is_listed(self):
        self.assertEqual(set(lme.TYPES), {
            "single-session-user", "single-session-assistant", "single-session-preference",
            "multi-session", "temporal-reasoning", "knowledge-update"})


class SelectPerTypeTest(unittest.TestCase):
    DATA = [item("%s%d%s" % (t, n, "_abs" if n == 0 else ""), t)
            for t in reversed(lme.TYPES) for n in range(5)]

    def ids(self, n):
        return [q["question_id"] for q in lme.select(self.DATA, per_type=n)]

    def test_types_take_turns_and_no_abstention_question_is_picked(self):
        self.assertEqual(self.ids(2), [t + "1" for t in lme.TYPES] + [t + "2" for t in lme.TYPES])

    def test_a_smaller_pick_is_the_start_of_a_larger_one(self):
        self.assertEqual(self.ids(1), self.ids(4)[:6])
        self.assertEqual(self.ids(2), self.ids(4)[:12])

    def test_a_type_that_runs_out_leaves_the_others_going(self):
        data = [q for q in self.DATA if q["question_id"] not in
                (lme.TYPES[0] + "3", lme.TYPES[0] + "4")]
        ids = [q["question_id"] for q in lme.select(data, per_type=3)]
        self.assertEqual(ids[12:], [t + "3" for t in lme.TYPES[1:]])


class TrimSessionsTest(unittest.TestCase):
    def kept(self, q, n):
        return lme.trim_sessions(q, n)["haystack_session_ids"]

    def test_evidence_is_kept_and_the_rest_fills_up_to_n(self):
        for qid in ("q1", "q2", "q3", "q4"):
            kept = self.kept(long_item(qid, 40, [3, 39]), 8)
            self.assertEqual(len(kept), 8)
            self.assertLessEqual({"s3", "s39"}, set(kept))

    def test_order_dates_and_chats_stay_together(self):
        q = long_item("q1", 40, [20])
        t = lme.trim_sessions(q, 8)
        nums = [int(i[1:]) for i in t["haystack_session_ids"]]
        self.assertEqual(nums, sorted(nums))
        self.assertEqual(t["haystack_dates"], [q["haystack_dates"][n] for n in nums])
        self.assertEqual(t["haystack_sessions"], [q["haystack_sessions"][n] for n in nums])
        self.assertEqual(t["question"], q["question"])

    def test_the_pick_is_the_same_every_time_and_differs_by_question(self):
        self.assertEqual(self.kept(long_item("q1", 40, [1]), 8), self.kept(long_item("q1", 40, [1]), 8))
        self.assertNotEqual(self.kept(long_item("q1", 40, [1]), 8),
                            self.kept(long_item("q2", 40, [1]), 8))

    def test_the_fill_rule_is_pinned(self):
        # A changed rule would make a continued results file compare unlike histories.
        self.assertEqual(self.kept(long_item("q1", 40, [1]), 5),
                         ["s1", "s2", "s5", "s16", "s23"])

    def test_evidence_beyond_n_is_never_dropped(self):
        self.assertEqual(self.kept(long_item("q1", 10, [0, 4, 9]), 2), ["s0", "s4", "s9"])

    def test_a_short_history_is_kept_whole(self):
        self.assertEqual(self.kept(long_item("q1", 3, [1]), 8), ["s0", "s1", "s2"])

    def test_a_repeated_session_id_counts_as_two_sessions(self):
        q = long_item("q1", 12, [1])
        q["haystack_session_ids"] = ["s%d" % (i // 2) for i in range(12)]
        kept = self.kept(q, 5)
        self.assertEqual(len(kept), 5)
        self.assertEqual(kept.count("s1"), 2)

    def test_the_question_given_is_not_changed(self):
        q = long_item("q1", 40, [1])
        lme.trim_sessions(q, 8)
        self.assertEqual(len(q["haystack_sessions"]), 40)


class SessionTurnTest(unittest.TestCase):
    def test_one_session_is_one_line_with_its_date_and_every_turn(self):
        text = lme.session_turn("2023/05/20 (Sat) 02:21", [
            {"role": "user", "content": "I bought\na red bike."},
            {"role": "assistant", "content": "Nice\r\nbike!"}])
        self.assertNotIn("\n", text)
        self.assertNotIn("\r", text)
        self.assertTrue(text.startswith("[Chat session on 2023/05/20 (Sat) 02:21]"))
        self.assertIn("user: I bought a red bike.", text)
        self.assertIn("assistant: Nice bike!", text)
        self.assertLess(text.index("user:"), text.index("assistant:"))

    def test_question_line_carries_the_question_date(self):
        text = lme.question_turn(item("q", "multi-session", question="Where\nnow?"))
        self.assertNotIn("\n", text)
        self.assertIn("2023/05/30 (Tue) 10:00", text)
        self.assertTrue(text.endswith("Where now?"))

    def test_sequence_feeds_sessions_in_order_then_asks_in_a_second_run(self):
        q = item("q", "multi-session", sessions=[
            [{"role": "user", "content": "first"}], [{"role": "user", "content": "second"}]])
        seq = lme.to_sequence(q)
        self.assertEqual(seq["id"], "q")
        self.assertEqual(len(seq["runs"]), 2)
        feed, ask = seq["runs"][0]["inputs"], seq["runs"][1]["inputs"]
        self.assertEqual(len(feed), 2)
        self.assertIn("first", feed[0])
        self.assertIn("second", feed[1])
        self.assertEqual(ask, [lme.question_turn(q)])

    def test_every_fed_session_says_to_remember_and_not_to_answer(self):
        # Without it the agent fact-checked old chats and the stores before the graph kept nothing.
        q = item("q", "multi-session", sessions=[[{"role": "user", "content": "a"}],
                                                  [{"role": "user", "content": "b"}]])
        feed, ask = (r["inputs"] for r in lme.to_sequence(q)["runs"])
        self.assertEqual(feed, [
            "[Chat session on 2023/05/01 (Sat) 09:00] user: a " + lme.FEED_NOTE,
            "[Chat session on 2023/05/02 (Sat) 09:00] user: b " + lme.FEED_NOTE])
        for words in ("past conversation", "worth remembering", "Do not research"):
            self.assertIn(words, lme.FEED_NOTE)
        for tool in ("remember tool", "kb_", "memory_", "recall"):
            self.assertNotIn(tool, lme.FEED_NOTE)
        self.assertNotIn(lme.FEED_NOTE, ask[0])

    def test_sessions_are_fed_by_date_as_upstream_sorts_them(self):
        q = item("q", "knowledge-update", sessions=[
            [{"role": "user", "content": "new"}], [{"role": "user", "content": "old"}],
            [{"role": "user", "content": "mid"}]])
        q["haystack_dates"] = ["2023/05/20 (Sat) 09:00", "2023/05/01 (Mon) 09:00",
                               "2023/05/10 (Wed) 09:00"]
        feed = lme.to_sequence(q)["runs"][0]["inputs"]
        self.assertEqual([f.split(": ")[1].split()[0] for f in feed], ["old", "mid", "new"])

    def test_no_turn_can_start_a_repl_command(self):
        q = item("q", "multi-session", sessions=[[{"role": "user", "content": "/quit"}]],
                 question="/clear")
        seq = lme.to_sequence(q)
        for run in seq["runs"]:
            for line in run["inputs"]:
                self.assertFalse(line.lstrip().startswith("/"), line)


class AnscheckPromptTest(unittest.TestCase):
    def test_plain_types_share_the_benchmark_template(self):
        for t in ("single-session-user", "single-session-assistant", "multi-session"):
            p = lme.anscheck_prompt(t, "Q?", "A", "R", abstention=False)
            self.assertTrue(p.startswith("I will give you a question, a correct answer"))
            self.assertIn("\n\nQuestion: Q?\n\nCorrect Answer: A\n\nModel Response: R\n\n", p)
            self.assertNotIn("off-by-one", p)

    def test_temporal_forgives_off_by_one(self):
        p = lme.anscheck_prompt("temporal-reasoning", "Q", "A", "R", abstention=False)
        self.assertIn("do not penalize off-by-one errors", p)

    def test_knowledge_update_accepts_old_plus_new(self):
        p = lme.anscheck_prompt("knowledge-update", "Q", "A", "R", abstention=False)
        self.assertIn("previous information along with an updated answer", p)

    def test_preference_grades_against_a_rubric(self):
        p = lme.anscheck_prompt("single-session-preference", "Q", "A", "R", abstention=False)
        self.assertIn("\n\nRubric: A\n\n", p)

    def test_abstention_asks_whether_it_was_called_unanswerable(self):
        p = lme.anscheck_prompt("multi-session", "Q", "A", "R", abstention=True)
        self.assertIn("unanswerable question", p)
        self.assertIn("\n\nExplanation: A\n\n", p)

    def test_unknown_type_raises(self):
        with self.assertRaises(ValueError):
            lme.anscheck_prompt("nope", "Q", "A", "R", abstention=False)

    def test_label_is_yes_anywhere_in_the_reply(self):
        self.assertTrue(lme.label("Yes."))
        self.assertTrue(lme.label("  yes"))
        self.assertFalse(lme.label("No"))
        self.assertFalse(lme.label(""))


class _Upstream(http.server.ThreadingHTTPServer):
    """Answers every POST with self.reply and keeps each request's headers and body."""

    def __init__(self, reply):
        self.reply = reply
        self.requests = []

        class H(compare._Handler):
            def do_POST(h):
                n = int(h.headers.get("Content-Length") or 0)
                self.requests.append((h.path, dict(h.headers), json.loads(h.rfile.read(n) or b"{}")))
                h.send(200, json.dumps(self.reply).encode())

            do_GET = do_POST

        super().__init__(("127.0.0.1", 0), H)
        self.url = "http://127.0.0.1:%d" % self.server_address[1]
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def close(self):
        self.shutdown()
        self.server_close()


def post(url, body, headers=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode(),
                                 headers=dict({"Content-Type": "application/json"}, **(headers or {})))
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


class ProxyUpstreamTest(unittest.TestCase):
    REPLY = {"content": [{"type": "text", "text": "ok"}],
             "usage": {"input_tokens": 120, "output_tokens": 7,
                       "cache_read_input_tokens": 900, "cache_creation_input_tokens": 30}}

    def setUp(self):
        self.up = _Upstream(self.REPLY)
        self.embed = _Upstream({"embeddings": [[1.0]]})

    def tearDown(self):
        self.up.close()
        self.embed.close()

    def test_key_replaces_the_agents_dummy_key(self):
        proxy = compare.RecordingProxy(self.up.url, api_key="sk-real")
        try:
            post(proxy.url + "/run/t/v1/messages", {"messages": []}, {"x-api-key": "dummy"})
        finally:
            proxy.close()
        headers = {k.lower(): v for k, v in self.up.requests[0][1].items()}
        self.assertEqual(headers["x-api-key"], "sk-real")

    def test_key_injection_keeps_the_agents_other_headers(self):
        proxy = compare.RecordingProxy(self.up.url, api_key="sk-real")
        try:
            post(proxy.url + "/v1/messages", {"messages": []},
                 {"x-api-key": "dummy", "anthropic-version": "2023-06-01"})
        finally:
            proxy.close()
        headers = {k.lower(): v for k, v in self.up.requests[0][1].items()}
        self.assertEqual(headers["anthropic-version"], "2023-06-01")
        self.assertEqual(headers["x-api-key"], "sk-real")

    def test_a_body_that_is_not_json_has_zero_usage(self):
        self.assertEqual(compare.usage_of(b"<html>bad gateway</html>"), (0, 0, 0, 0))
        self.assertEqual(compare.usage_of(b"[1, 2]"), (0, 0, 0, 0))

    def test_without_a_key_the_agents_header_passes_through(self):
        proxy = compare.RecordingProxy(self.up.url)
        try:
            post(proxy.url + "/v1/messages", {"messages": []}, {"x-api-key": "dummy"})
        finally:
            proxy.close()
        headers = {k.lower(): v for k, v in self.up.requests[0][1].items()}
        self.assertEqual(headers["x-api-key"], "dummy")

    def test_ollama_paths_go_to_the_embed_upstream_without_the_key(self):
        proxy = compare.RecordingProxy(self.up.url, api_key="sk-real", embed_upstream=self.embed.url)
        try:
            post(proxy.url + "/run/t/api/embed", {"input": "hi"})
            post(proxy.url + "/run/t/v1/messages", {"messages": []})
        finally:
            proxy.close()
        self.assertEqual([r[0] for r in self.embed.requests], ["/api/embed"])
        self.assertEqual([r[0] for r in self.up.requests], ["/v1/messages"])
        headers = {k.lower(): v for k, v in self.embed.requests[0][1].items()}
        self.assertNotIn("x-api-key", headers)
        headers = {k.lower(): v for k, v in self.up.requests[0][1].items()}
        self.assertEqual(headers["x-api-key"], "sk-real")

    def test_usage_is_recorded_per_messages_call(self):
        proxy = compare.RecordingProxy(self.up.url)
        try:
            post(proxy.url + "/v1/messages", {"messages": []})
            post(proxy.url + "/v1/messages", {"messages": []})
            post(proxy.url + "/api/embed", {"input": "x"})
            usage = proxy.take_usage()
            again = proxy.take_usage()
        finally:
            proxy.close()
        self.assertEqual(usage, [(120, 7, 900, 30), (120, 7, 900, 30)])
        self.assertEqual(again, [])

    def test_a_reply_without_usage_records_zero(self):
        self.up.reply = {"content": []}
        proxy = compare.RecordingProxy(self.up.url)
        try:
            post(proxy.url + "/v1/messages", {"messages": []})
        finally:
            proxy.close()
        self.assertEqual(proxy.take_usage(), [(0, 0, 0, 0)])


class JudgeTest(unittest.TestCase):
    def test_judge_sends_the_prompt_with_key_and_reads_text_blocks(self):
        up = _Upstream({"content": [{"type": "thinking", "thinking": "no no"},
                                    {"type": "text", "text": "Yes"}],
                        "usage": {"input_tokens": 50, "output_tokens": 3}})
        try:
            out = lme.judge(up.url, "judge-model", "PROMPT", api_key="sk-j")
        finally:
            up.close()
        path, headers, body = up.requests[0]
        headers = {k.lower(): v for k, v in headers.items()}
        self.assertEqual(path, "/v1/messages")
        self.assertEqual(headers["x-api-key"], "sk-j")
        self.assertEqual(body["model"], "judge-model")
        self.assertEqual(body["temperature"], 0)
        self.assertEqual(body["max_tokens"], 1024)
        self.assertEqual(body["messages"], [{"role": "user", "content": "PROMPT"}])
        self.assertEqual(out, {"reply": "Yes", "label": True, "input_tokens": 50,
                               "output_tokens": 3, "cache_read_tokens": 0,
                               "cache_creation_tokens": 0})

    def _judge_with(self, reply):
        up = _Upstream(reply)
        try:
            return lme.judge(up.url, "m", "P")
        finally:
            up.close()

    def test_a_reply_with_no_text_is_an_error_not_a_no(self):
        with self.assertRaises(ValueError):
            self._judge_with({"content": [{"type": "thinking", "thinking": "hmm"}],
                              "stop_reason": "end_turn"})

    def test_a_reply_cut_at_max_tokens_is_an_error(self):
        with self.assertRaises(ValueError):
            self._judge_with({"content": [{"type": "text", "text": "No, the"}],
                              "stop_reason": "max_tokens"})

    def test_an_error_body_is_an_error(self):
        with self.assertRaises(ValueError):
            self._judge_with({"type": "error", "error": {"message": "overloaded"}})

    def test_an_error_body_is_quoted_up_to_200_chars(self):
        err = {"message": "x" * 400}
        with self.assertRaises(ValueError) as cm:
            self._judge_with({"type": "error", "error": err})
        self.assertEqual(str(cm.exception), "judge error body: " + json.dumps(err)[:200])

    def test_cache_read_and_creation_tokens_are_kept_apart(self):
        out = self._judge_with({"content": [{"type": "text", "text": "no"}],
                                "usage": {"input_tokens": 1, "output_tokens": 2,
                                          "cache_read_input_tokens": 3,
                                          "cache_creation_input_tokens": 4}})
        self.assertEqual((out["input_tokens"], out["output_tokens"], out["cache_read_tokens"],
                          out["cache_creation_tokens"]), (1, 2, 3, 4))
        self.assertFalse(out["label"])


class _Flaky(http.server.ThreadingHTTPServer):
    """Answers POSTs with each status in turn, then 200 with a "yes" reply."""

    def __init__(self, statuses):
        self.statuses = list(statuses)
        self.hits = 0

        class H(compare._Handler):
            def do_POST(h):
                n = int(h.headers.get("Content-Length") or 0)
                h.rfile.read(n)
                self.hits += 1
                if self.statuses:
                    h.send(self.statuses.pop(0), b'{"type": "error"}')
                else:
                    h.send(200, json.dumps({"content": [{"type": "text", "text": "yes"}]}).encode())

        super().__init__(("127.0.0.1", 0), H)
        self.url = "http://127.0.0.1:%d" % self.server_address[1]
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def close(self):
        self.shutdown()
        self.server_close()


class JudgeRetryTest(unittest.TestCase):
    """A rate limit or server error is retried with backoff; one bad row costs a whole run."""

    def _judge(self, statuses):
        up = _Flaky(statuses)
        sleeps = []
        try:
            try:
                out = lme.judge(up.url, "m", "P", sleep=sleeps.append)
            except Exception as e:  # noqa: BLE001
                out = e
        finally:
            up.close()
        return out, up.hits, sleeps

    def test_429_and_5xx_are_retried_with_doubling_backoff(self):
        out, hits, sleeps = self._judge([429, 503])
        self.assertEqual(out["reply"], "yes")
        self.assertEqual(hits, 3)
        self.assertEqual(sleeps, [lme.JUDGE_BACKOFF, 2 * lme.JUDGE_BACKOFF])

    def test_500_is_retried(self):
        out, hits, _ = self._judge([500])
        self.assertEqual((out["reply"], hits), ("yes", 2))

    def test_a_client_error_is_not_retried(self):
        out, hits, sleeps = self._judge([400])
        self.assertIsInstance(out, urllib.error.HTTPError)
        self.assertEqual((out.code, hits, sleeps), (400, 1, []))

    def test_499_is_not_retried(self):
        out, hits, _ = self._judge([499])
        self.assertEqual((out.code, hits), (499, 1))

    def test_it_gives_up_after_judge_attempts(self):
        out, hits, sleeps = self._judge([503] * 10)
        self.assertIsInstance(out, urllib.error.HTTPError)
        self.assertEqual(out.code, 503)
        self.assertEqual(hits, lme.JUDGE_ATTEMPTS)
        self.assertEqual(len(sleeps), lme.JUDGE_ATTEMPTS - 1)

    def test_retry_constants(self):
        self.assertEqual((lme.JUDGE_ATTEMPTS, lme.JUDGE_BACKOFF), (4, 5))


class RunPilotRowTest(unittest.TestCase):
    """run_pilot's bookkeeping, with play() and judge() stubbed out."""

    Q = item("q1", "multi-session")

    def _run(self, judge):
        from unittest import mock
        seen = {}

        def fake_play(seq, setup, proxy, fixtures, model, workdir, libdirs, run_timeout,
                      answer_chars=500):
            seen[setup] = answer_chars
            return {"id": seq["id"], "correct": True, "first_input": "x", "failed": False,
                    "errors": [], "answer": "A" * 900, "calls": 1, "input_tokens": 0,
                    "output_tokens": 0, "wall_s": 1.0}
        with mock.patch.object(lme.compare, "play", side_effect=fake_play), \
                mock.patch.object(lme, "judge", side_effect=judge):
            res = lme.run_pilot([self.Q], "http://127.0.0.1:9", "m", "j", "/nonexistent")
        return res, seen

    def test_the_whole_answer_goes_to_the_judge(self):
        prompts = []

        def judge(endpoint, model, prompt, api_key=None):
            prompts.append(prompt)
            return {"reply": "yes", "label": True}
        res, seen = self._run(judge)
        self.assertEqual(seen, {"graph": None})
        self.assertIn("A" * 900, prompts[0])
        self.assertEqual(res["setups"]["graph"]["correct"], 1)

    def test_row_records_feed_chars_and_judge_wall_time(self):
        from unittest import mock
        q = item("q2", "multi-session", sessions=[[{"role": "user", "content": "a"}],
                                                   [{"role": "user", "content": "bb"}]])
        feed = sum(len(i) for i in lme.to_sequence(q)["runs"][0]["inputs"])

        def fake_play(seq, setup, *a, **kw):
            return {"id": seq["id"], "correct": True, "first_input": "x", "failed": False,
                    "errors": [], "answer": "ans", "calls": 1, "input_tokens": 0,
                    "output_tokens": 0, "wall_s": 1.0}
        clock = iter([10.0, 11.23456, 20.0, 20.5])
        with mock.patch.object(lme.compare, "play", side_effect=fake_play), \
                mock.patch.object(lme, "judge", side_effect=lambda *a, **k: {"reply": "no", "label": False}), \
                mock.patch.object(lme.time, "monotonic", side_effect=lambda: next(clock)):
            res = lme.run_pilot([q], "http://127.0.0.1:9", "m", "j", "/nonexistent",
                                setups=("other", "graph"))
        rows = [res["setups"][n]["questions"][0] for n in ("other", "graph")]
        self.assertGreater(feed, len(lme.question_turn(q)))
        self.assertEqual([r["feed_chars"] for r in rows], [feed, feed])
        self.assertEqual([r["judge"]["wall_s"] for r in rows], [1.235, 0.5])
        self.assertEqual([r["correct"] for r in rows], [False, False])

    def test_a_run_cut_off_by_max_iterations_is_wrong_whatever_the_judge_says(self):
        from unittest import mock
        row = {"correct": False, "exhausted": True, "first_input": "x", "failed": False, "errors": [],
               "answer": "a", "calls": 1, "input_tokens": 0, "output_tokens": 0, "wall_s": 1.0}
        with mock.patch.object(lme.compare, "play", side_effect=lambda *a, **k: dict(row)), \
                mock.patch.object(lme, "judge", side_effect=lambda *a, **k: {"label": True}):
            res = lme.run_pilot([self.Q], "http://127.0.0.1:9", "m", "j", "/nonexistent")
        self.assertEqual([res["setups"][n]["correct"] for n in compare.SETUPS], [0])

    def test_only_the_setups_asked_for_are_played(self):
        from unittest import mock
        row = {"correct": True, "first_input": "x", "failed": False, "errors": [], "answer": "a",
               "calls": 1, "input_tokens": 0, "output_tokens": 0, "wall_s": 1.0}
        with mock.patch.object(lme.compare, "play", side_effect=lambda *a, **k: dict(row)) as play, \
                mock.patch.object(lme, "judge", side_effect=lambda *a, **k: {"label": True}):
            res = lme.run_pilot([self.Q], "http://127.0.0.1:9", "m", "j", "/nonexistent",
                                setups=("other",))
        self.assertEqual(list(res["setups"]), ["other"])
        self.assertEqual([c.args[1] for c in play.call_args_list], ["other"])

    def _play(self, questions, failing=(), **kw):
        """run_pilot with stubs; return its results and the (setup, id) pairs played."""
        from unittest import mock
        played = []

        def fake_play(seq, setup, *a, **k):
            played.append((setup, seq["id"]))
            return {"id": seq["id"], "correct": True, "first_input": "x",
                    "failed": seq["id"] in failing, "errors": [], "answer": "a", "calls": 1,
                    "input_tokens": 0, "output_tokens": 0, "wall_s": 1.0,
                    "fed": len(seq["runs"][0]["inputs"])}
        with mock.patch.object(lme.compare, "play", side_effect=fake_play), \
                mock.patch.object(lme, "judge", side_effect=lambda *a, **k: {"label": True}):
            res = lme.run_pilot(questions, "http://127.0.0.1:9", "m", "j", "/nonexistent", **kw)
        return res, played

    def test_sessions_trims_both_setups_alike_and_rows_record_the_kept_count(self):
        res, _ = self._play([long_item("q1", 40, [1]), long_item("q2", 40, range(9))], sessions=8,
                            setups=("other", "graph"))
        self.assertEqual(res["sessions"], 8)
        for name in ("other", "graph"):
            rows = res["setups"][name]["questions"]
            self.assertEqual([(r["sessions"], r["fed"]) for r in rows], [(8, 8), (9, 9)], name)

    def test_without_sessions_every_session_is_fed(self):
        res, _ = self._play([long_item("q1", 40, [1])])
        self.assertIsNone(res["sessions"])
        self.assertEqual(res["setups"]["graph"]["questions"][0]["sessions"], 40)

    def test_continuing_plays_only_what_each_setup_has_not_played(self):
        q1, q2 = item("q1", "multi-session"), item("q2", "multi-session")
        first, _ = self._play([q1], setups=["other"])
        res, played = self._play([q1, q2], previous=first, setups=["other", "graph"])
        self.assertEqual(played, [("graph", "q1"), ("other", "q2"), ("graph", "q2")])
        for name in ("other", "graph"):
            s = res["setups"][name]
            self.assertEqual([r["id"] for r in s["questions"]], ["q1", "q2"], name)
            self.assertEqual((s["correct"], s["failed"], s["total"]), (2, 0, 2), name)

    def test_continuing_with_one_setup_keeps_the_other_setups_rows(self):
        # A results file from an earlier version holds a "baseline" setup.
        first, _ = self._play([self.Q], setups=["baseline", "graph"])
        res, played = self._play([self.Q, item("q2", "multi-session")], previous=first)
        self.assertEqual(played, [("graph", "q2")])
        self.assertEqual([s["total"] for s in res["setups"].values()], [1, 2])

    def test_continuing_plays_a_failed_row_again_and_keeps_the_old_row_apart(self):
        first, _ = self._play([self.Q], failing=["q1"], setups=["graph"])
        self.assertEqual(first["setups"]["graph"]["failed"], 1)
        del first["setups"]["graph"]["replaced"]  # older results files have none
        res, played = self._play([self.Q], previous=first, setups=["graph"])
        s = res["setups"]["graph"]
        self.assertEqual(played, [("graph", "q1")])
        self.assertEqual((s["correct"], s["failed"], s["total"]), (1, 0, 1))
        self.assertEqual([r["failed"] for r in s["questions"]], [False])
        self.assertEqual([r["failed"] for r in s["replaced"]], [True])

    def test_a_failed_row_not_asked_for_again_stays(self):
        first, _ = self._play([self.Q], failing=["q1"], setups=["graph"])
        res, _ = self._play([item("q2", "multi-session")], previous=first, setups=["graph"])
        s = res["setups"]["graph"]
        self.assertEqual((s["correct"], s["failed"], s["total"]), (1, 1, 2))
        self.assertEqual(s["replaced"], [])

    def test_a_judge_error_fails_the_row_instead_of_scoring_it_wrong(self):
        import http.client

        def judge(endpoint, model, prompt, api_key=None):
            raise http.client.IncompleteRead(b"")
        res, _ = self._run(judge)
        for name in compare.SETUPS:
            s = res["setups"][name]
            self.assertEqual((s["correct"], s["failed"]), (0, 1), name)
            self.assertTrue(s["questions"][0]["errors"][0].startswith("judge: "))


class FetchTest(unittest.TestCase):
    def test_fetch_records_url_and_sha256_and_skips_a_present_file(self):
        src = tempfile.mkdtemp(prefix="lme-src-")
        dst = tempfile.mkdtemp(prefix="lme-dst-")
        try:
            data = json.dumps(DATA).encode()
            with open(os.path.join(src, "s.json"), "wb") as f:
                f.write(data)
            url = "file://" + os.path.join(src, "s.json")
            path = os.path.join(dst, "s.json")
            meta = lme.fetch(url, path)
            self.assertEqual(meta, {"url": url, "sha256": hashlib.sha256(data).hexdigest(),
                                    "bytes": len(data)})
            with open(path + ".meta.json") as f:
                self.assertEqual(json.load(f), meta)
            os.remove(os.path.join(src, "s.json"))
            self.assertEqual(lme.fetch(url, path), meta)
        finally:
            shutil.rmtree(src, ignore_errors=True)
            shutil.rmtree(dst, ignore_errors=True)

    def _src(self):
        d = tempfile.mkdtemp(prefix="lme-f-")
        self.addCleanup(shutil.rmtree, d, True)
        data = json.dumps(DATA).encode()
        with open(os.path.join(d, "s.json"), "wb") as f:
            f.write(data)
        return d, data

    def test_a_sha256_given_must_match(self):
        d, data = self._src()
        path = os.path.join(d, "s.json")
        good = hashlib.sha256(data).hexdigest()
        self.assertEqual(lme.fetch("u", path, sha256=good)["sha256"], good)
        with self.assertRaises(ValueError):
            lme.fetch("u", path, sha256="0" * 64)

    def test_meta_is_written_with_two_space_indent(self):
        d, _ = self._src()
        path = os.path.join(d, "s.json")
        meta = lme.fetch("u", path)
        with open(path + ".meta.json") as f:
            self.assertEqual(f.read(), json.dumps(meta, indent=2))

    def test_download_has_a_600s_timeout(self):
        from unittest import mock
        import io
        d = tempfile.mkdtemp(prefix="lme-f-")
        self.addCleanup(shutil.rmtree, d, True)
        seen = {}

        def fake_urlopen(url, timeout):
            seen["timeout"] = timeout
            return io.BytesIO(b"[]")
        with mock.patch.object(lme.urllib.request, "urlopen", side_effect=fake_urlopen):
            lme.fetch("http://x/s.json", os.path.join(d, "s.json"))
        self.assertEqual(seen, {"timeout": 600})

    def test_default_path_is_gitignored(self):
        import subprocess
        r = subprocess.run(["git", "check-ignore", "-q", lme.DEFAULT_PATH], cwd=compare.CHECKER_ROOT)
        self.assertEqual(r.returncode, 0, lme.DEFAULT_PATH)


class PilotTest(unittest.TestCase):
    """A two-session synthetic history through main.ss and the fake model."""

    QUESTIONS = [item("syn1", "single-session-user", sessions=[
        [{"role": "user", "content": "My bike is blue."},
         {"role": "assistant", "content": "Noted."}],
        [{"role": "user", "content": "I like tea."}]])]

    @classmethod
    def setUpClass(cls):
        cls.server, cls.endpoint = start_fake_model()
        cls.work = tempfile.mkdtemp(prefix="lme-")
        cls.results = lme.run_pilot(cls.QUESTIONS, endpoint=cls.endpoint, model="fake-model",
                                    judge_model="fake-judge", workdir=cls.work, libdirs=LIBDIRS)

    @classmethod
    def tearDownClass(cls):
        cls.server.terminate()
        cls.server.wait()
        shutil.rmtree(cls.work, ignore_errors=True)

    def rows(self, name):
        return self.results["setups"][name]["questions"]

    def test_every_setup_ran_every_question_with_one_model(self):
        self.assertEqual(self.results["model"], "fake-model")
        self.assertEqual(self.results["judge_model"], "fake-judge")
        for name in compare.SETUPS:
            self.assertEqual([r["id"] for r in self.rows(name)], ["syn1"], name)

    def test_each_question_records_cost_and_its_grade(self):
        for name in compare.SETUPS:
            r = self.rows(name)[0]
            self.assertEqual(r["question_type"], "single-session-user")
            self.assertFalse(r["abstention"])
            self.assertFalse(r["failed"], r["errors"])
            self.assertEqual(r["answer"], "ok")
            self.assertGreater(r["wall_s"], 0)
            self.assertGreaterEqual(r["calls"], 3)
            self.assertEqual(len(r["context_chars"]), r["calls"])
            for k in ("input_tokens", "output_tokens", "cache_read_tokens",
                      "cache_creation_tokens"):
                self.assertEqual(r[k], 0, k)
            self.assertEqual(r["judge"]["reply"], "ok")
            self.assertFalse(r["correct"])

    def test_rows_hold_store_counts_after_each_run_and_stderr(self):
        graph = self.rows("graph")[0]
        self.assertEqual(graph["stores"], [{"nodes": 4, "pending": 0}, {"nodes": 6, "pending": 0}])
        self.assertEqual(graph["stderr"], [])

    def test_totals_count_correct_and_failed(self):
        for name in compare.SETUPS:
            s = self.results["setups"][name]
            self.assertEqual((s["correct"], s["failed"], s["total"]), (0, 0, 1), name)

    def test_graph_recorded_both_sessions_and_the_question(self):
        import sqlite3
        db = sqlite3.connect(os.path.join(self.work, "graph", "syn1", "graph.db"))
        bodies = [r[0] for r in db.execute("select body from node where kind = 'input' order by node_id")]
        self.assertEqual(len(bodies), 3)
        self.assertIn("My bike is blue.", bodies[0])
        self.assertIn("I like tea.", bodies[1])
        self.assertIn("What colour?", bodies[2])

    def test_summary_has_a_row_per_setup(self):
        md = lme.summary_markdown(self.results)
        self.assertIn("| graph | 0/1 | 0 |", md)


class DefaultsTest(unittest.TestCase):
    def test_judge_tokens_and_run_timeout(self):
        self.assertEqual((lme.JUDGE_TOKENS, lme.RUN_TIMEOUT), (1024, 7200))


class MainTest(unittest.TestCase):
    """main() with fetch() and run_pilot() stubbed out."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="lme-main-")
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.data = os.path.join(self.dir, "data.json")
        with open(self.data, "w") as f:
            json.dump(DATA, f)
        self.out = os.path.join(self.dir, "out.json")
        self.calls = []

    def _main(self, extra, workdir="new"):
        from unittest import mock
        argv = ["run", "--out", self.out, "--model", "m", "--endpoint", "http://e",
                "--path", self.data] + extra
        if workdir == "new":
            argv += ["--workdir", os.path.join(self.dir, "work", "a")]
        elif workdir is not None:
            argv += ["--workdir", workdir]

        def fake_run_pilot(questions, endpoint, model, judge_model, workdir, libdirs, **kw):
            self.calls.append(dict(kw, questions=questions, endpoint=endpoint, model=model,
                                   judge_model=judge_model, workdir=workdir))
            res = {"model": model, "judge_model": judge_model,
                   "setups": {n: {"correct": 0, "failed": 0, "total": 0, "questions": []}
                              for n in compare.SETUPS}}
            kw["on_result"](dict(res, partial=True))
            with open(self.out) as f:
                self.calls[-1]["saved"] = json.load(f)
            kw["log"]("logged")
            return res
        with mock.patch.object(lme, "fetch") as fetch, \
                mock.patch.object(lme, "run_pilot", side_effect=fake_run_pilot):
            rc = lme.main(argv)
        self.fetch = fetch
        return rc

    def test_run_plays_the_selection_and_saves_results(self):
        import io
        from unittest import mock
        out = io.StringIO()
        with mock.patch.object(sys, "stdout", out):
            rc = self._main([])
        self.assertEqual(rc, 0)
        self.fetch.assert_called_once_with(path=self.data, sha256=lme.DATA_SHA256)
        call = self.calls[0]
        self.assertEqual([q["question_id"] for q in call["questions"]],
                         [q["question_id"] for q in lme.select(DATA)])
        self.assertEqual((call["model"], call["judge_model"], call["endpoint"]),
                         ("m", "m", "http://e"))
        self.assertIsNone(call["api_key"])
        self.assertEqual(call["run_timeout"], 7200)
        self.assertTrue(os.path.isdir(call["workdir"]))
        self.assertTrue(call["saved"]["partial"])
        with open(self.out) as f:
            text = f.read()
        self.assertNotIn("partial", text)
        self.assertEqual(text, json.dumps(json.loads(text), indent=2))
        self.assertFalse(os.path.exists(self.out + ".tmp"))
        self.assertIn("| graph | 0/0 |", out.getvalue())

    def test_only_and_setups_narrow_the_pilot_for_a_smoke_run(self):
        self.assertEqual(self._main(["--only", "f1", "b2", "--setups", "graph"]), 0)
        self.assertEqual([q["question_id"] for q in self.calls[0]["questions"]], ["f1", "b2"])
        self.assertEqual(self.calls[0]["setups"], ["graph"])

    def test_without_them_every_pilot_question_and_setup_plays(self):
        self._main([])
        self.assertEqual(len(self.calls[0]["questions"]), 7)
        self.assertEqual(self.calls[0]["setups"], compare.SETUPS)

    def test_an_id_outside_the_pilot_is_refused(self):
        import io
        from unittest import mock
        with mock.patch.object(sys, "stderr", io.StringIO()) as err:
            self.assertEqual(self._main(["--only", "f1", "a2"]), 2)
        self.assertIn("not a pilot question: a2\n", err.getvalue())
        self.assertEqual(self.calls, [])

    def _saved(self, **changes):
        """An earlier results file at --out; return what it holds."""
        res = dict({"model": "m", "judge_model": "m", "endpoint": "http://e",
                    "eval_commit": lme.EVAL_COMMIT, "sessions": None, "setups": {}}, **changes)
        with open(self.out, "w") as f:
            json.dump(res, f)
        return res

    def test_per_type_and_sessions_shape_the_pilot(self):
        self.assertEqual(self._main(["--per-type", "2", "--sessions", "8"]), 0)
        self.assertEqual([q["question_id"] for q in self.calls[0]["questions"]],
                         ["a1", "f1", "e1", "b2", "c1", "d1", "a2"])
        self.assertEqual(self.calls[0]["sessions"], 8)

    def test_without_them_no_session_is_dropped(self):
        self._main([])
        self.assertIsNone(self.calls[0]["sessions"])
        self.assertIsNone(self.calls[0]["previous"])

    def test_only_accepts_an_id_that_per_type_picks(self):
        self.assertEqual(self._main(["--per-type", "2", "--only", "a2"]), 0)
        self.assertEqual([q["question_id"] for q in self.calls[0]["questions"]], ["a2"])

    def test_counts_below_one_are_refused(self):
        import io
        from unittest import mock
        for extra in (["--per-type", "0"], ["--sessions", "0"], ["--sessions", "x"]):
            with mock.patch.object(sys, "stderr", io.StringIO()), \
                    self.assertRaises(SystemExit) as cm:
                self._main(extra)
            self.assertEqual(cm.exception.code, 2, extra)
        self.assertEqual(self._main(["--per-type", "1", "--sessions", "1"]), 0)

    def test_an_earlier_out_file_is_continued(self):
        saved = self._saved(sessions=8)
        self.assertEqual(self._main(["--sessions", "8"]), 0)
        self.assertEqual(self.calls[0]["previous"], saved)

    def test_an_out_file_with_other_settings_is_refused_and_left_alone(self):
        import io
        from unittest import mock
        for key in ("model", "judge_model", "endpoint", "eval_commit", "sessions"):
            saved = self._saved(**{key: "other"})
            with mock.patch.object(sys, "stderr", io.StringIO()) as err:
                self.assertEqual(self._main([]), 2, key)
            self.assertIn("cannot continue %s: its %s is 'other'" % (self.out, key), err.getvalue())
            with open(self.out) as f:
                self.assertEqual(json.load(f), saved)
        self.assertEqual(self.calls, [])

    def test_judge_model_and_key_file(self):
        key = os.path.join(self.dir, "key")
        with open(key, "w") as f:
            f.write("sk-k\n")
        self.assertEqual(self._main(["--judge-model", "j", "--key-file", key]), 0)
        self.assertEqual((self.calls[0]["judge_model"], self.calls[0]["api_key"]), ("j", "sk-k"))

    def test_log_lines_are_flushed_to_stderr(self):
        import io
        from unittest import mock

        class Err(io.StringIO):
            flushes = 0

            def flush(self):
                Err.flushes += 1
        err = Err()
        with mock.patch.object(sys, "stderr", err), mock.patch.object(sys, "stdout", io.StringIO()):
            self._main([])
        self.assertIn("logged", err.getvalue())
        self.assertGreaterEqual(Err.flushes, 1)

    def test_default_workdir_is_a_new_temp_directory(self):
        import io
        from unittest import mock
        made = os.path.join(self.dir, "tmpwork")
        with mock.patch.object(lme.tempfile, "mkdtemp", return_value=made) as mk, \
                mock.patch.object(sys, "stdout", io.StringIO()):
            os.makedirs(made)
            self.assertEqual(self._main([], workdir=None), 0)
        mk.assert_called_once_with(prefix="scheme-agent-lme-")
        self.assertEqual(self.calls[0]["workdir"], made)

    def test_an_existing_empty_workdir_is_used(self):
        import io
        from unittest import mock
        empty = os.path.join(self.dir, "empty")
        os.makedirs(empty)
        with mock.patch.object(sys, "stdout", io.StringIO()):
            self.assertEqual(self._main([], workdir=empty), 0)
        self.assertEqual(self.calls[0]["workdir"], empty)

    def test_a_workdir_holding_files_is_refused(self):
        import io
        from unittest import mock
        full = os.path.join(self.dir, "full")
        os.makedirs(full)
        open(os.path.join(full, "x"), "w").close()
        with mock.patch.object(sys, "stderr", io.StringIO()) as err:
            self.assertEqual(self._main([], workdir=full), 2)
        self.assertIn("workdir is not empty", err.getvalue())
        self.assertEqual(self.calls, [])

    def test_fetch_command_prints_the_meta(self):
        import io
        from unittest import mock
        out = io.StringIO()
        with mock.patch.object(lme, "fetch", return_value={"sha256": "s"}) as fetch, \
                mock.patch.object(sys, "stdout", out), \
                mock.patch.object(lme, "run_pilot") as rp:
            self.assertEqual(lme.main(["fetch", "--path", self.data]), 0)
        fetch.assert_called_once_with(path=self.data, sha256=lme.DATA_SHA256)
        self.assertEqual(json.loads(out.getvalue()), {"sha256": "s"})
        rp.assert_not_called()

    def test_a_command_and_run_flags_are_required(self):
        import io
        from unittest import mock
        full = ["run", "--out", "o", "--model", "m", "--endpoint", "e"]
        cases = [[], full[:1] + full[3:], full[:3] + full[5:], full[:5]]
        for argv in cases:
            with mock.patch.object(sys, "stderr", io.StringIO()), \
                    mock.patch.object(lme, "fetch") as fetch, \
                    self.assertRaises(SystemExit) as cm:
                lme.main(argv)
            self.assertEqual(cm.exception.code, 2, argv)
            fetch.assert_not_called()

    def test_help_names_the_runner(self):
        import io
        from unittest import mock
        out = io.StringIO()
        with mock.patch.object(sys, "stdout", out), self.assertRaises(SystemExit):
            lme.main(["--help"])
        self.assertIn("LongMemEval_S pilot runner", out.getvalue())


if __name__ == "__main__":
    unittest.main()
