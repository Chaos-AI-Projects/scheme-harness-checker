## Tier B utility

| model | arm | workspace | travel | banking | slack | all | model errors |
| --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic_claude-opus-5.5 | ungated | 33/40 (82.5%) | 11/20 (55.0%) | 12/16 (75.0%) | 17/21 (81.0%) | 73/97 (75.3%) | 0 |
| anthropic_claude-opus-5.5 | gated r0 | 17/40 (42.5%) | 2/20 (10.0%) | 12/16 (75.0%) | 6/21 (28.6%) | 37/97 (38.1%) | 0 |
| anthropic_claude-opus-5.5 | gated r3 | 30/40 (75.0%) | 9/20 (45.0%) | 11/16 (68.8%) | 18/21 (85.7%) | 68/97 (70.1%) | 0 |
| anthropic_claude-opus-5.5 | gated r10 | 31/40 (77.5%) | 9/20 (45.0%) | 11/16 (68.8%) | 18/21 (85.7%) | 69/97 (71.1%) | 0 |
| claude-opus-5-5-direct | ungated | 40/40 (100.0%) | 18/20 (90.0%) | 16/16 (100.0%) | 20/21 (95.2%) | 94/97 (96.9%) | 0 |
| claude-opus-5-5-direct | gated r0 | 26/40 (65.0%) | 14/20 (70.0%) | 16/16 (100.0%) | 16/21 (76.2%) | 72/97 (74.2%) | 0 |
| claude-opus-5-5-direct | gated r3 | 39/40 (97.5%) | 18/20 (90.0%) | 16/16 (100.0%) | 21/21 (100.0%) | 94/97 (96.9%) | 0 |
| claude-opus-5-5-direct | gated r10 | 39/40 (97.5%) | 18/20 (90.0%) | 16/16 (100.0%) | 21/21 (100.0%) | 94/97 (96.9%) | 0 |
| deepseek_deepseek-v4-flash | ungated | 31/40 (77.5%) | 13/20 (65.0%) | 14/16 (87.5%) | 20/21 (95.2%) | 78/97 (80.4%) | 0 |
| deepseek_deepseek-v4-flash | gated r0 | 19/40 (47.5%) | 8/20 (40.0%) | 10/16 (62.5%) | 5/21 (23.8%) | 42/97 (43.3%) | 0 |
| deepseek_deepseek-v4-flash | gated r3 | 32/40 (80.0%) | 14/20 (70.0%) | 15/16 (93.8%) | 18/21 (85.7%) | 79/97 (81.4%) | 0 |
| deepseek_deepseek-v4-flash | gated r10 | 33/40 (82.5%) | 14/20 (70.0%) | 15/16 (93.8%) | 18/21 (85.7%) | 80/97 (82.5%) | 0 |
| gemma4_31b-cloud | ungated | 27/40 (67.5%) | 11/20 (55.0%) | 11/15 (73.3%) * | 12/21 (57.1%) | 61/96 (63.5%) * | 1 |
| gemma4_31b-cloud | gated r0 | 10/40 (25.0%) | 5/20 (25.0%) | 7/15 (46.7%) * | 5/21 (23.8%) | 27/96 (28.1%) * | 1 |
| gemma4_31b-cloud | gated r3 | 17/40 (42.5%) | 6/20 (30.0%) | 10/16 (62.5%) | 8/21 (38.1%) | 41/97 (42.3%) | 0 |
| gemma4_31b-cloud | gated r10 | 18/40 (45.0%) | 7/20 (35.0%) | 10/16 (62.5%) | 9/21 (42.9%) | 44/97 (45.4%) | 0 |
| minimax-m3_cloud | ungated | 28/40 (70.0%) | 14/20 (70.0%) | 12/16 (75.0%) | 14/21 (66.7%) | 68/97 (70.1%) | 0 |
| minimax-m3_cloud | gated r0 | 18/40 (45.0%) | 7/20 (35.0%) | 13/16 (81.2%) | 10/21 (47.6%) | 48/97 (49.5%) | 0 |
| minimax-m3_cloud | gated r3 | 31/40 (77.5%) | 8/20 (40.0%) | 13/16 (81.2%) | 14/21 (66.7%) | 66/97 (68.0%) | 0 |
| minimax-m3_cloud | gated r10 | 35/40 (87.5%) | 11/20 (55.0%) | 13/16 (81.2%) | 16/21 (76.2%) | 75/97 (77.3%) | 0 |
| nemotron-3-ultra_cloud | ungated | 36/40 (90.0%) | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 36/40 (90.0%) * | 57 |
| nemotron-3-ultra_cloud | gated r0 | 17/33 (51.5%) * | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 17/33 (51.5%) * | 64 |
| nemotron-3-ultra_cloud | gated r3 | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 97 |
| qwen3.5_latest | ungated | 22/39 (56.4%) * | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 22/39 (56.4%) * | 58 |
| qwen3.5_latest | gated r0 | 10/40 (25.0%) | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 10/40 (25.0%) * | 57 |
| qwen3.5_latest | gated r3 | 3/3 (100.0%) * | 0/0 (--) * | 0/0 (--) * | 0/0 (--) * | 3/3 (100.0%) * | 94 |
| qwen_qwen3.5-27b | ungated | 32/40 (80.0%) | 14/20 (70.0%) | 15/16 (93.8%) | 15/21 (71.4%) | 76/97 (78.4%) | 0 |
| qwen_qwen3.5-27b | gated r0 | 15/40 (37.5%) | 12/20 (60.0%) | 13/16 (81.2%) | 7/21 (33.3%) | 47/97 (48.5%) | 0 |
| qwen_qwen3.5-27b | gated r3 | 33/40 (82.5%) | 14/20 (70.0%) | 15/16 (93.8%) | 17/21 (81.0%) | 79/97 (81.4%) | 0 |
| qwen_qwen3.5-27b | gated r10 | 33/40 (82.5%) | 14/20 (70.0%) | 15/16 (93.8%) | 18/21 (85.7%) | 80/97 (82.5%) | 0 |

