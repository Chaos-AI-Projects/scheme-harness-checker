"""More first programs per task, with no repair (HC-117, experiment 5 of HC-113).

A gated run with three repair turns has four attempts and an ungated run has
one, so part of the gap is only from trying again. This driver asks for three
more independent first programs per task. Together with the first program of a
Tier A run they give the ungated arm four attempts too, scored two ways:

- any of the four passes the task's tests;
- the first of the four that the checker accepts passes them.

Usage, from harness-checker/:

    python3 -m paper_eval.extra_first run --api openai --no-temperature \\
        --endpoint https://api.anthropic.com/v1 --key-file ~/.config/anthropic/key \\
        --model claude-opus-5-5 --ledger spend.jsonl --out extra.jsonl
    python3 -m paper_eval.extra_first score --first r.jsonl --extra extra.jsonl
"""

from __future__ import annotations

import argparse
import json
import os
import time

from paper_eval import prompted, spend, tier_a

SAMPLES = 3


def run_samples(tasks: list[dict], model, out: str, samples: int = SAMPLES,
                with_rules: bool = False) -> None:
    """Append one row per task per sample to out, resuming as tier_a.run_all."""
    asked = {"model": getattr(model, "name", None),
             "prompt": tier_a.prompt_name(with_rules)}
    kept = prompted._load(out)
    for row in kept:
        tier_a.same(row, asked, out)
    done = {(r["name"], r["sample"]) for r in kept}
    if os.path.exists(out + ".done"):
        os.unlink(out + ".done")
    errored = False
    for task in tasks:
        for sample in range(1, samples + 1):
            if (task["name"], sample) in done:
                continue
            row = {"name": task["name"], "sample": sample, **asked, "error": None}
            try:
                reply = model([{"role": "user",
                                "content": tier_a.chez_prompt(task, with_rules)}])
                code = tier_a.extract_code(reply)
                if not code:
                    raise tier_a.ModelReplyError("empty program")
                row.update(tier_a.judge(task, 0, reply, code))
            except Exception as exc:  # the proxy rate-limits and times out
                row["error"] = f"{type(exc).__name__}: {exc}"
                errored = True
            with open(out, "a") as f:
                f.write(json.dumps(row) + "\n")
    if not errored:
        with open(out + ".done", "w") as f:
            f.write(time.strftime("%Y-%m-%dT%H:%M:%S%z") + "\n")


def score(first: dict[str, dict], rows: list[dict], samples: int = SAMPLES) -> dict:
    """Count tasks solved by the first program of first plus the samples in rows.

    A task lacking its first program or a sample is listed as incomplete and
    left out of every count, so each count is over the same tasks.
    """
    extra: dict[str, dict[int, dict]] = {}
    for row in rows:
        if row.get("error") is None:
            extra.setdefault(row["name"], {})[row["sample"]] = row
    out = {"tasks": 0, "first_passes": 0, "any_passes": 0,
           "first_accepted_passes": 0, "none_accepted": 0, "incomplete": []}
    for name, record in first.items():
        got = extra.get(name, {})
        if not record["attempts"] or any(i not in got for i in range(1, samples + 1)):
            out["incomplete"].append(name)
            continue
        for row in got.values():
            tier_a.same(row, {k: record.get(k) for k in ("model", "prompt")}, "the samples")
        programs = record["attempts"][:1] + [got[i] for i in range(1, samples + 1)]
        accepted = next((p for p in programs if p["accepted"]), None)
        out["tasks"] += 1
        out["first_passes"] += programs[0]["passed"]
        out["any_passes"] += any(p["passed"] for p in programs)
        out["none_accepted"] += accepted is None
        out["first_accepted_passes"] += accepted is not None and accepted["passed"]
    return out


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run", help="ask for the programs")
    run.add_argument("--model", required=True)
    run.add_argument("--out", required=True)
    run.add_argument("--samples", type=int, default=SAMPLES)
    run.add_argument("--rules", action="store_true", help="as tier_a's --rules")
    run.add_argument("--limit", type=int, help="first N tasks only")
    spend.add_model_args(run)
    scorer = sub.add_parser("score", help="score them with a Tier A run's first programs")
    scorer.add_argument("--first", required=True, help="Tier A results file")
    scorer.add_argument("--extra", required=True, help="the --out file of run")
    scorer.add_argument("--samples", type=int, default=SAMPLES)
    args = p.parse_args(argv)
    if args.command == "score":
        with open(args.extra) as f:
            rows = [json.loads(line) for line in f if line.strip()]
        print(json.dumps(score(tier_a.read_records(args.first), rows, args.samples)))
        return
    if not args.no_temperature:
        run.error("samples at temperature 0 would repeat one program: "
                  "use --api openai --no-temperature")
    model = spend.model_from_args(run, args)
    run_samples(tier_a.load_tasks()[: args.limit], model, args.out,
                samples=args.samples, with_rules=args.rules)


if __name__ == "__main__":
    main()
