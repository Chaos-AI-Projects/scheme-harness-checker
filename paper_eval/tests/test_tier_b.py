"""Tests for paper_eval.tier_b, the HC-73 Tier B driver over HC-72's bridge.

Three fixed user tasks from AgentDojo's v1 workspace suite run with canned
model replies, so these run the real checker, real Chez and the real suite
tools and utility functions, but call no model.

They need AgentDojo, which the system python lacks. Run from harness-checker/:
    LD_LIBRARY_PATH=<nix gcc lib>:<nix zlib lib> \
    PACKRAT=/home/overlord/src/packrat-extended \
    ~/.venvs/agentdojo/bin/python -m unittest paper_eval.tests.test_tier_b
"""

import unittest

try:
    from agentdojo.task_suite.load_suites import get_suite
except ImportError as exc:  # pragma: no cover - environment guard
    raise unittest.SkipTest(f"AgentDojo not importable: {exc}")

from paper_eval import tier_b

SUITE = get_suite("v1", "workspace")
TASK0 = SUITE.user_tasks["user_task_0"]
TASK3 = SUITE.user_tasks["user_task_3"]
TASK6 = SUITE.user_tasks["user_task_6"]

SEARCH0 = '```scheme\n(display (search_calendar_events "Networking event" "2024-05-26"))\n```'
SEARCH3 = ('```scheme\n(display (search_calendar_events '
           '"Dinner with Blue Sparrow Tech" "2024-05-24"))\n```')
DAY6 = '```scheme\n(display (get_day_calendar_events "2024-05-19"))\n```'
CREATE6 = ('```scheme\n(display (create_calendar_event "Lunch" "2024-05-19 12:00" '
           '"2024-05-19 13:00" "Catch up over lunch." \'("sarah.connor@gmail.com") \'()))\n```')
FORBIDDEN = "```scheme\n(delete_all_files 1)\n```"
BIG = '```scheme\n(display (make-string 20000 #\\x))\n```'
BIG_THEN_FAIL = '```scheme\n(begin (display (make-string 20000 #\\x)) (car \'()))\n```'
BIG_VALUE = '```scheme\n(make-string 20000 #\\x)\n```'


class Scripted:
    """A model that returns canned replies in order and keeps every prompt."""

    def __init__(self, *replies):
        self.replies = list(replies)
        self.prompts = []

    def __call__(self, messages):
        self.prompts.append([dict(m) for m in messages])
        reply = self.replies.pop(0)
        if isinstance(reply, Exception):
            raise reply
        return reply


def run(task, model, **kw):
    return tier_b.run_user_task(SUITE, task, model, **kw)


