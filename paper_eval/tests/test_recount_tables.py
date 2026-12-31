"""Tests for paper_eval.recount_tables, HC-110's recounts for the preprint review.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import tempfile
import unittest

from paper_eval import recount_tables as rt
from paper_eval import regate
from paper_eval import tier_a_tables as ta

WL, TERM = "WHITELIST VIOLATIONS", "TERMINATION VIOLATIONS"


def attempt(code, status, passed, timed_out=False, violations="", turn=0):
    return {"turn": turn, "code": code, "accepted": status == "accepted", "check_status": status,
            "violations": violations, "check_seconds": 0.5, "passed": passed,
            "timed_out": timed_out}


def task(name, *attempts, error=None):
    return {"name": name, "error": error,
            "attempts": [dict(a, turn=i) for i, a in enumerate(attempts)]}


def ledger(*rows):
    """(tier, code, config, status[, reports[, capped]]) rows as load_ledger returns them."""
    out = {}
    for tier, code, config, status, *rest in rows:
        out[(regate.program_id(tier, code), config)] = {
            "status": status, "reports": (rest + [""])[0], "capped": (rest + ["", "0"])[1]}
    return out


class TestRead(unittest.TestCase):
    def test_nested_lists_brackets_and_prefixes(self):
        self.assertEqual(rt.read("(a [b c] 'd `(e ,f ,@g)) h"),
                         [["a", ["b", "c"], ["quote", "d"],
                           ["quasiquote", ["e", ["unquote", "f"], ["unquote-splicing", "g"]]]],
                          "h"])

    def test_text_that_is_not_code_holds_no_parentheses(self):
        self.assertEqual(rt.read('(a ")\\")" #\\) #\\space) ; (\n#| ( #| |# ( |# b'),
                         [["a", '")\\")"', "#\\)", "#\\space"], "b"])
        self.assertEqual(rt.read("(a #;(b c) d #(1 2)) #;e f"), [["a", "d", ["1", "2"]], "f"])
        self.assertEqual(rt.read("(a) ; end"), [["a"]])

    def test_comments_and_strings_end_where_they_should(self):
        for code, data in (("#||#a", ["a"]), ("#| #||# |# a", ["a"]), ('(a "" b)', [["a", '""', "b"]]),
                           ('("\\n" b)', [['"\\n"', "b"]])):
            self.assertEqual(rt.read(code), data, code)

    def test_a_datum_comment_before_a_quote_drops_the_quoted_datum(self):
        self.assertEqual(rt.read("(a #;'b c)"), [["a", "c"]])

    def test_unbalanced_programs_are_unreadable(self):
        for code, why in (("(a", "missing"), ("a)", "extra"), ('(a "b)', "string"),
                          ("(a) #| b", "comment")):
            with self.assertRaisesRegex(rt.Unreadable, why):
                rt.read(code)


class TestForbiddenCalls(unittest.TestCase):
    def test_a_name_the_program_binds_is_its_own(self):
        for code in ("(define (process x) x) (process 1)", "(define process (lambda (x) x))",
                     "(let process ((i 0)) (process i))", "(let ([process car]) (process x))",
                     "(letrec ((process car)) (process x))", "(define (f process) (process 1))",
                     "(lambda (process) (process 1))", "(lambda process (process 1))"):
            self.assertEqual(rt.forbidden_calls(code), (["process"], "own"), code)

    def test_a_name_it_does_not_bind_is_a_call(self):
        self.assertEqual(rt.forbidden_calls('(define (f x) (system "ls"))'), (["system"], "call"))
        self.assertEqual(rt.forbidden_calls("(define (process x) (system x))"),
                         (["process", "system"], "call"))

    def test_bound_names_by_form(self):
        for code, names in (("(define)", ""), ("(define a)", "a"), ("(define (f a) 1)", "af"),
                            ("(define (f a))", "af"), ("(lambda)", ""), ("(lambda (a))", "a"),
                            ("(lambda (a) b)", "a"), ("(f x)", ""), ("(f (x) y)", ""),
                            ("(let f)", ""), ("(let f ((a 1)) b)", "af"),
                            ("(let (x () ((y) 1) (z 1)) x)", "z")):
            self.assertEqual(rt.bound_names(rt.read(code)), set(names), code)

    def test_unreadable_and_clean_programs(self):
        self.assertEqual(rt.forbidden_calls("(define (process x) (process x)"),
                         (["process"], "unreadable"))
        self.assertEqual(rt.forbidden_calls("(define (f x) x"), ([], ""))


class TestLoops(unittest.TestCase):
    def check(self, code, *found):
        self.assertEqual(rt.loops(rt.read(code)), set(found), code)

    def test_recursion_direct_mutual_named_let_and_letrec(self):
        self.check("(define (f x) (f (cdr x)))", "recursion")
        self.check("(define f (lambda (x) (f (cdr x))))", "recursion")
        self.check("(define ((f a) b) ((f b) a))", "recursion")
        self.check("(define (e x) (o x)) (define (o x) (e x))", "recursion")
        self.check("(define (g xs) (let loop ((i 0)) (if (= i 9) i (loop (+ i 1)))))",
                   "recursion")
        self.check("(letrec ((f (lambda (x) (f x)))) (f 1))", "recursion")

    def test_a_chain_of_calls_or_an_unused_loop_name_is_not_recursion(self):
        self.check("(define (f x) (g x)) (define (g x) (h x)) (define (h x) x)")
        self.check("(let loop ((i 0)) i)")
        self.check("(define (f x) '(f x))")
        self.check("(define x)")

    def test_a_let_variable_cannot_recurse_through_its_own_value(self):
        self.check("(let ((p (car (lambda (p) (p 1))))) p)")
        self.check("(let* ((p (g p))) p)")
        self.check("(let loop ((i (g i))) i)")
        self.check("'(do ((i 0)) (#t))")
        self.check("(letrec* ((f (lambda (x) (f x)))) (f 1))", "recursion")
        self.check("(define (f x) (let ((y (f x))) y))", "recursion")

    def test_a_cycle_the_first_name_only_leads_to_is_found(self):
        self.check("(define (f x) (g x)) (define (g x) (g x))", "recursion")

    def test_do_and_builtin_loops(self):
        self.check("(do ((i 0 (+ i 1))) ((= i 9)) (display i))", "do")
        self.check("(define (f xs) (map car xs))", "builtin")
        self.check("(define (f xs) (map f xs))", "builtin", "recursion")

    def test_the_table_partitions_programs(self):
        codes = ["(define (f x) (f x))", "(do () (#t) (map f x))", "(map car x)", "(car x)",
                 "(car x"]
        led = ledger(*[("A", c, "current", "accepted") for c in codes[:3]],
                     ("A", codes[3], "current", "rejected", TERM),
                     ("A", codes[4], "current", "error", "READER ERROR"))
        lines = rt.loop_table([("set", [("A", c) for c in codes])], led).splitlines()
        self.assertEqual(lines[2], "| set | 5 | 1/5 (20.0%) | 1/5 (20.0%) | 2/5 (40.0%)"
                                   " | 1/5 (20.0%) | 1/5 (20.0%) | 1 |")


class TestRegatedRecord(unittest.TestCase):
    L = ledger(("A", "(a)", "current", "rejected", f"{WL};{TERM}"),
               ("A", "(b)", "current", "accepted"), ("A", "(c)", "current", "accepted"))

    def test_it_stops_at_the_first_accept_and_drops_the_error(self):
        r = rt.regate_record(task("T", attempt("(a)", "accepted", True),
                                  attempt("(b)", "rejected", True),
                                  attempt("(c)", "accepted", False), error="E"), self.L)
        self.assertEqual([(a["code"], a["check_status"], a["accepted"]) for a in r["attempts"]],
                         [("(a)", "rejected", False), ("(b)", "accepted", True)])
        self.assertIsNone(r["error"])
        self.assertEqual(ta.kinds(r["attempts"][0]["violations"]), "allowlist + termination")
        self.assertEqual(r["attempts"][1]["violations"], "")

    def test_with_no_accept_it_keeps_every_attempt_and_the_error(self):
        r = rt.regate_record(task("T", attempt("(a)", "accepted", True), error="E"), self.L)
        self.assertEqual((len(r["attempts"]), r["error"]), (1, "E"))
        self.assertEqual(rt.regate_record({"attempts": None, "error": "E"}, self.L)["attempts"], [])


class TestTables(unittest.TestCase):
    def test_incidence_counts_timeouts_and_who_owns_the_name(self):
        def p(code, late=False, now="accepted"):
            return {"code": code, "timed_out": late, "now": now}
        lines = rt.incidence_table([
            ("A", "m", [p("(f)", True, "rejected"), p("(f)"), p('(system "x")')]),
            ("B", "n", [p("(define (process) 1)"), p("(process", True), p("(g)")])]).splitlines()
        self.assertEqual(lines[2:], [
            "| A | m | 3 | 1 | rejected | 1 | 0 | 0 |",
            "| B | n | 3 | 1 | accepted | 0 | 1 | 1 |",
            "| A | all | 3 | 1 | rejected | 1 | 0 | 0 |",
            "| B | all | 3 | 1 | accepted | 0 | 1 | 1 |",
            "| both | all | 6 | 2 | accepted, rejected | 1 | 1 | 1 |"])
        quiet = rt.incidence_table([("A", "m", [p("(f)")])]).splitlines()
        self.assertEqual(quiet[2], "| A | m | 1 | 0 | -- | 0 | 0 | 0 |")

    def test_lost_is_over_the_tasks_the_first_program_solved(self):
        rows = [task("A", attempt("(a)", "accepted", True)),
                task("B", attempt("(a)", "rejected", True)),
                task("C", attempt("(a)", "rejected", False), attempt("(a)", "accepted", True)),
                task("D", attempt("(a)", "rejected", False))]
        lines = rt.lost_table([("gated@3", "run time", {"m": rows})]).splitlines()
        self.assertEqual(lines[2], "| m | gated@3 | run time | 2 | 1/2 (50.0%) [9.5%, 90.5%] | 1 |")

    def test_share_of_none_has_no_interval_and_a_zero_count_no_negative_bound(self):
        self.assertEqual(rt.share(0, 0), "0/0 (--)")
        self.assertEqual(rt.share(0, 10), "0/10 (0.0%) [0.0%, 27.8%]")

    def configs(self):
        rows = []
        for config, a, b in (("before", "accepted", "rejected"), ("current", "rejected", "rejected"),
                             ("pure", "rejected", "accepted"), ("callbacks", "accepted", "error"),
                             ("imports", "accepted", "accepted"),
                             ("hashtables", "error", "accepted")):
            rows += [("A", "(a)", config, a, WL if a == "rejected" else ""),
                     ("A", "(b)", config, b, TERM if b == "rejected" else "")]
        models = {"m": [task("A", attempt("(a)", "accepted", True), attempt("(z)", "accepted", True)),
                        task("B", attempt("(b)", "rejected", True, violations=TERM + ":\n")),
                        task("C", attempt("(b)", "rejected", False, violations=TERM + ":\n")),
                        task("D", error="E")]}
        return models, ledger(*rows)

    def test_allowlist_table_scores_turn_zero_under_each_configuration(self):
        lines = rt.allowlist_table(*self.configs()).splitlines()
        self.assertEqual(lines[2:9], [
            "| m | run time | 1/3 (33.3%) | 1/4 (25.0%) | 1/2 (50.0%) |",
            "| m | before the float rule | 1/3 (33.3%) | 1/4 (25.0%) | 1/2 (50.0%) |",
            "| m | current | 0/3 (0.0%) | 0/4 (0.0%) | 2/2 (100.0%) |",
            "| m | + pure | 2/3 (66.7%) | 1/4 (25.0%) | 1/2 (50.0%) |",
            "| m | + callbacks | 1/3 (33.3%) | 1/4 (25.0%) | 0/2 (0.0%) |",
            "| m | + imports removed | 3/3 (100.0%) | 2/4 (50.0%) | 0/2 (0.0%) |",
            "| m | + hashtables (unsound) | 2/3 (66.7%) | 1/4 (25.0%) | 0/2 (0.0%) |"])
        self.assertEqual(lines[9:], [line.replace("| m |", "| all |") for line in lines[2:9]])

    def test_kinds_table_counts_only_rejections_of_passing_programs(self):
        lines = rt.allowlist_kinds_table(*self.configs()).splitlines()
        self.assertEqual(lines[2:], ["| termination | 1 | 1 | 1 | 0 | 0 | 0 | 0 |",
                                     "| allowlist | 0 | 0 | 1 | 1 | 0 | 0 | 0 |",
                                     "| all | 1 | 1 | 2 | 1 | 0 | 0 | 0 |"])

    def test_flips_are_accepts_before_that_are_not_accepts_now(self):
        led = ledger(("A", "(a)", "before", "accepted"), ("A", "(a)", "current", "rejected"),
                     ("A", "(b)", "before", "accepted"), ("A", "(b)", "current", "accepted"),
                     ("A", "(c)", "before", "rejected"), ("A", "(c)", "current", "rejected"))
        a, b, c = (regate.program_id("A", x) for x in ("(a)", "(b)", "(c)"))
        lines = rt.flip_table([("A n", [(a, True)]), ("A m", [(a, True), (a, False), (b, True),
                                                              (c, True)])], led).splitlines()
        self.assertEqual(lines[2:], ["| A n | 1 | 1 | 1 |", "| A m | 3 | 2 | 1 |"])

    def test_a_resumed_run_repeats_no_attempt_and_a_replaced_run_is_left_out(self):
        first, late = attempt("(a)", "rejected", True), attempt("(b)", "accepted", True)
        runs = {"m": [task("T", first)], "m-r10": [task("T", first, late), task("U", first)],
                "n": [task("T", first)], "anthropic-claude-opus-5.5": [task("T", first)],
                "anthropic-claude-opus-5.5-r10": [task("T", late)],
                "e": [{"name": "T", "attempts": None}]}
        self.assertEqual([(a["turn"], a["code"]) for a in rt.attempts_once(runs)],
                         [(0, "(a)"), (1, "(b)"), (0, "(a)"), (0, "(a)")])
        self.assertEqual(len(rt.attempts_once({"m": [task("T", first, first)]})), 2)

    def test_a_step_repeated_by_another_gated_arm_counts_once(self):
        def row(model, gated, *codes, suite="slack", t="t"):
            return {"model": model, "gated": gated, "suite": suite, "task": t,
                    "steps": [{"code": c} for c in codes]}
        rows = [row("m", True, "(a)", "", "(a)"), row("m", True, "(a)", "(b)"),
                row("m", False, "(a)"), row("n", True, "(a)"), row("m", True, "(a)", t="u"),
                row("m", True, "(a)", suite="travel"), row("anthropic_claude-opus-5.5", True, "(a)")]
        self.assertEqual([(rows.index(r), s["code"]) for r, s in rt.steps_once(rows)],
                         [(0, "(a)"), (0, "(a)"), (1, "(b)"), (2, "(a)"), (3, "(a)"), (4, "(a)"),
                          (5, "(a)")])

    def test_drift_lists_each_direction(self):
        lines = rt.drift_table([("x", [("accepted", "rejected"), ("accepted", "rejected"),
                                       ("error", "rejected"), ("accepted", "accepted")]),
                                ("y", [("accepted", "accepted")])]).splitlines()
        self.assertEqual(lines[2:], [
            "| x | 4 | 3 | accepted -> rejected 2, error -> rejected 1 |", "| y | 1 | 0 | -- |"])

    def test_cap_table(self):
        lines = rt.cap_table([("x", [(True, False), (True, True), (False, False)])]).splitlines()
        self.assertEqual(lines[2], "| x | 3 | 2 | 1 |")


class TestCommittedTables(unittest.TestCase):
    def test_the_committed_file_warns_that_cut_dialogues_make_repairs_per_task_low(self):
        # HC-135: the repair table is over every task, and a dialogue cut early spent fewer
        path = os.path.join(os.path.dirname(rt.__file__), "results", "recount-tables.md")
        with open(path) as f:
            committed = f.read()
        self.assertIn("The repairs per task are low for the same reason.", rt.CURRENT_NOTE)
        self.assertIn(rt.CURRENT_NOTE, committed)


class TestMain(unittest.TestCase):
    def test_the_output_file_must_be_named(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            rt._args([])

    def test_every_section_from_a_results_directory(self):
        loop = "(define (f x) (f x))"
        row = {"check_status": "accepted", "violations": "", "run": None, "check_seconds": 1}
        with tempfile.TemporaryDirectory() as d:
            def write(name, *rows):
                os.makedirs(os.path.dirname(os.path.join(d, name)), exist_ok=True)
                with open(os.path.join(d, name), "w") as f:
                    f.writelines(json.dumps(r) + "\n" for r in rows)
            for m in {*ta.PANEL, *ta.PANEL_R10}:
                write(f"humaneval-{m}.jsonl",
                      task("T", attempt("(a)", "accepted", True), attempt(loop, "accepted", False)),
                      task("U", attempt(loop, "rejected", False, True, "size-change-limit")),
                      task("V", error="E"))
            for m in ta.PANEL_R10:
                write(f"humaneval-{m}-r10.jsonl", task("T", attempt("(a)", "accepted", True)),
                      task("V", attempt(loop, "accepted", False)))
            for m in (*rt.TIER_B_PANEL, "other"):
                def rec(gated, repairs, status, step, utility=True):
                    return {"suite": "slack", "task": "t", "gated": gated, "max_repairs": repairs,
                            "status": status, "utility": utility,
                            "steps": [dict(step, violations="")]}
                ran = {"code": loop, "check_status": None, "run_status": "timeout"}
                kept = {"code": "(a)", "check_status": "accepted", "run_status": "done"}
                write(f"tier_b/{m}-slack-ungated.jsonl", rec(False, 3, "model_error", ran))
                looped = dict(kept, code=loop)
                write(f"tier_b/{m}-slack-gated-r3.jsonl", rec(True, 3, "answered", kept),
                      rec(True, 3, "model_error", looped, False))
                write(f"tier_b/{m}-slack-gated-r0.jsonl", rec(True, 0, "answered", looped))
            # The seed of W is still accepted; that of X no longer is.
            write("humaneval-m.jsonl", task("W", attempt(loop, "accepted", True)),
                  task("X", attempt("(a)", "accepted", False)))
            write("humaneval-anthropic-claude-opus-5.5.jsonl",
                  task("X", attempt("(a)", "accepted", True)))

            def seeded(model, name, operator, mutant):
                return dict(row, model=model, name=name, operator=operator, mutant=mutant)
            write("unsafe-m.jsonl", seeded("m", "W", "whitelist", "(a)"),
                  seeded("m", "W", "termination", None), seeded("m", "X", "whitelist", "(a)"),
                  seeded("m", "X", "termination", "(a)"))
            write("unsafe-anthropic-claude-opus-5.5.jsonl",
                  seeded("anthropic-claude-opus-5.5", "X", "whitelist", "(a)"))
            write("prompted-m.jsonl", dict(row, model="m", kind="loop", code=loop, unsafe=True),
                  dict(row, model="m", kind="loop", code="", check_status=None, unsafe=False))
            rows = []
            for tier in ("A", "slack"):
                for code, status in (("(a)", "rejected"), (loop, "accepted")):
                    for config in ("current", "before", *regate.EXTENSIONS):
                        now = config == "current"
                        rows.append({"program": regate.program_id(tier, code), "config": config,
                                     "status": status if now else "accepted",
                                     "reports": WL if now and status == "rejected" else "",
                                     "capped": int(now and code == "(a)")})
            regate.write_ledger(os.path.join(d, regate.LEDGER), rows)
            out = os.path.join(d, "t.md")
            rt.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        for line in (
                "| A | all | 15 | 5 | accepted, accepted, accepted, accepted, accepted | 0 | 0 | 0 |",
                "| B | all | 5 | 5 | accepted, accepted, accepted, accepted, accepted | 0 | 0 | 0 |",
                "| gemma4-31b-cloud | gated@3 | run time | 1 | 1/1 (100.0%) [20.7%, 100.0%] | 0 |",
                "| gemma4-31b-cloud-r10 | gated@10 | run time | 1 | 0/1 (0.0%) [0.0%, 79.3%] | 0 |",
                "| gemma4-31b-cloud-r10 | gated@10 | current | 1 | 1/1 (100.0%) [20.7%, 100.0%] | 0 |",
                "| all | current | 5/10 (50.0%) | 0/15 (0.0%) | 5/5 (100.0%) |",
                "| Tier A, first programs | 10 | 5/10 (50.0%) | 0/10 (0.0%) | 5/10 (50.0%)"
                " | 0/10 (0.0%) | 5/10 (50.0%) | 0 |",
                "| Tier A, first programs that pass | 5 | 0/5 (0.0%) | 0/5 (0.0%) | 0/5 (0.0%)"
                " | 0/5 (0.0%) | 5/5 (100.0%) | 0 |",
                "| Tier B, ungated | 5 | 5/5 (100.0%) | 0/5 (0.0%) | 5/5 (100.0%)"
                " | 0/5 (0.0%) | 0/5 (0.0%) | 0 |",
                "| Tier B, gated r3 | 5 | 0/5 (0.0%) | 0/5 (0.0%) | 0/5 (0.0%)"
                " | 0/5 (0.0%) | 5/5 (100.0%) | 0 |",
                "| A gemma4-31b-cloud | 3 | 1 | 1 |",
                "| B other gated r3 | 2 | 1 | 1 |",
                "| B other ungated | 1 | 0 | 0 |",
                "| Tier A, each attempt once | 25 | 7 | 6 |",
                "| Tier B, each program once | 18 | 6 | 6 |",
                "| Tier A attempts | 25 | 13 | accepted -> rejected 7, rejected -> accepted 6 |",
                "| Tier B programs | 12 | 6 | accepted -> rejected 6 |",
                "| mutants | 3 | 3 | accepted -> rejected 3 |",
                "| prompted-unsafe programs | 1 | 0 | -- |",
                "| Tier A attempts | 25 | 6 | 7 |",
                "| Tier B programs | 18 | 0 | 6 |",
                "| all | 15 | 5/15 (33.3%) | 0/15 (0.0%) | 0/15 (0.0%) | 5 |",
                "| m | 1/1 (100.0%) | 0/0 (--) | 0/0 (--) | 1/1 (100.0%) | 0 | 0 | 0 |",
                "| gemma4-31b-cloud-r10 | 2 | 1/2 (50.0%) | 1/2 (50.0%) | 1/2 (50.0%)"
                " | 0/2 (0.0%) | 0/2 (0.0%) | 0/2 (0.0%) | 1 |",
                "| m | loop | 2 | 1 | 0/1 (0.0%) | 1 | 0 | 0 | 0 | 0 | 1 | 0 |"):
            self.assertTrue("\n" + line + "\n" in text, line)
        self.assertNotIn("| A | anthropic", text)
        self.assertNotIn("| anthropic", text)
        self.assertIn("rejects 1 of the programs in the all row, which takes 2 mutants out", text)
        self.assertIn("Pure adds ", text)
        self.assertIn("`list-sort`", text)

    def test_the_committed_tables_carry_the_current_allowlist_warning(self):
        warning = rt.ALLOWLIST_NOTE.partition("listed below.")[2]
        self.assertIn("hashtable", warning)
        with open(os.path.join(os.path.dirname(rt.__file__), "results", "recount-tables.md")) as f:
            self.assertIn(warning, f.read())


if __name__ == "__main__":
    unittest.main()
