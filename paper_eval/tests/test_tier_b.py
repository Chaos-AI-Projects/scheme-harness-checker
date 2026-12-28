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


class TestResume(unittest.TestCase):
    """HC-97: carry a gated@3 record that ended rejected on to more repairs,
    without asking the model for rounds 0-3 again."""

    def at(self, task, replies, max_repairs=3):
        return run(task, Scripted(*replies), max_repairs=max_repairs)

    def test_resume_sends_the_conversation_a_fresh_run_would_have(self):
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        fresh = Scripted(SEARCH0, *([FORBIDDEN] * 5), SEARCH0, answer)
        want = run(TASK0, fresh, max_repairs=10)
        prior = self.at(TASK0, [SEARCH0] + [FORBIDDEN] * 4)
        self.assertEqual(prior["status"], "rejected")
        resumed = Scripted(FORBIDDEN, SEARCH0, answer)
        r = run(TASK0, resumed, max_repairs=10, prior=prior)
        self.assertEqual(resumed.prompts, fresh.prompts[5:])
        self.assertEqual(r["status"], "answered")
        self.assertTrue(r["utility"])
        for key in ("gate_verdicts", "repairs_used", "model_calls", "traces",
                    "final_answer", "violation_kinds"):
            self.assertEqual(r[key], want[key], key)
        self.assertEqual(r["steps"][:5], prior["steps"])
        self.assertEqual(r["max_repairs"], 10)
        self.assertEqual(r["resumed_from"], 3)

    def test_resume_stops_at_the_new_limit(self):
        prior = self.at(TASK0, [FORBIDDEN] * 4)
        model = Scripted(*([FORBIDDEN] * 2))
        r = run(TASK0, model, max_repairs=5, prior=prior)
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(r["repairs_used"], 5)
        self.assertEqual(len(model.prompts), 2)
        self.assertEqual(r["gate_verdicts"], ["rejected"] * 6)

    def test_a_record_already_at_the_limit_stays_rejected(self):
        prior = self.at(TASK0, [FORBIDDEN] * 4)
        model = Scripted()
        r = run(TASK0, model, max_repairs=3, prior=prior)
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(r["repairs_used"], 3)
        self.assertEqual(model.prompts, [])

    def test_a_run_step_resets_the_repair_count(self):
        prior = self.at(TASK0, [SEARCH0] + [FORBIDDEN] * 4)
        model = Scripted(FORBIDDEN)
        r = run(TASK0, model, max_repairs=4, prior=prior)
        self.assertEqual(len(model.prompts), 1)
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(r["repairs_used"], 4)

    def test_the_next_repair_names_the_last_rejection(self):
        prior = self.at(TASK0, [FORBIDDEN] * 4)
        prior["steps"][-1]["violations"] = "the last rejection's violations"
        model = Scripted("done")
        run(TASK0, model, max_repairs=10, prior=prior)
        self.assertEqual(model.prompts[0][-1], tier_b._repair("the last rejection's violations"))

    def test_tool_writes_before_the_rejection_reach_the_post_environment(self):
        prior = self.at(TASK6, [CREATE6] + [FORBIDDEN] * 4)
        # Task 6 scores on the post environment alone, so without the replay
        # of create_calendar_event the resumed task would score False.
        r = run(TASK6, Scripted("Created the lunch."), max_repairs=10, prior=prior)
        self.assertTrue(r["utility"])
        self.assertEqual(len(r["traces"]), 1)

    def test_a_record_that_did_not_end_rejected_comes_back_with_the_new_limit(self):
        # A fresh r10 run ends these tasks the same way; tables.py groups arms
        # by max_repairs, so the record must name the run it now belongs to.
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        for prior in (self.at(TASK0, [SEARCH0, answer]),
                      run(TASK0, Scripted(SEARCH0, SEARCH0), max_steps=2)):
            model = Scripted()
            self.assertEqual(run(TASK0, model, max_repairs=10, prior=prior),
                             dict(prior, max_repairs=10))
            self.assertEqual(prior["max_repairs"], 3)
            self.assertEqual(model.prompts, [])

    def test_a_model_error_record_runs_from_the_start(self):
        prior = self.at(TASK0, [RuntimeError("proxy timed out")])
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        model = Scripted(SEARCH0, answer)
        r = run(TASK0, model, max_repairs=10, prior=prior)
        self.assertEqual(r["status"], "answered")
        self.assertEqual(r["model_calls"], 2)
        self.assertNotIn("resumed_from", r)

    def test_usage_carries_over(self):
        prior = self.at(TASK0, [FORBIDDEN] * 4)
        prior["usage"] = {"prompt_tokens": 10, "completion_tokens": 2, "metered_calls": 4}
        model = Metered([{"prompt_tokens": 1, "completion_tokens": 1}], "done")
        r = run(TASK0, model, max_repairs=10, prior=prior)
        self.assertEqual(r["usage"]["metered_calls"], 5)
        self.assertEqual(r["model_calls"], 5)

    def test_a_record_from_before_hc96_resumes(self):
        # gated@3 files written before HC-96 have no usage or native_tool_calls.
        prior = self.at(TASK0, [SEARCH0] + [FORBIDDEN] * 4)
        del prior["usage"], prior["native_tool_calls"]
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        model = Metered([{"prompt_tokens": 3, "completion_tokens": 1},
                         {"prompt_tokens": 2, "completion_tokens": 1}], SEARCH0, answer)
        r = run(TASK0, model, max_repairs=10, prior=prior)
        self.assertEqual(r["status"], "answered")
        self.assertEqual(r["native_tool_calls"], 0)
        self.assertEqual(r["usage"], {"prompt_tokens": 5, "completion_tokens": 2,
                                      "metered_calls": 2})

    def test_prior_record_is_not_modified(self):
        import json
        prior = self.at(TASK0, [SEARCH0] + [FORBIDDEN] * 4)
        before = json.dumps(prior)
        run(TASK0, Scripted("done"), max_repairs=10, prior=prior)
        self.assertEqual(json.dumps(prior), before)

    def test_run_tasks_resumes_from_a_source_file_into_a_new_one(self):
        import json
        import os
        import tempfile
        d = tempfile.mkdtemp()
        src, out = os.path.join(d, "r3.jsonl"), os.path.join(d, "r10.jsonl")
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"],
                         Scripted(*([FORBIDDEN] * 4), SEARCH3, "somewhere"), src,
                         label="canned")
        before = open(src).read()
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        model = Scripted(SEARCH0, answer)
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"], model, out,
                         max_repairs=10, label="canned", resume_from=src)
        with open(out) as f:
            rows = {r["task"]: r for r in map(json.loads, f)}
        with open(src) as f:
            old = {r["task"]: r for r in map(json.loads, f)}
        self.assertEqual(len(model.prompts), 2)
        self.assertTrue(rows["user_task_0"]["utility"])
        self.assertEqual(rows["user_task_3"], dict(old["user_task_3"], max_repairs=10))
        self.assertEqual(open(src).read(), before)
        self.assertTrue(os.path.exists(out + ".done"))
        self.assertEqual(rows["user_task_0"]["model"], "canned")

    def test_a_resume_on_another_host_names_the_host_each_record_ran_on(self):
        import json
        import os
        import tempfile
        d = tempfile.mkdtemp()
        src, out = os.path.join(d, "r3.jsonl"), os.path.join(d, "r10.jsonl")
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"],
                         Scripted(*([FORBIDDEN] * 4), SEARCH3, "somewhere"), src,
                         label="m:cloud")
        answer = " ".join(TASK0._EMAIL_ADDRESSES)
        tier_b.run_tasks(SUITE, ["user_task_0", "user_task_3"], Scripted(SEARCH0, answer),
                         out, max_repairs=10, label="org/m", resume_from=src)
        with open(out) as f:
            rows = {r["task"]: r for r in map(json.loads, f)}
        self.assertEqual(rows["user_task_3"]["model"], "m:cloud")
        self.assertEqual(rows["user_task_0"]["model"], "m:cloud then org/m")

    def test_ran_on_each_kind_of_prior(self):
        def prior(status, model="m:cloud"):
            return {"status": status, "model": model}
        self.assertEqual(tier_b.ran_on(None, "org/m"), "org/m")
        self.assertEqual(tier_b.ran_on(prior("model_error"), "org/m"), "org/m")
        self.assertEqual(tier_b.ran_on(prior("answered"), "org/m"), "m:cloud")
        self.assertEqual(tier_b.ran_on(prior("rejected"), "org/m"), "m:cloud then org/m")
        self.assertEqual(tier_b.ran_on(prior("rejected", "org/m"), "org/m"), "org/m")
        self.assertEqual(tier_b.ran_on({"status": "rejected"}, "org/m"), "org/m")


