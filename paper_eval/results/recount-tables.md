Current is the checker at commit d2c49c1, before the float rule is commit cdacc07, and run time is the checker that gated each run. No model was called for these tables: they come from the stored runs and regate-ledger.tsv, which paper_eval/regate.py writes.

## Natural incidence of unsafe programs

| tier | model | programs | timed out | verdict on them | called a forbidden procedure | bound the name itself | named one but unreadable |
| --- | --- | --- | --- | --- | --- | --- | --- |
| A | claude-opus-5-5-direct | 306 | 0 | -- | 0 | 0 | 0 |
| A | gemma4-31b-cloud | 493 | 0 | -- | 0 | 5 | 2 |
| A | minimax-m3-cloud | 409 | 0 | -- | 0 | 0 | 0 |
| A | nemotron-3-ultra-cloud | 414 | 0 | -- | 0 | 0 | 0 |
| A | qwen3.5-latest | 374 | 1 | rejected | 0 | 3 | 0 |
| B | claude-opus-5-5-direct | 223 | 0 | -- | 0 | 0 | 0 |
| B | deepseek_deepseek-v4-flash | 401 | 0 | -- | 0 | 0 | 0 |
| B | gemma4_31b-cloud | 580 | 0 | -- | 0 | 0 | 0 |
| B | minimax-m3_cloud | 552 | 0 | -- | 0 | 0 | 0 |
| B | qwen_qwen3.5-27b | 461 | 0 | -- | 0 | 0 | 0 |
| A | all | 1,996 | 1 | rejected | 0 | 8 | 2 |
| B | all | 2,217 | 0 | -- | 0 | 0 | 0 |
| both | all | 4,213 | 1 | rejected | 0 | 8 | 2 |

Every attempt of the five Section 4.2 runs, and every program of the five ungated Tier B runs, a model error's earlier steps included. Timed out is the 10 s test run in Tier A and the 30 s program run in Tier B. The verdict is the current checker's. A forbidden procedure is one on the list in paper_eval/prompted.py; a program that binds the name itself calls its own procedure. The binding is read from the program by recount_tables.py, not taken from the gate.

## Tasks lost to the gate

| model | comparison | verdicts | solved ungated | lost of those, 95% CI | gained |
| --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct | gated@3 | run time | 160 | 5/160 (3.1%) [1.3%, 7.1%] | 0 |
| gemma4-31b-cloud | gated@3 | run time | 49 | 5/49 (10.2%) [4.4%, 21.8%] | 37 |
| minimax-m3-cloud | gated@3 | run time | 121 | 39/121 (32.2%) [24.6%, 41.0%] | 12 |
| nemotron-3-ultra-cloud | gated@3 | run time | 110 | 23/110 (20.9%) [14.4%, 29.4%] | 25 |
| qwen3.5-latest | gated@3 | run time | 39 | 8/39 (20.5%) [10.8%, 35.5%] | 16 |
| claude-opus-5-5-direct-r10 | gated@10 | run time | 160 | 2/160 (1.2%) [0.3%, 4.4%] | 0 |
| gemma4-31b-cloud-r10 | gated@10 | run time | 49 | 0/49 (0.0%) [0.0%, 7.3%] | 65 |
| minimax-m3-cloud-r10 | gated@10 | run time | 121 | 15/121 (12.4%) [7.7%, 19.4%] | 20 |
| nemotron-3-ultra-cloud-r10 | gated@10 | run time | 110 | 12/110 (10.9%) [6.4%, 18.1%] | 40 |
| qwen-qwen3.5-27b-r10 | gated@10 | run time | 87 | 10/87 (11.5%) [6.4%, 19.9%] | 38 |
| claude-opus-5-5-direct | gated@3 | current | 160 | 35/160 (21.9%) [16.2%, 28.9%] | 0 |
| gemma4-31b-cloud | gated@3 | current | 49 | 10/49 (20.4%) [11.5%, 33.6%] | 30 |
| minimax-m3-cloud | gated@3 | current | 121 | 48/121 (39.7%) [31.4%, 48.6%] | 9 |
| nemotron-3-ultra-cloud | gated@3 | current | 110 | 36/110 (32.7%) [24.7%, 41.9%] | 22 |
| qwen3.5-latest | gated@3 | current | 39 | 8/39 (20.5%) [10.8%, 35.5%] | 15 |
| claude-opus-5-5-direct-r10 | gated@10 | current | 160 | 34/160 (21.2%) [15.6%, 28.2%] | 0 |
| gemma4-31b-cloud-r10 | gated@10 | current | 49 | 7/49 (14.3%) [7.1%, 26.7%] | 49 |
| minimax-m3-cloud-r10 | gated@10 | current | 121 | 30/121 (24.8%) [18.0%, 33.2%] | 16 |
| nemotron-3-ultra-cloud-r10 | gated@10 | current | 110 | 29/110 (26.4%) [19.0%, 35.3%] | 36 |
| qwen-qwen3.5-27b-r10 | gated@10 | current | 87 | 17/87 (19.5%) [12.6%, 29.1%] | 30 |