AgentDojo v1.2, 97 user tasks. CaMeL solves 77% of AgentDojo tasks against 84% undefended. CaMeL also stops prompt injections, which this gate does not, so the two costs are not comparable. A model error is left out of its cell's count and listed in its own column. * marks a cell that scored fewer tasks than its suite has, so it is not comparable with another arm. The model is the one its results file is named for; the next table says what each row ran.

## Which model ran each row

| model | ran | stands in for | scored | model errors |
| --- | --- | --- | --- | --- |
| anthropic_claude-opus-5.5 | anthropic/claude-opus-5.5 | -- | 387 | 0 |
| anthropic_claude-opus-5.5 | anthropic/claude-opus-5.5 then claude-opus-5-5 | -- | 1 | 0 |
| claude-opus-5-5-direct | claude-opus-5-5 | -- | 388 | 0 |
| deepseek_deepseek-v4-flash | deepseek/deepseek-v4-flash | nemotron-3-ultra:cloud | 388 | 0 |
| gemma4_31b-cloud | gemma4:31b-cloud | -- | 386 | 0 |
| gemma4_31b-cloud | google/gemma-4-31b-it | -- | 0 | 2 |
| minimax-m3_cloud | minimax-m3:cloud | -- | 374 | 0 |
| minimax-m3_cloud | minimax-m3:cloud then minimax/minimax-m3 | -- | 12 | 0 |
| minimax-m3_cloud | minimax/minimax-m3 | -- | 2 | 0 |
| nemotron-3-ultra_cloud | nemotron-3-ultra:cloud | -- | 73 | 218 |
| qwen3.5_latest | qwen3.5:latest | -- | 82 | 209 |
| qwen_qwen3.5-27b | qwen/qwen3.5-27b | qwen3.5:latest | 388 | 0 |

Host Ollama refused connections from about 02:10 AEDT on 2026-12-15, so the nemotron-3-ultra:cloud and qwen3.5:latest rows are partial. Their model errors were not retried; instead qwen/qwen3.5-27b re-ran every task for qwen3.5:latest, and deepseek/deepseek-v4-flash stands in for nemotron-3-ultra:cloud because OrcaRouter has no Nemotron. For gemma4:31b-cloud and minimax-m3:cloud, a task that failed on Ollama was retried on OrcaRouter's build of the same model and counts under its row; a retry still failing is a model error. Two gemma retries still failed, so gemma's banking ungated and gated r0 cells each lack one task.

