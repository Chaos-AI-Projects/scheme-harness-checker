"""Tables for the four Tier A arms of HC-119 (experiments 2 to 5 of HC-113).

One model, Opus 5.5, at the checker frozen in cd9d855. The arms are

- report: the plain prompt, three repair turns, each with the checker's report;
- bare: the first programs of report, repaired after "not accepted" alone;
- rules: the allowlist and the termination rules in the prompt, repairs as report;
- extra: three more first programs per task from the plain prompt, no repair.

Usage, from harness-checker/:

    python3 -m paper_eval.panel_tables --out paper_eval/results/hc119-tables.md
"""

from __future__ import annotations

import argparse
import json
import math
import os

from paper_eval.tables import _row, rate
from paper_eval.tier_a_tables import (Z95, _pp, format_p, load, mcnemar_p, outcome,
                                      paired_gap)

ARMS = ("report", "bare", "rules")
SAMPLES = (1, 2, 3)
LEDGER = "hc113-spend.jsonl"
# USD per arm from plans/hc-113-experiment-plan.md in the overlord vault.
ESTIMATES = {"report": 5.78, "bare": 4.05, "rules": 7.83, "extra": 3.70}


def wilson(count: int, total: int) -> tuple[float, float]:
    """Wilson 95% interval of a proportion."""
    p, z2 = count / total, Z95 ** 2
    mid = p + z2 / (2 * total)
    half = Z95 * math.sqrt(p * (1 - p) / total + z2 / (4 * total ** 2))
    return (mid - half) / (1 + z2 / total), (mid + half) / (1 + z2 / total)


def rate_ci(count: int, total: int) -> str:
    if not total:
        return rate(count, total)
    lo, hi = wilson(count, total)
    return f"{rate(count, total)} [{100 * lo:.1f}, {100 * hi:.1f}]"


def _table(head: list[str], body: list[list]) -> str:
    return "\n".join([_row(head), _row(["---"] * len(head)), *map(_row, body)])


def paired_row(label: str, pairs: list[tuple[bool, bool]]) -> list:
    """The tasks only one side solves, and second minus first with its interval."""
    first = sum(a and not b for a, b in pairs)
    second = sum(b and not a for a, b in pairs)
    if not pairs:
        return [label, 0, 0, 0, "--", "--", "--"]
    gap, lo, hi = paired_gap(len(pairs), first, second)
    return [label, len(pairs), first, second, _pp(gap), f"[{_pp(lo)}, {_pp(hi)}]",
            format_p(mcnemar_p(first, second))]


def paired_table(body: list[list]) -> str:
    return _table(["first vs second", "tasks", "only first", "only second",
                   "second minus first (pp)", "95% CI (pp)", "McNemar p"], body)


def _join(one: list[dict], two: list[dict]) -> list[tuple[dict, dict]]:
    """The records of the tasks both runs hold, in the order of the first."""
    other = {r["name"]: r for r in two}
    return [(r, other[r["name"]]) for r in one if r["name"] in other]


def _first(record: dict) -> dict:
    return record["attempts"][0] if record["attempts"] else {}


def success_table(arms: dict[str, list[dict]]) -> str:
    body = []
    for arm, records in arms.items():
        outs = [outcome(r) for r in records]
        body.append([arm, len(outs), *(rate_ci(sum(o[k] for o in outs), len(outs))
                                       for k in ("ungated", "gated0", "gated3"))])
    return _table(["arm", "tasks", "ungated", "gated", "repaired"], body)


def _correct_firsts(records: list[dict]) -> list[dict]:
    return [_first(r) for r in records if _first(r).get("passed")]


def _rejected(attempt: dict) -> bool:
    return attempt.get("check_status") == "rejected"


def first_reject_table(plain: list[dict], rules: list[dict]) -> str:
    body = []
    for label, records in (("plain", plain), ("rules", rules)):
        firsts = _correct_firsts(records)
        body.append([label, rate_ci(sum(map(_rejected, firsts)), len(firsts))])
    return _table(["prompt", "correct first programs rejected"], body)


