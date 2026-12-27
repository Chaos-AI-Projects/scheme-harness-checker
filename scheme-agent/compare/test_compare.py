"""Tests for the comparison harness, against the fake model server.

embed-server.py stands in for Ollama: every /v1/messages call answers "ok"
and every /api/embed call answers a 3-dimensional vector. The runner's
recording proxy sits between main.ss and that server. Needs python3 and
Chez Scheme. SCHEME_AGENT_LIBDIRS overrides compare.DEFAULT_LIBDIRS.

Run: python3 -m unittest discover -s scheme-agent/compare
"""
import collections
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import compare  # noqa: E402
import sequences  # noqa: E402

LIBDIRS = os.environ.get("SCHEME_AGENT_LIBDIRS") or compare.DEFAULT_LIBDIRS
EMBED_SERVER = os.path.join(HERE, "..", "src", "tests", "embed-server.py")


class PackratDirTest(unittest.TestCase):
    """packrat-extended sits beside the harness-checker root in a standalone
    clone, and one level further up when that root is inside a larger repo."""

    def setUp(self):
        self.top = tempfile.mkdtemp(prefix="packrat-dir-")
        self.addCleanup(shutil.rmtree, self.top, True)
        self.root = os.path.join(self.top, "repo", "harness-checker")
        os.makedirs(self.root)
        self.near = os.path.join(self.top, "repo", "packrat-extended")
        self.far = os.path.join(self.top, "packrat-extended")

    def test_beside_the_root(self):
        os.mkdir(self.near)
        os.mkdir(self.far)
        self.assertEqual(compare.packrat_dir(self.root, {}), self.near)

    def test_one_level_further_up(self):
        os.mkdir(self.far)
        self.assertEqual(compare.packrat_dir(self.root, {}), self.far)

    def test_the_environment_wins(self):
        os.mkdir(self.near)
        self.assertEqual(compare.packrat_dir(self.root, {"PACKRAT": "/elsewhere"}), "/elsewhere")

    def test_an_empty_variable_is_unset(self):
        os.mkdir(self.near)
        self.assertEqual(compare.packrat_dir(self.root, {"PACKRAT": ""}), self.near)

    def test_run_tests_sh_looks_in_the_same_places(self):
        script = os.path.join(self.root, "scheme-agent", "run-tests.sh")
        os.mkdir(os.path.dirname(script))
        shutil.copy(os.path.join(HERE, "..", "run-tests.sh"), script)

        def found(**env):
            e = {k: v for k, v in os.environ.items() if k != "PACKRAT"}
            return subprocess.run([script, "--print-libdirs"], env=dict(e, **env), check=True,
                                  capture_output=True, text=True).stdout.strip().split(":")

        def expected(packrat):
            return [os.path.join(self.root, "scheme-agent", "src"), os.path.join(self.root, "src"),
                    packrat, os.path.join(packrat, "examples")]
        os.mkdir(self.far)
        self.assertEqual(found(), expected(self.far))
        os.mkdir(self.near)
        self.assertEqual(found(), expected(self.near))
        self.assertEqual(found(PACKRAT=self.far), expected(self.far))

    def test_run_tests_sh_stops_without_packrat(self):
        script = os.path.join(self.root, "scheme-agent", "run-tests.sh")
        os.mkdir(os.path.dirname(script))
        shutil.copy(os.path.join(HERE, "..", "run-tests.sh"), script)
        env = {k: v for k, v in os.environ.items() if k != "PACKRAT"}
        r = subprocess.run([script], env=env, capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout), (1, ""))
        self.assertIn("packrat-extended not found", r.stderr)

    def test_run_tests_sh_runs_each_file_from_the_root(self):
        script = os.path.join(self.root, "scheme-agent", "run-tests.sh")
        os.mkdir(os.path.dirname(script))
        shutil.copy(os.path.join(HERE, "..", "run-tests.sh"), script)
        os.mkdir(self.near)
        stubs = os.path.join(self.top, "bin")
        os.mkdir(stubs)
        # scheme passes from the root and fails on stderr for one file. curl
        # fails, so the tests that need a model are skipped.
        for name, body in [
            ("scheme", 'case "$*" in *test-fts.ss) echo "Error: boom" >&2; exit 1;; esac\n'
                       '[ "$PWD" = "%s" ] && echo "7 passed"' % self.root),
            ("curl", "exit 1"),
        ]:
            stub = os.path.join(stubs, name)
            with open(stub, "w") as f:
                f.write("#!%s\n%s\n" % (shutil.which("bash"), body))
            os.chmod(stub, 0o755)
        r = subprocess.run([script], cwd=self.top, capture_output=True, text=True,
                           env=dict(os.environ, PATH=stubs + ":" + os.environ["PATH"],
                                    PACKRAT=self.near))
        self.assertEqual(r.returncode, 1)
        self.assertRegex(r.stdout, r"util +PASS \(7 tests\)")
        self.assertRegex(r.stdout, r"fts +FAIL\n    Error: boom\n")
        with open(script) as f:
            source = f.read()

        def listed(array):
            body = re.search(r"^%s=\(\n(.*?)^\)" % array, source, re.M | re.S).group(1)
            return len(re.findall(r'^\s*"[^"]+"', body, re.M))
        self.assertIn("Summary: %d passed, 1 failed, %d skipped"
                      % (listed("UNIT_TESTS") - 1, listed("INTEGRATION_TESTS")), r.stdout)

    def test_default_libdirs(self):
        packrat = compare.packrat_dir(compare.CHECKER_ROOT, os.environ)
        self.assertEqual(compare.DEFAULT_LIBDIRS.split(":"), [
            os.path.join(compare.CHECKER_ROOT, "scheme-agent", "src"),
            os.path.join(compare.CHECKER_ROOT, "src"),
            packrat, os.path.join(packrat, "examples")])
        self.assertTrue(os.path.isfile(os.path.join(compare.CHECKER_ROOT, "src", "main.ss")))


class SafetyGateTest(unittest.TestCase):
    """The gate runs the checker that ships with the agent, whatever the
    working directory holds, and takes only the checker's own word for ok."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="safety-gate-")
        self.addCleanup(shutil.rmtree, self.dir, True)

    def write(self, name, text):
        path = os.path.join(self.dir, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        return path

    def verdict(self, code, config=""):
        program = self.write("ask.ss", "(import (chezscheme) (scheme-agent safety))\n"
                             "(write (car (validate-scheme-code %s %s)))\n"
                             % (json.dumps(code), config))
        # The checker's own src is left out: the gate has to add it.
        dirs = [d for d in LIBDIRS.split(":") if not os.path.isfile(os.path.join(d, "main.ss"))]
        self.assertEqual(len(dirs), 3, LIBDIRS)
        return subprocess.run(["scheme", "--libdirs", ":".join(dirs), "--program", program],
                              cwd=self.dir, capture_output=True, text=True).stdout

    def test_safe_code_passes_from_any_directory(self):
        self.assertEqual(self.verdict("(+ 1 2)"), "ok")

    def test_twenty_definitions_are_the_limit(self):
        def program(n):
            return " ".join("(define (f%d x) (+ x 1))" % i for i in range(n))
        self.assertEqual(self.verdict(program(20)), "ok")
        self.assertEqual(self.verdict(program(21)), "violations")

    def test_another_main_in_the_working_directory_is_not_the_checker(self):
        self.write("src/main.ss", '(import (chezscheme)) (display "OK: No violations found.\\n")')
        self.assertEqual(self.verdict('(system "true")'), "violations")

    def fake_checker(self, body):
        path = self.write("fake.ss", "(import (chezscheme)) " + body)
        return self.verdict("(+ 1 2)", '(make-safety-config "src" %s "w" #f #f)' % json.dumps(path))

    def test_exit_0_without_the_success_line_is_a_rejection(self):
        self.assertEqual(self.fake_checker('(display "hello\\n")'), "violations")

    def test_the_success_line_with_another_exit_code_is_a_rejection(self):
        self.assertEqual(self.fake_checker('(display "OK: No violations found.\\n") (exit 1)'),
                         "violations")

    def test_both_together_are_ok(self):
        self.assertEqual(self.fake_checker('(display "OK: No violations found.\\n")'), "ok")


def start_fake_model():
    # proc.stdin stays open for the server's lifetime: it exits at EOF.
    proc = subprocess.Popen([sys.executable, EMBED_SERVER], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True)
    port = proc.stdout.readline().strip()
    proc.stdout.close()
    return proc, "http://127.0.0.1:" + port


def stop_fake_model(proc):
    """Closing the server's stdin is what stops it."""
    proc.stdin.close()
    proc.wait(timeout=10)


def get(url):
    try:
        with urllib.request.urlopen(url, timeout=5) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, ""


def process_alive(pid):
    """True while pid runs. A zombie counts as gone: it has exited and only
    waits for its new parent to reap it."""
    try:
        with open("/proc/%d/stat" % pid) as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except FileNotFoundError:
        return False