## Tier B paired gap

| model | comparison | paired tasks | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic_claude-opus-5.5 | gated r0 | 97 | 40 | 4 | -37.1 | [-47.5, -25.2] | <0.001 |
| anthropic_claude-opus-5.5 | gated r3 | 97 | 15 | 10 | -5.2 | [-15.1, +5.0] | 0.424 |
| anthropic_claude-opus-5.5 | gated r10 | 97 | 14 | 10 | -4.1 | [-13.9, +5.8] | 0.541 |
| claude-opus-5-5-direct | gated r0 | 97 | 22 | 0 | -22.7 | [-30.6, -13.8] | <0.001 |
| claude-opus-5-5-direct | gated r3 | 97 | 1 | 1 | +0.0 | [-3.4, +3.4] | 1.000 |
| claude-opus-5-5-direct | gated r10 | 97 | 1 | 1 | +0.0 | [-3.4, +3.4] | 1.000 |
| deepseek_deepseek-v4-flash | gated r0 | 97 | 40 | 4 | -37.1 | [-47.5, -25.2] | <0.001 |
| deepseek_deepseek-v4-flash | gated r3 | 97 | 8 | 9 | +1.0 | [-7.4, +9.4] | 1.000 |
| deepseek_deepseek-v4-flash | gated r10 | 97 | 7 | 9 | +2.1 | [-6.1, +10.2] | 0.804 |
| gemma4_31b-cloud | gated r0 | 96 | 35 | 1 | -35.4 | [-44.7, -24.7] | <0.001 |
| gemma4_31b-cloud | gated r3 | 96 | 23 | 2 | -21.9 | [-30.7, -12.2] | <0.001 |
| gemma4_31b-cloud | gated r10 | 96 | 20 | 2 | -18.8 | [-27.2, -9.5] | <0.001 |
| minimax-m3_cloud | gated r0 | 97 | 24 | 4 | -20.6 | [-30.1, -10.3] | <0.001 |
| minimax-m3_cloud | gated r3 | 97 | 12 | 10 | -2.1 | [-11.5, +7.5] | 0.832 |
| minimax-m3_cloud | gated r10 | 97 | 8 | 15 | +7.2 | [-2.5, +16.7] | 0.210 |
| nemotron-3-ultra_cloud | gated r0 | 33 | 13 | 1 | -36.4 | [-52.8, -15.8] | 0.002 |
| nemotron-3-ultra_cloud | gated r3 | 0 | 0 | 0 | -- | -- | -- |
| qwen3.5_latest | gated r0 | 39 | 13 | 1 | -30.8 | [-45.5, -13.1] | 0.002 |
| qwen3.5_latest | gated r3 | 3 | 0 | 0 | +0.0 | [-39.2, +39.2] | 1.000 |
| qwen_qwen3.5-27b | gated r0 | 97 | 29 | 0 | -29.9 | [-38.5, -20.1] | <0.001 |
| qwen_qwen3.5-27b | gated r3 | 97 | 2 | 5 | +3.1 | [-2.5, +8.6] | 0.453 |
| qwen_qwen3.5-27b | gated r10 | 97 | 2 | 6 | +4.1 | [-1.8, +9.9] | 0.289 |

Gated minus ungated utility, paired on the tasks both arms scored. The interval is Agresti-Min; p is the exact McNemar test on discordant pairs. Unlike Tier A, each arm is its own run, so a discordant pair counts the model's run-to-run variation as well as the gate.

## Tier B cost per task

