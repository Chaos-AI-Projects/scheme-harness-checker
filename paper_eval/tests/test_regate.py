"""Tests for paper_eval.regate, HC-110's re-gate of the stored programs.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import contextlib
import io
import json
import os
import sys
import tempfile
import types
import unittest
from unittest import mock

from paper_eval import regate, tier_a, tool_bridge


def write(d, name, *rows):
    path = os.path.join(d, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.writelines(json.dumps(r) + "\n" for r in rows)


class TestStoredPrograms(unittest.TestCase):
    def test_reads_every_kind_of_log_once_per_program_and_marks_first_programs(self):
        with tempfile.TemporaryDirectory() as d:
            write(d, "humaneval-m.jsonl",
                  {"attempts": [{"turn": 0, "code": "(a)"}, {"turn": 1, "code": "(b)"}]},
                  {"attempts": [{"turn": 0, "code": "(b)"}, {"turn": 1, "code": "(a)"}]},
                  {"attempts": [{"turn": 0, "code": "(c)"}, {"turn": 1, "code": "(d)"}]},
                  {"attempts": None})
            write(d, "unsafe-m.jsonl", {"mutant": "(m)"}, {"mutant": None})
            write(d, "prompted-m.jsonl", {"code": "(p)"}, {"code": ""})
            write(d, "tier_b/m-slack-ungated.jsonl",
                  {"suite": "slack", "steps": [{"code": "(a)"}, {"code": ""}]})
            self.assertEqual(regate.stored_programs(d), {
                ("A", "(a)"): True, ("A", "(b)"): True, ("A", "(c)"): True,
                ("A", "(d)"): False, ("A", "(m)"): False, ("A", "(p)"): False,
                ("slack", "(a)"): False})

    def test_every_program_is_asked_twice_and_a_first_one_under_each_extension(self):
        asked = regate.jobs({("A", "(a)"): True, ("slack", "(b)"): False})
        self.assertEqual(asked, [
            ("current", "A", "(a)"), ("current", "slack", "(b)"),
            ("pure", "A", "(a)"), ("callbacks", "A", "(a)"), ("imports", "A", "(a)"),
            ("hashtables", "A", "(a)"),
            ("before", "A", "(a)"), ("before", "slack", "(b)")])

    def test_program_id_separates_the_same_code_in_two_tiers(self):
        self.assertNotEqual(regate.program_id("A", "(a)"), regate.program_id("slack", "(a)"))
        self.assertEqual(len(regate.program_id("A", "(a)")), 16)


class TestStripImports(unittest.TestCase):
    def test_drops_each_top_level_import_and_nothing_else(self):
        self.assertEqual(regate.strip_imports(
            "(import (rnrs)\n        (rnrs lists))\n(define (f) 1)\n(import (a))\n(f)"),
            "\n(define (f) 1)\n\n(f)")

    def test_leaves_a_name_that_only_starts_with_import_and_a_nested_form(self):
        for code in ("(imported 1)", "(define x\n  (import (rnrs)))", "(f)"):
            self.assertEqual(regate.strip_imports(code), code)


class TestLedger(unittest.TestCase):
    def test_a_row_keeps_the_report_headers_and_the_cap(self):
        report = ("WHITELIST VIOLATIONS:\n  - mod (unbound)\nTERMINATION VIOLATIONS:\n"
                  "    - size-change-limit: f\n2 violation(s) total.")
        self.assertEqual(regate.verdict_row("p", "pure", {"status": "rejected", "violations": report}),
                         {"program": "p", "config": "pure", "status": "rejected", "capped": 1,
                          "reports": "WHITELIST VIOLATIONS;TERMINATION VIOLATIONS"})
        self.assertEqual(regate.verdict_row("p", "pure", {"status": "accepted", "violations": ""}),
                         {"program": "p", "config": "pure", "status": "accepted", "capped": 0,
                          "reports": ""})

    def test_a_written_ledger_loads_by_program_and_config(self):
        rows = [regate.verdict_row(p, c, {"status": "accepted", "violations": ""})
                for p, c in (("q", "pure"), ("p", "pure"), ("p", "current"))]
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "l.tsv")
            regate.write_ledger(path, rows)
            with open(path) as f:
                lines = f.read().splitlines()
            ledger = regate.load_ledger(path)
        self.assertEqual(lines[0], "program\tconfig\tstatus\treports\tcapped")
        self.assertEqual([line.split("\t")[:2] for line in lines[1:]],
                         [["p", "current"], ["p", "pure"], ["q", "pure"]])
        self.assertEqual(ledger[("p", "pure")]["status"], "accepted")


class TestMain(unittest.TestCase):
    def test_the_older_checker_must_be_named(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            regate._args([])
        self.assertEqual(regate._args(["--before-dir", "d"]).workers, 8)

    def test_each_configuration_asks_its_own_checker_and_allowlist(self):
        asked = []

        def check(code, whitelist=tier_a.WHITELIST):
            names = set(regate.allowlist_names(whitelist))
            asked.append((code, "car" in names, "mod" in names, "list-sort" in names,
                          "hashtable-ref" in names, tier_a._CHECKER_DIR))
            return {"status": "accepted", "violations": ""}

        def check_tools(code, specs):
            asked.append((code, specs, tier_a._CHECKER_DIR))
            return {"status": "rejected", "violations": "TYPE ERRORS:\n"}

        suites = types.SimpleNamespace(get_suite=lambda version, name: (version, name))
        fakes = {"agentdojo": types.ModuleType("agentdojo"),
                 "agentdojo.task_suite": types.ModuleType("agentdojo.task_suite"),
                 "agentdojo.task_suite.load_suites": suites,
                 "paper_eval.tier_b": types.SimpleNamespace(_runtime=lambda suite: suite)}
        here, code = tier_a._CHECKER_DIR, "(import (rnrs))(f)"
        with (tempfile.TemporaryDirectory() as d, mock.patch.dict(sys.modules, fakes),
              mock.patch.dict(os.environ), mock.patch.object(tier_a, "_CHECKER_DIR", here),
              mock.patch.object(tier_a, "check_program", check),
              mock.patch.object(tool_bridge, "check_with_tools", check_tools),
              mock.patch.object(tool_bridge, "tool_specs", lambda runtime: runtime),
              contextlib.redirect_stdout(io.StringIO()) as printed):
            write(d, "humaneval-m.jsonl", {"attempts": [{"turn": 0, "code": code}]})
            write(d, "tier_b/m-slack-ungated.jsonl", {"suite": "slack", "steps": [{"code": "(t)"}]})
            packrat = tier_a._packrat()
            regate.main(["--results", d, "--before-dir", d, "--workers", "1"])
            self.assertEqual(os.environ["PACKRAT"], packrat)
            ledger = regate.load_ledger(os.path.join(d, regate.LEDGER))
            old = os.path.abspath(d)
        self.assertEqual(asked, [
            (code, True, False, False, False, here), ("(t)", ("v1", "slack"), here),
            (code, True, True, False, False, here), (code, True, True, True, False, here),
            ("(f)", True, True, True, False, here), ("(f)", True, True, True, True, here),
            (code, True, False, False, False, old), ("(t)", ("v1", "slack"), old)])
        self.assertEqual({config: v["status"] for (_, config), v in ledger.items()
                          if v["reports"] == ""},
                         dict.fromkeys(("current", "pure", "callbacks", "imports", "hashtables",
                                        "before"), "accepted"))
        self.assertEqual(ledger[(regate.program_id("slack", "(t)"), "before")]["reports"],
                         "TYPE ERRORS")
        self.assertEqual(printed.getvalue(), "2 distinct programs, 8 verdicts\n")


class TestAllowlists(unittest.TestCase):
    def test_comments_are_not_names_and_a_line_holds_many(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "a.txt")
            with open(path, "w") as f:
                f.write("; (rnrs base)\ndiv mod\n\ngcd\n")
            self.assertEqual(regate.allowlist_names(path), ["div", "mod", "gcd"])

    def test_the_added_lists_repeat_nothing_and_hold_nothing_forbidden(self):
        from paper_eval.prompted import DANGEROUS
        names = [n for path in (tier_a.WHITELIST, *regate.EXTENSIONS["hashtables"])
                 for n in regate.allowlist_names(path)]
        added = names[len(regate.allowlist_names(tier_a.WHITELIST)):]
        self.assertEqual(len(set(added)), len(added))
        self.assertFalse(set(added) & set(regate.allowlist_names(tier_a.WHITELIST)))
        self.assertFalse(set(added) & (DANGEROUS | {"call/cc", "call-with-current-continuation"}))

    def check(self, config, code):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "a.txt")
            with open(path, "w") as f:
                f.write("\n".join(n for q in (tier_a.WHITELIST, *regate.EXTENSIONS[config])
                                  for n in regate.allowlist_names(q)) + "\n")
            return tier_a.check_program(code, path)

    def test_a_loop_through_an_added_callback_procedure_is_still_rejected(self):
        loop = self.check("callbacks",
                          "(define (f x) (list-sort (lambda (a b) (f x)) (list 2 1)))\n(f 1)")
        fine = self.check("callbacks", "(define (f x) (list-sort < x))")
        self.assertEqual((loop["status"], fine["status"]), ("rejected", "accepted"))
        self.assertIn("no-decreasing-arg", loop["violations"])

    def test_a_direct_call_of_a_procedure_from_a_hashtable_is_rejected(self):
        verdict = self.check("hashtables", (
            "(define h (make-eq-hashtable))\n(define (f x) ((hashtable-ref h 'f #f) x))\n"
            "(hashtable-set! h 'f f)\n(f 1)"))
        self.assertEqual(verdict["status"], "rejected")
        self.assertIn("unresolved-call", verdict["violations"])

    def test_the_hashtable_list_admits_the_endless_programs_its_note_describes(self):
        # None of these ends in Chez. When the checker rejects one, drop it here and from the
        # warnings in allowlist-hashtables.txt and recount_tables.ALLOWLIST_NOTE.
        table = "(define h (make-eq-hashtable))\n"
        for name, code in (
                ("a stored procedure given to a library procedure",
                 "(define (f a b) (list-sort (hashtable-ref h 'f #f) (list a b)))\n"
                 "(hashtable-set! h 'f f)\n(f 1 2)"),
                ("a hash function that reads its own table",
                 "(define (g x) (hashtable-ref (hashtable-ref h 'g #f) x 0))\n"
                 "(hashtable-set! h 'g (make-hashtable g equal?))\n(g 1)"),
                ("an equivalence that reads its own table",
                 "(define (same? x y) (hashtable-contains? (hashtable-ref h 't #f) x))\n"
                 "(define t (make-hashtable (lambda (x) 0) same?))\n(hashtable-set! t 1 1)\n"
                 "(hashtable-set! h 't t)\n(hashtable-ref t 2 0)"),
                ("a vector put inside itself",
                 "(define v (vector 0))\n(hashtable-set! h 'v v)\n"
                 "(vector-set! v 0 (hashtable-ref h 'v 0))\n(display v)")):
            with self.subTest(name):
                self.assertEqual(self.check("hashtables", table + code)["status"], "accepted")

    def test_a_procedure_stored_in_a_vector_is_followed(self):
        self.assertEqual(self.check("callbacks", (
            "(define v (vector #f))\n(define (f x) ((find procedure? (vector-ref v 0)) x))\n"
            "(vector-set! v 0 (list f))\n(f 1)"))["status"], "rejected")


if __name__ == "__main__":
    unittest.main()
