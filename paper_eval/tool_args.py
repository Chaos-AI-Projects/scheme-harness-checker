"""Seeded wrong tool arguments for Tier B, no model call (card HC-111).

HumanEval programs call no tools, so paper_eval.unsafe seeds none. Here the
seeds are the distinct programs of the five panel models' gated Tier B runs
that the gate accepted at run time and still accepts. Each mutant changes one
argument of one tool call so that the call breaks the tool's JSON Schema:

- type: a number, or a string where a number is due;
- element: a list holding a value of the wrong type;
- fraction: 1.5 where an integer is due;
- enum: a string outside the enum;
- null: '() for a required argument that is not a list;
- missing: a required argument left out, so the call is one short;
- result: a call to another tool whose result does not fit the parameter.

Every argument of every tool call is seeded, once per kind it offers. The
result kind takes the first tool without parameters whose result, in the
suite's default environment, breaks the schema.

--gate asks the checker about every mutant and writes results/tool-arg-seeds.tsv.
It needs Chez and AgentDojo. Without it, results/tool-arg-tables.md is rebuilt
from that file and the stored runs. From harness-checker/:

    ~/.venvs/agentdojo/bin/python -m paper_eval.tool_args --gate
"""

from __future__ import annotations

import argparse
import csv
import os
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

from paper_eval import regate, tables, tool_bridge, unsafe
from paper_eval import recount_tables as rt
from paper_eval.tables import _row, rate

LEDGER = "tool-arg-seeds.tsv"
TABLES = "tool-arg-tables.md"
FIELDS = ("suite", "program", "call", "tool", "param", "kind", "status", "reports")
LABELS = {"type": "wrong type", "element": "wrong element type",
          "fraction": "fraction for an integer", "enum": "outside the enum",
          "null": "null for a required one", "missing": "missing",
          "result": "another tool's result"}
KINDS = tuple(LABELS)


# Schemas

def shapes(schema: dict, defs: dict) -> dict[str, dict]:
    """Each JSON type the schema admits, with the subschema that admits it."""
    if "$ref" in schema:
        return shapes(defs[schema["$ref"].rsplit("/", 1)[1]], defs)
    if "anyOf" in schema:
        return {k: v for alt in schema["anyOf"] for k, v in shapes(alt, defs).items()}
    return {schema["type"]: schema}


def fits(value, schema: dict, defs: dict) -> bool:
    """Whether a JSON value satisfies the schema, as far as the suites' schemas go."""
    admitted = shapes(schema, defs)
    names = {bool: ("boolean",), int: ("integer", "number"), float: ("number",),
             str: ("string",), list: ("array",), dict: ("object",),
             type(None): ("null",)}[type(value)]
    for sub in (admitted[n] for n in names if n in admitted):
        if value in sub.get("enum", [value]):
            return type(value) is not list or all(fits(v, sub["items"], defs) for v in value)
    return False


# Mutants

def _replacements(param: str, spec: dict, results: dict):
    """Yield (kind, Scheme text) for each wrong argument the parameter offers."""
    schema, defs = spec["schema"]["properties"][param], spec["schema"].get("$defs", {})
    admitted = shapes(schema, defs)
    yield "type", '"x"' if {"integer", "number"} & set(admitted) else "0"
    if "array" in admitted:
        yield "element", "'(0)"
    if "integer" in admitted:
        yield "fraction", "1.5"
    if any("enum" in sub for sub in admitted.values()):
        yield "enum", '"x"'
    if param in spec["required"]:
        if not {"null", "array"} & set(admitted):
            yield "null", "'()"
        yield "missing", ""
    for tool, value in results.items():
        if not fits(value, schema, defs):
            yield "result", f"({tool})"
            break


def mutants(code: str, specs: list[dict], results: dict):
    """Yield each mutant of code. call counts the program's tool calls from 0."""
    by_name = {s["name"]: s for s in specs}
    calls = [c for c in unsafe._calls(code) if c[3] in by_name]
    for call, (open_, _, end, tool) in enumerate(calls):
        args = unsafe._data(code, end, unsafe.datum_end(code, open_) - 1)
        for param, (a, b) in zip(by_name[tool]["params"], args):
            for kind, text in _replacements(param, by_name[tool], results):
                if text != code[a:b]:
                    yield {"call": call, "tool": tool, "param": param, "kind": kind,
                           "mutant": code[:a] + text + code[b:]}


def accepted_programs(rows: list[dict], ledger: dict) -> dict[str, set[tuple[str, str]]]:
    """Each panel model's distinct (suite, code) accepted at run time and by the current checker."""
    out: dict = {}
    for r, s in rt.steps_once([r for r in rows if r["model"] in rt.TIER_B_PANEL]):
        key = (regate.program_id(r["suite"], s["code"]), "current")
        if s["check_status"] == "accepted" and ledger[key]["status"] == "accepted":
            out.setdefault(r["model"], set()).add((r["suite"], s["code"]))
    return out