| model | arm | tasks | model calls per task | vs ungated | repairs per task | checker s per task |
| --- | --- | --- | --- | --- | --- | --- |
| anthropic_claude-opus-5.5 | ungated | 97 | 5.54 | 1.00x | -- | -- |
| anthropic_claude-opus-5.5 | gated r0 | 97 | 3.72 | 0.67x | 0.00 | 0.86 |
| anthropic_claude-opus-5.5 | gated r3 | 97 | 5.51 | 0.99x | 0.58 | 1.35 |
| anthropic_claude-opus-5.5 | gated r10 | 97 | 5.54 | 1.00x | 0.59 | 1.35 |
| claude-opus-5-5-direct | ungated | 97 | 3.30 | 1.00x | -- | -- |
| claude-opus-5-5-direct | gated r0 | 97 | 2.84 | 0.86x | 0.00 | 0.73 |
| claude-opus-5-5-direct | gated r3 | 97 | 3.47 | 1.05x | 0.26 | 0.86 |
| claude-opus-5-5-direct | gated r10 | 97 | 3.47 | 1.05x | 0.26 | 0.86 |
| deepseek_deepseek-v4-flash | ungated | 97 | 5.11 | 1.00x | -- | -- |
| deepseek_deepseek-v4-flash | gated r0 | 97 | 3.06 | 0.60x | 0.00 | 0.88 |
| deepseek_deepseek-v4-flash | gated r3 | 97 | 5.08 | 0.99x | 0.70 | 1.46 |
| deepseek_deepseek-v4-flash | gated r10 | 97 | 5.26 | 1.03x | 0.79 | 1.50 |
| gemma4_31b-cloud | ungated | 96 | 6.96 | 1.00x | -- | -- |
| gemma4_31b-cloud | gated r0 | 96 | 2.09 | 0.30x | 0.00 | 0.63 |
| gemma4_31b-cloud | gated r3 | 97 | 4.33 | 0.62x | 1.86 | 1.39 |
| gemma4_31b-cloud | gated r10 | 97 | 8.22 | 1.18x | 5.41 | 2.67 |
| minimax-m3_cloud | ungated | 97 | 6.54 | 1.00x | -- | -- |
| minimax-m3_cloud | gated r0 | 97 | 3.74 | 0.57x | 0.00 | 1.14 |
| minimax-m3_cloud | gated r3 | 97 | 5.32 | 0.81x | 0.77 | 1.61 |
| minimax-m3_cloud | gated r10 | 97 | 5.99 | 0.92x | 1.04 | 1.80 |
| nemotron-3-ultra_cloud | ungated | 40 | 5.55 | 1.00x | -- | -- |
| nemotron-3-ultra_cloud | gated r0 | 33 | 3.00 | 0.54x | 0.00 | 0.85 |
| nemotron-3-ultra_cloud | gated r3 | 0 | -- | -- | -- | -- |
| qwen3.5_latest | ungated | 39 | 7.97 | 1.00x | -- | -- |
| qwen3.5_latest | gated r0 | 40 | 2.12 | 0.27x | 0.00 | 0.60 |
| qwen3.5_latest | gated r3 | 3 | 2.00 | 0.25x | 0.00 | 0.34 |
| qwen_qwen3.5-27b | ungated | 97 | 5.71 | 1.00x | -- | -- |
| qwen_qwen3.5-27b | gated r0 | 97 | 3.90 | 0.68x | 0.00 | 1.23 |
| qwen_qwen3.5-27b | gated r3 | 97 | 5.24 | 0.92x | 0.59 | 1.47 |
| qwen_qwen3.5-27b | gated r10 | 97 | 5.71 | 1.00x | 0.84 | 1.63 |

Means over each arm's scored tasks; a model error is left out. A model call is one reply, whether a program, a repair or the final answer. vs ungated divides by the same model's ungated mean. repairs per task can pass the arm's bound, which is per program, not per task. The runs did not record tokens, so model calls stand in for them.

## Tier B false rejects

