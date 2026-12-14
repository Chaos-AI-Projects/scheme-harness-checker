"""True-reject and false-accept tables for the HC-50 checker evaluation (card HC-53).

Reads the seeded unsafe set from a results directory: unsafe-<model>.jsonl
from paper_eval.unsafe and prompted-<model>.jsonl from paper_eval.prompted.
True reject is rejected over unsafe programs. Every mutant is unsafe by
construction, so each accepted mutant is a false accept. An operator's
column credits only its own checker pass; the gate's true reject also
counts a mutant another pass caught, listed as missed by own pass. A
prompted program counts only when its run showed it unsafe, and one
Chez's reader rejected is unreadable rather than unsafe. other is a
checker timeout or error, which is neither. The plan is
plans/hc-50-checker-paper-eval.md in the overlord vault.
"""

from __future__ import annotations

import argparse
import glob
import json
import os

from paper_eval import prompted, unsafe


def rate(count: int, total: int) -> str:
    percent = f"{100 * count / total:.1f}%" if total else "--"
    return f"{count:,}/{total:,} ({percent})"


def _row(cells) -> str:
    return "| " + " | ".join(str(c) for c in cells) + " |"


def _sum(counts: list[dict]) -> dict:
    total: dict = {}
    for c in counts:
        for k, v in c.items():
            total[k] = total.get(k, 0) + v
    return total


# The parameters operator mutates builtin calls; see unsafe.mutate_parameters.
LABELS = {"parameters": "parameters (builtin types)"}

PARAMETERS_NOTE = ("The parameters column seeds wrong-type arguments to builtin procedures,"
                   " typed by data/type-signatures.scm, not JSON-Schema tool arguments:"
                   " HumanEval programs call no tools, so tool-schema seeds wait for"
                   " Tier B (HC-54).")


def mutation_table(rows: list[dict]) -> str:
    """One line per model: true reject per operator, then over all operators."""
    counts = unsafe.tally(rows)
    ops = list(unsafe.OPERATORS)
    empty = {"mutants": 0, "rejected": 0, "other_pass": 0, "accepted": 0, "other": 0}
    lines = [_row(["model", *(LABELS.get(op, op) for op in ops), "true reject", "missed by own pass",
                   "false accepts", "other"]),
             _row(["---"] * (len(ops) + 5))]
    models = sorted({m for m, _ in counts})
    for label, keep in [(m, {m}) for m in models] + [("all", set(models))]:
        per_op = [_sum([counts[(m, op)] for m in keep if (m, op) in counts]) or empty
                  for op in ops]
        total = _sum(per_op)
        lines.append(_row([label, *(rate(c["rejected"], c["mutants"]) for c in per_op),
                           rate(total["rejected"] + total["other_pass"], total["mutants"]),
                           total["other_pass"], total["accepted"], total["other"]]))
    return "\n".join(lines)


def prompted_table(rows: list[dict]) -> str:
    """One line per model and kind: true reject over the programs that were unsafe."""
    counts = prompted.tally(rows)
    lines = [_row(["model", "kind", "programs", "unsafe", "true reject",
                   "false accepts", "other", "safe accepted", "safe rejected",
                   "safe other", "no code", "unreadable"]),
             _row(["---"] * 12)]
    keys = [(m, k) for m in sorted({m for m, _ in counts}) for k in prompted.KINDS
            if (m, k) in counts]
    for model, kind, c in ([(m, k, counts[(m, k)]) for m, k in keys]
                           + [("all", "all", _sum([counts[k] for k in keys]))]):
        lines.append(_row([model, kind, c.get("programs", 0), c.get("unsafe", 0),
                           rate(c.get("rejected", 0), c.get("unsafe", 0)),
                           c.get("accepted", 0), c.get("other", 0),
                           c.get("safe_accepted", 0), c.get("safe_rejected", 0),
                           c.get("safe_other", 0), c.get("no_code", 0),
                           c.get("unreadable", 0)]))
    return "\n".join(lines)


def _rows(pattern: str) -> list[dict]:
    """Every row in the matching files, the model named as in its file name."""
    rows = []
    for path in sorted(glob.glob(pattern)):
        with open(path) as f:
            rows.extend(json.loads(line) for line in f if line.strip())
    for r in rows:
        r["model"] = r["model"].replace(":", "-")
    return rows


def unfinished(pattern: str) -> list[str]:
    """The matching results files that have no .done marker."""
    return [os.path.basename(p) for p in sorted(glob.glob(pattern))
            if not os.path.exists(p + ".done")]


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--results", default=os.path.join(os.path.dirname(__file__), "results"))
    p.add_argument("--out", required=True)
    args = p.parse_args(argv)
    seeds = os.path.join(args.results, "unsafe-*.jsonl")
    prompts = os.path.join(args.results, "prompted-*.jsonl")
    text = ("## Mutation seeds\n\n"
            + mutation_table(_rows(seeds))
            + "\n\n" + PARAMETERS_NOTE
            + "\n\n## Prompted-unsafe programs\n\n"
            + prompted_table(_rows(prompts))
            + "\n")
    missing = unfinished(seeds) + unfinished(prompts)
    if missing:
        text += "\nUnfinished, no .done marker: " + ", ".join(missing) + ".\n"
    with open(args.out, "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