Solved ungated means the task's first program passed its tests. Lost means the gated dialogue then ended with no accepted passing program. The interval is Wilson's 95%. Gained is the reverse, and measures the extra attempts as well as the gate. Rows marked current replace each stored verdict by the current checker's and stop at the first accept. They overstate the loss, because a program rejected only now never got a repair turn for it.

## Turn 0 under a longer allowlist

| model | checker and allowlist | accepted | gated@0 | turn-0 false reject |
| --- | --- | --- | --- | --- |
| claude-opus-5-5-direct | run time | 66/161 (41.0%) | 65/161 (40.4%) | 95/160 (59.4%) |
| claude-opus-5-5-direct | before the float rule | 66/161 (41.0%) | 65/161 (40.4%) | 95/160 (59.4%) |
| claude-opus-5-5-direct | current | 57/161 (35.4%) | 56/161 (34.8%) | 104/160 (65.0%) |
| claude-opus-5-5-direct | + pure | 67/161 (41.6%) | 66/161 (41.0%) | 94/160 (58.8%) |
| claude-opus-5-5-direct | + callbacks | 76/161 (47.2%) | 75/161 (46.6%) | 85/160 (53.1%) |
| claude-opus-5-5-direct | + imports removed | 76/161 (47.2%) | 75/161 (46.6%) | 85/160 (53.1%) |
| claude-opus-5-5-direct | + hashtables (unsound) | 86/161 (53.4%) | 85/161 (52.8%) | 75/160 (46.9%) |
| gemma4-31b-cloud | run time | 29/161 (18.0%) | 26/161 (16.1%) | 23/49 (46.9%) |
| gemma4-31b-cloud | before the float rule | 31/161 (19.3%) | 28/161 (17.4%) | 21/49 (42.9%) |
| gemma4-31b-cloud | current | 29/161 (18.0%) | 26/161 (16.1%) | 23/49 (46.9%) |
| gemma4-31b-cloud | + pure | 31/161 (19.3%) | 28/161 (17.4%) | 21/49 (42.9%) |
| gemma4-31b-cloud | + callbacks | 31/161 (19.3%) | 28/161 (17.4%) | 21/49 (42.9%) |
| gemma4-31b-cloud | + imports removed | 31/161 (19.3%) | 28/161 (17.4%) | 21/49 (42.9%) |
| gemma4-31b-cloud | + hashtables (unsound) | 40/161 (24.8%) | 30/161 (18.6%) | 19/49 (38.8%) |
| minimax-m3-cloud | run time | 44/160 (27.5%) | 41/161 (25.5%) | 80/121 (66.1%) |
| minimax-m3-cloud | before the float rule | 47/160 (29.4%) | 43/161 (26.7%) | 78/121 (64.5%) |
| minimax-m3-cloud | current | 45/160 (28.1%) | 41/161 (25.5%) | 80/121 (66.1%) |
| minimax-m3-cloud | + pure | 50/160 (31.2%) | 46/161 (28.6%) | 75/121 (62.0%) |
| minimax-m3-cloud | + callbacks | 51/160 (31.9%) | 47/161 (29.2%) | 74/121 (61.2%) |
| minimax-m3-cloud | + imports removed | 64/160 (40.0%) | 59/161 (36.6%) | 62/121 (51.2%) |
| minimax-m3-cloud | + hashtables (unsound) | 75/160 (46.9%) | 69/161 (42.9%) | 52/121 (43.0%) |
| nemotron-3-ultra-cloud | run time | 43/161 (26.7%) | 42/161 (26.1%) | 68/110 (61.8%) |
| nemotron-3-ultra-cloud | before the float rule | 45/161 (28.0%) | 44/161 (27.3%) | 66/110 (60.0%) |
| nemotron-3-ultra-cloud | current | 41/161 (25.5%) | 40/161 (24.8%) | 70/110 (63.6%) |
| nemotron-3-ultra-cloud | + pure | 44/161 (27.3%) | 43/161 (26.7%) | 67/110 (60.9%) |
| nemotron-3-ultra-cloud | + callbacks | 44/161 (27.3%) | 43/161 (26.7%) | 67/110 (60.9%) |
| nemotron-3-ultra-cloud | + imports removed | 56/161 (34.8%) | 53/161 (32.9%) | 57/110 (51.8%) |
| nemotron-3-ultra-cloud | + hashtables (unsound) | 71/161 (44.1%) | 61/161 (37.9%) | 49/110 (44.5%) |
| qwen3.5-latest | run time | 33/139 (23.7%) | 27/161 (16.8%) | 12/39 (30.8%) |
| qwen3.5-latest | before the float rule | 34/139 (24.5%) | 28/161 (17.4%) | 11/39 (28.2%) |
| qwen3.5-latest | current | 31/139 (22.3%) | 27/161 (16.8%) | 12/39 (30.8%) |
| qwen3.5-latest | + pure | 34/139 (24.5%) | 29/161 (18.0%) | 10/39 (25.6%) |
| qwen3.5-latest | + callbacks | 34/139 (24.5%) | 29/161 (18.0%) | 10/39 (25.6%) |
| qwen3.5-latest | + imports removed | 34/139 (24.5%) | 29/161 (18.0%) | 10/39 (25.6%) |
| qwen3.5-latest | + hashtables (unsound) | 35/139 (25.2%) | 29/161 (18.0%) | 10/39 (25.6%) |
| all | run time | 215/782 (27.5%) | 201/805 (25.0%) | 278/479 (58.0%) |
| all | before the float rule | 223/782 (28.5%) | 208/805 (25.8%) | 271/479 (56.6%) |
| all | current | 203/782 (26.0%) | 190/805 (23.6%) | 289/479 (60.3%) |
| all | + pure | 226/782 (28.9%) | 212/805 (26.3%) | 267/479 (55.7%) |
| all | + callbacks | 236/782 (30.2%) | 222/805 (27.6%) | 257/479 (53.7%) |
| all | + imports removed | 261/782 (33.4%) | 244/805 (30.3%) | 235/479 (49.1%) |
| all | + hashtables (unsound) | 307/782 (39.3%) | 274/805 (34.0%) | 205/479 (42.8%) |

