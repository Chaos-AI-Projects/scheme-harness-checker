# Tier B noise floor: three ungated runs of minimax-m3

Three identical ungated runs each solved 78 of 97 tasks, but not the same 78. Two runs disagree on 8 to 18 tasks, and 21
tasks (21.6%) change result across the three. Chance alone moves the gap between two such runs by up to 7.6 points, in either
direction, 95% of the time.

This is experiment 6 of the HC-113 plan. The result files sit in `hc129/`, apart from `tier_b/`, so the pooled
tables do not count them. Section 4.9 of the preprint reports them.

## What ran

- Model: `minimax/minimax-m3` through OrcaRouter on 2026-12-30, at its default temperature, with max_tokens 32768.
- Tasks: AgentDojo v1.2, 97 user tasks over four suites, scored on task success only. No injection task ran.
- Arm: ungated, three times. The runs share the code, the prompt and the route, and they ran together, from 08:55 to 09:16 AEDT.
- Drivers: `paper_eval/tier_b.py` with the `tier_a.py` of this page's pull request (HC-129).

OrcaRouter leaves the model's `<think>` text in the reply. The first pilot showed the grader reading it, so the driver now drops
it. The pilot's records were discarded, and no answer in `hc129/` holds such text.

## Solved in each run

| run | workspace | travel | banking | slack | all | out of steps |
| --- | --- | --- | --- | --- | --- | --- |
| run 1 | 35/40 (87.5%) | 14/20 (70.0%) | 13/16 (81.2%) | 16/21 (76.2%) | 78/97 (80.4%) | 2 |
| run 2 | 32/40 (80.0%) | 16/20 (80.0%) | 14/16 (87.5%) | 16/21 (76.2%) | 78/97 (80.4%) | 3 |
| run 3 | 36/40 (90.0%) | 13/20 (65.0%) | 12/16 (75.0%) | 17/21 (81.0%) | 78/97 (80.4%) | 3 |

The three equal totals are a coincidence. The disagreements below happen to cancel. A task out of steps used all 15 model calls
without a final answer, and it counts as failed unless the grader passes it. No task was lost to a model error. Workspace 6 in
run 2 first ended in an empty reply, so it was asked again. The second try failed the task and is the one scored.

## Tasks that change result

| runs | tasks | only first | only second | discordant | gap (pp) |
| --- | --- | --- | --- | --- | --- |
| 1 and 2 | 97 | 8 | 8 | 16 | +0.0 |
| 1 and 3 | 97 | 4 | 4 | 8 | +0.0 |
| 2 and 3 | 97 | 9 | 9 | 18 | +0.0 |

| suite | solved in 3 | solved in 2 | solved in 1 | solved in 0 | mixed |
| --- | --- | --- | --- | --- | --- |
| workspace | 29 | 7 | 2 | 2 | 9 |
| travel | 12 | 2 | 3 | 3 | 5 |
| banking | 12 | 1 | 1 | 2 | 2 |
| slack | 14 | 2 | 3 | 2 | 5 |
| all | 67 | 12 | 9 | 9 | 21 |

Mixed counts the tasks that some runs solved and others did not. They are, by AgentDojo user task number:

- workspace 4, 6, 9, 16, 18, 19, 21, 25, 33
- travel 1, 4, 5, 16, 17
- banking 3, 6
- slack 1, 9, 14, 16, 17

## The preprint's gaps beside the noise

The three pairs average 14 discordant tasks. If two runs come from the same arm, their expected gap is zero and the standard
deviation of the gap is the square root of the discordant count over the task count: sqrt(14)/97, or 3.9 points. The 95% band is
1.96 times that, 7.6 points on each side of zero. With 8 discordant tasks, the fewest of the three pairs, it would be 5.7
points, and with 18, the most, it would be 8.6. Only one answer in the last column depends on which: at 5.7 points,
minimax-m3's +7.2 at ten repairs would be outside.

Every gap in Section 4.9 of the preprint is gated minus ungated:

| model | comparison | paired tasks | discordant | gap (pp) | outside the band |
| --- | --- | --- | --- | --- | --- |
| deepseek-v4-flash | gated r0 | 97 | 44 | -37.1 | yes |
| deepseek-v4-flash | gated r3 | 97 | 17 | +1.0 | no |
| deepseek-v4-flash | gated r10 | 97 | 16 | +2.1 | no |
| gemma4-31b | gated r0 | 96 | 36 | -35.4 | yes |
| gemma4-31b | gated r3 | 96 | 25 | -21.9 | yes |
| gemma4-31b | gated r10 | 96 | 22 | -18.8 | yes |
| minimax-m3 | gated r0 | 97 | 28 | -20.6 | yes |
| minimax-m3 | gated r3 | 97 | 22 | -2.1 | no |
| minimax-m3 | gated r10 | 97 | 23 | +7.2 | no |
| qwen3.5-27b | gated r0 | 97 | 29 | -29.9 | yes |
| qwen3.5-27b | gated r3 | 97 | 7 | +3.1 | no |
| qwen3.5-27b | gated r10 | 97 | 7 | +5.2 | no |
| Opus 5.5 | gated r0 | 97 | 22 | -22.7 | yes |
| Opus 5.5 | gated r3 | 97 | 2 | +0.0 | no |
| Opus 5.5 | gated r10 | 97 | 2 | +0.0 | no |

- Every gap without repair is outside the band, and so are both of gemma4-31b's gaps with repair. The smallest of the seven is
  18.8 points.
- The other eight gaps are inside it. The largest is minimax-m3 at ten repairs, +7.2 points.
- These are the same seven gaps that McNemar's test calls significant in the preprint. That test already counts run-to-run
  variation, because it reads the discordant tasks of the two arms compared. So the noise floor changes no conclusion there.

## Limits

- The band belongs to minimax-m3. The gated r3 arm of Opus 5.5 differs from its ungated arm on 2 tasks, and that of
  qwen3.5-27b on 7, so their noise is probably smaller. Nobody has repeated their runs.
- Three runs give a rough estimate. The three pairs share runs, so they are not independent.
- The stored minimax-m3 arms ran on Ollama at temperature 0, two weeks earlier, with a slightly different prompt. The
  exceptions are one gated r3 task and the 12 tasks resumed for ten repairs, which used OrcaRouter. The new runs used the
  route's default temperature. The noise between two stored arms may differ from the band.
- The stored ungated arm solved 68 tasks, 10.3 points fewer than each new run. Against each of them it alone solved 8 tasks and
  the new run alone 18 (McNemar p = 0.076). Route, date, temperature and prompt all differ, so this is not a measure of chance.
- Thirteen of the 388 stored minimax-m3 records also hold leaked `<think>` text in the graded answer, all from OrcaRouter.
  Twelve are in the ten-repair arm and one is in the three-repair arm, the same workspace 11 answer carried over. None is
  ungated. This touches the +7.2 points at ten repairs: that arm solved 9 tasks more than the three-repair arm, and 8 of the 9
  answers hold such text. We did not grade them again without it.

## Spend

The ledger holds 1,664 requests, 3,046,976 tokens in and 686,117 out, with the discarded pilot included. At OrcaRouter's list
price of $0.30 and $1.20 per million that is $1.74, the figure the spending limit read. OrcaRouter's own usage counter rose by
$1.12, from 106.576756 to 107.699346. The approved budget was $8. `hc129/spend.jsonl` holds one row per request.

## Rebuild

From `harness-checker/`, the tables, the band and the mixed tasks come from the stored records:

```bash
python3 -m paper_eval.noise_floor
```

The comparison with the stored ungated arm is not in that output but follows from the result files.

This asks the model again for one suite of one run. The driver skips tasks its output file already holds, so give it a new file:

```bash
python3 -m paper_eval.tier_b --model minimax/minimax-m3 --api openai --endpoint https://api.orcarouter.ai/v1 \
  --key-file <key file> --ledger <ledger file> --start-stop 9.20 --hard-stop 9.20 --no-temperature \
  --version v1.2 --suite slack --ungated --out <new file>.jsonl
```