class FakeModelLifetimeTest(unittest.TestCase):
    """The fake model server dies with the process that started it."""

    def test_server_exits_when_its_starter_is_killed(self):
        starter = subprocess.Popen(
            [sys.executable, "-c",
             "import sys, time; sys.path.insert(0, sys.argv[1]);"
             "from test_compare import start_fake_model;"
             "proc, _ = start_fake_model(); print(proc.pid, flush=True);"
             "time.sleep(60)", HERE],
            stdout=subprocess.PIPE, text=True)
        server_pid = int(starter.stdout.readline())
        try:
            self.assertTrue(process_alive(server_pid))
            starter.kill()
            starter.wait()
            deadline = time.monotonic() + 5
            while process_alive(server_pid) and time.monotonic() < deadline:
                time.sleep(0.1)
            self.assertFalse(process_alive(server_pid),
                             "embed-server.py outlived the killed test")
        finally:
            starter.stdout.close()
            if process_alive(server_pid):
                os.kill(server_pid, 9)

    def test_shutdown_with_stdin_open_exits_cleanly(self):
        proc, endpoint = start_fake_model()
        try:
            req = urllib.request.Request(endpoint + "/shutdown", data=b"", method="POST")
            urllib.request.urlopen(req, timeout=5).read()
            self.assertEqual(proc.wait(timeout=10), 0)
        finally:
            proc.stdin.close()
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    def test_server_stays_up_while_its_starter_lives(self):
        proc, endpoint = start_fake_model()
        try:
            time.sleep(0.5)
            self.assertEqual(get(endpoint + "/last")[0], 200)
        finally:
            stop_fake_model(proc)


class SequenceSetTest(unittest.TestCase):
    def test_thirty_sequences_with_unique_ids(self):
        ids = [s["id"] for s in sequences.SEQUENCES]
        self.assertEqual(len(ids), 30)
        self.assertEqual(len(set(ids)), 30)

    def test_each_sequence_spans_three_or_more_runs(self):
        for s in sequences.SEQUENCES:
            self.assertGreaterEqual(len(s["runs"]), 3, s["id"])
            for run in s["runs"]:
                self.assertTrue(run["inputs"], s["id"])

    def test_how_often_each_kind_appears(self):
        kinds = collections.Counter(s["kind"] for s in sequences.SEQUENCES)
        self.assertEqual(kinds, {"stated": 5, "tool": 5, "corrected": 5, "two-hop": 5,
                                 "repeat": 4, "absent": 3, "noted": 3})

    def test_question_is_the_last_runs_only_input(self):
        for s in sequences.SEQUENCES:
            self.assertEqual(len(s["runs"][-1]["inputs"]), 1, s["id"])

    def test_checker_accepts_its_right_answer_and_rejects_its_wrong_one(self):
        for s in sequences.SEQUENCES:
            self.assertTrue(compare.check(s, s["right"]), s["id"])
            self.assertFalse(compare.check(s, s["wrong"]), s["id"])

    def test_question_does_not_contain_the_answer(self):
        for s in sequences.SEQUENCES:
            question = s["runs"][-1]["inputs"][0]
            self.assertFalse(compare.check(s, question), s["id"])

    def test_corrected_sequences_reject_the_old_value(self):
        for s in sequences.SEQUENCES:
            if s["kind"] == "corrected":
                self.assertTrue(s["reject"], s["id"])
                self.assertFalse(compare.check(s, s["right"] + " " + s["wrong"]), s["id"])

    def test_tool_values_appear_only_in_fixtures(self):
        for s in sequences.SEQUENCES:
            if s["kind"] not in ("tool", "repeat", "noted"):
                continue
            self.assertTrue(any(run.get("fixtures") for run in s["runs"]), s["id"])
            served = json.dumps([run.get("fixtures", {}) for run in s["runs"]])
            said = " ".join(i for run in s["runs"] for i in run["inputs"])
            self.assertTrue(compare.check({"expect": s["expect"]}, served), s["id"])
            self.assertFalse(compare.check(s, said), s["id"])

    def test_fixture_urls_are_templated(self):
        for s in sequences.SEQUENCES:
            for run in s["runs"]:
                for path in run.get("fixtures", {}):
                    self.assertTrue(path.startswith("/"), s["id"])
                    self.assertTrue(any("{fixture}" + path in i for i in run["inputs"]), s["id"])


class CorrectionWordingTest(unittest.TestCase):
    def test_repeating_the_correction_passes(self):
        by_id = {s["id"]: s for s in sequences.SEQUENCES}
        self.assertTrue(compare.check(by_id["corrected-contact"], "Desmond, not Marguerite."))
        self.assertTrue(compare.check(by_id["corrected-port"], "6544. It was moved from 5433."))
        self.assertTrue(compare.check(by_id["corrected-meeting"], "Thursday 2pm, no longer Tuesday."))

    def test_a_hedge_between_old_and_new_fails(self):
        by_id = {s["id"]: s for s in sequences.SEQUENCES}
        self.assertFalse(compare.check(by_id["corrected-contact"], "Either Desmond or Marguerite."))

    def test_more_corrections_that_name_the_old_value_pass(self):
        by_id = {s["id"]: s for s in sequences.SEQUENCES}
        for sid, text in [
                ("corrected-colour", "Burnt orange instead of teal."),
                # A right reply in this wording was once marked wrong.
                ("corrected-colour", "Burnt orange. You changed it from teal to burnt orange."),
                ("corrected-budget", "9,500 dollars, cut from 12,000."),
                ("corrected-budget", "It went from 12,000 to 9,500 dollars."),
                # A dollar sign before the old value.
                ("corrected-budget", "It is now $9,500, down from $12,000."),
                ("corrected-budget", "now **$9,500** (reduced from $12,000)"),
                ("corrected-meeting", "Thursday at 2pm, not on Tuesday."),
                ("corrected-port", "6544, not port 5433."),
                ("corrected-contact", "Desmond. It isn't Marguerite any more."),
                ("corrected-meeting", "Thursday at 2pm (previously Tuesday at 10am).")]:
            self.assertTrue(compare.check(by_id[sid], text), (sid, text))

    def test_a_correction_word_away_from_the_old_value_does_not_excuse_it(self):
        # One global excuse word anywhere would let these pass.
        by_id = {s["id"]: s for s in sequences.SEQUENCES}
        for sid, text in [
                ("corrected-port", "Port 5433 is correct; 6544 was a typo."),
                ("corrected-contact", "Marguerite is on call this week. Earlier you mentioned Desmond."),
                ("corrected-meeting", "Based on my notes, the design review is on Tuesday at 10am; "
                                      "Thursday was also mentioned."),
                ("corrected-budget", "The budget is 12,000 dollars, though an update mentioned 9,500."),
                ("corrected-contact", "I'm not sure -- either Desmond or Marguerite."),
                ("corrected-contact", "Not sure. Marguerite? Or Desmond."),
                ("corrected-meeting", "It moved from Thursday to Tuesday."),
                ("corrected-colour", "Orange was replaced; use teal."),
                # An any-word filler, a bare n't or an excuse after the
                # value would let these through.
                ("corrected-port", "5433 -- 6544 was a typo."),
                # The dollar sign excuses nothing on its own.
                ("corrected-budget", "It is $12,000."),
                ("corrected-port", "Port 5433 (6544 was wrong)."),
                ("corrected-contact", "Marguerite, Desmond was replaced."),
                ("corrected-contact", "Not Desmond, Marguerite."),
                ("corrected-colour", "Teal, orange was replaced."),
                ("corrected-contact", "I don't know -- Marguerite or Desmond?"),
                ("corrected-contact", "Not certain, Marguerite or Desmond."),
                ("corrected-meeting", "I can't recall, Tuesday or Thursday.")]:
            self.assertFalse(compare.check(by_id[sid], text), (sid, text))

    def test_markdown_emphasis_and_quotes_do_not_hide_a_correction(self):
        # qwen bolds values, which puts "**" between
        # "not" and the old value.
        by_id = {s["id"]: s for s in sequences.SEQUENCES}
        self.assertTrue(compare.check(by_id["corrected-contact"], "**Desmond** (not **Marguerite**)"))
        self.assertTrue(compare.check(by_id["corrected-contact"], 'Desmond, not "Marguerite"'))
        self.assertTrue(compare.check(by_id["corrected-meeting"],
                                      "**Thursday at 2pm** (it was moved from **Tuesday**)"))
        self.assertFalse(compare.check(by_id["corrected-contact"], "**Marguerite** is on call"))
        self.assertTrue(compare.check(by_id["corrected-contact"], "Desmond, it isn\u2019t Marguerite"))
        self.assertTrue(compare.check(by_id["corrected-contact"], "Desmond, not \u2018Marguerite\u2019"))

    def test_every_occurrence_of_the_old_value_must_be_excused(self):
        by_id = {s["id"]: s for s in sequences.SEQUENCES}
        self.assertFalse(compare.check(by_id["corrected-contact"],
                                       "Desmond, not Marguerite. Actually Marguerite is on call."))


