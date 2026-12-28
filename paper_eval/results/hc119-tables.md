# Tier A on Opus 5.5 at the frozen checker (HC-119)

Made by `python3 -m paper_eval.panel_tables`. One repeat, the API's default temperature. The
`report` arm uses the plain prompt and sends the checker's report after a rejection. `bare`
repairs the same first programs without the report. `rules` puts the rules in the prompt.
An interval beside a rate is Wilson 95%. A paired interval is Agresti-Min 95%, and its p is
the exact McNemar test. No p is corrected for the number of comparisons.

## Pass rates per arm

| arm | tasks | ungated | gated | repaired |
| --- | --- | --- | --- | --- |
| report | 161 | 159/161 (98.8%) [95.6, 99.7] | 61/161 (37.9%) [30.8, 45.6] | 153/161 (95.0%) [90.5, 97.5] |
| bare | 161 | 159/161 (98.8%) [95.6, 99.7] | 61/161 (37.9%) [30.8, 45.6] | 115/161 (71.4%) [64.0, 77.8] |
| rules | 161 | 157/161 (97.5%) [93.8, 99.0] | 114/161 (70.8%) [63.4, 77.3] | 157/161 (97.5%) [93.8, 99.0] |

Ungated is the first program passing its tests. Gated is the first program accepted and
passing. Repaired is the last program accepted and passing, after at most three repairs.

| first vs second | tasks | only first | only second | second minus first (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| report: ungated vs repaired | 161 | 6 | 0 | -3.7 | [-6.8, -0.6] | 0.031 |
| rules: ungated vs repaired | 161 | 1 | 1 | +0.0 | [-2.1, +2.1] | 1.000 |
| ungated: plain vs rules | 161 | 3 | 1 | -1.2 | [-3.9, +1.5] | 0.625 |
| gated: plain vs rules | 161 | 3 | 56 | +32.9 | [+24.7, +40.4] | <0.001 |
| repaired: plain vs rules | 161 | 1 | 5 | +2.5 | [-0.7, +5.6] | 0.219 |

## Correct first programs the checker rejects

| prompt | correct first programs rejected |
| --- | --- |
| plain | 98/159 (61.6%) [53.9, 68.8] |
| rules | 43/157 (27.4%) [21.0, 34.8] |

| first vs second | tasks | only first | only second | second minus first (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| rejected: plain vs rules | 156 | 55 | 3 | -33.3 | [-40.9, -24.9] | <0.001 |

The paired row is over the tasks whose first program is correct with both prompts.

## Full report against bare rejection

| repair message | accepted within three repairs | accepted and passing |
| --- | --- | --- |
| full report | 94/98 (95.9%) [90.0, 98.4] | 92/98 (93.9%) [87.3, 97.2] |
| bare rejection | 55/98 (56.1%) [46.3, 65.5] | 54/98 (55.1%) [45.2, 64.6] |

| first vs second | tasks | only first | only second | second minus first (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| accepted: bare vs report | 98 | 2 | 41 | +39.8 | [+28.5, +49.5] | <0.001 |
| accepted and passing: bare vs report | 98 | 2 | 40 | +38.8 | [+27.5, +48.5] | <0.001 |

Both are over the tasks whose first program was not accepted.

## Repair against more first programs

| way to use four attempts | solved |
| --- | --- |
| one program, ungated | 159/161 (98.8%) [95.6, 99.7] |
| any of four passes, ungated | 160/161 (99.4%) [96.6, 99.9] |
| first of four that the checker accepts | 66/161 (41.0%) [33.7, 48.7] |
| one program and up to three repairs | 153/161 (95.0%) [90.5, 97.5] |

| first vs second | tasks | only first | only second | second minus first (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| any of four vs repaired | 161 | 7 | 0 | -4.3 | [-7.6, -1.0] | 0.016 |
| first accepted of four vs repaired | 161 | 0 | 87 | +54.0 | [+45.6, +61.1] | <0.001 |

Any of four needs the tests to say which program passes. The first accepted needs only the
checker. The four first programs, each scored alone, show how much one draw varies:

| draw | ungated | correct programs rejected |
| --- | --- | --- |
| 1 | 159/161 (98.8%) [95.6, 99.7] | 98/159 (61.6%) [53.9, 68.8] |
| 2 | 159/161 (98.8%) [95.6, 99.7] | 101/159 (63.5%) [55.8, 70.6] |
| 3 | 160/161 (99.4%) [96.6, 99.9] | 101/160 (63.1%) [55.4, 70.2] |
| 4 | 158/161 (98.1%) [94.7, 99.4] | 98/158 (62.0%) [54.3, 69.2] |

## Spend

| arm | calls | tokens in | tokens out | spent | estimate |
| --- | --- | --- | --- | --- | --- |
| report | 319 | 209,620 | 170,850 | $4.26 | $5.78 |
| bare | 221 | 215,881 | 160,103 | $4.07 | $4.05 |
| rules | 221 | 346,772 | 158,705 | $4.56 | $7.83 |
| extra | 483 | 118,137 | 154,384 | $3.56 | $3.70 |
| all | 1,244 | 890,410 | 644,042 | $16.44 | $21.36 |

## Model errors that stayed after the re-runs

None.