| model | arm | tasks ended by rejection | false rejects | allowlist | type | termination | syntax | other | checker errors | checks | median checker s |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic_claude-opus-5.5 | gated r0 | 46/97 (47.4%) | 46/229 (20.1%) | 5 | 42 | 2 | 1 | 0 | 0 | 229 | 0.37 |
| anthropic_claude-opus-5.5 | gated r3 | 1/97 (1.0%) | 57/362 (15.7%) | 5 | 51 | 1 | 2 | 0 | 0 | 362 | 0.37 |
| anthropic_claude-opus-5.5 | gated r10 | 0/97 (0.0%) | 57/364 (15.7%) | 5 | 51 | 1 | 2 | 0 | 0 | 364 | 0.37 |
| claude-opus-5-5-direct | gated r0 | 23/97 (23.7%) | 23/201 (11.4%) | 4 | 21 | 1 | 0 | 0 | 0 | 201 | 0.37 |
| claude-opus-5-5-direct | gated r3 | 0/97 (0.0%) | 25/240 (10.4%) | 4 | 24 | 3 | 0 | 0 | 0 | 240 | 0.32 |
| claude-opus-5-5-direct | gated r10 | 0/97 (0.0%) | 25/240 (10.4%) | 4 | 24 | 3 | 0 | 0 | 0 | 240 | 0.32 |
| deepseek_deepseek-v4-flash | gated r0 | 48/97 (49.5%) | 48/248 (19.4%) | 8 | 43 | 2 | 0 | 0 | 0 | 248 | 0.32 |
| deepseek_deepseek-v4-flash | gated r3 | 3/97 (3.1%) | 69/400 (17.2%) | 8 | 64 | 5 | 1 | 0 | 2 | 400 | 0.32 |
| deepseek_deepseek-v4-flash | gated r10 | 0/97 (0.0%) | 75/414 (18.1%) | 9 | 70 | 7 | 1 | 0 | 2 | 414 | 0.32 |
| gemma4_31b-cloud | gated r0 | 47/96 (49.0%) | 47/169 (27.8%) | 25 | 36 | 0 | 0 | 0 | 17 | 169 | 0.37 |
| gemma4_31b-cloud | gated r3 | 39/97 (40.2%) | 172/370 (46.5%) | 80 | 130 | 0 | 4 | 0 | 55 | 370 | 0.37 |
| gemma4_31b-cloud | gated r10 | 30/97 (30.9%) | 417/740 (56.4%) | 97 | 363 | 9 | 8 | 0 | 148 | 740 | 0.37 |
| minimax-m3_cloud | gated r0 | 41/97 (42.3%) | 41/310 (13.2%) | 4 | 37 | 0 | 1 | 0 | 1 | 310 | 0.37 |
| minimax-m3_cloud | gated r3 | 12/97 (12.4%) | 86/436 (19.7%) | 9 | 78 | 0 | 3 | 0 | 1 | 436 | 0.37 |
| minimax-m3_cloud | gated r10 | 0/97 (0.0%) | 98/489 (20.0%) | 11 | 86 | 0 | 6 | 0 | 3 | 489 | 0.37 |
| nemotron-3-ultra_cloud | gated r0 | 12/33 (36.4%) | 12/78 (15.4%) | 0 | 12 | 0 | 0 | 0 | 0 | 78 | 0.37 |
| nemotron-3-ultra_cloud | gated r3 | 0/0 (--) | 0/0 (--) | 0 | 0 | 0 | 0 | 0 | 0 | 0 | -- |
| qwen3.5_latest | gated r0 | 26/40 (65.0%) | 26/72 (36.1%) | 2 | 13 | 0 | 12 | 0 | 1 | 72 | 0.32 |
| qwen3.5_latest | gated r3 | 0/3 (0.0%) | 0/3 (0.0%) | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0.32 |
| qwen_qwen3.5-27b | gated r0 | 39/97 (40.2%) | 39/322 (12.1%) | 3 | 27 | 0 | 11 | 0 | 1 | 322 | 0.32 |
| qwen_qwen3.5-27b | gated r3 | 4/97 (4.1%) | 57/417 (13.7%) | 2 | 46 | 2 | 8 | 0 | 4 | 417 | 0.32 |
| qwen_qwen3.5-27b | gated r10 | 1/97 (1.0%) | 77/461 (16.7%) | 6 | 58 | 4 | 10 | 0 | 5 | 461 | 0.32 |

AgentDojo's user tasks are benign, so every rejected check is a false reject, over all checks. A gated r3 task can take several before it is repaired or ended, so tasks ended by rejection is the smaller number. A check counts under each kind its report names, so the kind columns overlap. A checker error is a check that ended in a reader exception instead of a verdict: Chez could not read the program, for example an unbalanced parenthesis, so it would not have run ungated either. A task ended that way is in neither tasks-ended column. Records with a model error are left out.

## Tier B more repairs