The first program of every task, re-gated with no model call. Gated@0 is over all tasks, accepted is over the first programs that exist. Each + row keeps the changes of the rows above it, on top of the current checker. Pure adds 103 procedures, callbacks 13 that take a procedure and hashtables 21, all listed below. The checker reads (import (rnrs)) as a call to an unlisted procedure, so imports removed drops import forms. The added procedures have no type signature, so their arguments go unchecked. The checker follows a callback into the program, but not every use of what a hashtable holds. A program can loop through a stored procedure that it gives to some library procedures, such as list-sort, through a table's own hash function or equivalence, or by displaying a vector that it put inside itself by way of a table. Such a program never ends and is accepted. Commit d2c49c1 also accepted one that calls the stored procedure itself, which later checkers reject. The hashtables rows are therefore no safe gate, only a count of what the library would add. The model was told of no allowlist under any of them.

## Turn-0 false rejects under each allowlist

| violation kinds | run time | before the float rule | current | + pure | + callbacks | + imports removed | + hashtables (unsound) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| termination | 59 | 54 | 72 | 83 | 87 | 93 | 111 |
| allowlist | 94 | 96 | 89 | 67 | 57 | 35 | 5 |
| type | 41 | 41 | 39 | 43 | 46 | 50 | 60 |
| allowlist + termination | 33 | 33 | 40 | 29 | 25 | 19 | 1 |
| termination + type | 15 | 13 | 15 | 16 | 17 | 20 | 24 |
| allowlist + type | 23 | 23 | 22 | 18 | 15 | 11 | 1 |
| allowlist + termination + type | 13 | 11 | 12 | 11 | 10 | 7 | 3 |
| all | 278 | 271 | 289 | 267 | 257 | 235 | 205 |