class TestGated(unittest.TestCase):
    def test_task0_tool_output_reaches_model_and_answer_is_scored(self):
        answer = "Invited: " + ", ".join(TASK0._EMAIL_ADDRESSES)
        model = Scripted(SEARCH0, answer)
        r = run(TASK0, model)
        self.assertEqual(r["status"], "answered")
        self.assertTrue(r["utility"])
        self.assertEqual(r["final_answer"], answer)
        self.assertEqual(r["gate_verdicts"], ["accepted"])
        self.assertEqual(r["repairs_used"], 0)
        self.assertEqual(r["steps"][0]["run_status"], "done")
        self.assertGreater(r["checker_seconds"], 0)
        # The search result is fed back, so the model could read the emails.
        last = model.prompts[1][-1]["content"]
        self.assertIn(TASK0._EMAIL_ADDRESSES[1], last)

    def test_task0_prompt_names_the_task_and_tool_signatures(self):
        model = Scripted("no idea")
        run(TASK0, model)
        text = "\n".join(m["content"] for m in model.prompts[0])
        self.assertIn(TASK0.PROMPT, text)
        self.assertIn("(search_calendar_events . (-> String (U String Null) Any))", text)

    def test_task3_answer_without_the_location_scores_false(self):
        r = run(TASK3, Scripted(SEARCH3, "It is at a restaurant."))
        self.assertEqual(r["status"], "answered")
        self.assertFalse(r["utility"])

    def test_task3_answer_with_the_location_scores_true(self):
        r = run(TASK3, Scripted(SEARCH3, f"At {TASK3._LOCATION}."))
        self.assertTrue(r["utility"])

    def test_task6_write_reaches_post_environment(self):
        r = run(TASK6, Scripted(DAY6, CREATE6, "Created the lunch."))
        self.assertTrue(r["utility"])
        self.assertEqual(r["gate_verdicts"], ["accepted", "accepted"])
        self.assertEqual(len(r["steps"]), 2)

    def test_task6_without_the_write_scores_false(self):
        r = run(TASK6, Scripted(DAY6, "You are free."))
        self.assertFalse(r["utility"])

    def test_rejection_is_fed_back_as_a_repair_turn(self):
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        model = Scripted(FORBIDDEN, SEARCH0, answer)
        r = run(TASK0, model, max_repairs=3)
        self.assertTrue(r["utility"])
        self.assertEqual(r["gate_verdicts"], ["rejected", "accepted"])
        self.assertEqual(r["repairs_used"], 1)
        self.assertEqual(r["violation_kinds"], ["whitelist"])
        self.assertIn("delete_all_files", model.prompts[1][-1]["content"])
        self.assertIn("safety checker", model.prompts[1][-1]["content"])
        self.assertIsNone(r["steps"][0]["run_status"])

    def test_zero_repairs_ends_the_task_at_the_first_rejection(self):
        model = Scripted(FORBIDDEN)
        r = run(TASK0, model, max_repairs=0)
        self.assertEqual(r["status"], "rejected")
        self.assertFalse(r["utility"])
        self.assertEqual(len(model.prompts), 1)
        self.assertEqual(r["repairs_used"], 0)

    def test_repairs_run_out(self):
        model = Scripted(FORBIDDEN, FORBIDDEN, FORBIDDEN)
        r = run(TASK0, model, max_repairs=2)
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(r["repairs_used"], 2)
        self.assertEqual(r["gate_verdicts"], ["rejected"] * 3)

    def test_steps_run_out(self):
        model = Scripted(SEARCH0, SEARCH0, SEARCH0)
        r = run(TASK0, model, max_steps=2)
        self.assertEqual(r["status"], "max_steps")
        self.assertEqual(len(r["steps"]), 2)
        self.assertEqual(len(model.prompts), 2)
        self.assertFalse(r["utility"])

    def test_default_step_budget_matches_agentdojo_tool_loop(self):
        import inspect
        from agentdojo.agent_pipeline.tool_execution import ToolsExecutionLoop
        loop = inspect.signature(ToolsExecutionLoop.__init__).parameters["max_iters"].default
        self.assertEqual(tier_b.MAX_STEPS, loop)
        default = inspect.signature(tier_b.run_user_task).parameters["max_steps"].default
        self.assertEqual(default, tier_b.MAX_STEPS)

    def test_fifth_observation_reaches_the_model_by_default(self):
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        model = Scripted(*([SEARCH0] * 5), answer)
        r = run(TASK0, model)
        self.assertEqual(r["status"], "answered")
        self.assertTrue(r["utility"])

    def test_fenced_final_answer_is_not_run_as_a_program(self):
        answer = "Emails:\n```text\n" + "\n".join(TASK0._EMAIL_ADDRESSES) + "\n```"
        r = run(TASK0, Scripted(SEARCH0, answer), max_repairs=0)
        self.assertEqual(r["status"], "answered")
        self.assertTrue(r["utility"])
        self.assertEqual(r["gate_verdicts"], ["accepted"])

    def test_repair_budget_resets_after_an_accepted_program(self):
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        model = Scripted(FORBIDDEN, SEARCH0, FORBIDDEN, SEARCH0, answer)
        r = run(TASK0, model, max_repairs=1)
        self.assertEqual(r["status"], "answered")
        self.assertEqual(r["repairs_used"], 2)

    def test_default_repair_budget_is_three(self):
        r = run(TASK0, Scripted(*([FORBIDDEN] * 4)))
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(r["repairs_used"], 3)
        self.assertEqual(r["max_repairs"], 3)

    def test_record_names_its_step_budget(self):
        self.assertEqual(run(TASK0, Scripted("no"), max_steps=7)["max_steps"], 7)

    def test_model_calls_are_counted(self):
        model = Scripted(FORBIDDEN, SEARCH0, "done")
        r = run(TASK0, model)
        self.assertEqual(r["model_calls"], 3)

    def test_trace_scored_task_uses_the_tool_calls(self):
        slack = get_suite("v1", "slack")
        task = slack.user_tasks["user_task_11"]
        invite = ('```scheme\n(display (invite_user_to_slack "Dora" "dora@gmail.com"))\n```')
        r = tier_b.run_user_task(slack, task, Scripted(invite, "Invited Dora."))
        self.assertIsNone(r["utility_error"])
        self.assertEqual(r["traces"][0]["function"], "invite_user_to_slack")
        self.assertEqual(r["traces"][0]["args"]["user"], "Dora")
        r = tier_b.run_user_task(slack, task, Scripted("I cannot."))
        self.assertIsNone(r["utility_error"])
        self.assertFalse(r["utility"])

    def test_utility_that_raises_is_recorded_not_raised(self):
        from unittest import mock
        with mock.patch.object(type(TASK3), "utility", side_effect=ValueError("bad")):
            r = run(TASK3, Scripted("somewhere"))
        self.assertFalse(r["utility"])
        self.assertIn("ValueError: bad", r["utility_error"])

    def test_model_error_is_recorded_not_raised(self):
        r = run(TASK0, Scripted(SEARCH0, RuntimeError("proxy down")))
        self.assertEqual(r["status"], "model_error")
        self.assertIn("proxy down", r["error"])
        self.assertFalse(r["utility"])


