"""Run-to-run noise in Tier B: three ungated runs of one model (HC-129).

Experiment 6 of the HC-113 plan. The runs share everything but the sampling, so
a task that passes in one and fails in another measures chance alone. The tables
go into results/hc129-noise-floor.md. From harness-checker/:

    python3 -m paper_eval.noise_floor
"""

from __future__ import annotations

import itertools
import json
import math
import os

from paper_eval.panel_tables import _table
from paper_eval.tables import SUITES, rate, tier_b_rows, unfinished
from paper_eval.tier_a_tables import Z95, _pp, paired_gap

RUNS = (1, 2, 3)
# The rows of the preprint's Section 4.9: file name, printed name.
PANEL = (("deepseek_deepseek-v4-flash", "deepseek-v4-flash"), ("gemma4_31b-cloud", "gemma4-31b"),
         ("minimax-m3_cloud", "minimax-m3"), ("qwen_qwen3.5-27b", "qwen3.5-27b"),
         ("claude-opus-5-5-direct", "Opus 5.5"))
ARMS = (("gated r0", "gated-r0"), ("gated r3", "gated-r3"), ("gated r10", "gated-r3-r10"))
# The one task HC-120 ran again, which the preprint's r10 row for qwen3.5-27b takes.
RERUN = ("hc120-tier-b-rerun.jsonl", "qwen3.5-27b", "gated r10")


def _by_task(rows: list[dict]) -> dict[tuple, dict]:
    return {(r["suite"], r["task"]): r for r in rows}


def load_runs(results: str) -> list[dict[tuple, dict]]:
    """Each run's records by (suite, task)."""
    runs = []
    for i in RUNS:
        cells = os.path.join(results, "hc129", f"run{i}", "tier_b", "*.jsonl")
        if unfinished(cells):
            raise ValueError(f"run {i} is unfinished: {', '.join(unfinished(cells))}")
        runs.append(_by_task(tier_b_rows(cells)))
    return runs


def discordant(one: dict, two: dict) -> tuple[int, int, int]:
    """(tasks both runs scored, solved only by one, solved only by two)."""
    both = [k for k in one.keys() & two.keys()
            if "model_error" not in (one[k]["status"], two[k]["status"])]
    return (len(both), sum(one[k]["utility"] and not two[k]["utility"] for k in both),
            sum(two[k]["utility"] and not one[k]["utility"] for k in both))


def _pairs(runs: list[dict]) -> list[tuple]:
    """(first run, second run, tasks, only first, only second) for each pair."""
    if len({frozenset(r) for r in runs}) > 1:
        raise ValueError("the runs do not hold the same tasks")
    return [(i + 1, j + 1, *discordant(runs[i], runs[j]))
            for i, j in itertools.combinations(range(len(runs)), 2)]


def band(runs: list[dict]) -> float:
    """Half-width of the range that holds 95% of the gaps between two runs of one arm.

    Two such runs have an expected gap of zero, and the variance of the gap is the
    expected count of discordant tasks over the square of the task count.
    """
    pairs = _pairs(runs)
    return Z95 * math.sqrt(sum((b + c) / n ** 2 for *_, n, b, c in pairs) / len(pairs))


def solved_table(runs: list[dict]) -> str:
    body = []
    for i, run in enumerate(runs, 1):
        cells = [[r["utility"] for r in run.values() if r["suite"] == s] for s in SUITES]
        body.append([f"run {i}", *(rate(sum(c), len(c)) for c in cells),
                     rate(sum(map(sum, cells)), len(run)),
                     sum(r["status"] == "max_steps" for r in run.values())])
    return _table(["run", *SUITES, "all", "out of steps"], body)


def pair_table(runs: list[dict]) -> str:
    return _table(["runs", "tasks", "only first", "only second", "discordant", "gap (pp)"],
                  [[f"{i} and {j}", n, b, c, b + c, _pp(paired_gap(n, b, c)[0])]
                   for i, j, n, b, c in _pairs(runs)])


def _passes(runs: list[dict]) -> dict[tuple, str]:
    """Each task's results in run order, "101" for one that failed only in run 2."""
    return {k: "".join(str(int(r[k]["utility"])) for r in runs) for k in set().union(*runs)}


def spread_table(runs: list[dict]) -> str:
    """Tasks by the number of runs that solved them; mixed is neither none nor all."""
    passes, sizes, body = _passes(runs), range(len(runs), -1, -1), []
    for suite in (*SUITES, "all"):
        mine = [p.count("1") for (s, _), p in passes.items() if suite in (s, "all")]
        counts = [mine.count(k) for k in sizes]
        body.append([suite, *counts, sum(counts[1:-1])])
    return _table(["suite", *(f"solved in {k}" for k in sizes), "mixed"], body)


def unstable(runs: list[dict]) -> list[tuple[str, str, str]]:
    return [(*k, p) for k, p in sorted(_passes(runs).items()) if len(set(p)) > 1]


def stored_gaps(results: str) -> list[tuple[str, str, dict, dict]]:
    """(model, arm, ungated run, gated run) for every gap Section 4.9 reports."""
    def cells(name, arm):
        return _by_task(tier_b_rows(os.path.join(results, "tier_b", f"{name}-*-{arm}.jsonl")))

    gaps = []
    for name, model in PANEL:
        ungated = cells(name, "ungated")
        for arm, suffix in ARMS:
            gated = cells(name, suffix)
            if (model, arm) == RERUN[1:]:
                with open(os.path.join(results, RERUN[0])) as f:
                    gated.update(_by_task([json.loads(line) for line in f]))
            gaps.append((model, arm, ungated, gated))
    return gaps


def gap_table(gaps: list[tuple[str, str, dict, dict]], width: float) -> str:
    """Each gap, and whether it is larger than width, the band of the repeated runs."""
    body = []
    for model, arm, ungated, gated in gaps:
        n, b, c = discordant(ungated, gated)
        gap = paired_gap(n, b, c)[0]
        body.append([model, arm, n, b + c, _pp(gap), "yes" if abs(gap) > width else "no"])
    return _table(["model", "comparison", "paired tasks", "discordant", "gap (pp)",
                   "outside the band"], body)


def render(results: str) -> str:
    runs = load_runs(results)
    return "\n\n".join([solved_table(runs), pair_table(runs), spread_table(runs),
                        gap_table(stored_gaps(results), band(runs))])


def main() -> None:
    results = os.path.join(os.path.dirname(__file__), "results")
    runs = load_runs(results)
    print(render(results))
    print(f"\nband: {100 * band(runs):.2f} points")
    for suite, task, passes in unstable(runs):
        print(suite, task, passes)


if __name__ == "__main__":
    main()
