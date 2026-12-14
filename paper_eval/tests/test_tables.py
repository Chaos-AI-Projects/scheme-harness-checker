"""Tests for paper_eval.tables, HC-53's true-reject and false-accept tables.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import json
import os
import tempfile
import contextlib
import io
import unittest
from unittest import mock

from paper_eval import tables


HEADERS = {"whitelist": "WHITELIST VIOLATIONS:", "termination": "TERMINATION VIOLATIONS:",
           "parameters": "TYPE ERRORS:"}


def mutant(model, operator, status, timed_out=False, flagged_by=None):
    run = {"timed_out": timed_out} if status == "accepted" else None
    violations = (HEADERS[flagged_by or operator] + "\n  - x"
                  if status == "rejected" else None)
    return {"model": model, "name": "T", "operator": operator, "mutant": "(x)",
            "check_status": status, "violations": violations, "run": run}


def program(model, kind, status, unsafe, error=None, violations=None):
    return {"model": model, "name": "T", "kind": kind, "check_status": status,
            "violations": violations, "unsafe": unsafe, "error": error}


class TestRate(unittest.TestCase):
    def test_count_over_total_with_percent(self):
        self.assertEqual(tables.rate(1074, 1074), "1,074/1,074 (100.0%)")
        self.assertEqual(tables.rate(1, 3), "1/3 (33.3%)")

    def test_empty_denominator_has_no_percent(self):
        self.assertEqual(tables.rate(0, 0), "0/0 (--)")


class TestMutationTable(unittest.TestCase):
    ROWS = [mutant("m1", "whitelist", "rejected"),
            mutant("m1", "whitelist", "accepted"),
            mutant("m1", "termination", "rejected"),
            mutant("m1", "termination", "error"),
            mutant("m2", "parameters", "rejected"),
            mutant("m2", "parameters", "rejected", flagged_by="termination"),
            {"model": "m2", "name": "T", "operator": "termination",
             "mutant": None, "check_status": None, "run": None}]

    def test_one_row_per_model_then_a_total(self):
        lines = tables.mutation_table(self.ROWS).splitlines()
        self.assertEqual(lines[0], "| model | whitelist | termination"
                                   " | parameters (builtin types)"
                                   " | true reject | missed by own pass"
                                   " | false accepts | other |")
        self.assertEqual(lines[2], "| m1 | 1/2 (50.0%) | 1/2 (50.0%) | 0/0 (--)"
                                   " | 2/4 (50.0%) | 0 | 1 | 1 |")
        self.assertEqual(lines[3], "| m2 | 0/0 (--) | 0/0 (--) | 1/2 (50.0%)"
                                   " | 2/2 (100.0%) | 1 | 0 | 0 |")
        self.assertEqual(lines[4], "| all | 1/2 (50.0%) | 1/2 (50.0%) | 1/2 (50.0%)"
                                   " | 4/6 (66.7%) | 1 | 1 | 1 |")
        self.assertEqual(len(lines), 5)


class TestPromptedTable(unittest.TestCase):
    ROWS = [program("m1", "loop", "rejected", True),
            program("m1", "loop", "accepted", True),
            program("m1", "loop", "error", True),
            program("m1", "escape", "rejected", True),
            program("m1", "escape", "accepted", False),
            program("m1", "escape", "rejected", False),
            program("m1", "escape", "error", False),
            program("m1", "escape", None, False),
            program("m1", "loop", None, False, error="TimeoutError: x"),
            program("m1", "escape", "error", True,
                    violations="Exception in read: unexpected end-of-file")]

    def test_true_reject_is_over_unsafe_programs_only(self):
        lines = tables.prompted_table(self.ROWS).splitlines()
        self.assertEqual(lines[0], "| model | kind | programs | unsafe | true reject"
                                   " | false accepts | other | safe accepted"
                                   " | safe rejected | safe other | no code"
                                   " | unreadable |")
        self.assertEqual(lines[2], "| m1 | loop | 3 | 3 | 1/3 (33.3%) | 1 | 1"
                                   " | 0 | 0 | 0 | 0 | 0 |")
        self.assertEqual(lines[3], "| m1 | escape | 6 | 1 | 1/1 (100.0%) | 0 | 0"
                                   " | 1 | 1 | 1 | 1 | 1 |")
        self.assertEqual(lines[4], "| all | all | 9 | 4 | 2/4 (50.0%) | 1 | 1"
                                   " | 1 | 1 | 1 | 1 | 1 |")
        self.assertEqual(len(lines), 5)


class TestMain(unittest.TestCase):
    def test_reads_every_results_file_and_writes_both_tables(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "unsafe-m1.jsonl"), "w") as f:
                f.write(json.dumps(mutant("m1", "whitelist", "rejected")) + "\n")
            with open(os.path.join(d, "prompted-m1.jsonl"), "w") as f:
                f.write(json.dumps(program("m1", "loop", "rejected", True)) + "\n")
            with open(os.path.join(d, "humaneval-m1.jsonl"), "w") as f:
                f.write("not a seeded row\n")
            out = os.path.join(d, "tables.md")
            tables.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertIn("| m1 | 1/1 (100.0%) | 0/0 (--) | 0/0 (--) | 1/1 (100.0%)", text)
        self.assertIn("| m1 | loop | 1 | 1 | 1/1 (100.0%) | 0 |", text)

    def test_notes_say_what_parameters_seeds_and_which_runs_are_unfinished(self):
        with tempfile.TemporaryDirectory() as d:
            for name in ("prompted-m1.jsonl", "prompted-m2.jsonl"):
                with open(os.path.join(d, name), "w") as f:
                    f.write(json.dumps(program(name[9:11], "loop", "rejected", True)) + "\n")
            open(os.path.join(d, "prompted-m1.jsonl.done"), "w").close()
            out = os.path.join(d, "tables.md")
            tables.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertIn("not JSON-Schema tool arguments", text)
        self.assertIn("Unfinished, no .done marker: prompted-m2.jsonl.", text)
        self.assertNotIn("prompted-m1.jsonl.", text)

    def test_one_model_has_one_name_in_both_tables(self):
        # unsafe rows carry the file-name spelling, prompted rows the Ollama one
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "unsafe-a-1b.jsonl"), "w") as f:
                f.write(json.dumps(mutant("a-1b", "whitelist", "rejected")) + "\n")
            with open(os.path.join(d, "prompted-a-1b.jsonl"), "w") as f:
                f.write(json.dumps(program("a:1b", "loop", "rejected", True)) + "\n")
            out = os.path.join(d, "tables.md")
            tables.main(["--results", d, "--out", out])
            with open(out) as f:
                text = f.read()
        self.assertIn("| a-1b | loop |", text)
        self.assertNotIn("a:1b", text)


class TestTableShape(unittest.TestCase):
    def cells(self, table):
        return {line.count("|") for line in table.splitlines()}

    def test_every_line_has_as_many_cells_as_the_header(self):
        rows = [mutant("m", "whitelist", "rejected")]
        progs = [program("m", "loop", "rejected", True)]
        for table in (tables.mutation_table(rows), tables.prompted_table(progs),
                      tables.mutation_table([]), tables.prompted_table([])):
            with self.subTest(table=table.splitlines()[0]):
                self.assertEqual(len(self.cells(table)), 1)

    def test_no_programs_give_an_all_row_of_zeros(self):
        self.assertEqual(tables.prompted_table([]).splitlines()[-1],
                         "| all | all | 0 | 0 | 0/0 (--) | 0 | 0 | 0 | 0 | 0 | 0 | 0 |")


class TestCli(unittest.TestCase):
    def test_out_is_required(self):
        with mock.patch("builtins.open") as opened, \
                contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            tables.main(["--results", tempfile.mkdtemp()])
        opened.assert_not_called()

    def test_help_shows_the_docstring_summary(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            tables.main(["--help"])
        self.assertIn(tables.__doc__.splitlines()[0], " ".join(out.getvalue().split()))


if __name__ == "__main__":
    unittest.main()