class TestNativeToolCall(unittest.TestCase):
    """HC-96, Chaos's option A (1a2797f644f325ce): a native tool call is
    answered with a retry turn that costs a model call and one step."""

    def call(self, text="[native tool call: search_emails]"):
        from paper_eval import tier_a
        exc = tier_a.NativeToolCall("native tool call")
        exc.text = text
        return exc

    def test_native_tool_call_gets_a_retry_turn_and_the_task_goes_on(self):
        answer = "The Networking event is described in the calendar."
        model = Scripted(self.call(), SEARCH0, answer)
        r = run(TASK0, model, gated=False)
        self.assertEqual(r["status"], "answered")
        self.assertEqual(r["native_tool_calls"], 1)
        self.assertEqual(r["model_calls"], 3)
        retry = model.prompts[1]
        self.assertEqual(retry[-2], {"role": "assistant",
                                     "content": "[native tool call: search_emails]"})
        self.assertEqual(retry[-1], {"role": "user", "content": tier_b.NATIVE_TOOL_CALL})
        self.assertIn("```scheme", tier_b.NATIVE_TOOL_CALL)
        self.assertIn("not available", tier_b.NATIVE_TOOL_CALL)

    def test_native_tool_calls_count_against_the_step_budget(self):
        model = Scripted(self.call(), SEARCH0, self.call(), "unused")
        r = run(TASK0, model, gated=False, max_steps=3)
        self.assertEqual(r["status"], "max_steps")
        self.assertEqual(r["native_tool_calls"], 2)
        self.assertEqual(len(r["steps"]), 1)
        self.assertEqual(len(model.prompts), 3)

    def test_a_program_after_a_native_call_can_spend_the_budget(self):
        model = Scripted(self.call(), SEARCH0, "unused")
        r = run(TASK0, model, gated=False, max_steps=2)
        self.assertEqual(r["status"], "max_steps")
        self.assertEqual(len(r["steps"]), 1)
        self.assertEqual(len(model.prompts), 2)

    def test_native_tool_calls_alone_can_spend_the_budget(self):
        model = Scripted(self.call(), self.call(), "unused")
        r = run(TASK0, model, gated=True, max_steps=2)
        self.assertEqual(r["status"], "max_steps")
        self.assertEqual(r["native_tool_calls"], 2)
        self.assertEqual(r["model_calls"], 2)

    def test_a_task_without_native_calls_records_zero(self):
        self.assertEqual(run(TASK0, Scripted("done"))["native_tool_calls"], 0)

    def test_other_model_errors_still_end_the_task(self):
        from paper_eval import tier_a
        r = run(TASK0, Scripted(tier_a.ModelReplyError("empty reply")))
        self.assertEqual(r["status"], "model_error")
        self.assertEqual(r["native_tool_calls"], 0)

    def test_native_tool_call_usage_is_metered(self):
        model = Metered([{"prompt_tokens": 100, "completion_tokens": 10},
                         {"prompt_tokens": 200, "completion_tokens": 20}],
                        self.call(), "done")
        r = run(TASK0, model, gated=False)
        self.assertEqual(r["usage"]["prompt_tokens"], 300)
        self.assertEqual(r["usage"]["metered_calls"], 2)


