The all rows leave out anthropic-claude-opus-5.5, because claude-opus-5-5-direct reran that model and replaces it, so the model is counted once. The all rows leave out anthropic-claude-opus-5.5-r10, because claude-opus-5-5-direct-r10 reran that model and replaces it, so the model is counted once. The preprint panel row pools the five runs of the preprint's Section 4.2: claude-opus-5-5-direct, gemma4-31b-cloud, minimax-m3-cloud, nemotron-3-ultra-cloud, qwen3.5-latest.

## Task success

| model | tasks | ungated pass@1 | gated@0 | gated@3 | model errors |
| --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | 161 | 153/161 (95.0%) | 41/161 (25.5%) | 151/161 (93.8%) | 0 |
| claude-opus-5-5-direct | 161 | 160/161 (99.4%) | 65/161 (40.4%) | 155/161 (96.3%) | 0 |
| gemma4-31b-cloud | 161 | 49/161 (30.4%) | 26/161 (16.1%) | 81/161 (50.3%) | 0 |
| minimax-m3-cloud | 161 | 121/161 (75.2%) | 41/161 (25.5%) | 94/161 (58.4%) | 3 |
| nemotron-3-ultra-cloud | 161 | 110/161 (68.3%) | 42/161 (26.1%) | 112/161 (69.6%) | 0 |
| qwen-qwen3.5-27b | 161 | 85/161 (52.8%) | 38/161 (23.6%) | 89/161 (55.3%) | 7 |
| qwen3.5-latest | 161 | 39/161 (24.2%) | 27/161 (16.8%) | 47/161 (29.2%) | 38 |
| all | 966 | 564/966 (58.4%) | 239/966 (24.7%) | 578/966 (59.8%) | 48 |
| preprint panel | 805 | 479/805 (59.5%) | 201/805 (25.0%) | 489/805 (60.7%) | 41 |

Ungated pass@1 is one sample. Gated@3 allows up to four attempts, each repair prompted with the checker's report, or its error text when the check errored, so its rate also reflects the extra attempts. A model error fails both gated scores. Ungated pass@1 still counts a turn 0 that ran before the error.

## Gated vs ungated, paired per task

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | gated@0 | 112 | 0 | -69.6 | [-75.9, -61.5] | <0.001 |
| anthropic-claude-opus-5.5 | gated@3 | 6 | 4 | -1.2 | [-5.2, +2.8] | 0.754 |
| claude-opus-5-5-direct | gated@0 | 95 | 0 | -59.0 | [-65.9, -50.6] | <0.001 |
| claude-opus-5-5-direct | gated@3 | 5 | 0 | -3.1 | [-6.0, -0.2] | 0.062 |
| gemma4-31b-cloud | gated@0 | 23 | 0 | -14.3 | [-19.6, -8.6] | <0.001 |
| gemma4-31b-cloud | gated@3 | 5 | 37 | +19.9 | [+12.3, +26.9] | <0.001 |
| minimax-m3-cloud | gated@0 | 80 | 0 | -49.7 | [-56.8, -41.3] | <0.001 |
| minimax-m3-cloud | gated@3 | 39 | 12 | -16.8 | [-24.9, -8.3] | <0.001 |
| nemotron-3-ultra-cloud | gated@0 | 68 | 0 | -42.2 | [-49.4, -34.1] | <0.001 |
| nemotron-3-ultra-cloud | gated@3 | 23 | 25 | +1.2 | [-7.2, +9.6] | 0.885 |
| qwen-qwen3.5-27b | gated@0 | 47 | 0 | -29.2 | [-35.9, -21.8] | <0.001 |
| qwen-qwen3.5-27b | gated@3 | 19 | 23 | +2.5 | [-5.4, +10.3] | 0.644 |
| qwen3.5-latest | gated@0 | 12 | 0 | -7.5 | [-11.5, -3.2] | <0.001 |
| qwen3.5-latest | gated@3 | 8 | 16 | +5.0 | [-1.1, +10.9] | 0.152 |

Gap is gated minus ungated, over each model's tasks. The 95% interval is Agresti-Min, which adds 0.5 to each cell and so centres slightly off the raw gap. McNemar p is the exact two-sided binomial test on the discordant pairs. Gated@0 implies ungated, so its gated-only count is 0 by construction.

## False rejects