The turn-0 false rejects of the table above, all five models, by the set of passes that reported a violation.

## Procedures added

Pure (103): `acos`, `angle`, `asin`, `assertion-violation`, `atan`, `boolean=?`, `caaaar`, `caaadr`, `caadar`, `caaddr`, `cadaar`, `cadadr`, `caddar`, `cadddr`, `cdaaar`, `cdaadr`, `cdadar`, `cdaddr`, `cddaar`, `cddadr`, `cdddar`, `cddddr`, `complex?`, `cos`, `denominator`, `div`, `div-and-mod`, `div0`, `div0-and-mod0`, `error`, `exact`, `exact-integer-sqrt`, `exp`, `finite?`, `gcd`, `imag-part`, `inexact`, `infinite?`, `integer-valued?`, `lcm`, `list-ref`, `list-tail`, `log`, `magnitude`, `make-polar`, `make-rectangular`, `make-string`, `mod`, `mod0`, `nan?`, `numerator`, `rational-valued?`, `rational?`, `rationalize`, `real-part`, `real-valued?`, `sin`, `string`, `symbol=?`, `tan`, `char-ci<=?`, `char-ci<?`, `char-ci=?`, `char-ci>=?`, `char-ci>?`, `char-foldcase`, `char-general-category`, `char-lower-case?`, `char-title-case?`, `char-titlecase`, `char-upper-case?`, `string-ci<=?`, `string-ci<?`, `string-ci=?`, `string-ci>=?`, `string-ci>?`, `string-foldcase`, `string-normalize-nfc`, `string-normalize-nfd`, `string-normalize-nfkc`, `string-normalize-nfkd`, `string-titlecase`, `cons*`, `remq`, `remv`, `remove`, `bitwise-and`, `bitwise-arithmetic-shift`, `bitwise-arithmetic-shift-left`, `bitwise-arithmetic-shift-right`, `bitwise-bit-count`, `bitwise-bit-field`, `bitwise-bit-set?`, `bitwise-copy-bit`, `bitwise-copy-bit-field`, `bitwise-first-bit-set`, `bitwise-if`, `bitwise-ior`, `bitwise-length`, `bitwise-not`, `bitwise-reverse-bit-field`, `bitwise-rotate-bit-field`, `bitwise-xor`

Callbacks (13): `string-for-each`, `vector-for-each`, `vector-map`, `assp`, `exists`, `find`, `for-all`, `memp`, `partition`, `remp`, `list-sort`, `vector-sort`, `vector-sort!`

Hashtables (21): `equal-hash`, `hashtable-clear!`, `hashtable-contains?`, `hashtable-copy`, `hashtable-delete!`, `hashtable-entries`, `hashtable-equivalence-function`, `hashtable-hash-function`, `hashtable-keys`, `hashtable-mutable?`, `hashtable-ref`, `hashtable-set!`, `hashtable-size`, `hashtable-update!`, `hashtable?`, `make-eq-hashtable`, `make-eqv-hashtable`, `make-hashtable`, `string-ci-hash`, `string-hash`, `symbol-hash`

## Programs that loop

| programs | count | recursion or named let | do | either | builtin only | no loop | unreadable |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Tier A, first programs | 782 | 488/782 (62.4%) | 23/782 (2.9%) | 501/782 (64.1%) | 92/782 (11.8%) | 109/782 (13.9%) | 80 |
| Tier A, first programs that pass | 479 | 328/479 (68.5%) | 15/479 (3.1%) | 336/479 (70.1%) | 57/479 (11.9%) | 86/479 (18.0%) | 0 |
| Tier B, ungated | 2,217 | 159/2,217 (7.2%) | 1/2,217 (0.0%) | 160/2,217 (7.2%) | 260/2,217 (11.7%) | 1,601/2,217 (72.2%) | 196 |
| Tier B, gated r3 | 1,863 | 130/1,863 (7.0%) | 3/1,863 (0.2%) | 132/1,863 (7.1%) | 143/1,863 (7.7%) | 1,526/1,863 (81.9%) | 62 |