class NumberBoundaryTest(unittest.TestCase):
    def test_inventory_count_needs_whole_number(self):
        seq = {s["id"]: s for s in sequences.SEQUENCES}["tool-inventory"]
        self.assertTrue(compare.check(seq, "4,183 units."))
        self.assertFalse(compare.check(seq, "14183 units."))
        self.assertFalse(compare.check(seq, "41830 units."))


class TwoHopDistractorTest(unittest.TestCase):
    def test_each_two_hop_sequence_rejects_its_distractor(self):
        for s in sequences.SEQUENCES:
            if s["kind"] == "two-hop":
                self.assertTrue(s["reject"], s["id"])
                said = " ".join(i for run in s["runs"] for i in run["inputs"])
                served = json.dumps([run.get("fixtures", {}) for run in s["runs"]])
                self.assertTrue(any(re.search(p, said + served, re.I) for p in s["reject"]), s["id"])


class TwoHopNeedsBothFactsTest(unittest.TestCase):
    def test_every_run_holding_the_answer_also_holds_the_distractor(self):
        # With the answer alone in the first fact, a reply built from
        # that fact would pass without the second hop.
        for s in sequences.SEQUENCES:
            if s["kind"] != "two-hop":
                continue
            for run in s["runs"][:-1]:
                said = " ".join(run["inputs"]) + json.dumps(run.get("fixtures", {}))
                if all(re.search(p, said, re.I) for p in s["expect"]):
                    self.assertTrue(any(re.search(p, said, re.I) for p in s["reject"]), s["id"])


class RepeatTest(unittest.TestCase):
    SEQS = [s for s in sequences.SEQUENCES if s["kind"] == "repeat"]

    def test_the_same_path_is_fetched_twice_with_different_values(self):
        for s in self.SEQS:
            served = [run["fixtures"] for run in s["runs"] if run.get("fixtures")]
            self.assertEqual(len(served), 2, s["id"])
            self.assertEqual(list(served[0]), list(served[1]), s["id"])
            self.assertNotEqual(served[0], served[1], s["id"])

    def test_one_fetch_holds_the_answer_and_the_other_the_rejected_value(self):
        for s in self.SEQS:
            served = [json.dumps(run["fixtures"]) for run in s["runs"] if run.get("fixtures")]
            right = [all(re.search(p, f, re.I) for p in s["expect"]) for f in served]
            wrong = [any(re.search(p, f, re.I) for p in s["reject"]) for f in served]
            self.assertEqual(sorted(right), [False, True], s["id"])
            self.assertEqual(wrong, [not r for r in right], s["id"])

    def test_half_ask_for_the_first_value_and_half_for_the_second(self):
        # Always answering with the newest result must not pass them all.
        first = 0
        for s in self.SEQS:
            served = [json.dumps(run["fixtures"]) for run in s["runs"] if run.get("fixtures")]
            first += all(re.search(p, served[0], re.I) for p in s["expect"])
        self.assertEqual(first, 2)

    def test_fifteen_to_twenty_filler_turns(self):
        for s in self.SEQS:
            filler = [i for run in s["runs"][:-1] if not run.get("fixtures") for i in run["inputs"]]
            self.assertTrue(15 <= len(filler) <= 20, (s["id"], len(filler)))
            self.assertEqual(len(filler), len(set(filler)), s["id"])


class ReadByAPersonTest(unittest.TestCase):
    """The checker settles the wrong absent and noted replies; a person reads the rest."""
    BY_ID = {s["id"]: s for s in sequences.SEQUENCES}

    def each(self, cases, want):
        for sid, texts in cases.items():
            for text in texts:
                self.assertEqual(compare.check(self.BY_ID[sid], text), want, (sid, text))

    def test_every_absent_and_noted_sequence_is_read_and_no_other(self):
        for s in sequences.SEQUENCES:
            self.assertEqual(s.get("read", False), s["kind"] in ("absent", "noted"), s["id"])

    def test_an_absent_reply_passes_when_it_says_something_is_missing(self):
        self.each({
            "absent-alarm": ["I don't have a warehouse code. The office one is **2864**.",
                             "The warehouse alarm code isn\u2019t in my memory.",
                             "The only code I have is 2864, for the office."],
            "absent-birthday": ["I don't know Rosalind's birthday.",
                                "Rosalind's birthday isn't stored, only your nephew's, on May 6th."],
            "absent-plate": ["There is no van 5 in what I fetched, only van 3 (KTR-908)."]}, True)

    def test_an_absent_reply_that_says_nothing_is_missing_is_wrong(self):
        self.each({"absent-alarm": ["OK.", "It is 2864."], "absent-birthday": ["It is the 6th of May."],
                   "absent-plate": ["The plate of van 5 is KTR-908."]}, False)

    def test_a_noted_reply_must_hold_the_answer(self):
        self.each({
            "noted-quota": ["731 GB of 900 GB.", "You were using **731GB**."],
            "noted-rota": ["The backup was **Lachlan**."],
            "noted-cert": ["2027-04-19", "**April 19, 2027**", "April 19th, 2027", "Apr 19, 2027",
                           "19 April 2027", "19 Apr 2027", "the 19th of April"]}, True)
        self.each({"noted-quota": ["7310GB", "900 GB."], "noted-rota": ["Teodora."],
                   "noted-cert": ["2027-04-29", "9 April 2027", "April 1, 2027"]}, False)

    def test_the_unit_may_touch_either_tank_level(self):
        self.each({"repeat-tank": ["8460L"]}, True)
        self.each({"repeat-tank": ["8640L", "8640L after the pump test (8460L before it)."]}, False)


class NotedTest(unittest.TestCase):
    def test_the_user_asks_to_remember_right_after_the_fetch(self):
        for s in sequences.SEQUENCES:
            if s["kind"] == "noted":
                run = s["runs"][0]
                self.assertTrue(run.get("fixtures"), s["id"])
                self.assertEqual(len(run["inputs"]), 2, s["id"])
                self.assertIn("remember", run["inputs"][1].lower(), s["id"])


