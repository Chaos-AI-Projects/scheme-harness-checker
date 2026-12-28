"""Tests for paper_eval.tool_args, HC-111's seeded wrong tool arguments.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import json
import os
import sys
import tempfile
import types
import unittest
from unittest import mock

from paper_eval import regate, tier_b, tool_args, tool_bridge

STRING, NULL = {"type": "string"}, {"type": "null"}
PROPS = {
    "to": {"type": "array", "items": STRING},
    "body": STRING,
    "id": {"type": "integer"},
    "amount": {"anyOf": [{"type": "number"}, NULL]},
    "mode": {"$ref": "#/$defs/Mode"},
    "flag": {"type": "boolean"},
    "files": {"anyOf": [{"type": "array", "items": {"type": "object"}}, NULL]},
}
DEFS = {"Mode": {"enum": ["r", "rw"], "type": "string"}}


def spec(name, params, required=None):
    return {"name": name, "description": name, "params": params,
            "required": params if required is None else required,
            "schema": {"properties": {p: PROPS[p] for p in params}, "$defs": DEFS}}


SPECS = [spec("send", ["to", "body"]), spec("move", ["id", "amount"], ["id"]),
         spec("share", ["body", "mode"]), spec("set", ["flag", "files"], ["flag"]),
         spec("now", []), spec("inbox", [])]
RESULTS = {"now": "2024-05-15", "inbox": [{"id": 1}]}


def seeds(code):
    return {(s["call"], s["param"], s["kind"]): s["mutant"]
            for s in tool_args.mutants(code, SPECS, RESULTS)}


class TestFits(unittest.TestCase):
    def test_a_value_fits_only_what_the_schema_admits(self):
        cases = [
            ("body", "x", True), ("body", 0, False), ("body", None, False),
            ("id", 1, True), ("id", 1.5, False), ("id", True, False),
            ("amount", 1, True), ("amount", 1.5, True), ("amount", None, True),
            ("amount", "x", False), ("mode", "rw", True), ("mode", "x", False),
            ("flag", True, True), ("flag", 1, False),
            ("to", [], True), ("to", ["a"], True), ("to", ["a", 1], False), ("to", "a", False),
            ("files", [{}], True), ("files", ["a"], False), ("files", {}, False),
        ]
        for param, value, want in cases:
            with self.subTest(param=param, value=value):
                self.assertIs(tool_args.fits(value, PROPS[param], DEFS), want)


class TestMutants(unittest.TestCase):
    def test_a_list_and_a_string_argument(self):
        self.assertEqual(seeds("(send '(\"a\") (f \"b\"))"), {
            (0, "to", "type"): '(send 0 (f "b"))',
            (0, "to", "element"): "(send '(0) (f \"b\"))",
            (0, "to", "missing"): '(send  (f "b"))',
            (0, "to", "result"): '(send (now) (f "b"))',
            (0, "body", "type"): "(send '(\"a\") 0)",
            (0, "body", "null"): "(send '(\"a\") '())",
            (0, "body", "missing"): "(send '(\"a\") )",
            (0, "body", "result"): "(send '(\"a\") (inbox))",
        })

    def test_an_integer_takes_a_fraction_and_a_number_does_not(self):
        got = seeds("(move 1 2)")
        self.assertEqual(got[(0, "id", "fraction")], "(move 1.5 2)")
        self.assertEqual(got[(0, "id", "type")], '(move "x" 2)')
        self.assertEqual({k[2] for k in got if k[1] == "amount"}, {"type", "result"})

    def test_an_optional_argument_is_never_dropped_or_made_null(self):
        got = seeds("(set #t '())")
        self.assertEqual({k[2] for k in got if k[1] == "files"}, {"type", "element", "result"})
        self.assertEqual({k[2] for k in got if k[1] == "flag"},
                         {"type", "null", "missing", "result"})
        self.assertEqual(got[(0, "files", "result")], "(set #t (now))")

    def test_an_enum_takes_a_string_outside_it(self):
        self.assertEqual(seeds('(share "a" "r")')[(0, "mode", "enum")], '(share "a" "x")')

    def test_every_tool_call_is_seeded_and_nothing_else_is(self):
        code = '(define (f x) (g x)) ; (move 1 2)\n(let ([y (move 1 2)]) (move 3 y))'
        got = seeds(code)
        self.assertEqual({k[0] for k in got}, {0, 1})
        self.assertEqual(got[(1, "id", "type")],
                         code.replace("(move 3 y)", '(move "x" y)'))

    def test_a_seed_that_leaves_the_program_as_it_was_is_no_mutant(self):
        self.assertNotIn((0, "mode", "enum"), seeds('(share "a" "x")'))


class TestGate(unittest.TestCase):
    """What the gate says of each kind, which is what the tables count."""

    def test_verdict_by_kind(self):
        codes = {"send": "(display (send '(\"a\") \"b\"))", "move": "(display (move 1 2))",
                 "share": '(display (share "a" "r"))'}
        rejected = {("to", "type"), ("to", "element"), ("to", "missing"), ("body", "type"),
                    ("body", "null"), ("body", "missing"), ("id", "type"), ("id", "missing"),
                    ("id", "null"), ("amount", "type"), ("mode", "type"), ("mode", "null"),
                    ("mode", "missing")}
        accepted = {("to", "result"), ("body", "result"), ("id", "result"), ("id", "fraction"),
                    ("amount", "result"), ("mode", "enum"), ("mode", "result")}
        got = {"rejected": set(), "accepted": set()}
        for code in codes.values():
            self.assertTrue(tool_bridge.check_with_tools(code, SPECS)["accepted"], code)
            for s in tool_args.mutants(code, SPECS, RESULTS):
                verdict = tool_bridge.check_with_tools(s["mutant"], SPECS)
                got[verdict["status"]].add((s["param"], s["kind"]))
                if not verdict["accepted"]:
                    self.assertIn("TYPE ERRORS", verdict["violations"])
        self.assertEqual(got, {"rejected": rejected, "accepted": accepted})


def record(model, suite, code, **step):
    return {"model": model, "suite": suite, "gated": True, "task": "t",
            "steps": [{"code": code, "check_status": "accepted", **step}]}


def row(code, kind, status, reports="", suite="slack", call=0, param="body"):
    return {"suite": suite, "program": regate.program_id(suite, code), "call": str(call),
            "tool": "send", "param": param, "kind": kind, "status": status, "reports": reports}


class TestPrograms(unittest.TestCase):
    def test_keeps_a_program_accepted_then_and_now(self):
        m = "gemma4_31b-cloud"
        rows = [record(m, "slack", "(a)"), record(m, "slack", "(b)"),
                record(m, "slack", "(c)", check_status="rejected"),
                record("elsewhere", "slack", "(d)")]
        ledger = {(regate.program_id("slack", c), "current"): {"status": s} for c, s in
                  (("(a)", "accepted"), ("(b)", "rejected"), ("(c)", "accepted"),
                   ("(d)", "accepted"))}
        self.assertEqual(tool_args.accepted_programs(rows, ledger), {m: {("slack", "(a)")}})


class TestTables(unittest.TestCase):
    ROWS = [row("(a)", "type", "rejected", "TYPE ERRORS"),
            row("(a)", "result", "accepted"),
            row("(b)", "type", "rejected", "WHITELIST VIOLATIONS"),
            row("(b)", "null", "rejected", "TYPE ERRORS"),
            row("(b)", "type", "timeout", call=1),
            row("(b)", "enum", "accepted", param="mode")]

    def test_by_model_counts_a_shared_program_once_in_all(self):
        programs = {"m1": {("slack", "(a)")}, "m2": {("slack", "(a)"), ("slack", "(b)")},
                    "m3": {("slack", "(z)")}}
        lines = tool_args.model_table(programs, self.ROWS).splitlines()
        cells = [[c.strip() for c in line.strip("|").split("|")] for line in lines]
        self.assertEqual(cells[0], ["model", "programs", *(tool_args.LABELS[k] for k in
                                    tool_args.KINDS), "missed by type pass", "other"])
        self.assertEqual(cells[1], ["---"] * len(cells[0]))
        m1, m2, m3, all_ = cells[2:]
        self.assertEqual(m1[-2:], ["0", "0"])
        self.assertEqual(m1[:3], ["m1", "1", "1/1 (100.0%)"])
        self.assertEqual(m2[:3], ["m2", "2", "2/3 (66.7%)"])
        self.assertEqual(m2[-2:], ["1", "1"])
        self.assertEqual(m2[2 + tool_args.KINDS.index("result")], "0/1 (0.0%)")
        self.assertEqual(m3[1], "0")
        self.assertEqual(all_[1:], m2[1:])

    def test_accepted_mutants_are_listed_by_argument(self):
        lines = tool_args.accepted_table(self.ROWS + [row("(c)", "enum", "accepted", param="mode"),
                                                      row("(c)", "enum", "rejected", param="mode")])
        self.assertEqual(lines.splitlines()[1:],
                         ["| --- | --- | --- | --- |",
                          "| outside the enum | send | mode | 2 of 3 |",
                          "| another tool's result | send | body | 1 of 1 |"])


class TestLedger(unittest.TestCase):
    def test_round_trip_is_sorted(self):
        rows = [row("(b)", "type", "rejected", call=10), row("(b)", "type", "rejected", call=9)]
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "t.tsv")
            tool_args.write_rows(path, [dict(r, call=int(r["call"])) for r in rows])
            self.assertEqual(tool_args.load_rows(path), rows[::-1])


class TestMain(unittest.TestCase):
    CODE = '(display (get "a"))'

    def results(self, d):
        """A results directory with one stored program and its regate ledger."""
        os.mkdir(os.path.join(d, "tier_b"))
        cell = record("m", "slack", self.CODE)
        with open(os.path.join(d, "tier_b", "gemma4_31b-cloud-slack-gated-r3.jsonl"), "w") as f:
            f.write(json.dumps(cell) + "\n")
        regate.write_ledger(os.path.join(d, regate.LEDGER), [
            {"program": regate.program_id("slack", self.CODE), "config": "current",
             "status": "accepted", "reports": "", "capped": 0}])

    def test_gate_asks_about_every_mutant_and_the_tables_are_rebuilt_without_it(self):
        def function(name, props):
            schema = {"properties": props, "required": list(props)}
            return types.SimpleNamespace(name=name, description=name, parameters=types.SimpleNamespace(
                model_json_schema=lambda: schema))

        runtime = types.SimpleNamespace(
            functions={"get": function("get", {"q": STRING}), "count": function("count", {})},
            run_function=lambda env, name, args: ({"count": 7}[name], "an error"))
        suite = types.SimpleNamespace(load_and_inject_default_environment=lambda injections: None)
        load = types.SimpleNamespace(get_suite=lambda version, name: suite)
        stubs = {"agentdojo": types.ModuleType("agentdojo"),
                 "agentdojo.task_suite": types.ModuleType("agentdojo.task_suite"),
                 "agentdojo.task_suite.load_suites": load}
        with tempfile.TemporaryDirectory() as d:
            self.results(d)
            with mock.patch.dict(sys.modules, stubs), \
                    mock.patch.object(tier_b, "_runtime", lambda s: runtime):
                tool_args.main(["--results", d, "--gate"])
            rows = tool_args.load_rows(os.path.join(d, tool_args.LEDGER))
            self.assertEqual({(r["tool"], r["param"], r["kind"], r["status"], r["reports"])
                              for r in rows},
                             {("get", "q", "type", "rejected", "TYPE ERRORS"),
                              ("get", "q", "null", "rejected", "TYPE ERRORS"),
                              ("get", "q", "missing", "rejected", "TYPE ERRORS"),
                              ("get", "q", "result", "accepted", "")})
            path = os.path.join(d, tool_args.TABLES)
            with open(path) as f:
                first = f.read()
            self.assertIn("| another tool's result | get | q | 1 of 1 |", first)
            self.assertIn("| all | 1 | 1/1 (100.0%) |", first)
            os.unlink(path)
            tool_args.main(["--results", d])
            with open(path) as f:
                self.assertEqual(f.read(), first)


if __name__ == "__main__":
    unittest.main()