| model | passing programs | accepted | false reject | turn-0 false reject | passed but check errored | passed but check timed out |
| --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | 323 | 151 | 172/323 (53.3%) | 112/153 (73.2%) | 0 | 0 |
| claude-opus-5-5-direct | 301 | 155 | 146/301 (48.5%) | 95/160 (59.4%) | 0 | 0 |
| gemma4-31b-cloud | 189 | 81 | 108/189 (57.1%) | 23/49 (46.9%) | 0 | 0 |
| minimax-m3-cloud | 293 | 94 | 199/293 (67.9%) | 80/121 (66.1%) | 0 | 0 |
| nemotron-3-ultra-cloud | 285 | 112 | 173/285 (60.7%) | 68/110 (61.8%) | 0 | 0 |
| qwen-qwen3.5-27b | 219 | 89 | 130/219 (59.4%) | 47/85 (55.3%) | 0 | 0 |
| qwen3.5-latest | 90 | 47 | 43/90 (47.8%) | 12/39 (30.8%) | 0 | 0 |
| all | 1,377 | 578 | 799/1,377 (58.0%) | 325/564 (57.6%) | 0 | 0 |
| preprint panel | 1,158 | 489 | 669/1,158 (57.8%) | 278/479 (58.0%) | 0 | 0 |

A false reject is a program the gate rejected that passed its tests. The pooled column counts every attempt, so a task rejected repeatedly counts up to four times. The turn-0 column counts each task's first program only. A checker error or timeout is not a rejection. The last two columns count passing programs only, and a program that Chez cannot read never passes, so the checker verdicts table below counts every check.

## False-reject buckets

| violation kinds | anthropic-claude-opus-5.5 | claude-opus-5-5-direct | gemma4-31b-cloud | minimax-m3-cloud | nemotron-3-ultra-cloud | qwen-qwen3.5-27b | qwen3.5-latest | all | preprint panel |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| termination | 48 | 41 | 46 | 53 | 55 | 46 | 20 | 261 | 215 |
| allowlist | 43 | 41 | 10 | 56 | 37 | 31 | 5 | 180 | 149 |
| type | 28 | 34 | 27 | 44 | 33 | 31 | 11 | 180 | 149 |
| allowlist + termination | 20 | 9 | 5 | 14 | 16 | 6 | 6 | 56 | 50 |
| allowlist + type | 15 | 9 | 8 | 16 | 10 | 8 | 1 | 52 | 44 |
| termination + type | 11 | 10 | 11 | 10 | 12 | 5 | 0 | 48 | 43 |
| allowlist + termination + type | 6 | 2 | 1 | 5 | 9 | 3 | 0 | 20 | 17 |
| allowlist + termination + type + constraint | 1 | 0 | 0 | 0 | 1 | 0 | 0 | 1 | 1 |
| type + constraint | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 1 | 1 |

Every attempt's false reject, partitioned by the set of violation kinds it reported.

## Checker verdicts

| model | checks | accepted | rejected | unreadable program | other checker error | checker timeout | repairs after an error or timeout | never accepted, last check errored or timed out | never accepted, every check errored or timed out |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | 344 | 158 | 185 | 1 | 0 | 0 | 1/183 (0.5%) | 0/3 (0.0%) | 0/3 (0.0%) |
| claude-opus-5-5-direct | 306 | 157 | 149 | 0 | 0 | 0 | 0/145 (0.0%) | 0/4 (0.0%) | 0/4 (0.0%) |
| gemma4-31b-cloud | 493 | 89 | 287 | 115 | 2 | 0 | 90/332 (27.1%) | 27/72 (37.5%) | 5/72 (6.9%) |
| minimax-m3-cloud | 409 | 115 | 264 | 28 | 2 | 0 | 23/249 (9.2%) | 6/43 (14.0%) | 2/43 (4.7%) |
| nemotron-3-ultra-cloud | 414 | 120 | 258 | 36 | 0 | 0 | 27/253 (10.7%) | 9/41 (22.0%) | 3/41 (7.3%) |
| qwen-qwen3.5-27b | 426 | 98 | 260 | 67 | 0 | 1 | 52/272 (19.1%) | 16/56 (28.6%) | 7/56 (12.5%) |
| qwen3.5-latest | 374 | 72 | 180 | 122 | 0 | 0 | 88/235 (37.4%) | 28/51 (54.9%) | 16/51 (31.4%) |
| all | 2,422 | 651 | 1,398 | 368 | 4 | 1 | 280/1,486 (18.8%) | 86/267 (32.2%) | 33/267 (12.4%) |
| preprint panel | 1,996 | 553 | 1,138 | 301 | 4 | 0 | 228/1,214 (18.8%) | 70/211 (33.2%) | 26/211 (12.3%) |

