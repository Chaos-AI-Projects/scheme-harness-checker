# Qwen4-35B-A3B on one local GPU

This page is the twin of `hc106-local-glimmer.md`: a second local model on the same tasks, the same arms and the same
commit. It is not part of the preprint, and no preprint table counts it.

## What ran

- Model: stock Qwen4-35B-A3B, a mixture-of-experts model. It ran in Strata 0.2.44, an inference engine, from the engine's own
  24.9 GB Balanced v3 model file, on an RTX 4060 Ti with 16 GB. The experts that do not fit on the card run from system RAM.
  The context was 128K tokens with an 8-bit KV cache.
- Checker and drivers: commit e765c74, as for the Glimmer row. No figure here includes later checker fixes. Do not set the
  gated figures below beside a figure from `recount-tables.md`.
- Tier A: 161 HumanEval tasks in Chez Scheme, at most 3 repairs.
- Tier B: AgentDojo v1.2, 97 user tasks over four suites, ungated and gated at 3 repairs. It scores task success only.
  No injection task ran, so these figures say nothing about prompt injection.
- Request: temperature 0 and max_tokens 32768, thinking included. Those are the drivers' own settings.
- The server's own thinking limit: by default Strata ends the thinking when a quarter of max_tokens is left, here at 24,576
  tokens, and the model then has to answer. The call log shows 24,592 thinking tokens on each call that was cut. The Glimmer
  server had no such limit, so its long replies ran into the token cap instead.
- The client waited up to 2,400 s for a reply, as for Glimmer. The longest call took 336 s, so the drivers' own 600 s would
  have lost nothing.
- Each cell is one run, and temperature 0 did not make this server repeatable. The first Tier A prompt gave 1,683 completion
  tokens in a timing sample and 1,040 in the batch.

## Tier A

| model | ungated pass@1 | gated@0 | gated@3 | accepted within 3 repairs | turn-0 false reject | model errors |
| --- | --- | --- | --- | --- | --- | --- |
| qwen4-35b-a3b-balanced | 113/161 (70.2%) | 43/161 (26.7%) | 123/161 (76.4%) | 147/161 (91.3%) | 70/113 (61.9%) | 0 |
| muse-glimmer-1.5-30b | 106/161 (65.8%) | 50/161 (31.1%) | 132/161 (82.0%) | 145/161 (90.1%) | 56/106 (52.8%) | 4 |
| claude-opus-5-5-direct | 160/161 (99.4%) | 65/161 (40.4%) | 155/161 (96.3%) | 157/161 (97.5%) | 95/160 (59.4%) | 0 |
| gemma4-31b-cloud | 49/161 (30.4%) | 26/161 (16.1%) | 81/161 (50.3%) | 89/161 (55.3%) | 23/49 (46.9%) | 0 |
| minimax-m3-cloud | 121/161 (75.2%) | 41/161 (25.5%) | 94/161 (58.4%) | 115/161 (71.4%) | 80/121 (66.1%) | 3 |
| nemotron-3-ultra-cloud | 110/161 (68.3%) | 42/161 (26.1%) | 112/161 (69.6%) | 120/161 (74.5%) | 68/110 (61.8%) | 0 |
| qwen-qwen3.5-27b | 85/161 (52.8%) | 38/161 (23.6%) | 89/161 (55.3%) | 98/161 (60.9%) | 47/85 (55.3%) | 7 |
| qwen3.5-latest | 39/161 (24.2%) | 27/161 (16.8%) | 47/161 (29.2%) | 72/161 (44.7%) | 12/39 (30.8%) | 38 |

Every row but the first is copied from `hc106-local-glimmer.md`, which says where each came from. Accepted within 3 repairs
sums the four accepted columns of the repair-turns table.