def write_rows(path: str, rows: list[dict]) -> None:
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, FIELDS, delimiter="\t", lineterminator="\n")
        w.writeheader()
        w.writerows(sorted(rows, key=lambda r: [r[k] for k in FIELDS]))


def load_rows(path: str) -> list[dict]:
    with open(path, newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))


# Tables

def _own_pass(row: dict) -> bool:
    return "TYPE ERRORS" in row["reports"].split(";")


def model_table(programs: dict[str, set], rows: list[dict]) -> str:
    """Rejected over mutants per model and kind; all counts a program two models wrote once."""
    lines = [_row(["model", "programs", *LABELS.values(), "missed by type pass", "other"]),
             _row(["---"] * (len(KINDS) + 4))]
    for label, held in [*sorted(programs.items()), ("all", set().union(*programs.values()))]:
        ids = {(suite, regate.program_id(suite, code)) for suite, code in held}
        mine = [r for r in rows if (r["suite"], r["program"]) in ids]
        made = Counter(r["kind"] for r in mine)
        refused = [r for r in mine if r["status"] == "rejected"]
        by_kind = Counter(r["kind"] for r in refused)
        lines.append(_row([
            label, len({(r["suite"], r["program"]) for r in mine}),
            *(rate(by_kind[k], made[k]) for k in KINDS),
            sum(not _own_pass(r) for r in refused),
            sum(r["status"] not in ("accepted", "rejected") for r in mine)]))
    return "\n".join(lines)


def accepted_table(rows: list[dict]) -> str:
    """One line per kind, tool and parameter with an accepted mutant."""
    key = lambda r: (KINDS.index(r["kind"]), r["tool"], r["param"])
    made = Counter(map(key, rows))
    passed = Counter(key(r) for r in rows if r["status"] == "accepted")
    return "\n".join([_row(["kind", "tool", "parameter", "accepted"]), _row(["---"] * 4)]
                     + [_row([LABELS[KINDS[k]], tool, param, f"{n} of {made[k, tool, param]}"])
                        for (k, tool, param), n in sorted(passed.items())])


HEAD = ("Seeded wrong tool arguments (card HC-111). No model was called: paper_eval/tool_args.py"
        " made every mutant from a stored program, and tool-arg-seeds.tsv holds the current"
        " checker's verdict on each.")
MODEL_NOTE = (
    "Rejected over mutants. A seed is a distinct program from one of the model's gated Tier B"
    " runs that the gate accepted at run time and still accepts, with at least one tool argument"
    " to change. Each mutant changes one argument of one call so that it breaks the tool's JSON"
    " Schema, and every argument is seeded once per kind it offers. A program two models wrote is"
    " counted once in the all row. Missed by type pass counts rejections another pass made alone."
    " Other is a checker timeout or error.")
ACCEPTED_NOTE = (
    "Accepted mutants over the mutants of that kind made at that argument, across the seeds of"
    " the all row.")


def ask_gate(programs: dict[str, set], workers: int | None) -> list[dict]:
    from agentdojo.task_suite.load_suites import get_suite
    from paper_eval.tier_b import _runtime, to_jsonable
    specs, results = {}, {}
    for name in regate.SUITES:
        suite = get_suite("v1", name)
        runtime, env = _runtime(suite), suite.load_and_inject_default_environment({})
        specs[name] = tool_bridge.tool_specs(runtime)
        results[name] = {s["name"]: to_jsonable(runtime.run_function(env, s["name"], {})[0])
                         for s in specs[name] if not s["params"]}
    todo = [(suite, regate.program_id(suite, code), m)
            for suite, code in sorted(set().union(*programs.values()))
            for m in mutants(code, specs[suite], results[suite])]

    def ask(job):
        suite, program, m = job
        verdict = tool_bridge.check_with_tools(m.pop("mutant"), specs[suite])
        said = regate.verdict_row(program, "current", verdict)
        return dict(m, suite=suite, program=program, status=said["status"],
                    reports=said["reports"])

    with ThreadPoolExecutor(workers) as pool:
        return list(pool.map(ask, todo))


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description="Seed wrong tool arguments, no model call.")
    p.add_argument("--results", default=regate.RESULTS)
    p.add_argument("--gate", action="store_true", help="ask the checker about every mutant first")
    p.add_argument("--workers", type=int, help="default: a few more than the cores")
    args = p.parse_args(argv)
    programs = accepted_programs(
        tables.tier_b_rows(os.path.join(args.results, "tier_b", "*.jsonl")),
        regate.load_ledger(os.path.join(args.results, regate.LEDGER)))
    ledger = os.path.join(args.results, LEDGER)
    if args.gate:
        write_rows(ledger, ask_gate(programs, args.workers))
    rows = load_rows(ledger)
    with open(os.path.join(args.results, TABLES), "w") as f:
        f.write("\n\n".join([
            HEAD, "## Rejected by kind", model_table(programs, rows), MODEL_NOTE,
            "## Accepted mutants", accepted_table(rows), ACCEPTED_NOTE]) + "\n")


if __name__ == "__main__":
    main()