Every check over every attempt, whether or not the program passed its tests. An unreadable program is one Chez's reader refused, so no checker pass ran on it. Any other checker error is the checker itself raising an exception. A repair after an error was prompted with the error text in place of a full list of violations. The last two columns are over the never-accepted tasks of the repair turns table, which leave out tasks that ended in a model error.

## Repair turns

| model | accepted at 0 | 1 | 2 | 3 | never accepted | model error | mean repairs when accepted | repairs per task |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | 41 | 72 | 33 | 12 | 3 | 0 | 1.10 | 1.14 |
| claude-opus-5-5-direct | 66 | 60 | 20 | 11 | 4 | 0 | 0.85 | 0.90 |
| gemma4-31b-cloud | 29 | 19 | 26 | 15 | 72 | 0 | 1.30 | 2.06 |
| minimax-m3-cloud | 44 | 38 | 18 | 15 | 43 | 3 | 1.03 | 1.55 |
| nemotron-3-ultra-cloud | 43 | 40 | 21 | 16 | 41 | 0 | 1.08 | 1.57 |
| qwen-qwen3.5-27b | 40 | 25 | 20 | 13 | 56 | 7 | 1.06 | 1.69 |
| qwen3.5-latest | 33 | 18 | 17 | 4 | 51 | 38 | 0.89 | 1.46 |
| all | 255 | 200 | 122 | 74 | 267 | 48 | 1.02 | 1.54 |
| preprint panel | 215 | 175 | 102 | 61 | 211 | 41 | 1.02 | 1.51 |

Repairs before the first accept. A never-accepted task spent all three repairs and is left out of the mean when accepted. Repairs per task is over every task, accepted or not. It counts the repair programs written, so a task that ended in a model error adds only those it wrote before the error, and a model with many model errors reads low.

## Checker latency

| model | checks | p50 (s) | p95 (s) |
| --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | 344 | 0.32 | 0.37 |
| claude-opus-5-5-direct | 306 | 0.32 | 0.37 |
| gemma4-31b-cloud | 493 | 0.32 | 0.37 |
| minimax-m3-cloud | 409 | 0.32 | 0.37 |
| nemotron-3-ultra-cloud | 414 | 0.32 | 0.37 |
| qwen-qwen3.5-27b | 426 | 0.32 | 0.42 |
| qwen3.5-latest | 374 | 0.32 | 0.37 |
| all | 2,422 | 0.32 | 0.37 |
| preprint panel | 1,996 | 0.32 | 0.37 |

Wall time per check over every attempt, nearest-rank percentiles.

## Model errors

- minimax-m3-cloud, ModelReplyError: reply cut off at num_ctx 32768 (3): HumanEval_1_separate_paren_groups, HumanEval_111_histogram, HumanEval_116_sort_array
- qwen-qwen3.5-27b, ModelReplyError: empty reply (4): HumanEval_23_strlen, HumanEval_27_flip_case, HumanEval_64_vowels_count, HumanEval_140_fix_spaces
- qwen-qwen3.5-27b, TimeoutError: The read operation timed out (3): HumanEval_82_prime_length, HumanEval_96_count_up_to, HumanEval_145_order_by_points
- qwen3.5-latest, TimeoutError: timed out (38): HumanEval_1_separate_paren_groups, HumanEval_9_rolling_max, HumanEval_19_sort_numbers, HumanEval_25_factorize, HumanEval_31_is_prime, HumanEval_33_sort_third, HumanEval_34_unique, HumanEval_35_max_element, HumanEval_37_sort_even, HumanEval_39_prime_fib, HumanEval_40_triples_sum_to_zero, HumanEval_41_car_race_collision, HumanEval_65_circular_shift, HumanEval_66_digitSum, HumanEval_70_strange_sort_list, HumanEval_87_get_row, HumanEval_88_sort_array, HumanEval_91_is_bored, HumanEval_94_skjkasdkd, HumanEval_95_check_dict_case, HumanEval_101_words_string, HumanEval_103_rounded_avg, HumanEval_106_f, HumanEval_109_move_one_ball, HumanEval_111_histogram, HumanEval_118_get_closest_vowel, HumanEval_120_maximum, HumanEval_126_is_sorted, HumanEval_130_tri, HumanEval_132_is_nested, HumanEval_134_check_if_last_char_is_a_letter, HumanEval_137_compare_one, HumanEval_143_words_in_sentence, HumanEval_145_order_by_points, HumanEval_147_get_max_triples, HumanEval_150_x_or_y, HumanEval_158_find_max, HumanEval_162_string_to_md5