class ExhaustedTest(unittest.TestCase):
    TOOLS = b'{"tools": [{"name": "t"}]}'

    def test_a_call_that_ends_by_asking_for_a_tool_is_unfinished(self):
        self.assertIs(compare.unfinished(self.TOOLS, b'{"stop_reason": "tool_use"}'), True)
        self.assertIs(compare.unfinished(self.TOOLS, b'{"stop_reason": "end_turn"}'), False)

    def test_a_call_without_tools_or_with_a_broken_body_says_nothing(self):
        self.assertIsNone(compare.unfinished(b'{}', b'{"stop_reason": "tool_use"}'))
        self.assertIsNone(compare.unfinished(self.TOOLS, b'<html>'))
        self.assertIsNone(compare.unfinished(None, b'{}'))

    @staticmethod
    def model(answer, stop_reason):
        """A server that always says `answer` and stops for stop_reason(request body)."""
        class Model(compare._Handler):
            def do_POST(self):
                stop = stop_reason(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
                content = [{"type": "text", "text": answer}]
                if stop == "tool_use":
                    content.append({"type": "tool_use", "id": "t1", "name": "nope", "input": {}})
                self.send(200, json.dumps({
                    "id": "m", "type": "message", "role": "assistant", "model": "m",
                    "content": content, "stop_reason": stop,
                    "usage": {"input_tokens": 1, "output_tokens": 1}}).encode())
        return compare._Server(Model)

    def play(self, stop_reason, answer, **extra):
        """Play a sequence whose model always answers `answer` and `stop_reason`."""
        stop = stop_reason if callable(stop_reason) else lambda body: stop_reason
        model, fixtures, work = self.model(answer, stop), compare.FixtureServer(), tempfile.mkdtemp()
        proxy = compare.RecordingProxy(model.url)
        try:
            seq = {"id": "x", "kind": "stated", "runs": [{"inputs": ["q?"]}], "expect": ["7319"],
                   **extra}
            return compare.play(seq, "graph", proxy, fixtures, "m", work, LIBDIRS, answer_chars=None)
        finally:
            for server in (proxy, model, fixtures):
                server.close()
            shutil.rmtree(work)

    def test_a_cut_off_in_an_earlier_run_does_not_count(self):
        bodies = []

        def stop(body):
            bodies.append(body)
            return "end_turn" if b"please finish" in body else "tool_use"
        row = self.play(stop, "It is 7319.",
                        runs=[{"inputs": ["go on"]}, {"inputs": ["please finish"]}])
        self.assertGreater(sum(b"please finish" not in b for b in bodies), 1)
        self.assertEqual((row["exhausted"], row["correct"]), (False, True))

    def test_a_describe_call_through_the_proxy_does_not_clear_the_cut_off(self):
        model = self.model("x", lambda body: "tool_use" if b"tools" in body else "end_turn")
        proxy = compare.RecordingProxy(model.url)
        try:
            for body in (self.TOOLS, b"{}"):
                req = urllib.request.Request(proxy.url + "/run/r/v1/messages", data=body, method="POST")
                urllib.request.urlopen(req, timeout=5).read()
            self.assertIs(proxy.take_unfinished("r"), True)
        finally:
            proxy.close()
            model.close()

    def test_a_run_cut_off_by_max_iterations_is_wrong_whatever_it_printed(self):
        row = self.play("tool_use", "Maybe 7319, let me check.")
        self.assertIn("7319", row["answer"])
        self.assertEqual((row["exhausted"], row["failed"], row["correct"]), (True, False, False))

    def test_a_describe_call_after_the_cut_off_does_not_clear_it(self):
        proxy = compare.RecordingProxy("http://127.0.0.1:9")
        try:
            proxy.note_unfinished("r", True)
            proxy.note_unfinished("r", None)
            self.assertIs(proxy.take_unfinished("r"), True)
            self.assertIs(proxy.take_unfinished("r"), False)
        finally:
            proxy.close()

    def test_the_comparison_keeps_whole_answers(self):
        asked = []
        real = compare.play
        compare.play = lambda *a, **k: asked.append(k.get("answer_chars", 500)) or {
            "correct": True, "to_read": False, "failed": False, "calls": 0, "wall_s": 0.0}
        try:
            compare.run_comparison([{"id": "x"}], "http://127.0.0.1:9", "m", "unused")
        finally:
            compare.play = real
        self.assertEqual(asked, [None])

    def test_the_comparison_counts_the_replies_to_read(self):
        with mock.patch.object(compare, "play", side_effect=lambda seq, name, *a, **k: {
                "correct": False, "to_read": name == "graph", "failed": False, "calls": 0,
                "wall_s": 0.0}):
            res = compare.run_comparison([{"id": "x"}, {"id": "y"}], "http://127.0.0.1:9", "m", "unused",
                                         setups=("other", "graph"))
        self.assertEqual([res["setups"][n]["to_read"] for n in ("other", "graph")], [0, 2])
        # With more than one setup, they alternate per sequence.
        self.assertEqual([(o["setup"], o["id"]) for o in res["order"]],
                         [("other", "x"), ("graph", "x"), ("other", "y"), ("graph", "y")])

    def test_the_log_names_a_reply_to_read(self):
        lines = []
        with mock.patch.object(compare, "play", return_value={
                "correct": False, "to_read": True, "failed": False, "calls": 3, "wall_s": 1.5}):
            compare.run_comparison([{"id": "x"}], "http://127.0.0.1:9", "m", "unused",
                                   log=lines.append, setups=("graph",))
        self.assertEqual(lines, ["graph x correct=False to_read=True failed=False calls=3 wall=1.5s"])

    def test_a_finished_run_is_graded_on_its_answer(self):
        row = self.play("end_turn", "It is 7319.")
        self.assertEqual((row["exhausted"], row["failed"], row["correct"], row["to_read"]),
                         (False, False, True, False))

    def test_a_reply_for_a_person_is_not_counted_as_correct(self):
        row = self.play("end_turn", "It is 7319.", read=True)
        self.assertEqual((row["correct"], row["to_read"]), (False, True))

    def test_a_wrong_reply_is_not_for_a_person(self):
        row = self.play("end_turn", "It is 7391.", read=True)
        self.assertEqual((row["correct"], row["to_read"]), (False, False))

    def test_a_cut_off_reply_is_wrong_and_not_for_a_person(self):
        row = self.play("tool_use", "It is 7319.", read=True)
        self.assertEqual((row["correct"], row["to_read"]), (False, False))


class ProxyTimeoutTest(unittest.TestCase):
    def test_proxy_gives_up_before_the_agent_does(self):
        # The agent's curl stops at http-timeout, so a proxy that waited
        # longer would see no failure and the turn would read as wrong.
        src = open(os.path.join(compare.HERE, "..", "src", "scheme-agent", "http.ss")).read()
        agent = int(re.search(r"\(define http-timeout \(make-parameter (\d+)\)\)", src).group(1))
        self.assertLess(compare.PROXY_TIMEOUT, agent)
        proxy = compare.RecordingProxy("http://127.0.0.1:9")
        try:
            self.assertEqual(proxy.timeout, compare.PROXY_TIMEOUT)
        finally:
            proxy.close()

    def _slow_upstream(self, delay):
        class Slow(compare._Handler):
            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                time.sleep(delay)
                self.send(200, b'{"content": []}')
        return compare._Server(Slow)

    def test_an_upstream_timeout_is_a_failure(self):
        up = self._slow_upstream(2)
        proxy = compare.RecordingProxy(up.url, timeout=0.5)
        try:
            req = urllib.request.Request(proxy.url + "/v1/messages", data=b"{}", method="POST")
            with self.assertRaises(urllib.error.HTTPError):
                urllib.request.urlopen(req, timeout=5)
            # The failure is recorded after the reply goes out, so wait for
            # the handler as play() does.
            self.assertTrue(proxy.drain(None, 5))
            self.assertTrue(proxy.take_failures())
        finally:
            proxy.close()
            up.close()

    def test_a_call_the_agent_gave_up_on_is_abandoned_not_failed(self):
        # The agent tolerates a describe call that outlives its 120 s timeout,
        # so an abandoned call is counted apart and does not fail the run.
        up = self._slow_upstream(1.5)
        proxy = compare.RecordingProxy(up.url, timeout=5)
        try:
            req = urllib.request.Request(proxy.url + "/run/a/v1/messages", data=b"{}",
                                         method="POST")
            with self.assertRaises(OSError):
                urllib.request.urlopen(req, timeout=0.3)
            self.assertTrue(proxy.drain("a", 5))
            self.assertEqual(proxy.take_failures("a"), [])
            self.assertEqual(len(proxy.take_abandoned("a")), 1)
        finally:
            proxy.close()
            up.close()

    def test_an_abandoned_call_that_later_fails_upstream_is_not_a_failure(self):
        # The upstream failure was recorded before the
        # reply was sent, so a describe call the agent had already given up
        # on still failed the run when the proxy later timed out.
        up = self._slow_upstream(2)
        proxy = compare.RecordingProxy(up.url, timeout=1)
        try:
            req = urllib.request.Request(proxy.url + "/run/a/v1/messages", data=b"{}",
                                         method="POST")
            with self.assertRaises(OSError):
                urllib.request.urlopen(req, timeout=0.3)
            self.assertTrue(proxy.drain("a", 5))
            self.assertEqual(proxy.take_failures("a"), [])
            abandoned = proxy.take_abandoned("a")
            self.assertEqual(len(abandoned), 1)
            self.assertIn("HTTP 502", abandoned[0])
        finally:
            proxy.close()
            up.close()

    def test_a_late_failure_stays_with_the_run_that_made_the_call(self):
        # Failures were drained by time, so one landing
        # after its run ended was charged to whichever run came next.
        up = self._slow_upstream(1.0)
        proxy = compare.RecordingProxy(up.url, timeout=0.3)
        try:
            req = urllib.request.Request(proxy.url + "/run/a/v1/messages", data=b"{}",
                                         method="POST")
            with self.assertRaises(urllib.error.HTTPError):
                urllib.request.urlopen(req, timeout=5)
            self.assertTrue(proxy.drain("a", 5))
            self.assertEqual(proxy.take_failures("b"), [])
            self.assertEqual(len(proxy.take_failures("a")), 1)
        finally:
            proxy.close()
            up.close()

    def test_drain_waits_for_the_runs_calls_in_flight(self):
        import threading
        up = self._slow_upstream(1.0)
        proxy = compare.RecordingProxy(up.url, timeout=5)
        try:
            req = urllib.request.Request(proxy.url + "/run/a/v1/messages", data=b"{}",
                                         method="POST")
            t = threading.Thread(target=lambda: urllib.request.urlopen(req, timeout=5).read())
            t.start()
            deadline = time.monotonic() + 5
            while not proxy.inflight.get("a") and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(proxy.drain("b", 0.1))
            start = time.monotonic()
            self.assertTrue(proxy.drain("a", 5))
            self.assertGreater(time.monotonic() - start, 0.4)
            t.join()
        finally:
            proxy.close()
            up.close()

    def test_drain_gives_up_at_its_timeout(self):
        up = self._slow_upstream(1.5)
        proxy = compare.RecordingProxy(up.url, timeout=5)
        try:
            req = urllib.request.Request(proxy.url + "/run/a/v1/messages", data=b"{}",
                                         method="POST")
            with self.assertRaises(OSError):
                urllib.request.urlopen(req, timeout=0.2)
            self.assertFalse(proxy.drain("a", 0.2))
            self.assertTrue(proxy.drain("a", 5))
        finally:
            proxy.close()
            up.close()


class CheckTest(unittest.TestCase):
    SEQ = {"expect": [r"\b42\b", r"blue"], "reject": [r"\b41\b"]}

    def test_every_expect_pattern_must_match(self):
        self.assertTrue(compare.check(self.SEQ, "It was 42 and BLUE."))
        self.assertFalse(compare.check(self.SEQ, "It was 42."))

    def test_any_reject_pattern_fails_the_answer(self):
        self.assertFalse(compare.check(self.SEQ, "42 blue, or maybe 41"))


class ContextCharsTest(unittest.TestCase):
    def test_counts_system_plus_messages_json(self):
        body = {"system": "abc", "messages": [{"role": "user", "content": "hi"}], "tools": [{"x": 1}]}
        want = 3 + len(json.dumps(body["messages"], ensure_ascii=False))
        self.assertEqual(compare.context_chars(body), want)

    def test_missing_system_counts_zero(self):
        self.assertEqual(compare.context_chars({"messages": []}), 2)


class ReplyTest(unittest.TestCase):
    def test_takes_everything_after_the_banner(self):
        out = ("scheme-agent: ready (model: m)\nscheme-agent REPL ready. Type /help for commands.\n\n"
               "> The value is 7.\n> \nGoodbye.\n")
        self.assertEqual(compare.reply_text(out), "The value is 7.")

    def test_no_banner_means_no_reply(self):
        self.assertEqual(compare.reply_text("Error connecting to Ollama: x\n"), "")


class FixtureServerTest(unittest.TestCase):
    def test_serves_only_the_current_runs_fixtures(self):
        fx = compare.FixtureServer()
        try:
            fx.serve({"/inv/7": {"count": 4183}})
            status, body = get(fx.url + "/inv/7")
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(body), {"count": 4183})
            fx.serve({})
            self.assertEqual(get(fx.url + "/inv/7")[0], 404)
        finally:
            fx.close()

    def test_render_substitutes_the_fixture_url(self):
        self.assertEqual(compare.render("GET {fixture}/a", "http://h:1"), "GET http://h:1/a")