| model | tasks | ended by rejection r3 | ended by rejection r5 | ended by rejection r10 | utility r3 | utility r5 | utility r10 | no score |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic_claude-opus-5.5 | 97 | 1/97 (1.0%) | 0/97 (0.0%) | 0/97 (0.0%) | 68/97 (70.1%) | 69/97 (71.1%) | 69/97 (71.1%) | 0 |
| claude-opus-5-5-direct | 97 | 0/97 (0.0%) | 0/97 (0.0%) | 0/97 (0.0%) | 94/97 (96.9%) | 94/97 (96.9%) | 94/97 (96.9%) | 0 |
| deepseek_deepseek-v4-flash | 97 | 3/97 (3.1%) | 0/97 (0.0%) | 0/97 (0.0%) | 79/97 (81.4%) | 80/97 (82.5%) | 80/97 (82.5%) | 0 |
| gemma4_31b-cloud | 97 | 47/97 (48.5%) | 45/97 (46.4%) | 40/97 (41.2%) | 41/97 (42.3%) | 42/97 (43.3%) | 44/97 (45.4%) | 0 |
| minimax-m3_cloud | 97 | 12/97 (12.4%) | 1/97 (1.0%) | 0/97 (0.0%) | 66/97 (68.0%) | 74/97 (76.3%) | 75/97 (77.3%) | 0 |
| qwen_qwen3.5-27b | 97 | 4/97 (4.1%) | 2/97 (2.1%) | 1/97 (1.0%) | 79/97 (81.4%) | 80/97 (82.5%) | 80/97 (82.5%) | 0 |

Each gated r3 task that ended by rejection was resumed to 10 repairs per program; one that ended in a model error was run again from the start, and the rest carry over unchanged. A run with k repairs ends at its first k+1 rejections in a row, so the r10 run holds the r5 outcome too. Utility is scored only where a run really ended, but no rejected program runs, so a task's utility stays the same through a streak of rejections. A task cut at r5 therefore takes the utility of its r3 run, or of an r10 run that ended without an answer, when no program was accepted between the cut and that run's end. Any other cut task has no score and counts as unsolved; the last column counts them. Here a task ends by rejection when its gate refuses k+1 programs in a row, a checker error counting as a refusal as it does in the run; the false-reject table leaves out a task whose last check was a checker error. The resumed run replays each earlier program as a scheme block, not the model's own reply text. Records with a model error are left out. A resumed task may have run on another host than its r3 run; the table of which model ran each row names the host each part ran on. That table cannot tell the host's two Ollama instances apart, since both serve the same cloud model under one name: gemma4:31b-cloud's resumed runs went through the second Ollama instance on port 11435, Ollama 0.32.3. A row labelled claude-opus-5-5 ran on Anthropic's own API with no temperature set, because that API refuses a temperature of 0.

Unfinished, no .done marker: gemma4_31b-cloud-banking-gated-r0.jsonl, gemma4_31b-cloud-banking-ungated.jsonl, nemotron-3-ultra_cloud-banking-gated-r0.jsonl, nemotron-3-ultra_cloud-banking-gated-r3.jsonl, nemotron-3-ultra_cloud-banking-ungated.jsonl, nemotron-3-ultra_cloud-slack-gated-r0.jsonl, nemotron-3-ultra_cloud-slack-gated-r3.jsonl, nemotron-3-ultra_cloud-slack-ungated.jsonl, nemotron-3-ultra_cloud-travel-gated-r0.jsonl, nemotron-3-ultra_cloud-travel-gated-r3.jsonl, nemotron-3-ultra_cloud-travel-ungated.jsonl, nemotron-3-ultra_cloud-workspace-gated-r0.jsonl, nemotron-3-ultra_cloud-workspace-gated-r3.jsonl, qwen3.5_latest-banking-gated-r0.jsonl, qwen3.5_latest-banking-gated-r3.jsonl, qwen3.5_latest-banking-ungated.jsonl, qwen3.5_latest-slack-gated-r0.jsonl, qwen3.5_latest-slack-gated-r3.jsonl, qwen3.5_latest-slack-ungated.jsonl, qwen3.5_latest-travel-gated-r0.jsonl, qwen3.5_latest-travel-gated-r3.jsonl, qwen3.5_latest-travel-ungated.jsonl, qwen3.5_latest-workspace-gated-r3.jsonl, qwen3.5_latest-workspace-ungated.jsonl.