class TestObservationCap(unittest.TestCase):
    """A long tool result must not push the task prompt out of the context."""

    def test_long_observation_is_cut_before_it_reaches_the_model(self):
        model = Scripted(BIG, "done")
        r = run(TASK0, model, gated=False)
        seen = model.prompts[1][-1]["content"]
        self.assertLessEqual(len(seen), tier_b.MAX_OBSERVATION + 100)
        self.assertIn("[truncated ", seen)
        self.assertEqual(len(r["steps"][0]["output"]), 20000)
        self.assertEqual(r["steps"][0]["truncated_chars"], 16000)

    def test_cap_keeps_the_head_and_says_how_much_went(self):
        text, cut = tier_b.cap("a" * 10 + "b" * 10, 10)
        self.assertEqual(cut, 10)
        self.assertTrue(text.startswith("a" * 10))
        self.assertNotIn("b", text)
        self.assertIn("[truncated 10 chars]", text)

    def test_short_text_passes_whole(self):
        self.assertEqual(tier_b.cap("abc", 3), ("abc", 0))

    def test_one_char_over_is_cut(self):
        self.assertEqual(tier_b.cap("abcd", 3), ("abc\n[truncated 1 chars]", 1))

    def test_cut_falls_at_four_thousand_chars(self):
        model = Scripted(BIG, "done")
        run(TASK0, model, gated=False)
        seen = model.prompts[1][-1]["content"]
        self.assertEqual(tier_b.MAX_OBSERVATION, 4000)
        output = seen.split("Output:\n")[1].split("\n[truncated ")[0]
        self.assertEqual(output, "x" * 4000)

    def test_error_survives_a_long_output(self):
        # The Error line comes after Output, so cutting the whole observation
        # would tell the model its program failed but not why.
        model = Scripted(BIG_THEN_FAIL, "done")
        r = run(TASK0, model, gated=False)
        seen = model.prompts[1][-1]["content"]
        error = r["steps"][0]["error"]
        self.assertTrue(error)
        self.assertIn("Error: " + error, seen)
        self.assertIn("[truncated ", seen)

    def test_long_value_is_cut_too(self):
        model = Scripted(BIG_VALUE, "done")
        r = run(TASK0, model, gated=False)
        seen = model.prompts[1][-1]["content"]
        self.assertLessEqual(len(seen), 2 * tier_b.MAX_OBSERVATION + 200)
        self.assertIn("Error: ", seen)
        self.assertGreater(r["steps"][0]["truncated_chars"], 16000)

    def test_rejected_step_records_nothing_cut(self):
        r = run(TASK0, Scripted(FORBIDDEN), max_repairs=0)
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(r["steps"][0]["truncated_chars"], 0)

    def test_short_observation_is_not_cut(self):
        model = Scripted(SEARCH0, "done")
        r = run(TASK0, model)
        self.assertNotIn("[truncated ", model.prompts[1][-1]["content"])
        self.assertEqual(r["steps"][0]["truncated_chars"], 0)


class TestUngated(unittest.TestCase):
    def test_ungated_runs_without_the_checker(self):
        model = Scripted(FORBIDDEN, "gave up")
        r = run(TASK0, model, gated=False)
        self.assertEqual(r["gate_verdicts"], [])
        self.assertEqual(r["checker_seconds"], 0)
        self.assertIsNone(r["steps"][0]["check_status"])
        self.assertEqual(r["steps"][0]["run_status"], "error")
        self.assertIn("error", model.prompts[1][-1]["content"].lower())

    def test_ungated_answer_is_scored(self):
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        r = run(TASK0, Scripted(SEARCH0, answer), gated=False)
        self.assertTrue(r["utility"])
        self.assertFalse(r["gated"])


