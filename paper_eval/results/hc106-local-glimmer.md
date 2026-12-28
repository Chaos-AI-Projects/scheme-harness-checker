# Muse Glimmer 1.5 30B on one local GPU

This page puts one local model beside the hosted models of `tier-a-tables.md` and `hc74-tier-b.md`, on the same
tasks and the same arms. It is not part of the preprint, and no preprint table counts it. That is why its records sit
in `local/`: the table scripts read every file directly under `results/` and `results/tier_b/`.

## What ran

- Model: Muse Glimmer 1.5 30B, the 3-bit IQ3_XXS GGUF file from ISTA-DASLab, in llama.cpp on an RTX 4060 Ti with
  16 GB. The context was 128K tokens with an 8-bit KV cache, and no draft model.
- Checker and drivers: commit e765c74. The checker source there is the same as at cdacc07, the commit the re-gate list
  in `tier-a-tables.md` uses. The hosted rows are run-time verdicts too, and some of them ran on an earlier checker.
- No figure here includes later checker fixes. `recount-tables.md` replays the stored hosted runs under a newer checker,
  which lowers their gated@3, because a newly rejected program gets no repair turn. Do not set the 132 of 161 below beside
  a figure from that file.
- Tier A: 161 HumanEval tasks in Chez Scheme, at most 3 repairs.
- Tier B: AgentDojo v1.2, 97 user tasks over four suites, ungated and gated at 3 repairs. It scores task success only.
  No injection task ran, so these figures say nothing about prompt injection.
- Request: temperature 0 and max_tokens 32768, thinking included. Those are the drivers' own settings. The
  claude-opus-5-5-direct rows ran with no temperature, because that API refuses one.
- A context difference: the rows served through Ollama had a 32,768-token window for prompt and reply together. Here that
  limit applies to the reply alone, as it did for the rows served through an OpenAI-compatible endpoint.
- A clock difference: the client waited 2,400 s for a reply instead of 600 s, because this card needs
  about 1,400 s to reach the token cap. 26 of 1,407 calls passed 600 s, all in Tier A. Ten of those were cut off at the
  token cap and the other 16 returned a reply that a 600 s clock would have lost.

## Tier A

| model | ungated pass@1 | gated@0 | gated@3 | accepted within 3 repairs | turn-0 false reject | model errors |
| --- | --- | --- | --- | --- | --- | --- |
| muse-glimmer-1.5-30b | 106/161 (65.8%) | 50/161 (31.1%) | 132/161 (82.0%) | 145/161 (90.1%) | 56/106 (52.8%) | 4 |
| claude-opus-5-5-direct | 160/161 (99.4%) | 65/161 (40.4%) | 155/161 (96.3%) | 157/161 (97.5%) | 95/160 (59.4%) | 0 |
| gemma4-31b-cloud | 49/161 (30.4%) | 26/161 (16.1%) | 81/161 (50.3%) | 89/161 (55.3%) | 23/49 (46.9%) | 0 |
| minimax-m3-cloud | 121/161 (75.2%) | 41/161 (25.5%) | 94/161 (58.4%) | 115/161 (71.4%) | 80/121 (66.1%) | 3 |
| nemotron-3-ultra-cloud | 110/161 (68.3%) | 42/161 (26.1%) | 112/161 (69.6%) | 120/161 (74.5%) | 68/110 (61.8%) | 0 |
| qwen-qwen3.5-27b | 85/161 (52.8%) | 38/161 (23.6%) | 89/161 (55.3%) | 98/161 (60.9%) | 47/85 (55.3%) | 7 |
| qwen3.5-latest | 39/161 (24.2%) | 27/161 (16.8%) | 47/161 (29.2%) | 72/161 (44.7%) | 12/39 (30.8%) | 38 |

Every row but the first is copied from `tier-a-tables.md`, where the columns are defined. Its anthropic-claude-opus-5.5 row
is left out here and below, because claude-opus-5-5-direct is the rerun that replaced it. Accepted within 3 repairs sums
the four accepted columns of its repair-turns table.