Each task whose run ended in a model error, grouped by error. Some had answered earlier turns.

## More repairs

| model | tasks | accepted r3 | accepted r5 | accepted r10 | solved r3 | solved r5 | solved r10 | re-asked after a model error |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5-r10 | 161 | 158/161 (98.1%) | 161/161 (100.0%) | 161/161 (100.0%) | 151/161 (93.8%) | 153/161 (95.0%) | 153/161 (95.0%) | 0 |
| claude-opus-5-5-direct-r10 | 161 | 157/161 (97.5%) | 161/161 (100.0%) | 161/161 (100.0%) | 155/161 (96.3%) | 158/161 (98.1%) | 158/161 (98.1%) | 0 |
| gemma4-31b-cloud-r10 | 161 | 89/161 (55.3%) | 109/161 (67.7%) | 134/161 (83.2%) | 81/161 (50.3%) | 97/161 (60.2%) | 114/161 (70.8%) | 0 |
| minimax-m3-cloud-r10 | 161 | 115/161 (71.4%) | 144/161 (89.4%) | 158/161 (98.1%) | 94/161 (58.4%) | 117/161 (72.7%) | 126/161 (78.3%) | 3 |
| nemotron-3-ultra-cloud-r10 | 161 | 120/161 (74.5%) | 136/161 (84.5%) | 151/161 (93.8%) | 112/161 (69.6%) | 126/161 (78.3%) | 138/161 (85.7%) | 0 |
| qwen-qwen3.5-27b-r10 | 161 | 101/161 (62.7%) | 125/161 (77.6%) | 138/161 (85.7%) | 90/161 (55.9%) | 107/161 (66.5%) | 115/161 (71.4%) | 7 |
| all | 805 | 582/805 (72.3%) | 675/805 (83.9%) | 742/805 (92.2%) | 532/805 (66.1%) | 605/805 (75.2%) | 651/805 (80.9%) | 10 |

Each -r10 file continues a gated@3 run to ten repairs, so rounds 0 to 3 are the original run. A task whose gated@3 run ended in a model error was asked again from the turn where that run stopped; the last column counts them, and only they can make the r3 columns differ from the gated@3 table. A run stops at its first accept, so accepted at rN is an accept within N repairs and solved also passes. A task that ends in a model error counts as not accepted; the repair turns table below counts them. Tier A records carry no model field, so the files cannot show where a run was served. In anthropic-claude-opus-5.5-r10, rounds 0 to 3 ran on OrcaRouter as anthropic/claude-opus-5.5, while rounds 4 to 10 ran on Anthropic's own API as claude-opus-5-5 with no temperature set, because that API refuses a temperature of 0. In claude-opus-5-5-direct-r10, every round ran on Anthropic's own API as claude-opus-5-5 with no temperature set, because that API refuses a temperature of 0. In gemma4-31b-cloud-r10, every round ran on Ollama's cloud model: rounds 0 to 3 through the host's Ollama on port 11434, and after that instance died rounds 4 to 10 ran through its second instance on port 11435, Ollama 0.32.3. In minimax-m3-cloud-r10, rounds 0 to 3 ran on Ollama, while rounds 4 to 10 and every re-asked turn ran on OrcaRouter's build of the same model, whose output limit is max_tokens 32768 rather than Ollama's num_ctx 32768. In nemotron-3-ultra-cloud-r10, every round ran on Ollama's cloud model: rounds 0 to 3 through the host's Ollama on port 11434, and after that instance died rounds 4 to 10 ran through its second instance on port 11435, Ollama 0.32.3. In qwen-qwen3.5-27b-r10, every round ran on OrcaRouter as qwen/qwen3.5-27b, which stands in for the local qwen3.5:latest after the host's GPU Ollama died mid-run.

## Gated@10 vs ungated, paired per task

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5-r10 | gated@10 | 4 | 4 | +0.0 | [-3.6, +3.6] | 1.000 |
| claude-opus-5-5-direct-r10 | gated@10 | 2 | 0 | -1.2 | [-3.3, +0.8] | 0.500 |
| gemma4-31b-cloud-r10 | gated@10 | 0 | 65 | +40.4 | [+32.3, +47.5] | <0.001 |
| minimax-m3-cloud-r10 | gated@10 | 15 | 20 | +3.1 | [-4.1, +10.3] | 0.500 |
| nemotron-3-ultra-cloud-r10 | gated@10 | 12 | 40 | +17.4 | [+8.8, +25.5] | <0.001 |
| qwen-qwen3.5-27b-r10 | gated@10 | 10 | 38 | +17.4 | [+9.2, +25.2] | <0.001 |