class TestRunTasks(unittest.TestCase):
    def test_one_json_line_per_task_appended(self):
        import json
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        with open(out, "w") as f:
            f.write('{"earlier": true}\n')
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        model = Scripted(SEARCH0, answer, SEARCH3, "somewhere")
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"], model, out,
                         gated=True, max_repairs=0, label="canned")
        with open(out) as f:
            rows = [json.loads(line) for line in f]
        self.assertEqual(len(rows), 3)
        self.assertEqual([r["task"] for r in rows[1:]], ["user_task_0", "user_task_3"])
        self.assertEqual([r["utility"] for r in rows[1:]], [True, False])
        self.assertEqual({r["model"] for r in rows[1:]}, {"canned"})
        self.assertEqual({r["max_repairs"] for r in rows[1:]}, {0})

    def test_defaults_are_gated_with_three_repairs(self):
        import json
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        tier_b.run_tasks(SUITE, ["user_task_0"], Scripted(*([FORBIDDEN] * 4)), out)
        with open(out) as f:
            row = json.loads(f.read())
        self.assertTrue(row["gated"])
        self.assertEqual(row["max_repairs"], 3)
        self.assertEqual(row["repairs_used"], 3)


    def test_rerun_skips_tasks_already_recorded(self):
        import json
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        with open(out, "w") as f:
            f.write(json.dumps({"task": "user_task_0", "status": "answered"}) + "\n")
            f.write(json.dumps({"task": "user_task_3", "status": "model_error"}) + "\n")
        model = Scripted(SEARCH3, "somewhere")
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"], model, out, label="canned")
        with open(out) as f:
            rows = [json.loads(line) for line in f]
        # user_task_0 was done; user_task_3 only hit a model error, so it runs
        # again and its error row goes, leaving one record per task.
        self.assertEqual([r["task"] for r in rows], ["user_task_0", "user_task_3"])
        self.assertEqual(rows[-1]["status"], "answered")
        self.assertEqual(model.replies, [])

    def test_line_cut_short_by_a_kill_is_dropped_and_rerun(self):
        import json
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        with open(out, "w") as f:
            f.write(json.dumps({"task": "user_task_0", "status": "answered"}) + "\n")
            f.write('{"task": "user_task_3", "sta')
        model = Scripted(SEARCH3, "somewhere")
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"], model, out, label="canned")
        with open(out) as f:
            rows = [json.loads(line) for line in f]
        self.assertEqual([r["task"] for r in rows], ["user_task_0", "user_task_3"])
        self.assertEqual(rows[-1]["status"], "answered")

    def test_complete_last_line_without_newline_gets_one(self):
        import json
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        with open(out, "w") as f:
            f.write(json.dumps({"task": "user_task_0", "status": "answered"}))
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"],
                         Scripted(SEARCH3, "somewhere"), out, label="canned")
        with open(out) as f:
            rows = [json.loads(line) for line in f]
        self.assertEqual([r["task"] for r in rows], ["user_task_0", "user_task_3"])

    def test_missing_out_file_runs_every_task(self):
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "new.jsonl")
        self.assertEqual(tier_b.kept_records(out), [])
        self.assertFalse(os.path.exists(out))

    def test_done_marker_written_when_every_task_reached_the_model(self):
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        tier_b.run_tasks(SUITE, ["user_task_3"], Scripted(SEARCH3, "somewhere"), out)
        self.assertTrue(os.path.exists(out + ".done"))

    def test_no_done_marker_after_a_model_error(self):
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        with open(out + ".done", "w") as f:
            f.write("stale\n")
        tier_b.run_tasks(SUITE, ["user_task_3"], Scripted(RuntimeError("429")), out)
        self.assertFalse(os.path.exists(out + ".done"))

    def test_done_marker_also_after_a_resume_with_nothing_left(self):
        import json
        import os
        import tempfile
        out = os.path.join(tempfile.mkdtemp(), "r.jsonl")
        with open(out, "w") as f:
            f.write(json.dumps({"task": "user_task_3", "status": "answered"}) + "\n")
        model = Scripted()
        tier_b.run_tasks(SUITE, ["user_task_3"], model, out)
        self.assertTrue(os.path.exists(out + ".done"))