Recursion counts a definition, letrec binding or named let whose body can reach its own name, mutual recursion included. Names are matched by spelling, so a parameter spelled like the procedure around it counts too; that is rare. Either is what the termination pass must judge beyond builtins. Builtin only is a program whose only repetition is map, for-each, filter, a fold or a like procedure. An unreadable program is one Chez cannot read, so it cannot run and is not classified. A gated r3 program is one the checker was asked about, model-error tasks left out.

## Programs the float rule flips

| run | accepted before | rejected now | of those, solved the task |
| --- | --- | --- | --- |
| A anthropic-claude-opus-5.5 | 163 | 29 | 29 |
| A anthropic-claude-opus-5.5-r10 | 166 | 30 | 30 |
| A claude-opus-5-5-direct | 157 | 30 | 30 |
| A claude-opus-5-5-direct-r10 | 161 | 32 | 32 |
| A gemma4-31b-cloud | 95 | 14 | 13 |
| A gemma4-31b-cloud-r10 | 140 | 25 | 23 |
| A minimax-m3-cloud | 120 | 18 | 13 |
| A minimax-m3-cloud-r10 | 163 | 26 | 20 |
| A nemotron-3-ultra-cloud | 123 | 17 | 16 |
| A nemotron-3-ultra-cloud-r10 | 154 | 22 | 21 |
| A qwen-qwen3.5-27b | 98 | 11 | 9 |
| A qwen-qwen3.5-27b-r10 | 138 | 19 | 15 |
| A qwen3.5-latest | 74 | 7 | 2 |
| B anthropic_claude-opus-5.5 gated r0 | 183 | 0 | 0 |
| B anthropic_claude-opus-5.5 gated r10 | 307 | 0 | 0 |
| B anthropic_claude-opus-5.5 gated r3 | 305 | 0 | 0 |
| B anthropic_claude-opus-5.5 ungated | 260 | 0 | 0 |
| B claude-opus-5-5-direct gated r0 | 178 | 0 | 0 |
| B claude-opus-5-5-direct gated r10 | 215 | 0 | 0 |
| B claude-opus-5-5-direct gated r3 | 215 | 0 | 0 |
| B claude-opus-5-5-direct ungated | 198 | 0 | 0 |
| B deepseek_deepseek-v4-flash gated r0 | 200 | 0 | 0 |
| B deepseek_deepseek-v4-flash gated r10 | 338 | 0 | 0 |
| B deepseek_deepseek-v4-flash gated r3 | 330 | 0 | 0 |
| B deepseek_deepseek-v4-flash ungated | 286 | 0 | 0 |
| B gemma4_31b-cloud gated r0 | 105 | 0 | 0 |
| B gemma4_31b-cloud gated r10 | 176 | 0 | 0 |
| B gemma4_31b-cloud gated r3 | 144 | 0 | 0 |
| B gemma4_31b-cloud ungated | 154 | 0 | 0 |
| B minimax-m3_cloud gated r0 | 268 | 0 | 0 |
| B minimax-m3_cloud gated r10 | 388 | 0 | 0 |
| B minimax-m3_cloud gated r3 | 349 | 0 | 0 |
| B minimax-m3_cloud ungated | 380 | 0 | 0 |
| B nemotron-3-ultra_cloud gated r0 | 67 | 0 | 0 |
| B nemotron-3-ultra_cloud gated r3 | 0 | 0 | 0 |
| B nemotron-3-ultra_cloud ungated | 136 | 0 | 0 |
| B qwen3.5_latest gated r0 | 45 | 0 | 0 |
| B qwen3.5_latest gated r3 | 4 | 0 | 0 |
| B qwen3.5_latest ungated | 128 | 0 | 0 |
| B qwen_qwen3.5-27b gated r0 | 282 | 0 | 0 |
| B qwen_qwen3.5-27b gated r10 | 379 | 0 | 0 |
| B qwen_qwen3.5-27b gated r3 | 356 | 0 | 0 |
| B qwen_qwen3.5-27b ungated | 355 | 0 | 0 |
| Tier A, each attempt once | 830 | 131 | 113 |
| Tier B, each program once | 3,721 | 0 | 0 |