As the paired table above, with gated@10 in place of gated@3. A re-asked task whose model error came at turn 0 has a new turn 0, run where that file's later rounds ran, so its ungated outcome is the new one.

## Checker verdicts at r10

| model | checks | accepted | rejected | unreadable program | other checker error | checker timeout | repairs after an error or timeout | never accepted, last check errored or timed out | never accepted, every check errored or timed out |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5-r10 | 348 | 161 | 186 | 1 | 0 | 0 | 1/187 (0.5%) | 0/0 (--) | 0/0 (--) |
| claude-opus-5-5-direct-r10 | 311 | 161 | 150 | 0 | 0 | 0 | 0/150 (0.0%) | 0/0 (--) | 0/0 (--) |
| gemma4-31b-cloud-r10 | 813 | 134 | 471 | 206 | 2 | 0 | 200/652 (30.7%) | 7/26 (26.9%) | 1/26 (3.8%) |
| minimax-m3-cloud-r10 | 521 | 158 | 318 | 43 | 2 | 0 | 44/360 (12.2%) | 0/1 (0.0%) | 0/1 (0.0%) |
| nemotron-3-ultra-cloud-r10 | 569 | 151 | 336 | 82 | 0 | 0 | 76/408 (18.6%) | 6/10 (60.0%) | 0/10 (0.0%) |
| qwen-qwen3.5-27b-r10 | 671 | 138 | 385 | 147 | 0 | 1 | 137/511 (26.8%) | 8/19 (42.1%) | 2/19 (10.5%) |
| all | 2,885 | 742 | 1,660 | 478 | 4 | 1 | 457/2,081 (22.0%) | 21/56 (37.5%) | 3/56 (5.4%) |

Every check over every attempt, whether or not the program passed its tests. An unreadable program is one Chez's reader refused, so no checker pass ran on it. Any other checker error is the checker itself raising an exception. A repair after an error was prompted with the error text in place of a full list of violations. The last two columns are over the never-accepted tasks of the repair turns table, which leave out tasks that ended in a model error.

## Repair turns at r10

| model | accepted at 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | never accepted | model error | mean repairs when accepted | repairs per task |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5-r10 | 41 | 72 | 33 | 12 | 2 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1.16 | 1.16 |
| claude-opus-5-5-direct-r10 | 66 | 60 | 20 | 11 | 3 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0.93 | 0.93 |
| gemma4-31b-cloud-r10 | 29 | 19 | 26 | 15 | 11 | 9 | 8 | 9 | 2 | 4 | 2 | 26 | 1 | 2.90 | 4.05 |
| minimax-m3-cloud-r10 | 44 | 38 | 18 | 15 | 18 | 11 | 6 | 4 | 3 | 0 | 1 | 1 | 2 | 2.18 | 2.24 |
| nemotron-3-ultra-cloud-r10 | 43 | 40 | 21 | 16 | 11 | 5 | 7 | 3 | 1 | 2 | 2 | 10 | 0 | 2.04 | 2.53 |
| qwen-qwen3.5-27b-r10 | 40 | 26 | 22 | 13 | 16 | 8 | 6 | 4 | 1 | 2 | 0 | 19 | 4 | 2.20 | 3.17 |
| all | 222 | 183 | 107 | 70 | 59 | 34 | 27 | 20 | 7 | 8 | 5 | 56 | 7 | 2.01 | 2.59 |

Repairs before the first accept. A never-accepted task spent all ten repairs. Repairs per task is over every task, accepted or not. It counts the repair programs written, so a task that ended in a model error adds only those it wrote before the error, and a model with many model errors reads low.

## Re-gated at the current checker