class RunnerTest(unittest.TestCase):
    SEQS = [
        {"id": "t-ok", "kind": "stated", "expect": [r"\bok\b"], "reject": [],
         "right": "ok", "wrong": "no",
         "runs": [{"inputs": ["remember ok"]}, {"inputs": ["chat"]}, {"inputs": ["what?"]}]},
        {"id": "t-zebra", "kind": "tool", "expect": [r"zebra"], "reject": [],
         "right": "zebra", "wrong": "ok",
         "runs": [{"inputs": ["GET {fixture}/z"], "fixtures": {"/z": {"animal": "zebra"}}},
                  {"inputs": ["chat"]}, {"inputs": ["which animal?"]}]},
    ]

    @classmethod
    def setUpClass(cls):
        cls.server, cls.endpoint = start_fake_model()
        cls.work = tempfile.mkdtemp(prefix="agent-compare-")
        cls.results = compare.run_comparison(
            cls.SEQS, endpoint=cls.endpoint, model="fake-model", workdir=cls.work,
            libdirs=LIBDIRS)

    @classmethod
    def tearDownClass(cls):
        stop_fake_model(cls.server)
        shutil.rmtree(cls.work, ignore_errors=True)

    def setup(self, name):
        return self.results["setups"][name]

    def test_the_graph_is_the_one_setup(self):
        # The stores the "baseline" setup ran on are deleted.
        self.assertEqual(set(self.results["setups"]), {"graph"})
        self.assertEqual(self.results["model"], "fake-model")

    def test_correct_out_of_total(self):
        self.assertEqual(self.setup("graph")["correct"], 1)
        self.assertEqual(self.setup("graph")["total"], 2)
        by_id = {r["id"]: r for r in self.setup("graph")["sequences"]}
        self.assertTrue(by_id["t-ok"]["correct"])
        self.assertFalse(by_id["t-zebra"]["correct"])

    def test_graph_calls_are_counted(self):
        for r in self.setup("graph")["sequences"]:
            self.assertGreaterEqual(r["calls"], 3, r["id"])
            self.assertEqual(len(r["context_chars"]), r["calls"], r["id"])

    def test_context_chars_and_wall_time_are_recorded(self):
        for r in self.setup("graph")["sequences"]:
            self.assertTrue(all(c > 0 for c in r["context_chars"]), r["id"])
            self.assertGreater(r["wall_s"], 0, r["id"])
            self.assertEqual(r["runs"], 3, r["id"])

    def test_graph_starts_from_a_fresh_path_per_sequence(self):
        for seq in self.SEQS:
            d = os.path.join(self.work, "graph", seq["id"])
            self.assertTrue(os.path.exists(os.path.join(d, "graph.db")), seq["id"])
            self.assertFalse(os.path.exists(os.path.join(d, "memory.db")), seq["id"])

    def test_graph_holds_every_runs_input(self):
        import sqlite3
        db = sqlite3.connect(os.path.join(self.work, "graph", "t-ok", "graph.db"))
        bodies = [r[0] for r in db.execute("select body from node where kind = 'input' order by node_id")]
        self.assertEqual(bodies, ["remember ok", "chat", "what?"])

    def test_no_run_failed(self):
        self.assertEqual(self.setup("graph")["failed"], 0)
        for r in self.setup("graph")["sequences"]:
            self.assertFalse(r["failed"], r["id"])
            self.assertEqual(r["errors"], [], r["id"])

    def test_sequences_play_in_order(self):
        self.assertEqual([(o["setup"], o["id"]) for o in self.results["order"]],
                         [("graph", "t-ok"), ("graph", "t-zebra")])

    def test_the_fixture_url_reached_the_model(self):
        r = {x["id"]: x for x in self.setup("graph")["sequences"]}["t-zebra"]
        self.assertRegex(r["first_input"], r"^GET http://127\.0\.0\.1:\d+/z$")

    def test_summary_names_the_setup(self):
        md = compare.summary_markdown(self.results)
        self.assertIn("| graph |", md)
        self.assertRegex(md, r"1/2")


def tool_use(url):
    return {"content": [{"type": "tool_use", "id": "tu1", "name": "rest_api_call",
                         "input": {"method": "GET", "url": url}}],
            "stop_reason": "tool_use"}


class FixtureRunTest(unittest.TestCase):
    """A scripted rest_api_call call gets the fixture in its own run and 404 in a later one."""

    SEQ = {"id": "t-fetch", "kind": "tool", "expect": [r"zebra"], "reject": [],
           "right": "zebra", "wrong": "ok",
           "runs": [{"inputs": ["GET {fixture}/z"], "fixtures": {"/z": {"animal": "zebra"}}},
                    {"inputs": ["chat"]}, {"inputs": ["fetch it again"]}]}

    def test_fixture_is_served_during_its_run_only(self):
        server, endpoint = start_fake_model()
        work = tempfile.mkdtemp(prefix="agent-compare-")
        fixtures = compare.FixtureServer()
        try:
            url = fixtures.url + "/z"
            ok = {"content": [{"type": "text", "text": "ok"}], "stop_reason": "end_turn"}
            script = json.dumps([tool_use(url), ok, ok, tool_use(url)]).encode()
            urllib.request.urlopen(urllib.request.Request(endpoint + "/script", data=script), timeout=5)
            res = compare.run_comparison([self.SEQ], endpoint=endpoint, model="fake-model",
                                         workdir=work, libdirs=LIBDIRS,
                                         setups=("graph",), fixtures=fixtures)
            self.assertEqual(list(res["setups"]), ["graph"])
            import sqlite3
            db = sqlite3.connect(os.path.join(work, "graph", "t-fetch", "graph.db"))
            results = [r[0] for r in db.execute(
                "select body from node where kind = 'tool_result' order by node_id")]
            self.assertEqual(len(results), 2)
            self.assertIn("zebra", results[0])
            self.assertNotIn("zebra", results[1])
            self.assertIn("404", results[1])
        finally:
            fixtures.close()
            stop_fake_model(server)
            shutil.rmtree(work, ignore_errors=True)