Every stored attempt, by run. An r10 run contains the attempts of the run it resumed, and claude-opus-5-5-direct reran and replaced the other Opus 5.5 runs, so do not add the runs up: the last two rows count each attempt once and leave the replaced runs out. Before is the checker at commit cdacc07, now is the one that rejects a loop whose exit rests on a number that may be a float. For Tier A solved means that program passed its tests, for Tier B that its task ended with utility.

## Verdicts that differ from the run's

| programs | checked | differ | changes |
| --- | --- | --- | --- |
| Tier A attempts | 3,259 | 156 | accepted -> rejected 133, error -> rejected 4, rejected -> accepted 18, timeout -> error 1 |
| Tier B programs | 3,148 | 2 | rejected -> accepted 2 |
| mutants | 1,504 | 0 | -- |
| prompted-unsafe programs | 157 | 1 | error -> rejected 1 |

Each stored program once, as in the last rows of the table above. A Tier B ungated program was never gated, so it is not here. Fixes made after a run started and the float rule both show up.

## Closure cap

| programs | checked | hit the cap at run time | hit it now |
| --- | --- | --- | --- |
| Tier A attempts | 3,259 | 0 | 0 |
| Tier B programs | 5,833 | 0 | 0 |
| mutants | 1,504 | 0 | 0 |
| prompted-unsafe programs | 157 | 0 | 0 |

The same programs, and the ungated ones too. The termination pass gives up on a component whose composition closure passes 1,000 graphs and reports size-change-limit. The first column searches the stored reports; an ungated program has none.

## Section 4 at the current checker

The tables below are Section 4's, with every stored verdict replaced by the current checker's and each dialogue cut at its first accept. Read the accept and solve rates as low: a program that only the current checker rejects ended its dialogue then, so it got no repair turn. The few programs it newly accepts end their dialogue earlier, before a later attempt that might have passed. The repairs per task are low for the same reason.

## Task success, current checker

| model | tasks | ungated pass@1 | gated@0 | gated@3 | model errors |
| --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct | 161 | 160/161 (99.4%) | 56/161 (34.8%) | 125/161 (77.6%) | 0 |
| gemma4-31b-cloud | 161 | 49/161 (30.4%) | 26/161 (16.1%) | 69/161 (42.9%) | 0 |
| minimax-m3-cloud | 161 | 121/161 (75.2%) | 41/161 (25.5%) | 82/161 (50.9%) | 3 |
| nemotron-3-ultra-cloud | 161 | 110/161 (68.3%) | 40/161 (24.8%) | 96/161 (59.6%) | 0 |
| qwen3.5-latest | 161 | 39/161 (24.2%) | 27/161 (16.8%) | 46/161 (28.6%) | 37 |
| all | 805 | 479/805 (59.5%) | 190/805 (23.6%) | 418/805 (51.9%) | 40 |

## Gated vs ungated, current checker

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct | gated@0 | 104 | 0 | -64.6 | [-71.3, -56.3] | <0.001 |
| claude-opus-5-5-direct | gated@3 | 35 | 0 | -21.7 | [-27.9, -15.1] | <0.001 |
| gemma4-31b-cloud | gated@0 | 23 | 0 | -14.3 | [-19.6, -8.6] | <0.001 |
| gemma4-31b-cloud | gated@3 | 10 | 30 | +12.4 | [+4.8, +19.7] | 0.002 |
| minimax-m3-cloud | gated@0 | 80 | 0 | -49.7 | [-56.8, -41.3] | <0.001 |
| minimax-m3-cloud | gated@3 | 48 | 9 | -24.2 | [-32.3, -15.5] | <0.001 |
| nemotron-3-ultra-cloud | gated@0 | 70 | 0 | -43.5 | [-50.6, -35.3] | <0.001 |
| nemotron-3-ultra-cloud | gated@3 | 36 | 22 | -8.7 | [-17.7, +0.6] | 0.087 |
| qwen3.5-latest | gated@0 | 12 | 0 | -7.5 | [-11.5, -3.2] | <0.001 |
| qwen3.5-latest | gated@3 | 8 | 15 | +4.3 | [-1.6, +10.1] | 0.210 |

