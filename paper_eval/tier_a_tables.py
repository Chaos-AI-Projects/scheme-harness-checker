"""Tier A scoring tables for the HC-50 checker evaluation (card HC-75).

Reads humaneval-<model>.jsonl from paper_eval.tier_a, keeping the last row
per task. Every attempt ran whether or not the gate accepted it, so one
results file yields all three scores. Ungated pass@1 is turn 0 passing its
tests. Gated@0 is turn 0 accepted and passing. Gated@3 is the final attempt
accepted and passing, since a run stops at the first accept. A model error
fails the task. The ungated-to-gated gap is paired per task, so it gets an
exact McNemar test and an Agresti-Min 95% interval. A false reject is a
program the gate rejected that passed its tests, counted over every
attempt. A checker error or timeout is not a rejection. The checker verdicts
table counts them over every check, because a program Chez cannot read never
passes its tests (HC-135). The plan is plans/hc-50-checker-paper-eval.md in the overlord vault.
"""

from __future__ import annotations

import argparse
import csv
import glob
import json
import math
import os
import re

from paper_eval.tables import _row, pooled_note, rate, superseded, unfinished

KINDS = {"WHITELIST VIOLATIONS": "allowlist", "TERMINATION VIOLATIONS": "termination",
         "TYPE ERRORS": "type", "CONSTRAINT ERRORS": "constraint"}
REGATE = "regate-final.tsv"
# How a report starts when Chez could not read the program: before and after HC-91.
UNREADABLE = ("Exception in read:", "READER ERROR:")
HEADER = re.compile(r"^([A-Z][A-Z ]+):", re.M)
Z95 = 1.96
CURVE = (3, 5, 10)
# The preprint's five runs of its Section 4.2 tables, and of its ten-repair table. The
# qwen3.5-27b run stands in for qwen3.5 only in the second, so an all row over every
# loaded run counts six models where the preprint counts five.
PANEL = ("claude-opus-5-5-direct", "gemma4-31b-cloud", "minimax-m3-cloud",
         "nemotron-3-ultra-cloud", "qwen3.5-latest")
PANEL_R10 = PANEL[:-1] + ("qwen-qwen3.5-27b",)
RESUMED = re.compile(r"-r\d+$")  # humaneval-<model>-r10.jsonl, resumed by HC-97


def load(path: str) -> list[dict]:
    """The last row per task, in order of each task's first row."""
    rows: dict[str, dict] = {}
    with open(path) as f:
        for line in f:
            if line.strip():
                r = json.loads(line)
                rows[r["name"]] = r
    return list(rows.values())


def outcome(record: dict) -> dict:
    attempts = record.get("attempts") or []
    first = attempts[0] if attempts else {}
    last = attempts[-1] if attempts else {}
    accepted = bool(last.get("accepted"))
    return {"ungated": bool(first.get("passed")),
            "gated0": bool(first.get("accepted") and first.get("passed")),
            "gated3": accepted and bool(last.get("passed")),
            "repairs": len(attempts) - 1 if accepted else None,
            "repairs_spent": max(len(attempts) - 1, 0),
            "error": record.get("error")}


def mcnemar_p(ungated_only: int, gated_only: int) -> float:
    """Exact two-sided McNemar p: a binomial test on the discordant pairs."""
    n = ungated_only + gated_only
    tail = sum(math.comb(n, k) for k in range(min(ungated_only, gated_only) + 1)) / 2 ** n
    return min(1.0, 2 * tail)


def format_p(p: float) -> str:
    return "<0.001" if p < 0.001 else f"{p:.3f}"


def paired_gap(n: int, ungated_only: int, gated_only: int) -> tuple[float, float, float]:
    """Gated minus ungated, with an Agresti-Min 95% interval (0.5 added to each cell)."""
    b, c, m = ungated_only + 0.5, gated_only + 0.5, n + 2
    d = (c - b) / m
    se = math.sqrt((b + c) - (c - b) ** 2 / m) / m
    return (gated_only - ungated_only) / n, d - Z95 * se, d + Z95 * se


def kinds(violations: str) -> str:
    found = set(HEADER.findall(violations or ""))
    names = [short for header, short in KINDS.items() if header in found]
    return " + ".join(names) or "unclassified"