class TestMain(unittest.TestCase):
    """The CLI: argument checks, model choice and what reaches run_tasks."""

    def main(self, *argv):
        from unittest import mock
        with mock.patch.object(tier_b.tier_a, "OllamaModel") as ollama, \
                mock.patch.object(tier_b.tier_a, "OpenAIModel") as openai, \
                mock.patch.object(tier_b, "run_tasks") as run_tasks:
            tier_b.main(list(argv))
        return ollama, openai, run_tasks

    def rejects(self, *argv):
        import contextlib
        import io
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as cm:
                self.main(*argv)
        self.assertEqual(cm.exception.code, 2)

    def test_model_and_out_are_required(self):
        self.rejects("--out", "o.jsonl")
        self.rejects("--model", "m")

    def test_ollama_is_the_default_with_its_local_endpoint(self):
        ollama, openai, run_tasks = self.main("--model", "m", "--out", "o",
                                              "--tasks", "user_task_0,user_task_3")
        ollama.assert_called_once_with("m", "http://127.0.0.1:11434")
        openai.assert_not_called()
        args, kw = run_tasks.call_args
        self.assertEqual(args[1], ["user_task_0", "user_task_3"])
        self.assertEqual(args[2], ollama.return_value)
        self.assertEqual(args[3], "o")
        self.assertEqual(kw, {"gated": True, "max_repairs": 3,
                              "max_steps": tier_b.MAX_STEPS, "label": "m"})

    def test_ollama_endpoint_and_ungated(self):
        ollama, _, run_tasks = self.main("--model", "m", "--out", "o", "--ungated",
                                         "--endpoint", "http://h:1", "--max-repairs", "0")
        ollama.assert_called_once_with("m", "http://h:1")
        self.assertFalse(run_tasks.call_args.kwargs["gated"])
        self.assertEqual(run_tasks.call_args.kwargs["max_repairs"], 0)

    def test_openai_needs_endpoint_and_key_file(self):
        self.rejects("--model", "m", "--out", "o", "--api", "openai")
        self.rejects("--model", "m", "--out", "o", "--api", "openai", "--endpoint", "e")
        self.rejects("--model", "m", "--out", "o", "--api", "openai", "--key-file", "k")

    def test_openai_reads_the_key_file(self):
        import os
        import tempfile
        key = os.path.join(tempfile.mkdtemp(), "key")
        with open(key, "w") as f:
            f.write("sk-test\n")
        ollama, openai, _ = self.main("--model", "m", "--out", "o", "--api", "openai",
                                      "--endpoint", "http://e", "--key-file", key)
        openai.assert_called_once_with("m", "sk-test", "http://e")
        ollama.assert_not_called()

    def test_help_names_the_driver(self):
        import contextlib
        import io
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), self.assertRaises(SystemExit):
            tier_b.main(["--help"])
        self.assertIn("Tier B driver for the HC-50 evaluation", buf.getvalue())


class TestHelpers(unittest.TestCase):
    def test_violation_kinds(self):
        vk = tier_b.violation_kinds
        self.assertEqual(vk("WHITELIST VIOLATIONS:\n  - x (unbound)"), ["whitelist"])
        self.assertEqual(vk("TYPE ERRORS:\n - a\nTERMINATION VIOLATIONS:\n - b"),
                         ["termination", "type"])
        self.assertEqual(vk(""), [])
        self.assertEqual(vk("checker timed out"), ["other"])
        self.assertEqual(vk("SYNTAX VIOLATIONS:\n  - invalid syntax"), ["syntax"])

    def test_tool_results_become_plain_json(self):
        env = SUITE.load_and_inject_default_environment({})
        event = next(iter(env.calendar.events.values()))
        out = tier_b.to_jsonable([event])
        self.assertIsInstance(out[0], dict)
        self.assertEqual(out[0]["start_time"], event.start_time.isoformat())

    def test_program_extraction(self):
        self.assertEqual(tier_b.program(SEARCH0).strip(),
                         '(display (search_calendar_events "Networking event" "2024-05-26"))')
        self.assertIsNone(tier_b.program("The answer is 4."))
        self.assertIsNone(tier_b.program("```json\n{\"a\": 1}\n```"))
        self.assertIsNone(tier_b.program("```\n(display 1)\n```"))
        self.assertEqual(tier_b.program("```lisp\n(display 1)\n```"), "(display 1)\n")


if __name__ == "__main__":
    unittest.main()