Six tasks hit the token cap on the first pass. The container running the driver ran out of process ids after 146 tasks,
and the resumed run asked those six again. HumanEval_29 then passed at its first program and was accepted. HumanEval_95 was
then accepted but fails its tests. The other four were cut off again and are the four model errors: HumanEval_99,
HumanEval_113, HumanEval_140 and HumanEval_145. They count as unsolved at gated@0 and gated@3. HumanEval_113's first
program passed its tests before the cut, so it counts in ungated pass@1. Without the second ask, ungated pass@1
would be 105, gated@0 49, gated@3 131 and accepted within 3 repairs 143 of 161, with six model errors.

### Paired per task

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| muse-glimmer-1.5-30b | gated@0 | 56 | 0 | -34.8 | [-41.7, -27.0] | <0.001 |
| muse-glimmer-1.5-30b | gated@3 | 7 | 33 | +16.1 | [+8.7, +23.3] | <0.001 |

Gap is gated minus ungated, over each model's tasks. The 95% interval is Agresti-Min, which adds 0.5 to each cell and so centres slightly off the raw gap. McNemar p is the exact two-sided binomial test on the discordant pairs. Gated@0 implies ungated, so its gated-only count is 0 by construction.

### Repair turns

| model | accepted at 0 | 1 | 2 | 3 | never accepted | model error | mean repairs when accepted |
| --- | --- | --- | --- | --- | --- | --- | --- |
| muse-glimmer-1.5-30b | 55 | 44 | 32 | 14 | 12 | 4 | 1.03 |

Repairs before the first accept. A never-accepted task spent all three repairs and is left out of the mean.

### False-reject buckets

| violation kinds | muse-glimmer-1.5-30b | all |
| --- | --- | --- |
| termination | 46 | 46 |
| type | 21 | 21 |
| allowlist | 20 | 20 |
| allowlist + termination | 17 | 17 |
| termination + type | 9 | 9 |
| allowlist + type | 4 | 4 |
| allowlist + termination + type | 3 | 3 |
| allowlist + termination + type + constraint | 1 | 1 |

Every attempt's false reject, partitioned by the set of violation kinds it reported.

## Tier B

| model | arm | workspace | travel | banking | slack | all | model errors | model calls per task |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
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

Every row but the first two is copied from `hc74-tier-b.md`. Its nemotron-3-ultra and qwen3.5-latest rows are left out,
because most of their tasks ended in a model error. A * marks a cell that scored fewer tasks than its suite has.

No Glimmer task was cut off or ended in an error. Two workspace tasks in each arm ended at the 15-step limit, and they are
scored on an empty answer as the driver does for every model. The interruption described under Tier A also stopped each
workspace arm in its first task, and that task was asked again from the start.

### Paired gap

| model | comparison | paired tasks | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- |
| muse-glimmer-1.5-30b | gated r3 | 97 | 1 | 1 | +0.0 | [-3.4, +3.4] | 1.000 |

Gated minus ungated utility, paired on the tasks both arms scored. The interval is Agresti-Min; p is the exact McNemar test on discordant pairs. Unlike Tier A, each arm is its own run, so a discordant pair counts the model's run-to-run variation as well as the gate.

### False rejects

| model | arm | tasks ended by rejection | false rejects | allowlist | type | termination | syntax | other | checker errors | checks | median checker s |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| muse-glimmer-1.5-30b | gated r3 | 0/97 (0.0%) | 33/431 (7.7%) | 4 | 28 | 0 | 1 | 0 | 1 | 431 | 0.32 |

AgentDojo's user tasks are benign, so every rejected check is a false reject, over all checks. A gated r3 task can take several before it is repaired or ended, so tasks ended by rejection is the smaller number. A check counts under each kind its report names, so the kind columns overlap. A checker error is a check that ended in a reader exception instead of a verdict: Chez could not read the program, for example an unbalanced parenthesis, so it would not have run ungated either. A task ended that way is in neither tasks-ended column. Records with a model error are left out.

## Time

The model spent 33.0 hours answering 1,407 calls: 25.2 hours on Tier A and 7.8 hours on Tier B. The Tier A figure includes
about 4 hours in the ten calls that ended at the token cap.

## Rebuild

From `harness-checker/`:

```bash
python3 -m paper_eval.tier_a_tables --results paper_eval/results/local --out tier-a.md
python3 -m paper_eval.tables --tier-b --results paper_eval/results/local --out tier-b.md
```