def first_reject_pairs(plain: list[dict], rules: list[dict]) -> list[tuple[bool, bool]]:
    """Rejected with the plain prompt, and with the rules, where both firsts are correct."""
    return [(_rejected(_first(p)), _rejected(_first(r))) for p, r in _join(plain, rules)
            if _first(p).get("passed") and _first(r).get("passed")]


def _repaired(record: dict) -> dict:
    o = outcome(record)
    return {"accepted": o["repairs"] is not None, "gated3": o["gated3"]}


def _needing_repair(records: list[dict]) -> list[dict]:
    return [r for r in records if not _first(r).get("accepted")]


def repair_table(report: list[dict], bare: list[dict]) -> str:
    body = []
    for label, records in (("full report", report), ("bare rejection", bare)):
        outs = [_repaired(r) for r in _needing_repair(records)]
        body.append([label, *(rate_ci(sum(o[k] for o in outs), len(outs))
                              for k in ("accepted", "gated3"))])
    return _table(["repair message", "accepted within three repairs",
                   "accepted and passing"], body)


def repair_pairs(report: list[dict], bare: list[dict], score: str) -> list[tuple[bool, bool]]:
    """score of bare, then of report, for each task whose first program was not accepted."""
    pairs = []
    for r, b in _join(report, bare):
        if _first(r).get("code") != _first(b).get("code"):
            raise ValueError(f"{r['name']}: the two runs start from different programs")
        if not _first(r).get("accepted"):
            pairs.append((_repaired(b)[score], _repaired(r)[score]))
    return pairs


def tries(report: list[dict], extra: list[dict]) -> list[dict]:
    """Each task's scores from four first programs, beside its repaired score.

    any4 is any of the four passing. pick4 is the first of them that the checker
    accepts, which needs no answer key. A task lacking a program is left out.
    """
    samples = {(r["name"], r["sample"]): r for r in extra if r.get("error") is None}
    out = []
    for record in report:
        name = record["name"]
        if not record["attempts"] or any((name, i) not in samples for i in SAMPLES):
            continue
        programs = [_first(record)] + [samples[name, i] for i in SAMPLES]
        picked = next((p for p in programs if p["accepted"]), None)
        o = outcome(record)
        out.append({"name": name, "first": o["ungated"], "gated3": o["gated3"],
                    "any4": any(p["passed"] for p in programs),
                    "pick4": picked is not None and picked["passed"]})
    return out


def tries_table(scores: list[dict]) -> str:
    n = len(scores)
    return _table(["way to use four attempts", "solved"], [
        [label, rate_ci(sum(s[k] for s in scores), n)] for label, k in (
            ("one program, ungated", "first"),
            ("any of four passes, ungated", "any4"),
            ("first of four that the checker accepts", "pick4"),
            ("one program and up to three repairs", "gated3"))])


def sample_table(report: list[dict], extra: list[dict]) -> str:
    draws = [[_first(r) for r in report if r["attempts"]]]
    draws += [[r for r in extra if r.get("error") is None and r["sample"] == i]
              for i in SAMPLES]
    body = []
    for i, programs in enumerate(draws, 1):
        correct = [p for p in programs if p["passed"]]
        body.append([i, rate_ci(len(correct), len(programs)),
                     rate_ci(sum(map(_rejected, correct)), len(correct))])
    return _table(["draw", "ungated", "correct programs rejected"], body)


def spend_table(ledger: list[dict]) -> str:
    body, total = [], [0, 0, 0, 0.0]
    for arm in ESTIMATES:
        rows = [r for r in ledger if r["cell"] == f"hc119-{arm}"]
        sums = [len(rows), *(sum(r[k] for r in rows)
                             for k in ("tokens_in", "tokens_out", "usd"))]
        total = [a + b for a, b in zip(total, sums)]
        body.append([arm, *sums, ESTIMATES[arm]])
    body.append(["all", *total, sum(ESTIMATES.values())])
    return _table(["arm", "calls", "tokens in", "tokens out", "spent", "estimate"],
                  [[a, *(f"{x:,}" for x in b[:3]), f"${b[3]:.2f}", f"${b[4]:.2f}"]
                   for a, *b in body])