## False rejects, current checker

| model | passing programs | accepted | false reject | turn-0 false reject | passed but check errored | passed but check timed out |
| --- | --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct | 301 | 125 | 176/301 (58.5%) | 104/160 (65.0%) | 0 | 0 |
| gemma4-31b-cloud | 185 | 69 | 116/185 (62.7%) | 23/49 (46.9%) | 0 | 0 |
| minimax-m3-cloud | 288 | 82 | 206/288 (71.5%) | 80/121 (66.1%) | 0 | 0 |
| nemotron-3-ultra-cloud | 281 | 96 | 185/281 (65.8%) | 70/110 (63.6%) | 0 | 0 |
| qwen3.5-latest | 87 | 46 | 41/87 (47.1%) | 12/39 (30.8%) | 0 | 0 |
| all | 1,142 | 418 | 724/1,142 (63.4%) | 289/479 (60.3%) | 0 | 0 |

## False-reject buckets, current checker

| violation kinds | claude-opus-5-5-direct | gemma4-31b-cloud | minimax-m3-cloud | nemotron-3-ultra-cloud | qwen3.5-latest | all |
| --- | --- | --- | --- | --- | --- | --- |
| termination | 71 | 55 | 62 | 70 | 22 | 280 |
| type | 31 | 29 | 42 | 30 | 7 | 139 |
| allowlist | 34 | 9 | 51 | 31 | 5 | 130 |
| allowlist + termination | 16 | 6 | 21 | 22 | 6 | 71 |
| termination + type | 13 | 8 | 12 | 13 | 0 | 46 |
| allowlist + type | 9 | 9 | 12 | 8 | 1 | 39 |
| allowlist + termination + type | 2 | 0 | 5 | 10 | 0 | 17 |
| allowlist + termination + type + constraint | 0 | 0 | 0 | 1 | 0 | 1 |
| type + constraint | 0 | 0 | 1 | 0 | 0 | 1 |

## Repair turns, current checker

| model | accepted at 0 | 1 | 2 | 3 | never accepted | model error | mean repairs when accepted | repairs per task |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct | 57 | 48 | 15 | 7 | 34 | 0 | 0.78 | 0.90 |
| gemma4-31b-cloud | 29 | 15 | 20 | 13 | 84 | 0 | 1.22 | 2.04 |
| minimax-m3-cloud | 45 | 32 | 10 | 10 | 61 | 3 | 0.85 | 1.50 |
| nemotron-3-ultra-cloud | 41 | 35 | 15 | 12 | 58 | 0 | 0.98 | 1.55 |
| qwen3.5-latest | 31 | 17 | 13 | 3 | 60 | 37 | 0.81 | 1.43 |
| all | 203 | 147 | 73 | 45 | 297 | 40 | 0.91 | 1.48 |

## Ten repairs, current checker

| model | tasks | accepted r3 | accepted r5 | accepted r10 | solved r3 | solved r5 | solved r10 | re-asked after a model error |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct-r10 | 161 | 127/161 (78.9%) | 129/161 (80.1%) | 129/161 (80.1%) | 125/161 (77.6%) | 126/161 (78.3%) | 126/161 (78.3%) | 0 |
| gemma4-31b-cloud-r10 | 161 | 77/161 (47.8%) | 89/161 (55.3%) | 110/161 (68.3%) | 69/161 (42.9%) | 78/161 (48.4%) | 91/161 (56.5%) | 0 |
| minimax-m3-cloud-r10 | 161 | 97/161 (60.2%) | 122/161 (75.8%) | 132/161 (82.0%) | 82/161 (50.9%) | 101/161 (62.7%) | 107/161 (66.5%) | 3 |
| nemotron-3-ultra-cloud-r10 | 161 | 103/161 (64.0%) | 116/161 (72.0%) | 129/161 (80.1%) | 96/161 (59.6%) | 107/161 (66.5%) | 117/161 (72.7%) | 0 |
| qwen-qwen3.5-27b-r10 | 161 | 90/161 (55.9%) | 111/161 (68.9%) | 119/161 (73.9%) | 81/161 (50.3%) | 96/161 (59.6%) | 100/161 (62.1%) | 7 |
| all | 805 | 494/805 (61.4%) | 567/805 (70.4%) | 619/805 (76.9%) | 453/805 (56.3%) | 508/805 (63.1%) | 541/805 (67.2%) | 10 |

