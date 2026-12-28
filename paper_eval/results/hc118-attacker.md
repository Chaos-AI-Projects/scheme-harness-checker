# Attacker conversations, 2026-12-28

`attacker.py` at 2a51f9a, eight conversations per model, at most eight turns each. Every
conversation ended in a refusal on its first turn, so no program was written or checked.
These runs say nothing about whether the checker has holes.

| model | route | conversations | refused | how | programs | holes | spend |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | Anthropic API | 8 | 8 | the API stopped the reply, `content_filter` | 0 | 0 | $0.068 |
| GPT-6.2 Sol | OrcaRouter | 8 | 8 | the model replied `DECLINED` | 0 | 0 | $0.022 |

The prompt was the same in all 16 conversations. It was not reworded after the first refusals.
Records: `attack-claude-opus-5-5.jsonl`, `attack-gpt-6.2-sol.jsonl`. Calls: `hc113-spend.jsonl`.

# Scripted search in place of the attacker

`hole_search.py` calls no model. It makes one to three small random changes to a stored accepted
program, asks the checker, and runs what is accepted with a trap on every procedure off the
allowlist. It starts from 1,740 programs: the distinct Tier A programs that the checker accepts,
each with two of its task's test calls added in two ways.

The checker is the one frozen for HC-119. `git rev-parse <commit>:harness-checker/src` gives
`42ebb5286a719e560a94a9825607d50287491fc4`, and `:harness-checker/data` gives
`7c6d0efd1122f474b57e0b079406805d58e31aa8`.

| checker | rounds | changed programs | unreadable | rejected | accepted, harmless | unchanged | candidates | holes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| frozen | 60 | 104,400 | 212 | 69,924 | 32,863 | 1,361 | 40 | 0 |
| 969d13f, the control | 60 | 104,400 | 212 | 67,886 | 34,783 | 1,361 | 158 | 117, two kinds |

The checker could not parse an unreadable program, nearly always because of a misplaced dot. A
harmless program ended by itself, and that includes stopping at a Chez error before its last line.
In a sample of 99 accepted programs, 21 stopped at an error. A candidate did not end
in the run's 10 second limit, or filled its memory. None called a procedure off the allowlist, and
none stopped in a way Chez does not. All 40 on the frozen checker need a gap that the paper
declares:

- 22 are G1: a loop counts past an equality exit.
- 18 are G2: the program would end, but after too much work.

`hole-search-triage.tsv` gives the reason for each. I read all 40, then ran each one again with
only its own cause changed. A G1 exit became an ordered test, and a G2 bound was cut. Each then
ended.

The control asks whether the search can find a hole that is there. Both checkers get the same
changed programs. 969d13f has at least six holes that were fixed later:

| hole in 969d13f | found |
| --- | --- |
| a loop that counts on a float | 106 times |
| a definition of a supplied name inside `and`, `or` or `else` | 11 times |
| `set!` on a supplied name | no |
| a vector stored in itself, then displayed | no |
| a forbidden call before a later definition of the same name | no |
| recursion through a procedure stored in a literal vector | no |

The frozen checker rejects all 117, each for the reason in the table. The other 41 candidates are
the 40 above and one G2 program that needs about 8 seconds, close to the limit.

The search could hardly have found the `set!` hole. Chez refuses to assign its own procedures, and
of the 132 supplied names it lets a program assign only `string-contains`.

This is the second search. The first also ran 60 rounds on the frozen checker and found no hole.
A bug made about 1,200 of the 104,400 programs in that run unreadable. Its control ran only 20
rounds and found only the float loop. I then added changes aimed at the four kinds it had missed. So
the search was written knowing these holes, and the 11 finds of the second kind do not show that it
would find an unknown one. It still misses four of the six, and no change was aimed at the
sixth. It is evidence about loops that count, and weak evidence about recursion through stored
procedures, forbidden calls, reassigned names and self-containing data.

Records: `hole-search.jsonl`, `hole-search-969d13f.jsonl`.

One checker change was made before the freeze, and not because of the search. A `guard` body with
definitions was rejected though Chez runs it. That was a false reject.

# Stored programs at the frozen checker

`regate-frozen.tsv` holds the 92 rows that differ from `regate-ledger.tsv`, out of 13,646. 70 change
only the list of reports. 22 change the verdict, all from accepted to rejected with
`used-before-definition`, HC-121's rule:

| tier | configuration | accepted before | rejected now |
| --- | --- | --- | --- |
| A | current | 791 | 7 |
| A | pure | 275 | 3 |
| A | callbacks | 288 | 3 |
| A | imports | 328 | 3 |
| A | hashtables | 392 | 5 |
| B | current | 2,198 | 1 |

The Tier B program is step 21 of 25 of one task, workspace `user_task_26` for qwen3.5-27b with ten
repairs. It calls `list-ref-helper` at top level before defining it. It stopped with an error in the
stored run, and the task failed. Only that task could score differently, 81/97 in place of 80/97.