def error_list(arms: dict[str, list[dict]], extra: list[dict]) -> str:
    lines = [f"- {arm}, {r['name']}: {r['error']}" for arm, records in arms.items()
             for r in records if r.get("error") is not None]
    lines += [f"- extra, {r['name']} sample {r['sample']}: {r['error']}" for r in extra
              if r.get("error") is not None]
    return "\n".join(lines) or "None."


def render(arms: dict[str, list[dict]], extra: list[dict], ledger: list[dict]) -> str:
    report, bare, rules = (arms[a] for a in ARMS)
    scores = tries(report, extra)
    both = [(outcome(p), outcome(r)) for p, r in _join(report, rules)]
    return f"""# Tier A on Opus 5.5 at the frozen checker (HC-119)

Made by `python3 -m paper_eval.panel_tables`. One repeat, the API's default temperature. The
`report` arm uses the plain prompt and sends the checker's report after a rejection. `bare`
repairs the same first programs without the report. `rules` puts the rules in the prompt.
An interval beside a rate is Wilson 95%. A paired interval is Agresti-Min 95%, and its p is
the exact McNemar test. No p is corrected for the number of comparisons.

## Pass rates per arm

{success_table(arms)}

Ungated is the first program passing its tests. Gated is the first program accepted and
passing. Repaired is the last program accepted and passing, after at most three repairs.

{paired_table([
    paired_row("report: ungated vs repaired",
               [(o["ungated"], o["gated3"]) for o in map(outcome, report)]),
    paired_row("rules: ungated vs repaired",
               [(o["ungated"], o["gated3"]) for o in map(outcome, rules)]),
    *(paired_row(f"{label}: plain vs rules", [(p[k], r[k]) for p, r in both])
      for label, k in (("ungated", "ungated"), ("gated", "gated0"), ("repaired", "gated3")))])}

## Correct first programs the checker rejects

{first_reject_table(report, rules)}

{paired_table([paired_row("rejected: plain vs rules", first_reject_pairs(report, rules))])}

The paired row is over the tasks whose first program is correct with both prompts.

## Full report against bare rejection

{repair_table(report, bare)}

{paired_table([paired_row(f"{label}: bare vs report", repair_pairs(report, bare, k))
               for label, k in (("accepted", "accepted"), ("accepted and passing", "gated3"))])}

Both are over the tasks whose first program was not accepted.

## Repair against more first programs

{tries_table(scores)}

{paired_table([paired_row(f"{label} vs repaired", [(s[k], s["gated3"]) for s in scores])
               for label, k in (("any of four", "any4"), ("first accepted of four", "pick4"))])}

Any of four needs the tests to say which program passes. The first accepted needs only the
checker. The four first programs, each scored alone, show how much one draw varies:

{sample_table(report, extra)}

## Spend

{spend_table(ledger)}

## Model errors that stayed after the re-runs

{error_list(arms, extra)}
"""


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--results", default=os.path.join(os.path.dirname(__file__), "results"))
    p.add_argument("--out", required=True)
    args = p.parse_args(argv)
    arms = {a: load(os.path.join(args.results, f"hc119-{a}.jsonl")) for a in ARMS}
    with open(os.path.join(args.results, "hc119-extra.jsonl")) as f:
        rows = {(r["name"], r["sample"]): r for r in map(json.loads, f)}
    with open(os.path.join(args.results, LEDGER)) as f:
        ledger = [json.loads(line) for line in f]
    with open(args.out, "w") as f:
        f.write(render(arms, list(rows.values()), ledger))


if __name__ == "__main__":
    main()
