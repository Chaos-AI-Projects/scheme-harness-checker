"""Labelled sample of Tier A false rejects for the HC-50 paper (card HC-88).

The pool is every task's turn-0 program that passed its tests and was
rejected, the set behind Section 4.3's turn-0 false-reject rate. `draw`
takes a seeded random sample of it to a JSONL file. A labeller marks each
program in a TSV with one of three labels:

- true: some input in the task's domain makes the program loop, or the
  program calls a procedure with an effect outside itself (I/O, files,
  system, eval), so the rejection was correct;
- crash: neither, but some input in the domain raises a runtime error that
  a type or constraint violation reports on the faulting call;
- incomplete: none of these, so the rejection is the checker's
  incompleteness. A pure procedure missing from the allowlist is incomplete.

`tally` turns the labels into the Section 4.3 table. The plan is
plans/hc-50-checker-paper-eval.md in the overlord vault.
"""

from __future__ import annotations

import argparse
import csv
import glob
import json
import math
import os
import random

from paper_eval.tables import _row
from paper_eval.tier_a_tables import Z95, kinds, load

LABELS = ("true", "crash", "incomplete")


def pool(models: dict[str, list[dict]]) -> list[dict]:
    """Turn-0 false rejects, ordered by model then task file order."""
    items = []
    for model in sorted(models):
        for record in models[model]:
            first = (record.get("attempts") or [{}])[0]
            if (first.get("turn") == 0 and first.get("passed")
                    and first.get("check_status") == "rejected"):
                items.append({"model": model, "task": record["name"],
                              "kinds": kinds(first.get("violations")),
                              "violations": first.get("violations"),
                              "code": first.get("code")})
    return items


def draw(items: list[dict], n: int, seed: int) -> list[dict]:
    """n items without replacement, numbered from 1 in draw order."""
    picked = random.Random(seed).sample(items, n)
    return [dict(item, id=i, seed=seed) for i, item in enumerate(picked, 1)]


def counts(rows: list[dict]) -> dict[str, int]:
    out = {label: 0 for label in LABELS}
    for row in rows:
        if row["label"] not in out:
            raise ValueError(f"sample {row['id']}: unknown label {row['label']!r}")
        out[row["label"]] += 1
    return out


def wilson(k: int, n: int) -> tuple[float, float]:
    """Wilson score 95% interval for k successes in n."""
    p, z2 = k / n, Z95 ** 2
    centre = (p + z2 / (2 * n)) / (1 + z2 / n)
    half = Z95 * math.sqrt(p * (1 - p) / n + z2 / (4 * n * n)) / (1 + z2 / n)
    return centre - half, centre + half


def tally_table(rows: list[dict]) -> str:
    buckets: dict[str, list[dict]] = {}
    # The labels file keeps the pass name its labeller was shown.
    for row in rows:
        buckets.setdefault(row["kinds"].replace("whitelist", "allowlist"), []).append(row)
    lines = [_row(["violation kinds", "sampled", *LABELS]), _row(["---"] * 5)]
    for bucket in sorted(buckets, key=lambda k: (-len(buckets[k]), k)):
        lines.append(_row([bucket, len(buckets[bucket]), *counts(buckets[bucket]).values()]))
    lines.append(_row(["all", len(rows), *counts(rows).values()]))
    return "\n".join(lines)


def _interval_line(rows: list[dict]) -> str:
    c, n = counts(rows), len(rows)
    lo, hi = wilson(c["incomplete"], n)
    return (f"Incomplete: {c['incomplete']}/{n} ({100 * c['incomplete'] / n:.0f}%),"
            f" Wilson 95% interval [{100 * lo:.1f}%, {100 * hi:.1f}%].")


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("draw")
    d.add_argument("--results", default=os.path.join(os.path.dirname(__file__), "results"))
    d.add_argument("--n", type=int, default=50)
    d.add_argument("--seed", type=int, required=True)
    d.add_argument("--out", required=True)
    t = sub.add_parser("tally")
    t.add_argument("--labels", required=True)
    t.add_argument("--out", required=True)
    args = p.parse_args(argv)
    if args.cmd == "draw":
        pattern = os.path.join(args.results, "humaneval-*.jsonl")
        models = {os.path.basename(path)[len("humaneval-"):-len(".jsonl")]: load(path)
                  for path in sorted(glob.glob(pattern))}
        items = pool(models)
        with open(args.out, "w") as f:
            f.writelines(json.dumps(dict(row, pool=len(items))) + "\n"
                         for row in draw(items, args.n, args.seed))
    else:
        with open(args.labels, newline="") as f:
            rows = list(csv.DictReader(f, delimiter="\t"))
        with open(args.out, "w") as f:
            f.write(f"{tally_table(rows)}\n\n{_interval_line(rows)}\n")


if __name__ == "__main__":
    main()