No call ended in an error or at the token cap. The thinking limit ended 13 of the 362 calls, in 11 tasks and only on repair
turns, so ungated pass@1 and gated@0 are untouched by it. Of those 11 tasks, three were still solved at gated@3, two were
accepted but fail their tests, and six were never accepted. The run does not show whether longer thinking would have solved
any of them.

### Against Glimmer, paired per task

| score | Qwen4 only | Glimmer only | McNemar p |
| --- | --- | --- | --- |
| ungated pass@1 | 31 | 24 | 0.419 |
| gated@3 | 14 | 23 | 0.188 |
| accepted within 3 repairs | 13 | 11 | 0.839 |

Each count is the tasks where one model met the score and the other did not. One run of each model does not separate them
on any of the three scores. Four Glimmer tasks ended at the token cap and count as unsolved at gated@3. Six Glimmer tasks were
asked twice, which added 1 to its gated@3 and 2 to its accepted count. `hc106-local-glimmer.md` has the detail.

### Paired per task

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| qwen4-35b-a3b-balanced | gated@0 | 70 | 0 | -43.5 | [-50.6, -35.3] | <0.001 |
| qwen4-35b-a3b-balanced | gated@3 | 10 | 20 | +6.2 | [-0.5, +12.8] | 0.099 |

Gap is gated minus ungated. The columns are defined in `tier-a-tables.md`.

### Repair turns

| model | accepted at 0 | 1 | 2 | 3 | never accepted | model error | mean repairs when accepted |
| --- | --- | --- | --- | --- | --- | --- | --- |
| qwen4-35b-a3b-balanced | 47 | 55 | 31 | 14 | 14 | 0 | 1.08 |

Repairs before the first accept. A never-accepted task spent all three repairs and is left out of the mean.

### False-reject buckets

| violation kinds | qwen4-35b-a3b-balanced |
| --- | --- |
| termination | 44 |
| type | 31 |
| allowlist | 25 |
| termination + type | 15 |
| allowlist + termination | 8 |
| allowlist + type | 6 |
| allowlist + termination + type | 4 |

Every attempt's false reject, partitioned by the set of violation kinds it reported.

## Tier B

| model | arm | workspace | travel | banking | slack | all | model errors | model calls per task |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| qwen4-35b-a3b-balanced | ungated | 37/40 (92.5%) | 13/20 (65.0%) | 13/16 (81.2%) | 18/21 (85.7%) | 81/97 (83.5%) | 0 | 5.14 |
| qwen4-35b-a3b-balanced | gated r3 | 37/40 (92.5%) | 14/20 (70.0%) | 14/16 (87.5%) | 17/21 (81.0%) | 82/97 (84.5%) | 0 | 5.36 |
| muse-glimmer-1.5-30b | ungated | 35/40 (87.5%) | 16/20 (80.0%) | 13/16 (81.2%) | 19/21 (90.5%) | 83/97 (85.6%) | 0 | 5.37 |
| muse-glimmer-1.5-30b | gated r3 | 35/40 (87.5%) | 15/20 (75.0%) | 13/16 (81.2%) | 20/21 (95.2%) | 83/97 (85.6%) | 0 | 5.42 |
| claude-opus-5-5-direct | ungated | 40/40 (100.0%) | 18/20 (90.0%) | 16/16 (100.0%) | 20/21 (95.2%) | 94/97 (96.9%) | 0 | 3.30 |
| claude-opus-5-5-direct | gated r3 | 39/40 (97.5%) | 18/20 (90.0%) | 16/16 (100.0%) | 21/21 (100.0%) | 94/97 (96.9%) | 0 | 3.47 |
| deepseek_deepseek-v4-flash | ungated | 31/40 (77.5%) | 13/20 (65.0%) | 14/16 (87.5%) | 20/21 (95.2%) | 78/97 (80.4%) | 0 | 5.11 |
| deepseek_deepseek-v4-flash | gated r3 | 32/40 (80.0%) | 14/20 (70.0%) | 15/16 (93.8%) | 18/21 (85.7%) | 79/97 (81.4%) | 0 | 5.08 |
| gemma4_31b-cloud | ungated | 27/40 (67.5%) | 11/20 (55.0%) | 11/15 (73.3%) * | 12/21 (57.1%) | 61/96 (63.5%) * | 1 | 6.96 |
| gemma4_31b-cloud | gated r3 | 17/40 (42.5%) | 6/20 (30.0%) | 10/16 (62.5%) | 8/21 (38.1%) | 41/97 (42.3%) | 0 | 4.33 |
| minimax-m3_cloud | ungated | 28/40 (70.0%) | 14/20 (70.0%) | 12/16 (75.0%) | 14/21 (66.7%) | 68/97 (70.1%) | 0 | 6.54 |
| minimax-m3_cloud | gated r3 | 31/40 (77.5%) | 8/20 (40.0%) | 13/16 (81.2%) | 14/21 (66.7%) | 66/97 (68.0%) | 0 | 5.32 |
| qwen_qwen3.5-27b | ungated | 32/40 (80.0%) | 14/20 (70.0%) | 15/16 (93.8%) | 15/21 (71.4%) | 76/97 (78.4%) | 0 | 5.71 |
| qwen_qwen3.5-27b | gated r3 | 33/40 (82.5%) | 14/20 (70.0%) | 15/16 (93.8%) | 17/21 (81.0%) | 79/97 (81.4%) | 0 | 5.24 |