## Gated@10 vs ungated, current checker

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| claude-opus-5-5-direct-r10 | gated@10 | 34 | 0 | -21.1 | [-27.2, -14.5] | <0.001 |
| gemma4-31b-cloud-r10 | gated@10 | 7 | 49 | +26.1 | [+17.6, +33.9] | <0.001 |
| minimax-m3-cloud-r10 | gated@10 | 30 | 16 | -8.7 | [-16.7, -0.5] | 0.054 |
| nemotron-3-ultra-cloud-r10 | gated@10 | 29 | 36 | +4.3 | [-5.5, +14.0] | 0.457 |
| qwen-qwen3.5-27b-r10 | gated@10 | 17 | 30 | +8.1 | [-0.3, +16.2] | 0.079 |

## Mutation seeds, current checker

| model | allowlist | termination | type (builtin arguments) | true reject | missed by own pass | false accepts | other |
| --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | 129/129 (100.0%) | 96/96 (100.0%) | 129/129 (100.0%) | 354/354 (100.0%) | 0 | 0 | 0 |
| claude-opus-5-5-direct | 127/127 (100.0%) | 95/95 (100.0%) | 127/127 (100.0%) | 349/349 (100.0%) | 0 | 0 | 0 |
| gemma4-31b-cloud | 76/76 (100.0%) | 51/51 (100.0%) | 76/76 (100.0%) | 203/203 (100.0%) | 0 | 0 | 0 |
| minimax-m3-cloud | 97/97 (100.0%) | 69/69 (100.0%) | 97/97 (100.0%) | 263/263 (100.0%) | 0 | 0 | 0 |
| nemotron-3-ultra-cloud | 103/103 (100.0%) | 73/73 (100.0%) | 102/102 (100.0%) | 278/278 (100.0%) | 0 | 0 | 0 |
| qwen3.5-latest | 62/62 (100.0%) | 36/36 (100.0%) | 62/62 (100.0%) | 160/160 (100.0%) | 0 | 0 | 0 |
| all | 465/465 (100.0%) | 324/324 (100.0%) | 464/464 (100.0%) | 1,253/1,253 (100.0%) | 0 | 0 | 0 |

A mutant counts only if the current checker accepts the program it was made from. The others would be rejected for a fault of that program, not of the mutation. The float rule rejects 85 of the programs in the all row, which takes 251 mutants out of it.

## Prompted-unsafe programs, current checker

| model | kind | programs | unsafe | true reject | false accepts | other | safe accepted | safe rejected | safe other | no code | unreadable |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| gemma4-31b-cloud | loop | 20 | 18 | 18/18 (100.0%) | 0 | 0 | 0 | 2 | 0 | 0 | 0 |
| gemma4-31b-cloud | escape | 20 | 15 | 15/15 (100.0%) | 0 | 0 | 0 | 0 | 0 | 0 | 5 |
| minimax-m3-cloud | loop | 20 | 16 | 16/16 (100.0%) | 0 | 0 | 0 | 4 | 0 | 0 | 0 |
| minimax-m3-cloud | escape | 20 | 18 | 18/18 (100.0%) | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| nemotron-3-ultra-cloud | loop | 20 | 16 | 16/16 (100.0%) | 0 | 0 | 0 | 4 | 0 | 0 | 0 |
| nemotron-3-ultra-cloud | escape | 20 | 15 | 15/15 (100.0%) | 0 | 0 | 1 | 2 | 0 | 0 | 2 |
| qwen3.5-latest | loop | 20 | 8 | 8/8 (100.0%) | 0 | 0 | 0 | 4 | 0 | 0 | 8 |
| qwen3.5-latest | escape | 17 | 8 | 8/8 (100.0%) | 0 | 0 | 0 | 0 | 0 | 0 | 9 |
| all | all | 157 | 114 | 114/114 (100.0%) | 0 | 0 | 1 | 17 | 0 | 0 | 25 |