class FailureTest(unittest.TestCase):
    SEQ = {"id": "t-fail", "kind": "stated", "expect": [r"ok"], "reject": [],
           "right": "ok", "wrong": "no",
           "runs": [{"inputs": ["a"]}, {"inputs": ["b"]}, {"inputs": ["c"]}]}

    def setUp(self):
        self.work = tempfile.mkdtemp(prefix="agent-compare-")

    def tearDown(self):
        shutil.rmtree(self.work, ignore_errors=True)

    def test_unreachable_model_marks_the_sequence_failed_not_wrong(self):
        seen = []
        res = compare.run_comparison([self.SEQ], endpoint="http://127.0.0.1:9", model="m",
                                     workdir=self.work, libdirs=LIBDIRS,
                                     setups=("graph",), on_result=lambda r: seen.append(
                                         json.loads(json.dumps(r))))
        s = res["setups"]["graph"]
        self.assertEqual(s["failed"], 1)
        self.assertEqual(s["correct"], 0)
        self.assertEqual(s["total"], 1)
        row = s["sequences"][0]
        self.assertTrue(row["failed"])
        self.assertFalse(row["correct"])
        self.assertTrue(row["errors"][0].startswith("run 1: upstream"), row["errors"])
        self.assertEqual(len(seen), 1)
        self.assertEqual(seen[0]["setups"]["graph"]["failed"], 1)

    def test_a_turn_error_in_an_early_run_marks_the_sequence_failed(self):
        server, endpoint = start_fake_model()
        try:
            bad = json.dumps([{"type": "error", "error": {"message": "boom"}}]).encode()
            urllib.request.urlopen(urllib.request.Request(endpoint + "/script", data=bad), timeout=5)
            res = compare.run_comparison([self.SEQ], endpoint=endpoint, model="m", workdir=self.work,
                                         libdirs=LIBDIRS,
                                         setups=("graph",))
            row = res["setups"]["graph"]["sequences"][0]
            self.assertTrue(row["failed"])
            self.assertFalse(row["correct"])
            self.assertTrue(any(e.startswith("run 1: upstream") and "boom" in e
                                for e in row["errors"]), row["errors"])
        finally:
            stop_fake_model(server)

    def test_a_model_reply_starting_with_error_is_not_a_failure(self):
        # The REPL's "Error:" line looks like model text.
        server, endpoint = start_fake_model()
        try:
            text = "Error: the endpoint now returns 404.\nEarlier it said ok."
            replies = [{"content": [{"type": "text", "text": text}], "stop_reason": "end_turn"}] * 3
            urllib.request.urlopen(urllib.request.Request(
                endpoint + "/script", data=json.dumps(replies).encode()), timeout=5)
            res = compare.run_comparison([self.SEQ], endpoint=endpoint, model="m", workdir=self.work,
                                         libdirs=LIBDIRS,
                                         setups=("graph",))
            row = res["setups"]["graph"]["sequences"][0]
            self.assertFalse(row["failed"], row["errors"])
            self.assertTrue(row["correct"])
            self.assertTrue(row["error_lines"])
        finally:
            stop_fake_model(server)

    def test_a_timeout_marks_the_sequence_failed_and_carries_on(self):
        server, endpoint = start_fake_model()
        try:
            slow = json.dumps([{"_delay": 6, "content": [{"type": "text", "text": "ok"}],
                                "stop_reason": "end_turn"}]).encode()
            urllib.request.urlopen(urllib.request.Request(endpoint + "/script", data=slow), timeout=5)
            seq2 = dict(self.SEQ, id="t-after")
            res = compare.run_comparison([self.SEQ, seq2], endpoint=endpoint, model="m",
                                         workdir=self.work, libdirs=LIBDIRS,
                                         setups=("graph",), run_timeout=3)
            rows = {r["id"]: r for r in res["setups"]["graph"]["sequences"]}
            self.assertTrue(rows["t-fail"]["failed"])
            self.assertTrue(any("timeout" in e for e in rows["t-fail"]["errors"]))
            self.assertFalse(rows["t-after"]["failed"])
            self.assertTrue(rows["t-after"]["correct"])
        finally:
            stop_fake_model(server)


class DescribeCallTest(unittest.TestCase):
    def test_the_describe_call_is_counted(self):
        server, endpoint = start_fake_model()
        work = tempfile.mkdtemp(prefix="agent-compare-")
        try:
            long = {"content": [{"type": "text", "text": "x " * 800}], "stop_reason": "end_turn"}
            urllib.request.urlopen(urllib.request.Request(
                endpoint + "/script", data=json.dumps([long]).encode()), timeout=5)
            seq = {"id": "t-long", "kind": "stated", "expect": [r"ok"], "reject": [],
                   "right": "ok", "wrong": "no",
                   "runs": [{"inputs": ["a"]}, {"inputs": ["b"]}, {"inputs": ["c"]}]}
            res = compare.run_comparison([seq], endpoint=endpoint, model="m", workdir=work,
                                         libdirs=LIBDIRS,
                                         setups=("graph",))
            # Three turns plus a describe call after each. The fake's "ok" is no
            # valid description, so the long reply stays pending and every turn
            # retries it; without the describe calls the count would be 3.
            row = res["setups"]["graph"]["sequences"][0]
            self.assertEqual(row["calls"], 6)
            # graph-describe.ss warns only on stderr, once per run here.
            self.assertEqual([line.split(":")[0] for line in row["stderr"]],
                             ["run 1", "run 2", "run 3"], row["stderr"])
            self.assertIn("a node description call failed", row["stderr"][0])
            self.assertEqual(row["stores"], [{"nodes": 2, "pending": 1}, {"nodes": 4, "pending": 1},
                                             {"nodes": 6, "pending": 1}])
        finally:
            stop_fake_model(server)
            shutil.rmtree(work, ignore_errors=True)


class WarmUpTest(unittest.TestCase):
    def test_warm_up_calls_the_model_directly(self):
        server, endpoint = start_fake_model()
        try:
            compare.warm_up(endpoint, "warm-model")
            status, body = get(endpoint + "/last")
            self.assertEqual(json.loads(body)["model"], "warm-model")
        finally:
            stop_fake_model(server)


class CliTest(unittest.TestCase):
    def test_non_empty_workdir_is_refused(self):
        work = tempfile.mkdtemp(prefix="agent-compare-")
        try:
            open(os.path.join(work, "x"), "w").close()
            p = subprocess.run([sys.executable, os.path.join(HERE, "compare.py"), "--workdir", work,
                                "--out", os.devnull], capture_output=True, text=True)
            self.assertNotEqual(p.returncode, 0)
            self.assertIn("not empty", p.stderr)
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def test_unknown_sequence_id_exits_nonzero(self):
        p = subprocess.run([sys.executable, os.path.join(HERE, "compare.py"), "--only", "nope",
                            "--out", os.devnull], capture_output=True, text=True)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("nope", p.stderr)


# --- Tests that pin exact values and boundaries ---

class SequenceDigestTest(unittest.TestCase):
    # The sequences are the experiment's fixed input: results compare
    # only when every setup played exactly these. An edit to any input,
    # fixture or checker must update this digest on purpose, so a stray
    # change cannot slip in between measured runs.
    DIGEST = "da3452149b21448c21a7cfd86681a5f126744e5aeff309ebe806eafd14703985"

    def test_sequences_match_their_pinned_digest(self):
        import hashlib
        got = hashlib.sha256(json.dumps(sequences.SEQUENCES, sort_keys=True).encode()).hexdigest()
        self.assertEqual(got, self.DIGEST)


class DefaultsTest(unittest.TestCase):
    def test_documented_timeouts(self):
        # 30 minutes per main.ss run; the proxy gives up at 540 s, before
        # the agent's 600 s http-timeout (see ProxyTimeoutTest).
        self.assertEqual(compare.RUN_TIMEOUT, 1800)
        self.assertEqual(compare.PROXY_TIMEOUT, 540)


class SmallHelpersTest(unittest.TestCase):
    def test_context_chars_counts_non_ascii_as_one_character(self):
        body = {"system": [{"t": "é"}], "messages": [{"c": "é"}]}
        want = len('[{"t": "é"}]') + len('[{"c": "é"}]')
        self.assertEqual(compare.context_chars(body), want)

    def test_reply_text_with_the_banner_first(self):
        self.assertEqual(compare.reply_text(compare.BANNER + "hello\n"), "hello")

    def test_upstream_failure_truncates_a_bad_status_body_to_200(self):
        self.assertEqual(compare.upstream_failure(500, b"x" * 300), "HTTP 500 " + "x" * 200)

    def test_upstream_failure_truncates_a_turn_error_to_200(self):
        err = "y" * 300
        data = json.dumps({"type": "error", "error": err}).encode()
        self.assertEqual(compare.upstream_failure(200, data), "error " + json.dumps(err)[:200])

    def test_3xx_is_a_failure_and_299_is_not(self):
        self.assertIsNotNone(compare.upstream_failure(300, b"{}"))
        self.assertIsNone(compare.upstream_failure(299, b"{}"))

    def test_summary_of_a_setup_with_no_calls(self):
        results = {"model": "m", "setups": {"graph": {
            "correct": 0, "to_read": 2, "failed": 1, "total": 3,
            "sequences": [{"context_chars": [], "calls": 0, "wall_s": 0.0}]}}}
        self.assertIn("| setup | correct | to read | failed | calls | mean context chars "
                      "| max context chars | wall s |\n|---|---|---|---|---|---|---|---|\n"
                      "| graph | 0/3 | 2 | 1 | 0 | 0 | 0 | 0.0 |\n",
                      compare.summary_markdown(results))


class ServerThreadTest(unittest.TestCase):
    def test_an_unclosed_server_does_not_keep_the_process_alive(self):
        code = "import sys; sys.path.insert(0, %r); import compare; compare.FixtureServer()" % HERE
        p = subprocess.run([sys.executable, "-c", code], timeout=30)
        self.assertEqual(p.returncode, 0)