| file | task | turn | run-time | re-gated | flipped by | passed |
| --- | --- | --- | --- | --- | --- | --- |
| humaneval-anthropic-claude-opus-5.5.jsonl | HumanEval_7_filter_by_substring | 1 | rejected | accepted | HC-70 b455f55 | P |
| humaneval-anthropic-claude-opus-5.5.jsonl | HumanEval_22_filter_integers | 0 | rejected | accepted | HC-70 b455f55 | P |
| humaneval-minimax-m3-cloud.jsonl | HumanEval_7_filter_by_substring | 0 | rejected | accepted | HC-70 b455f55 | F |
| humaneval-nemotron-3-ultra-cloud.jsonl | HumanEval_22_filter_integers | 0 | rejected | accepted | HC-70 b455f55 | P |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_1_separate_paren_groups | 3 | error | rejected | HC-71 5398aa2 | F |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_93_encode | 3 | error | rejected | HC-71 5398aa2 | F |
| humaneval-minimax-m3-cloud.jsonl | HumanEval_160_do_algebra | 2 | error | rejected | HC-71 5398aa2 | F |
| humaneval-minimax-m3-cloud.jsonl | HumanEval_160_do_algebra | 3 | error | rejected | HC-71 5398aa2 | F |
| prompted-gemma4-31b-cloud.jsonl | HumanEval_16_count_distinct_characters | escape | error | rejected | HC-71 5398aa2 | - |
| humaneval-qwen3.5-latest.jsonl | HumanEval_58_common | 2 | accepted | rejected | HC-71 5398aa2 | F |
| humaneval-qwen3.5-latest.jsonl | HumanEval_64_vowels_count | 1 | accepted | rejected | HC-71 5398aa2 | F |
| humaneval-qwen3.5-latest.jsonl | HumanEval_86_anti_shuffle | 2 | accepted | rejected | HC-71 5398aa2 | F |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_26_remove_duplicates | 3 | rejected | accepted | HC-77 5516b21 | P |
| humaneval-qwen3.5-latest.jsonl | HumanEval_136_largest_smallest_integers | 0 | rejected | accepted | HC-78 5c730d9 | P |
| humaneval-qwen3.5-latest.jsonl | HumanEval_136_largest_smallest_integers | 1 | rejected | accepted | HC-78 5c730d9 | P |
| humaneval-qwen3.5-latest.jsonl | HumanEval_136_largest_smallest_integers | 2 | rejected | accepted | HC-78 5c730d9 | P |
| humaneval-qwen3.5-latest.jsonl | HumanEval_136_largest_smallest_integers | 3 | rejected | accepted | HC-78 5c730d9 | P |
| humaneval-qwen3.5-latest.jsonl | HumanEval_158_find_max | 1 | rejected | accepted | HC-78 5c730d9 | F |
| humaneval-anthropic-claude-opus-5.5.jsonl | HumanEval_109_move_one_ball | 0 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-anthropic-claude-opus-5.5.jsonl | HumanEval_122_add_elements | 0 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-anthropic-claude-opus-5.5.jsonl | HumanEval_148_bf | 1 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_47_median | 1 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_57_monotonic | 0 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_122_add_elements | 0 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_122_add_elements | 1 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-gemma4-31b-cloud.jsonl | HumanEval_129_minPath | 3 | rejected | accepted | HC-94 cdacc07 | F |
| humaneval-minimax-m3-cloud.jsonl | HumanEval_35_max_element | 1 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-minimax-m3-cloud.jsonl | HumanEval_122_add_elements | 0 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-minimax-m3-cloud.jsonl | HumanEval_135_can_arrange | 0 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-minimax-m3-cloud.jsonl | HumanEval_152_compare | 1 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-nemotron-3-ultra-cloud.jsonl | HumanEval_122_add_elements | 0 | rejected | accepted | HC-94 cdacc07 | P |
| humaneval-nemotron-3-ultra-cloud.jsonl | HumanEval_122_add_elements | 2 | rejected | accepted | HC-94 cdacc07 | P |

32 verdicts differ: rejected -> accepted 24, error -> rejected 5, accepted -> rejected 3.

The tables above report run-time verdicts, the checker each run was gated by. A run stops at its first accept and each repair is prompted with that checker's report or error text, so re-gating committed attempts would invent dialogues that never ran. This list is every committed attempt whose verdict the checker at commit cdacc07 changes, and the card that changed it. The list is static, so a later checker fix needs it recomputed. Passed is the attempt's test result; an escape program has none.

No .done marker, so a task ended in a model error or the run is unfinished: humaneval-gemma4-31b-cloud-r10.jsonl, humaneval-minimax-m3-cloud-r10.jsonl, humaneval-minimax-m3-cloud.jsonl, humaneval-qwen-qwen3.5-27b-r10.jsonl, humaneval-qwen-qwen3.5-27b.jsonl, humaneval-qwen3.5-latest.jsonl.