def percentile(values: list[float], pct: int) -> float:
    """Nearest-rank percentile, ranked in integers so no float rounds it."""
    xs = sorted(values)
    return xs[-(-pct * len(xs) // 100) - 1]


def _labelled(models: dict[str, list[dict]]):
    """Each model's records, then all of them under 'all', less any run a rerun replaced.

    When 'all' holds more than the preprint's panel, a last row pools the panel alone."""
    names = sorted(models)
    pooled = [m for m in names if m not in superseded(names)]
    rows = [(m, models[m]) for m in names] + [("all", [r for m in pooled for r in models[m]])]
    if set(PANEL) < set(pooled):
        rows.append(("preprint panel", [r for m in PANEL for r in models[m]]))
    return rows


def _attempts(records: list[dict]) -> list[dict]:
    return [a for r in records for a in r.get("attempts") or []]


def success_table(models: dict[str, list[dict]]) -> str:
    lines = [_row(["model", "tasks", "ungated pass@1", "gated@0", "gated@3", "model errors"]),
             _row(["---"] * 6)]
    for label, records in _labelled(models):
        outs = [outcome(r) for r in records]
        n = len(outs)
        lines.append(_row([label, f"{n:,}", *(rate(sum(o[k] for o in outs), n)
                                       for k in ("ungated", "gated0", "gated3")),
                           sum(o["error"] is not None for o in outs)]))
    return "\n".join(lines)


def _pp(x: float) -> str:
    return f"{100 * x:+.1f}"


def gap_table(models: dict[str, list[dict]]) -> str:
    lines = [_row(["model", "comparison", "ungated only", "gated only", "gap (pp)",
                   "95% CI (pp)", "McNemar p"]),
             _row(["---"] * 7)]
    for model in sorted(models):
        outs = [outcome(r) for r in models[model]]
        for key in ("gated0", "gated3"):
            b = sum(o["ungated"] and not o[key] for o in outs)
            c = sum(o[key] and not o["ungated"] for o in outs)
            gap, lo, hi = paired_gap(len(outs), b, c)
            lines.append(_row([model, key.replace("gated", "gated@"), b, c, _pp(gap),
                               f"[{_pp(lo)}, {_pp(hi)}]", format_p(mcnemar_p(b, c))]))
    return "\n".join(lines)


def false_reject_table(models: dict[str, list[dict]]) -> str:
    lines = [_row(["model", "passing programs", "accepted", "false reject",
                   "turn-0 false reject", "passed but check errored",
                   "passed but check timed out"]),
             _row(["---"] * 7)]
    for label, records in _labelled(models):
        passing = [a for a in _attempts(records) if a.get("passed")]
        count = {s: sum(a.get("check_status") == s for a in passing)
                 for s in ("accepted", "rejected", "error", "timeout")}
        first = [a for a in passing if a.get("turn") == 0]
        first_rejected = sum(a.get("check_status") == "rejected" for a in first)
        lines.append(_row([label, f"{len(passing):,}", f"{count['accepted']:,}",
                           rate(count["rejected"], len(passing)),
                           rate(first_rejected, len(first)), count["error"],
                           count["timeout"]]))
    return "\n".join(lines)


def bucket_table(models: dict[str, list[dict]]) -> str:
    """False rejects partitioned by the combination of violation kinds reported."""
    labelled = _labelled(models)
    counts: dict[str, dict[str, int]] = {}
    for label, records in labelled:
        for a in _attempts(records):
            if a.get("passed") and a.get("check_status") == "rejected":
                bucket = counts.setdefault(kinds(a.get("violations")), {})
                bucket[label] = bucket.get(label, 0) + 1
    lines = [_row(["violation kinds", *(label for label, _ in labelled)]),
             _row(["---"] * (len(labelled) + 1))]
    for bucket in sorted(counts, key=lambda k: (-counts[k].get("all", 0), k)):
        lines.append(_row([bucket, *(counts[bucket].get(label, 0) for label, _ in labelled)]))
    return "\n".join(lines)


def _no_verdict(attempt: dict) -> bool:
    return attempt.get("check_status") in ("error", "timeout")


def verdict_table(models: dict[str, list[dict]]) -> str:
    """Every check by how it ended, and the repairs and tasks that a failed check cost."""
    lines = [_row(["model", "checks", "accepted", "rejected", "unreadable program",
                   "other checker error", "checker timeout", "repairs after an error or timeout",
                   "never accepted, last check errored or timed out",
                   "never accepted, every check errored or timed out"]),
             _row(["---"] * 10)]
    for label, records in _labelled(models):
        checks = _attempts(records)
        count = {s: sum(a.get("check_status") == s for a in checks)
                 for s in ("accepted", "rejected", "error", "timeout")}
        unreadable = sum(a.get("check_status") == "error"
                         and (a.get("violations") or "").startswith(UNREADABLE) for a in checks)
        repaired = [a for r in records for a in (r.get("attempts") or [])[:-1]]
        lost = [r["attempts"] for r in records if r.get("attempts")
                and r.get("error") is None and not r["attempts"][-1].get("accepted")]
        lines.append(_row([label, f"{len(checks):,}", f"{count['accepted']:,}",
                           f"{count['rejected']:,}", unreadable, count["error"] - unreadable,
                           count["timeout"], rate(sum(map(_no_verdict, repaired)), len(repaired)),
                           rate(sum(_no_verdict(a[-1]) for a in lost), len(lost)),
                           rate(sum(all(map(_no_verdict, a)) for a in lost), len(lost))]))
    return "\n".join(lines)


def repair_table(models: dict[str, list[dict]]) -> str:
    """Turns to the first accept, one column per repair count up to the longest seen."""
    labelled = _labelled(models)
    top = max([3] + [o["repairs"] for _, records in labelled for o in map(outcome, records)
                     if o["repairs"] is not None])
    lines = [_row(["model", "accepted at 0", *range(1, top + 1), "never accepted",
                   "model error", "mean repairs when accepted", "repairs per task"]),
             _row(["---"] * (top + 6))]
    for label, records in labelled:
        outs = [outcome(r) for r in records]
        turns = [o["repairs"] for o in outs if o["repairs"] is not None]
        unaccepted = [o for o in outs if o["repairs"] is None]
        errors = sum(o["error"] is not None for o in unaccepted)
        mean = f"{sum(turns) / len(turns):.2f}" if turns else "--"
        lines.append(_row([label, *(turns.count(k) for k in range(top + 1)),
                           len(unaccepted) - errors, errors, mean,
                           f"{sum(o['repairs_spent'] for o in outs) / len(outs):.2f}"
                           if outs else "--"]))
    return "\n".join(lines)


def within(record: dict, k: int) -> tuple[bool, bool]:
    """Accepted, and accepted and passing, within k repairs. A run stops at its first
    accept, so a run with more repairs holds every smaller budget's outcome (HC-97)."""
    o = outcome(record)
    accepted = o["repairs"] is not None and o["repairs"] <= k
    return accepted, accepted and o["gated3"]


def curve_table(models: dict[str, list[dict]]) -> str:
    lines = [_row(["model", "tasks", *(f"accepted r{k}" for k in CURVE),
                   *(f"solved r{k}" for k in CURVE), "re-asked after a model error"]),
             _row(["---"] * (3 + 2 * len(CURVE)))]
    for label, records in _labelled(models):
        n = len(records)
        cells = [[within(r, k) for r in records] for k in CURVE]
        lines.append(_row([label, f"{n:,}", *(rate(sum(a for a, _ in c), n) for c in cells),
                           *(rate(sum(s for _, s in c), n) for c in cells),
                           sum(bool(r.get("reasked")) for r in records)]))
    return "\n".join(lines)


def curve_gap_table(models: dict[str, list[dict]]) -> str:
    top = CURVE[-1]
    lines = [_row(["model", "comparison", "ungated only", "gated only", "gap (pp)",
                   "95% CI (pp)", "McNemar p"]),
             _row(["---"] * 7)]
    for model in sorted(models):
        pairs = [(outcome(r)["ungated"], within(r, top)[1]) for r in models[model]]
        b = sum(u and not g for u, g in pairs)
        c = sum(g and not u for u, g in pairs)
        gap, lo, hi = paired_gap(len(pairs), b, c)
        lines.append(_row([model, f"gated@{top}", b, c, _pp(gap),
                           f"[{_pp(lo)}, {_pp(hi)}]", format_p(mcnemar_p(b, c))]))
    return "\n".join(lines)


def latency_table(models: dict[str, list[dict]]) -> str:
    lines = [_row(["model", "checks", "p50 (s)", "p95 (s)"]), _row(["---"] * 4)]
    for label, records in _labelled(models):
        secs = [a["check_seconds"] for a in _attempts(records)
                if a.get("check_seconds") is not None]
        cells = [f"{percentile(secs, q):.2f}" for q in (50, 95)] if secs else ["--", "--"]
        lines.append(_row([label, f"{len(secs):,}", *cells]))
    return "\n".join(lines)


def error_list(models: dict[str, list[dict]]) -> str:
    lines = []
    for model in sorted(models):
        by_error: dict[str, list[str]] = {}
        for r in models[model]:
            if r.get("error") is not None:
                by_error.setdefault(r["error"], []).append(r["name"])
        for error, names in sorted(by_error.items()):
            lines.append(f"- {model}, {error} ({len(names)}): {', '.join(names)}")
    return "\n".join(lines) or "No model errors."


def load_regate(path: str) -> list[dict]:
    with open(path, newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def regate_table(rows: list[dict]) -> str:
    """Each verdict the current checker would change, then counts by direction."""
    cols = ["file", "task", "turn", "run-time", "re-gated", "flipped by", "passed"]
    lines = [_row(cols), _row(["---"] * len(cols))]
    lines += [_row([r[c] for c in cols]) for r in rows]
    moves: dict[str, int] = {}
    for r in rows:
        move = f"{r['run-time']} -> {r['re-gated']}"
        moves[move] = moves.get(move, 0) + 1
    counts = ", ".join(f"{m} {n}" for m, n in sorted(moves.items(), key=lambda kv: (-kv[1], kv[0])))
    return "\n".join(lines) + f"\n\n{len(rows)} verdicts differ: {counts}."


REGATE_NOTE = (
    "The tables above report run-time verdicts, the checker each run was gated by. A run"
    " stops at its first accept and each repair is prompted with that checker's report or error"
    " text, so re-gating committed attempts would invent dialogues that never ran. This list is"
    " every committed attempt whose verdict the checker at commit cdacc07 changes, and the"
    " card that changed it. The list is static, so a later checker fix needs it recomputed."
    " Passed is the attempt's test result; an escape program has none.")

VERDICT_NOTE = (
    "Every check over every attempt, whether or not the program passed its tests. An unreadable"
    " program is one Chez's reader refused, so no checker pass ran on it. Any other checker error"
    " is the checker itself raising an exception. A repair after an error was prompted with the"
    " error text in place of a full list of violations. The last two columns are over the"
    " never-accepted tasks of the repair turns table, which leave out tasks that ended in a"
    " model error.")
PER_TASK_NOTE = (
    "Repairs per task is over every task, accepted or not. It counts the repair programs written,"
    " so a task that ended in a model error adds only those it wrote before the error, and a model"
    " with many model errors reads low.")

SECTIONS = [
    ("Task success", success_table,
     "Ungated pass@1 is one sample. Gated@3 allows up to four attempts, each repair prompted"
     " with the checker's report, or its error text when the check errored, so its rate also"
     " reflects the extra attempts. A model"
     " error fails both gated scores. Ungated pass@1 still counts a turn 0 that ran before"
     " the error."),
    ("Gated vs ungated, paired per task", gap_table,
     "Gap is gated minus ungated, over each model's tasks. The 95% interval is"
     " Agresti-Min, which adds 0.5 to each cell and so centres slightly off the raw gap."
     " McNemar p is the exact two-sided binomial test on the discordant pairs. Gated@0"
     " implies ungated, so its gated-only count is 0 by construction."),
    ("False rejects", false_reject_table,
     "A false reject is a program the gate rejected that passed its tests. The pooled column"
     " counts every attempt, so a task rejected repeatedly counts up to four times. The turn-0"
     " column counts each task's first program only. A checker error or timeout is not a"
     " rejection. The last two columns count passing programs only, and a program that Chez"
     " cannot read never passes, so the checker verdicts table below counts every check."),
    ("False-reject buckets", bucket_table,
     "Every attempt's false reject, partitioned by the set of violation kinds it reported."),
    ("Checker verdicts", verdict_table, VERDICT_NOTE),
    ("Repair turns", repair_table,
     "Repairs before the first accept. A never-accepted task spent all three repairs and is"
     " left out of the mean when accepted. " + PER_TASK_NOTE),
    ("Checker latency", latency_table,
     "Wall time per check over every attempt, nearest-rank percentiles."),
    ("Model errors", error_list,
     "Each task whose run ended in a model error, grouped by error. Some had answered"
     " earlier turns."),
]

# Where each resumed file ran. The records cannot say, so a new -r10 file needs a line here.
RESUMED_HOSTS = {
    "anthropic-claude-opus-5.5-r10":
        "rounds 0 to 3 ran on OrcaRouter as anthropic/claude-opus-5.5, while rounds 4 to 10"
        " ran on Anthropic's own API as claude-opus-5-5 with no temperature set, because"
        " that API refuses a temperature of 0",
    "claude-opus-5-5-direct-r10":
        "every round ran on Anthropic's own API as claude-opus-5-5 with no temperature"
        " set, because that API refuses a temperature of 0",
    "gemma4-31b-cloud-r10":
        "every round ran on Ollama's cloud model: rounds 0 to 3 through the host's Ollama"
        " on port 11434, and after that instance died rounds 4 to 10 ran through its second"
        " instance on port 11435, Ollama 0.32.3",
    "minimax-m3-cloud-r10":
        "rounds 0 to 3 ran on Ollama, while rounds 4 to 10 and every re-asked turn ran on"
        " OrcaRouter's build of the same model, whose output limit is max_tokens 32768"
        " rather than Ollama's num_ctx 32768",
    "nemotron-3-ultra-cloud-r10":
        "every round ran on Ollama's cloud model: rounds 0 to 3 through the host's Ollama"
        " on port 11434, and after that instance died rounds 4 to 10 ran through its second"
        " instance on port 11435, Ollama 0.32.3",
    "qwen-qwen3.5-27b-r10":
        "every round ran on OrcaRouter as qwen/qwen3.5-27b, which stands in for the local"
        " qwen3.5:latest after the host's GPU Ollama died mid-run",
}


def host_note(resumed: dict[str, list[dict]]) -> str:
    """One sentence per resumed file on where its rounds ran, and the files with none."""
    known = [f"In {m}, {RESUMED_HOSTS[m]}." for m in sorted(resumed) if m in RESUMED_HOSTS]
    unknown = [m for m in sorted(resumed) if m not in RESUMED_HOSTS]
    if unknown:
        known.append("No host is written down for " + ", ".join(unknown) + ".")
    return " ".join(known)


def mark_reasked(rows: list[dict], base: list[dict]) -> list[dict]:
    """A resumed run's records, each saying whether base ended that task in a model error."""
    errored = {r["name"] for r in base if r.get("error") is not None}
    return [dict(r, reasked=r["name"] in errored) for r in rows]


def curve_sections(resumed: dict[str, list[dict]]) -> list[tuple]:
    return [
    ("", curve_table,
     "Each -r10 file continues a gated@3 run to ten repairs, so rounds 0 to 3 are the"
     " original run. A task whose gated@3 run ended in a model error was asked again"
     " from the turn where that run stopped; the last column counts them, and only"
     " they can make the r3 columns differ from the gated@3 table. A run stops at its"
     " first accept, so accepted at rN is an accept within N repairs and solved also"
     " passes. A task that ends in a model error counts as not accepted; the repair"
     " turns table below counts them. Tier A records carry no model field, so the files"
     " cannot show where a run was served. " + host_note(resumed)),
    ("Gated@10 vs ungated, paired per task", curve_gap_table,
     "As the paired table above, with gated@10 in place of gated@3. A re-asked task whose"
     " model error came at turn 0 has a new turn 0, run where that file's later rounds"
     " ran, so its ungated outcome is the new one."),
    ("Checker verdicts at r10", verdict_table, VERDICT_NOTE),
    ("Repair turns at r10", repair_table,
     "Repairs before the first accept. A never-accepted task spent all ten repairs. "
     + PER_TASK_NOTE),
    ]


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--results", default=os.path.join(os.path.dirname(__file__), "results"))
    p.add_argument("--out", required=True)
    args = p.parse_args(argv)
    pattern = os.path.join(args.results, "humaneval-*.jsonl")
    loaded = {os.path.basename(path)[len("humaneval-"):-len(".jsonl")]: load(path)
              for path in sorted(glob.glob(pattern))}
    models = {m: rows for m, rows in loaded.items() if not RESUMED.search(m)}
    resumed = {}
    for m, rows in loaded.items():
        if RESUMED.search(m):
            resumed[m] = mark_reasked(rows, models.get(RESUMED.sub("", m), []))
    note = pooled_note(loaded, rows="rows")
    if set(PANEL) < set(models):
        note += (" " if note else "") + (
            "The preprint panel row pools the five runs of the preprint's Section 4.2: "
            + ", ".join(PANEL) + ".")
    text = (note + "\n\n" if note else "") + "\n\n".join(
        f"## {title}\n\n{fn(models)}\n\n{note}" for title, fn, note in SECTIONS) + "\n"
    if resumed:
        text += "\n## More repairs\n\n" + "\n\n".join(
            (f"## {title}\n\n" if title else "") + f"{fn(resumed)}\n\n{note}"
            for title, fn, note in curve_sections(resumed)) + "\n"
    regate = os.path.join(args.results, REGATE)
    if os.path.exists(regate):
        text += (f"\n## Re-gated at the current checker\n\n"
                 f"{regate_table(load_regate(regate))}\n\n{REGATE_NOTE}\n")
    missing = unfinished(pattern)
    if missing:
        text += ("\nNo .done marker, so a task ended in a model error or the run is unfinished: "
                 + ", ".join(missing) + ".\n")
    with open(args.out, "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