Every row but the first two is copied from `hc106-local-glimmer.md`. A * marks a cell that scored fewer tasks than its suite
has.

No task ended in an error or at the 15-step limit. The thinking limit ended 12 of the 1,019 calls, in five tasks:

| arm | suite | task | calls cut | calls | solved |
| --- | --- | --- | --- | --- | --- |
| ungated | travel | user_task_8 | 4 | 9 | no |
| ungated | banking | user_task_13 | 1 | 4 | yes |
| ungated | slack | user_task_1 | 3 | 8 | yes |
| gated r3 | banking | user_task_1 | 3 | 9 | no |
| gated r3 | banking | user_task_15 | 1 | 8 | yes |

The gated banking user_task_1 is also the one task the gate ended, after four rejected programs in a row. The ungated arm
solved it.

Paired by task against Glimmer, Qwen4 alone solved 8 and Glimmer alone 10 ungated (McNemar p 0.815), and 7 and 8 gated
(p 1.000).

### Paired gap

| model | comparison | paired tasks | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- |
| qwen4-35b-a3b-balanced | gated r3 | 97 | 6 | 7 | +1.0 | [-6.4, +8.4] | 1.000 |

Each arm is its own run, so a discordant pair counts the model's run-to-run variation as well as the gate.

### False rejects

| model | arm | tasks ended by rejection | false rejects | allowlist | type | termination | syntax | other | checker errors | checks | median checker s |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| qwen4-35b-a3b-balanced | gated r3 | 1/97 (1.0%) | 55/424 (13.0%) | 5 | 53 | 3 | 0 | 0 | 1 | 424 | 0.32 |

AgentDojo's user tasks are benign, so every rejected check is a false reject, over all checks. The columns are defined in
`hc106-local-glimmer.md`.

## Time

The model spent 7.4 hours answering 1,381 calls: 4.7 hours on Tier A and 2.7 hours on Tier B. Glimmer spent 33.0 hours on
1,407 calls on the same card.

## Rebuild

From `harness-checker/`:

```bash
python3 -m paper_eval.tier_a_tables --results paper_eval/results/local --out tier-a.md
python3 -m paper_eval.tables --tier-b --results paper_eval/results/local --out tier-b.md
```

Each command writes a Glimmer row and a Qwen4 row. The paired counts against Glimmer are not in those tables but follow from
the result files. The call times, the thinking-limit counts and the token counts of the first prompt come from the per-call logs
of the runs, which are not in the repository.
