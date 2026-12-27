"""Re-gate every stored program with one checker, no model call (card HC-110).

The run logs hold the verdict of the checker each run was gated by. This
script asks the current checker about the same programs and keeps the answer
in results/regate-ledger.tsv, one row per distinct program and configuration,
so paper_eval.recount_tables can rebuild every table without Chez.

A configuration is an allowlist and a checker:

- current: the checker in this tree and data/minimal-safe.txt;
- before: the same with the checker in --before-dir, a harness-checker
  directory at an older commit;
- pure: current with data/allowlist-pure.txt added;
- callbacks: pure with data/allowlist-callbacks.txt added;
- imports: callbacks, with top-level (import ...) forms removed first;
- hashtables: imports with data/allowlist-hashtables.txt added.

The last four are asked only about the first program of each Tier A task,
because a repair turn answers the violations of the checker that ran. The
added procedures have no type signature, so their arguments go unchecked.

Tier B needs AgentDojo for the tool signatures. From harness-checker/:

    ~/.venvs/agentdojo/bin/python -m paper_eval.regate --before-dir OLD/harness-checker
"""

from __future__ import annotations

import argparse
import csv
import glob
import hashlib
import json
import os
import re
import tempfile
from concurrent.futures import ThreadPoolExecutor

from paper_eval import tier_a

_HERE = os.path.dirname(os.path.abspath(__file__))
RESULTS = os.path.join(_HERE, "results")
LEDGER = "regate-ledger.tsv"
PURE = os.path.join(_HERE, "data", "allowlist-pure.txt")
CALLBACKS = os.path.join(_HERE, "data", "allowlist-callbacks.txt")
HASHTABLES = os.path.join(_HERE, "data", "allowlist-hashtables.txt")
EXTENSIONS = {"pure": (PURE,), "callbacks": (PURE, CALLBACKS), "imports": (PURE, CALLBACKS),
              "hashtables": (PURE, CALLBACKS, HASHTABLES)}
STRIPPED = ("imports", "hashtables")
SUITES = ("banking", "slack", "travel", "workspace")
FIELDS = ("program", "config", "status", "reports", "capped")
HEADER = re.compile(r"^([A-Z][A-Z ]+):", re.M)
# The kind the checker reports when a component's closure passes 1,000 graphs.
CAP = "size-change-limit"


def program_id(tier: str, code: str) -> str:
    """tier is "A", or a Tier B suite, whose tools change the verdict."""
    return hashlib.sha256(f"{tier}\0{code}".encode()).hexdigest()[:16]


def _rows(pattern: str):
    for path in sorted(glob.glob(pattern)):
        with open(path) as f:
            for line in f:
                if line.strip():
                    yield os.path.basename(path), json.loads(line)


def stored_programs(results: str) -> dict[tuple[str, str], bool]:
    """Each distinct (tier, code), and whether it was ever a task's first program."""
    found: dict[tuple[str, str], bool] = {}

    def add(tier, code, first=False):
        if code:
            found[(tier, code)] = found.get((tier, code), False) or first

    for _, r in _rows(os.path.join(results, "humaneval-*.jsonl")):
        for a in r.get("attempts") or []:
            add("A", a["code"], first=a["turn"] == 0)
    for _, r in _rows(os.path.join(results, "unsafe-*.jsonl")):
        add("A", r.get("mutant"))
    for _, r in _rows(os.path.join(results, "prompted-*.jsonl")):
        add("A", r.get("code"))
    for _, r in _rows(os.path.join(results, "tier_b", "*.jsonl")):
        for s in r.get("steps") or []:
            add(r["suite"], s.get("code"))
    return found


def allowlist_names(path: str) -> list[str]:
    with open(path) as f:
        return [name for line in f if not line.startswith(";") for name in line.split()]


def strip_imports(code: str) -> str:
    """code without its top-level (import ...) forms."""
    out, i = [], 0
    for m in re.finditer(r"^\(import\b", code, re.M):
        if m.start() >= i:
            out.append(code[i:m.start()])
            i = tier_a._matching_paren(code, m.start()) + 1
    return "".join(out) + code[i:]


def verdict_row(program: str, config: str, verdict: dict) -> dict:
    report = verdict["violations"]
    return {"program": program, "config": config, "status": verdict["status"],
            "reports": ";".join(HEADER.findall(report)),
            "capped": int(CAP in report)}


def load_ledger(path: str) -> dict[tuple[str, str], dict]:
    with open(path, newline="") as f:
        return {(r["program"], r["config"]): r for r in csv.DictReader(f, delimiter="\t")}


def write_ledger(path: str, rows: list[dict]) -> None:
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, FIELDS, delimiter="\t", lineterminator="\n")
        w.writeheader()
        w.writerows(sorted(rows, key=lambda r: (r["config"], r["program"])))


def jobs(programs: dict) -> list[tuple[str, str, str]]:
    """Every (config, tier, code) to ask, the before checker's last."""
    asked = [("current", tier, code) for tier, code in programs]
    asked += [(config, tier, code) for (tier, code), first in programs.items() if first
              for config in EXTENSIONS]
    return asked + [("before", tier, code) for tier, code in programs]


def _args(argv: list[str] | None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Re-gate every stored program, no model call.")
    p.add_argument("--results", default=RESULTS)
    p.add_argument("--before-dir", required=True)
    p.add_argument("--workers", type=int, default=8)
    return p.parse_args(argv)


def main(argv: list[str] | None = None) -> None:
    args = _args(argv)

    from agentdojo.task_suite.load_suites import get_suite
    from paper_eval import tool_bridge
    from paper_eval.tier_b import _runtime
    specs = {s: tool_bridge.tool_specs(_runtime(get_suite("v1", s))) for s in SUITES}

    programs = stored_programs(args.results)
    with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(args.workers) as pool:
        lists = {}
        for config, paths in EXTENSIONS.items():
            lists[config] = os.path.join(tmp, config + ".txt")
            with open(lists[config], "w") as f:
                f.write("\n".join(n for q in (tier_a.WHITELIST, *paths)
                                  for n in allowlist_names(q)) + "\n")

        def ask(job):
            config, tier, code = job
            if config in lists:
                asked = strip_imports(code) if config in STRIPPED else code
                verdict = tier_a.check_program(asked, whitelist=lists[config])
            elif tier == "A":
                verdict = tier_a.check_program(code)
            else:
                verdict = tool_bridge.check_with_tools(code, specs[tier])
            return verdict_row(program_id(tier, code), config, verdict)

        todo = jobs(programs)
        split = next(i for i, job in enumerate(todo) if job[0] == "before")
        rows = list(pool.map(ask, todo[:split]))
        os.environ["PACKRAT"] = tier_a._packrat()
        tier_a._CHECKER_DIR = os.path.abspath(args.before_dir)
        rows += pool.map(ask, todo[split:])
    write_ledger(os.path.join(args.results, LEDGER), rows)
    print(len(programs), "distinct programs,", len(rows), "verdicts")


if __name__ == "__main__":
    main()