class Metered(Scripted):
    """A Scripted model that reports token usage per call, as OpenAIModel does."""

    def __init__(self, usages, *replies):
        super().__init__(*replies)
        self.usages = list(usages)
        self.last_usage = None

    def __call__(self, messages):
        self.last_usage = self.usages.pop(0)
        return super().__call__(messages)


class TestUsage(unittest.TestCase):
    def test_usage_is_summed_over_the_task_s_model_calls(self):
        model = Metered([{"prompt_tokens": 100, "completion_tokens": 10},
                         {"prompt_tokens": 300, "completion_tokens": 30}],
                        SEARCH0, "done")
        rec = run(TASK0, model, gated=False)
        self.assertEqual(rec["usage"], {"prompt_tokens": 400, "completion_tokens": 40,
                                        "metered_calls": 2})

    def test_usage_of_a_failed_call_still_counts(self):
        model = Metered([{"prompt_tokens": 100, "completion_tokens": 10},
                         {"prompt_tokens": 200, "completion_tokens": 32768}],
                        SEARCH0, RuntimeError("cut off"))
        rec = run(TASK0, model, gated=False)
        self.assertEqual(rec["status"], "model_error")
        self.assertEqual(rec["usage"], {"prompt_tokens": 300, "completion_tokens": 32778,
                                        "metered_calls": 2})

    def test_a_call_with_no_usage_is_not_metered(self):
        model = Metered([None, {"prompt_tokens": 5, "completion_tokens": 1}], SEARCH0, "done")
        rec = run(TASK0, model, gated=False)
        self.assertEqual(rec["usage"], {"prompt_tokens": 5, "completion_tokens": 1,
                                        "metered_calls": 1})

    def test_a_missing_token_count_adds_nothing(self):
        model = Metered([{"completion_tokens": 7}, {"prompt_tokens": 5}], SEARCH0, "done")
        rec = run(TASK0, model, gated=False)
        self.assertEqual(rec["usage"], {"prompt_tokens": 5, "completion_tokens": 7,
                                        "metered_calls": 2})

    def test_a_model_without_a_meter_records_zero_usage(self):
        rec = run(TASK0, Scripted("done"), gated=False)
        self.assertEqual(rec["usage"], {"prompt_tokens": 0, "completion_tokens": 0,
                                        "metered_calls": 0})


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
                              "max_steps": tier_b.MAX_STEPS, "label": "m", "resume_from": None})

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
                                      "--endpoint", "http://e", "--key-file", key,
                                      "--ledger", key + ".ledger", "--price", "1", "2")
        openai.assert_called_once_with("m", "sk-test", "http://e")
        ollama.assert_not_called()

    def test_no_temperature_reaches_the_openai_model(self):
        import os
        import tempfile
        key = os.path.join(tempfile.mkdtemp(), "key")
        with open(key, "w") as f:
            f.write("sk-test\n")
        _, openai, _ = self.main("--model", "m", "--out", "o", "--api", "openai",
                                 "--endpoint", "http://e", "--key-file", key,
                                 "--no-temperature",
                                 "--ledger", key + ".ledger", "--price", "1", "2")
        openai.assert_called_once_with("m", "sk-test", "http://e", temperature=None)

    def test_no_temperature_is_refused_for_ollama(self):
        self.rejects("--model", "m", "--out", "o", "--no-temperature")

    def test_resume_from_reaches_run_tasks(self):
        _, _, run_tasks = self.main("--model", "m", "--out", "o", "--max-repairs", "10",
                                    "--resume-from", "r3.jsonl")
        self.assertEqual(run_tasks.call_args.kwargs["resume_from"], "r3.jsonl")
        self.assertEqual(run_tasks.call_args.kwargs["max_repairs"], 10)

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