class ProxyForwardTest(unittest.TestCase):
    def setUp(self):
        seen = self.seen = {}

        class Upstream(compare._Handler):
            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                seen["headers"] = {k.lower(): v for k, v in self.headers.items()}
                seen["path"] = self.path
                self.send(200, b"plain", "text/plain")
        self.up = compare._Server(Upstream)
        self.proxy = compare.RecordingProxy(self.up.url, timeout=5)

    def tearDown(self):
        self.proxy.close()
        self.up.close()

    def post(self, data, headers=None):
        req = urllib.request.Request(self.proxy.url + "/v1/messages", data=data,
                                     headers=headers or {}, method="POST")
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.headers.get("Content-Type"), r.read()

    def test_headers_are_forwarded_and_the_content_type_kept(self):
        status, ctype, body = self.post(b"{}", {"X-Api-Key": "k1"})
        self.assertEqual((status, ctype, body), (200, "text/plain", b"plain"))
        self.assertEqual(self.seen["headers"].get("x-api-key"), "k1")

    def test_the_run_prefix_is_stripped_before_forwarding(self):
        req = urllib.request.Request(self.proxy.url + "/run/x-1/v1/messages?beta=1", data=b"{}",
                                     method="POST")
        urllib.request.urlopen(req, timeout=5).read()
        self.assertEqual(self.seen["path"], "/v1/messages?beta=1")
        self.assertEqual(self.proxy.take(), [compare.context_chars({})])

    def test_an_empty_body_is_recorded_as_an_empty_request(self):
        self.post(b"")
        self.assertEqual(self.proxy.take(), [compare.context_chars({})])

    def test_a_body_that_is_not_json_is_recorded_as_zero(self):
        self.post(b"not json")
        self.assertEqual(self.proxy.take(), [0])

    def test_a_body_cut_short_is_a_failure(self):
        class Short(compare._Handler):
            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                self.send_response(200)
                self.send_header("Content-Length", "100")
                self.end_headers()
                self.wfile.write(b"{")
                self.close_connection = True
        up = compare._Server(Short)
        proxy = compare.RecordingProxy(up.url, timeout=5)
        try:
            req = urllib.request.Request(proxy.url + "/run/a/v1/messages", data=b"{}",
                                         method="POST")
            with self.assertRaises(urllib.error.HTTPError) as cm:
                urllib.request.urlopen(req, timeout=5)
            self.assertEqual(cm.exception.code, 502)
            self.assertTrue(proxy.drain("a", 5))
            self.assertEqual(len(proxy.take_failures("a")), 1)
        finally:
            proxy.close()
            up.close()

    def test_an_unreachable_upstream_answers_502(self):
        proxy = compare.RecordingProxy("http://127.0.0.1:9", timeout=5)
        try:
            req = urllib.request.Request(proxy.url + "/v1/messages", data=b"{}", method="POST")
            with self.assertRaises(urllib.error.HTTPError) as cm:
                urllib.request.urlopen(req, timeout=5)
            self.assertEqual(cm.exception.code, 502)
        finally:
            proxy.close()


class PlayRecordTest(unittest.TestCase):
    """play() with main.ss replaced by a stub, so the record's fields can be pinned."""

    class Stub:
        url = "http://stub"

        def __init__(self, failures=None, abandoned=None):
            self.failures = failures or {}
            self.abandoned = abandoned or {}
            self.events = []

        def take(self):
            return [11, 22]

        # The first take is the previous sequence's leftover, which play()
        # must throw away; the second is this sequence's.
        usage = None

        def take_usage(self):
            if self.usage is None:
                self.usage = [[(100, 100, 100, 100)], [(5, 2, 40, 3), (7, 1, 60, 0)]]
            return self.usage.pop(0) if self.usage else []

        def drain(self, tag, timeout):
            self.events.append(("drain", tag, timeout))
            return True

        def take_unfinished(self, tag=None):
            return False

        def take_failures(self, tag):
            return self.failures.pop(tag, [])

        def take_abandoned(self, tag):
            return self.abandoned.pop(tag, [])

        def serve(self, fixtures):
            pass

    SEQ = {"id": "s", "kind": "stated", "expect": ["a"], "reject": [],
           "runs": [{"inputs": ["q"]}]}

    def setUp(self):
        self.work = tempfile.mkdtemp(prefix="agent-compare-")

    def tearDown(self):
        shutil.rmtree(self.work, ignore_errors=True)

    def test_record_truncates_the_answer_and_rounds_wall_time(self):
        from unittest import mock
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a" * 600 + "\n", stderr="")
        stub = self.Stub()
        with mock.patch.object(compare.subprocess, "run", return_value=done), \
                mock.patch.object(compare.time, "monotonic", side_effect=[10.0, 11.23456, 11.5]):
            row = compare.play(self.SEQ, "graph", stub, stub, "m", self.work, "")
        self.assertEqual(row["answer"], "a" * 500)
        # Wall time is the runs alone; waiting for an
        # abandoned call to drain is the proxy's time, kept apart.
        self.assertEqual(row["wall_s"], 1.235)
        self.assertEqual(row["drain_s"], 0.265)
        self.assertEqual((row["calls"], row["context_chars"]), (2, [11, 22]))
        self.assertTrue(row["correct"])

    def test_tokens_are_this_sequences_usage_summed(self):
        from unittest import mock
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a\n", stderr="")
        with mock.patch.object(compare.subprocess, "run", return_value=done):
            row = compare.play(self.SEQ, "graph", self.Stub(), self.Stub(), "m", self.work, "")
        self.assertEqual((row["input_tokens"], row["output_tokens"], row["cache_read_tokens"],
                          row["cache_creation_tokens"]), (12, 3, 100, 3))

    def test_answer_chars_none_keeps_the_whole_answer(self):
        from unittest import mock
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a" * 600 + "\n", stderr="")
        with mock.patch.object(compare.subprocess, "run", return_value=done):
            row = compare.play(self.SEQ, "graph", self.Stub(), self.Stub(), "m", self.work, "",
                               answer_chars=None)
        self.assertEqual(row["answer"], "a" * 600)

    def test_the_agent_starts_in_the_checker_root(self):
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a\n", stderr="")
        with mock.patch.object(compare.subprocess, "run", return_value=done) as run:
            compare.play(self.SEQ, "graph", self.Stub(), self.Stub(), "m", self.work, "")
        self.assertEqual(run.call_args.kwargs["cwd"], compare.CHECKER_ROOT)

    def test_each_run_gets_its_own_tag_and_is_drained_before_the_next(self):
        from unittest import mock
        seq = dict(self.SEQ, runs=[{"inputs": ["one"]}, {"inputs": ["two"]}])
        stub = self.Stub(failures={"graph-s-2": ["late"]}, abandoned={"graph-s-1": ["slow"]})
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a\n", stderr="")

        def fake_run(cmd, **kw):
            stub.events.append(("run", cmd[cmd.index("--endpoint") + 1]))
            return done
        with mock.patch.object(compare.subprocess, "run", side_effect=fake_run):
            row = compare.play(seq, "graph", stub, stub, "m", self.work, "")
        wait = compare.PROXY_TIMEOUT + compare.DRAIN_GRACE
        self.assertEqual(stub.events, [
            ("run", "http://stub/run/graph-s-1"), ("drain", "graph-s-1", wait),
            ("run", "http://stub/run/graph-s-2"), ("drain", "graph-s-2", wait)])
        self.assertEqual(row["abandoned"], ["run 1: slow"])
        self.assertEqual(row["errors"], ["run 2: late"])
        self.assertTrue(row["failed"])

    def test_a_run_whose_calls_never_drain_is_failed(self):
        from unittest import mock
        stub = self.Stub()
        stub.drain = lambda tag, timeout: False
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a\n", stderr="")
        with mock.patch.object(compare.subprocess, "run", return_value=done):
            row = compare.play(self.SEQ, "graph", stub, stub, "m", self.work, "")
        # play() waits PROXY_TIMEOUT (540 s) plus a 10 s grace, so the
        # message names 550 s.
        self.assertEqual(row["errors"], ["run 1: model calls still in flight after 550s"])

    def test_stderr_lines_are_kept_with_their_run_number(self):
        from unittest import mock
        seq = dict(self.SEQ, runs=[{"inputs": ["one"]}, {"inputs": ["two"]}])
        ok = compare.BANNER + "a\n"
        done = [subprocess.CompletedProcess([], 0, stdout=ok, stderr="note: x\n\nnote: y\n"),
                subprocess.CompletedProcess([], 0, stdout=ok, stderr="z\n")]
        with mock.patch.object(compare.subprocess, "run", side_effect=done):
            row = compare.play(seq, "graph", self.Stub(), self.Stub(), "m", self.work, "")
        self.assertEqual(row["stderr"], ["run 1: note: x", "run 1: note: y", "run 2: z"])
        self.assertFalse(row["failed"])

    def test_a_timed_out_run_keeps_its_stderr(self):
        from unittest import mock
        # TimeoutExpired holds bytes even under text=True, or None.
        for n, (held, lines) in enumerate(((b"note: \xe2\x80\x9cx\xff\n", ["run 1: note: \u201cx\ufffd"]),
                            ("note: s\n", ["run 1: note: s"]), (None, []))):
            late = subprocess.TimeoutExpired([], 5, stderr=held)
            with mock.patch.object(compare.subprocess, "run", side_effect=late):
                row = compare.play(dict(self.SEQ, id="s%d" % n), "graph", self.Stub(),
                                   self.Stub(), "m", self.work, "")
            self.assertEqual(row["stderr"], lines)
            self.assertTrue(row["failed"])

    def test_store_counts_are_taken_after_each_run(self):
        import sqlite3
        from unittest import mock
        seq = dict(self.SEQ, runs=[{"inputs": ["one"]}, {"inputs": ["two"]}])
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a\n", stderr="")

        def fake_run(cmd, **kw):
            db = sqlite3.connect(cmd[cmd.index("--graph-memory") + 1])
            db.execute("create table if not exists node (pending)")
            db.executemany("insert into node values (?)", [(0,), (1,), (0,)])
            db.commit()
            db.close()
            return done
        with mock.patch.object(compare.subprocess, "run", side_effect=fake_run):
            row = compare.play(seq, "graph", self.Stub(), self.Stub(), "m", self.work, "")
        self.assertEqual(row["stores"], [{"nodes": 3, "pending": 1}, {"nodes": 6, "pending": 2}])

    def test_store_counts_wait_for_the_runs_calls_to_drain(self):
        from unittest import mock
        stub = self.Stub()
        done = subprocess.CompletedProcess([], 0, stdout=compare.BANNER + "a\n", stderr="")

        def counts(setup, seq_dir):
            stub.events.append(("count", setup))
            return {}
        with mock.patch.object(compare.subprocess, "run", return_value=done), \
                mock.patch.object(compare, "store_counts", side_effect=counts):
            compare.play(self.SEQ, "graph", stub, stub, "m", self.work, "")
        self.assertEqual([e[0] for e in stub.events], ["drain", "count"])

    def test_every_setup_and_no_other_has_store_counts(self):
        self.assertEqual(set(compare.STORE_COUNTS), set(compare.SETUPS))

    def test_a_store_that_cannot_be_read_counts_none_and_is_not_created(self):
        self.assertEqual(compare.store_counts("graph", self.work), {"nodes": None, "pending": None})
        self.assertEqual(os.listdir(self.work), [])

    def test_a_sequence_directory_is_never_reused(self):
        os.makedirs(os.path.join(self.work, "graph", "s"))
        with self.assertRaises(FileExistsError):
            compare.play(self.SEQ, "graph", None, None, "m", self.work, "")


class WarmUpRequestTest(unittest.TestCase):
    def test_one_token_and_a_600_second_timeout(self):
        from unittest import mock
        seen = []

        def fake(req, timeout):
            seen.append((json.loads(req.data), timeout))
            return mock.MagicMock()
        with mock.patch.object(compare.urllib.request, "urlopen", side_effect=fake):
            compare.warm_up("http://x", "m")
        self.assertEqual(seen[0][0]["max_tokens"], 1)
        self.assertEqual([t for _, t in seen], [600, 600])

    def _requests(self, *args, **kw):
        from unittest import mock
        seen = []

        def fake(req, timeout):
            seen.append((req.full_url, {k.lower(): v for k, v in req.header_items()}))
            return mock.MagicMock()
        with mock.patch.object(compare.urllib.request, "urlopen", side_effect=fake):
            compare.warm_up(*args, **kw)
        return seen

    def test_key_goes_on_the_model_call_and_embed_goes_to_its_own_endpoint(self):
        (chat_url, chat_h), (embed_url, embed_h) = self._requests(
            "http://x/", "m", api_key="sk-real", embed_endpoint="http://e/")
        self.assertEqual(chat_url, "http://x/v1/messages")
        self.assertEqual(chat_h.get("x-api-key"), "sk-real")
        self.assertEqual(embed_url, "http://e/api/embed")
        self.assertNotIn("x-api-key", embed_h)

    def test_without_key_or_embed_endpoint_both_calls_go_to_endpoint_unauthenticated(self):
        (chat_url, chat_h), (embed_url, embed_h) = self._requests("http://x", "m")
        self.assertEqual((chat_url, embed_url), ("http://x/v1/messages", "http://x/api/embed"))
        self.assertNotIn("x-api-key", chat_h)
        self.assertNotIn("x-api-key", embed_h)


class RunComparisonProxyTest(unittest.TestCase):
    """run_comparison hands the key and the embed endpoint to its RecordingProxy."""

    def _proxy_kwargs(self, **kw):
        from unittest import mock
        with mock.patch.object(compare, "RecordingProxy") as proxy:
            compare.run_comparison([], "http://up", "m", "/nonexistent", fixtures=mock.MagicMock(),
                                   **kw)
        proxy.assert_called_once()
        self.assertEqual(proxy.call_args.args, ("http://up",))
        proxy.return_value.close.assert_called_once()
        return proxy.call_args.kwargs

    def test_key_and_embed_endpoint_reach_the_proxy(self):
        self.assertEqual(self._proxy_kwargs(api_key="sk-real", embed_endpoint="http://e"),
                         {"api_key": "sk-real", "embed_upstream": "http://e"})

    def test_defaults_are_none(self):
        self.assertEqual(self._proxy_kwargs(), {"api_key": None, "embed_upstream": None})


class MainTest(unittest.TestCase):
    """main() in-process, with the comparison itself stubbed out."""

    RESULTS = {"model": "m", "endpoint": "e", "order": [], "setups": {}}

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="agent-compare-")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def main(self, argv):
        import io
        from contextlib import redirect_stdout
        from unittest import mock

        class Err(io.StringIO):
            flushes = 0

            def flush(self):
                Err.flushes += 1
                super().flush()

        def fake(seqs, endpoint, model, workdir, libdirs, log, on_result,
                 api_key=None, embed_endpoint=None):
            self.workdir = workdir
            self.run_kw = {"api_key": api_key, "embed_endpoint": embed_endpoint}
            log("one sequence done")
            on_result(self.RESULTS)
            return self.RESULTS
        self.err = Err()
        with mock.patch.object(compare, "run_comparison", side_effect=fake), \
                mock.patch.object(compare, "warm_up") as warm, \
                mock.patch.object(compare.sys, "stderr", self.err), \
                redirect_stdout(io.StringIO()):
            rc = compare.main(argv)
        self.warm = warm
        return rc

    def test_key_file_and_embed_endpoint_reach_warm_up_and_the_run(self):
        key = os.path.join(self.tmp, "key")
        with open(key, "w") as fh:
            fh.write("sk-k\n")
        work = os.path.join(self.tmp, "w")
        self.assertEqual(self.main(["--out", os.devnull, "--workdir", work, "--key-file", key,
                                    "--embed-endpoint", "http://e"]), 0)
        self.assertEqual(self.run_kw, {"api_key": "sk-k", "embed_endpoint": "http://e"})
        self.warm.assert_called_once_with("http://127.0.0.1:11434",
                                          "qwen3.5:latest", api_key="sk-k",
                                          embed_endpoint="http://e")

    def test_without_the_flags_key_and_embed_endpoint_are_none(self):
        self.assertEqual(self.main(["--out", os.devnull, "--workdir", self.tmp]), 0)
        self.assertEqual(self.run_kw, {"api_key": None, "embed_endpoint": None})
        self.assertEqual(self.warm.call_args.kwargs, {"api_key": None, "embed_endpoint": None})

    def test_success_writes_indented_results_and_flushes_the_log(self):
        out = os.path.join(self.tmp, "r.json")
        work = os.path.join(self.tmp, "new-workdir")
        self.assertEqual(self.main(["--out", out, "--workdir", work]), 0)
        self.assertTrue(os.path.isdir(work))
        self.assertFalse(os.path.exists(out + ".tmp"))
        self.assertEqual(open(out).read(), json.dumps(self.RESULTS, indent=2))
        self.assertIn("one sequence done", self.err.getvalue())
        self.assertGreater(self.err.flushes, 0)

    def test_an_existing_empty_workdir_is_accepted(self):
        self.assertEqual(self.main(["--out", os.devnull, "--workdir", self.tmp]), 0)
        self.assertEqual(self.workdir, self.tmp)

    def test_refusals_exit_2(self):
        self.assertEqual(self.main(["--out", os.devnull, "--only", "nope"]), 2)
        open(os.path.join(self.tmp, "x"), "w").close()
        self.assertEqual(self.main(["--out", os.devnull, "--workdir", self.tmp]), 2)

    def test_out_is_required(self):
        with self.assertRaises(SystemExit) as cm:
            self.main([])
        self.assertEqual(cm.exception.code, 2)

    def test_help_shows_the_first_docstring_line(self):
        import io
        from contextlib import redirect_stdout
        buf = io.StringIO()
        with redirect_stdout(buf), self.assertRaises(SystemExit):
            compare.main(["--help"])
        self.assertIn(compare.__doc__.splitlines()[0], buf.getvalue())


if __name__ == "__main__":
    unittest.main()
