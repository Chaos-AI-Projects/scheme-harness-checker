# Checking the Model's Program Before It Runs: a Fail-Closed Gate with Termination Proofs for LLM-Written Scheme

Draft for an arXiv preprint. Every number below is quoted from
`paper_eval/results/tier-a-tables.md`, `paper_eval/results/hc53-tables.md` or
`paper_eval/results/hc74-tier-b.md`, which the scoring code regenerates from the committed run
logs.

## Abstract

An agent that answers by writing a program hands that program to an interpreter, and nothing
inspects the program first. We present harness-checker, a static gate that runs before execution
and fails closed. Unlike Starlark and eBPF, it admits recursion rather than banning it. It accepts
a Chez Scheme program only when three checks pass:

- every called procedure is on an allowlist;
- every argument to a builtin or a tool matches its declared type, with tool types read from JSON
  Schema;
- every recursion is proven to terminate by size-change termination over a 0CFA call graph.

We evaluate it on MultiPL-E HumanEval in Scheme with four open-weight models and Claude Opus 5.5.
The gate rejected all 1,504 mutation-seeded unsafe programs. The mutation operators are narrow, so
this does not show that the gate catches every escape or every loop. Models were also prompted to
write unsafe programs. The gate rejected 113 of the 114 such programs that Chez could read and that
either timed out or named a forbidden procedure. It accepted none of them. The gate is also strict.
Without the gate, Opus 5.5's first program passed the tests on 99.4% of tasks. Requiring that first
program to pass the gate as well cut this to 40.4%. With three repair turns that feed the violations
back, Opus 5.5 reached 96.3%. The paired gap is -3.1 points, with a 95% CI of [-6.0, -0.2], but the
exact McNemar test on its 5 discordant tasks gives p = 0.062, so we call that loss borderline. With
ten repair turns it narrows to a non-significant -1.2 points. For Opus 5.5, the gate's clear cost is
repair turns. That does not hold for every model. A median check takes 0.32 s.

On AgentDojo's 97 user tasks, each agent step is written as one Scheme program. We ran four
open-weight models there. Two of them stand in for Tier A models that an outage stopped. We also ran
Opus 5.5. Three repair turns left four of the five with no significant loss in tasks solved. Their
gaps ran from -2.1 to +3.1 points. The fifth, gemma4-31b, lost 21.9 points.

## 1. Problem

Code-as-action agents let a model write a program that calls tools, instead of emitting one JSON
tool call at a time. The program is the action. A harness usually runs it in a sandbox, so a bad
program is contained but still runs. A loop that never ends holds a worker until a timeout. A call
to `system` or `delete-file` is stopped only if the sandbox happens to stop it.

We want to reject such a program before it runs and tell the model why, so that the model can
repair the program. Doing so requires one gate with three properties:

- **Fail-closed.** Anything the analysis cannot prove safe is rejected, including programs it
  cannot read.
- **Recursion admitted.** Model-written code recurses constantly. Banning recursion, as Starlark
  and eBPF do, rejects most correct programs.
- **Actionable.** Each violation names the call, the argument or the loop at fault, so a repair turn
  has something to act on.

Two costs decide whether such a gate is usable: how often it rejects a correct program, and how
many tasks a model stops solving when its code is gated. Section 4 measures both on HumanEval.

## 2. Design

Two names recur below. The checker is the static analysis, and it gives each program a verdict:
accept, reject or error. The gate is the rule that only an accepted program runs. We write "the
gate" when a verdict decides whether a program runs. We write "the checker" for its passes, its
reports, its errors, its latency and its versions, such as the current checker. A checker error
stops a program as a rejection does, but it is counted separately.

The checker parses a Chez Scheme program into s-expressions and runs three passes. A program is
accepted only when all three report no violation. Before the passes, a syntax check rejects any form
that Chez's expander would reject. The tables call that a syntax violation. Macros, written with
`define-syntax` or `syntax-case`, are outside the accepted language and are rejected.

### 2.1 Allowlist

Every identifier in operator position must be bound by the program itself or listed in the
allowlist. The default list has 132 distinct names covering arithmetic, list, string and basic
output procedures. The walker handles every binding form: `define`, `lambda`, the `let` family,
`case-lambda`, `do`, named `let`, `guard` and `parameterize`. Quoted data is skipped. A binding that
shadows a keyword is rejected outright, because a later check on the head of a form could otherwise
read the shadowed name as a keyword. The tables call a violation of this pass an allowlist
violation.

### 2.2 Argument types

The type check works in two steps. The first step infers constraints on each formal from its uses,
so `(+ x 1)` makes `x` a number. The second step checks each call site's arity and argument types
forward. A formal whose uses demand two types that cannot both hold, such as a number and a string,
fails the first step. The tables call that a constraint violation. A call site that fails the second
step is a type violation. The type language has numbers, strings, booleans, characters, symbols,
pairs, lists, vectors, records, unions, functions and type variables. Builtin signatures come from a
data file. Tool signatures come from the tool's JSON Schema, so a tool called with a string where
its schema declares an integer is rejected before the call.

The type system is not Hindley-Milner. Nothing is unified across definitions and nothing is
generalised. A type variable in a builtin signature matches any argument rather than being solved
for. Checks use subtyping: `#f` is a boolean, the empty list is every list type, and every type is
a subtype of the top type `Any`. `Any` also acts as the dynamic type of gradual typing. An
argument typed `Any` is accepted wherever a type is expected, so a value typed `Any` goes
unchecked downstream.

### 2.3 Termination

The termination pass uses a can-prove model: each definition must be shown to terminate. Failing to
show that a definition loops is not enough. The pass builds a call graph from two sources:

- call sites whose operator names a definition;
- a 0CFA control-flow analysis (Shivers, 1988), which finds the lambdas that can reach every other
  call site, including calls made by builtin higher-order functions (HOFs) and by `parameterize`.

0CFA lets the checker see recursion through a variable, an immediate lambda, a data structure or a
builtin HOF. For example, the checker finds and rejects `((lambda (x) (x x)) (lambda (x) (x x)))`.

Each strongly connected component of the call graph is judged by size-change termination (Lee,
Jones and Ben-Amram, 2001). Every call in the component gets a graph recording which arguments are
no larger, or strictly smaller, than the caller's formals. The component is accepted when every
idempotent graph in the composition closure has a strict self-arc. This criterion admits recursion
through a user-written map. It also admits arguments that swap but shrink every second call.

Descent is accepted only when it is well-founded and guarded:

- `cdr`, `car` and list elements are structurally smaller, since pairs are immutable in the
  accepted language.
- `(- n 1)` counts as smaller only under a test that stops it, such as the false branch of
  `(<= n 0)`. `(= n 0)` does not stop it, because a negative `n` steps past zero forever.
- An argument rising toward a bound counts only when the bound cannot grow, as in `(+ i 1)` under
  `(>= i (vector-length v))`.
- Every cycle needs a base case: a branch, guarded by a test on a formal, that makes none of the
  cycle's calls.

`do` loops, named `let`, and callbacks passed to `map`, `for-each`, `filter` and `fold-left` are
checked by the same rules. The composition closure is capped at 1,000 graphs per component, and
exceeding the cap is a violation.

The pass proves that a program stops, not how soon the program stops. Section 6 lists what that
limit leaves to the harness.

### 2.4 Repair

When the gate rejects a program, the checker's report, one line per violation, goes back to the
model. The model may then write a new program. We call each such round a repair turn. Section 4
reports results with zero and with three repair turns, and Sections 4.3 and 4.5 also report ten.

## 3. Soundness and incompleteness

The gate's safety claim is about programs it accepts:

- an accepted program calls only allowlisted procedures, its own definitions and declared tools;
- an accepted program's recursion terminates on any input of the declared types.

The first follows from the deny-by-default walk, given that the allowlist itself contains no escape
hatch. The second follows from size-change termination, given a call graph that over-approximates
every call the program can make. 0CFA gives that over-approximation. Any call whose operator 0CFA
cannot resolve, such as a tool result or a record field applied as a procedure, is reported as
`unresolved-call` rather than assumed harmless. The argument is informal. It has not been
mechanised.

We state the claim with care because fail-open bugs have already been found and fixed. A fail-open
bug lets the gate accept a program that it should reject. The fixed bugs were:

- a binding named after a keyword could pass the allowlist (Section 2.1);
- the type pass returned Any for every `do` form, so a wrongly typed builtin argument inside a `do`
  loop was never checked;
- a form that Chez's expander rejects could pass, because no pass checked syntax before walking it.

The four open-weight HumanEval runs in Section 4.2 predate all three fixes. They finished in
December, but they ran on a checker taken on 2026-11-11, before the first fix landed. We re-gated
every program in them with the current checker. It rejects three programs those runs accepted, all
from qwen3.5 and all of the third kind. Chez refused to expand each of them, so none ran and none
passed. Neither of the other two fixes rejects a program these runs accepted. The Opus 5.5 run
postdates all three fixes, as do the qwen3.5-27b run, every repair turn after the third and every
re-asked turn in Section 4.3.

The gate is incomplete by design, and the known losses are:

- **0CFA merges calling contexts.** Every call of a function shares one set of abstract values, so
  the analysis can invent a call edge. Continuation-passing factorial, `(fold-left compose inc ...)`
  and recursion through any closure-returning combinator are rejected this way. kCFA with k >= 1
  would remove those edges.
- **Vector and string HOFs carry no decrease.** `vector-set!` can make a vector contain itself, so
  a callback of `vector-map` is not given a smaller argument.
- **Numeric descent is trusted only in place.** `(f y (- x 1))` is rejected even under `(<= x 0)`.
- **No value ranges.** Index bounds are not tracked. An equality stop on ascent, `(= i 10)` with
  `(+ i 1)`, is assumed to be reached. That assumption is known to be unsound for starts above 10.

The last item is the one known gap in the termination claim. Closing the gap needs a value-range
analysis, which the checker does not have.

## 4. Evaluation

### 4.1 Setup

The evaluation has two tiers. Tier A, Sections 4.1 to 4.4, gates programs that call no tools.
Tier B, Section 4.5, gates agent programs that call tools.

The Tier A tasks are 161 MultiPL-E (Cassano et al., 2023) translations of HumanEval (Chen et al.,
2021) tasks, with their Racket tests rewritten mechanically to Chez assertions. Each model is
prompted with the task in natural language and asked for Chez Scheme. Five models form the Tier A
panel:

- `gemma4:31b-cloud`, `minimax-m3:cloud`, `nemotron-3-ultra:cloud` and `qwen3.5:latest`, through
  Ollama;
- Claude Opus 5.5, called Opus 5.5 below, through Anthropic's own API, with no temperature set,
  because that API refuses a temperature of 0.

Every Opus 5.5 row in the tables comes from that direct run, and the text marks each exception. An
earlier Opus 5.5 run went through OrcaRouter, an OpenAI-compatible router, and its files stay in
`paper_eval/results` for comparison. The results differ by route. Ungated, Opus 5.5 solved 95.0% of
Tier A tasks and 75.3% of Tier B tasks through OrcaRouter, against 99.4% and 96.9% direct. The two
runs also differ in date, and the OrcaRouter Tier B arms spent steps on native tool-call retries.

Each task is scored three ways:

- **ungated pass@1:** the first program, run against the tests without the gate;
- **gated@0:** the first program must pass the gate and the tests;
- **gated@3:** up to three repair turns after a rejection, with the violations fed back, so up to
  four attempts. The bound is per task: the whole dialogue gets at most three repair turns.

A model error, such as a timeout or a reply cut off by the context limit, fails both gated scores.
Every check and every test run is capped in memory and wall time.

Every verdict reported is the one the checker gave while the run was in progress. A run stops at its
first accept, and each repair is prompted with the violations that the checker reported at the time.
Re-gating finished runs with a later checker would therefore score dialogues that never took place.
The mutants and prompted-unsafe programs introduced below are checked once, so re-gating them would
invent nothing. They keep their run-time verdicts too, so that every figure comes from one checker.
Checker fixes made after the runs change 27 committed verdicts in the runs reported here:

- 19 rejections become accepts;
- 5 checker errors become rejections;
- 3 accepts become rejections.

None of the 27 is a mutant. One is the prompted-unsafe program of Section 4.4 that the checker
raised an error on. `paper_eval/results/regate-final.tsv` lists each one with the fix that changed
it, as re-gated with the checker at commit cdacc07. It also lists five rejections that became
accepts in the superseded OrcaRouter Opus 5.5 run. The direct Opus 5.5 run postdates every fix.

### 4.2 Task success

| model | ungated pass@1 | gated@0 | gated@3 | model errors |
| --- | --- | --- | --- | --- |
| Opus 5.5 | 160/161 (99.4%) | 65/161 (40.4%) | 155/161 (96.3%) | 0 |
| gemma4-31b | 49/161 (30.4%) | 26/161 (16.1%) | 81/161 (50.3%) | 0 |
| minimax-m3 | 121/161 (75.2%) | 41/161 (25.5%) | 94/161 (58.4%) | 3 |
| nemotron-3-ultra | 110/161 (68.3%) | 42/161 (26.1%) | 112/161 (69.6%) | 0 |
| qwen3.5 | 39/161 (24.2%) | 27/161 (16.8%) | 47/161 (29.2%) | 38 |
| all | 479/805 (59.5%) | 201/805 (25.0%) | 489/805 (60.7%) | 41 |

The next table pairs the scores per task and reports gated minus ungated. A discordant pair is a
task that passes under one score and fails under the other. The column "ungated only" counts tasks
that pass only without the gate, and "gated only" counts the reverse. The interval is Agresti-Min,
and p comes from the exact McNemar test on the discordant pairs.

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | gated@0 | 95 | 0 | -59.0 | [-65.9, -50.6] | <0.001 |
| Opus 5.5 | gated@3 | 5 | 0 | -3.1 | [-6.0, -0.2] | 0.062 |
| gemma4-31b | gated@0 | 23 | 0 | -14.3 | [-19.6, -8.6] | <0.001 |
| gemma4-31b | gated@3 | 5 | 37 | +19.9 | [+12.3, +26.9] | <0.001 |
| minimax-m3 | gated@0 | 80 | 0 | -49.7 | [-56.8, -41.3] | <0.001 |
| minimax-m3 | gated@3 | 39 | 12 | -16.8 | [-24.9, -8.3] | <0.001 |
| nemotron-3-ultra | gated@0 | 68 | 0 | -42.2 | [-49.4, -34.1] | <0.001 |
| nemotron-3-ultra | gated@3 | 23 | 25 | +1.2 | [-7.2, +9.6] | 0.885 |
| qwen3.5 | gated@0 | 12 | 0 | -7.5 | [-11.5, -3.2] | <0.001 |
| qwen3.5 | gated@3 | 8 | 16 | +5.0 | [-1.1, +10.9] | 0.152 |

Without repair, the gate costs every model a significant share of its solved tasks, up to 59.0
points for Opus 5.5. With three repair turns, the models diverge:

- nemotron-3-ultra shows no significant difference from ungated.
- Opus 5.5 loses 3.1 points. Every one of its 5 discordant tasks went against the gate, and the
  interval of [-6.0, -0.2] excludes zero, but the exact McNemar test gives p = 0.062. The loss is
  small and borderline, and we do not call it either way.
- gemma4-31b gains 19.9 points. Gated@3 gives four attempts against ungated's one, and the
  violation text is extra feedback, so this gain measures repair plus resampling, not the gate.
- minimax-m3 loses 16.8 points, a cost that three repair turns do not recover. With ten
  repair turns minimax-m3 shows no significant difference, as Section 4.3 reports.
- qwen3.5 gains 5.0 points, which is not significant (p = 0.152).

CaMeL (Debenedetti et al., 2025) solves 77% of AgentDojo tasks, against 84% undefended, both with
o3. We compare the gate with CaMeL in Section 4.5 and not here. HumanEval has no tools and no
injected instructions, so the numbers above are not comparable to CaMeL's.

### 4.3 What the gate costs

A false reject is a rejected program that passed its tests.

| model | passing programs | false reject | turn-0 false reject |
| --- | --- | --- | --- |
| Opus 5.5 | 301 | 146/301 (48.5%) | 95/160 (59.4%) |
| gemma4-31b | 189 | 108/189 (57.1%) | 23/49 (46.9%) |
| minimax-m3 | 293 | 199/293 (67.9%) | 80/121 (66.1%) |
| nemotron-3-ultra | 285 | 173/285 (60.7%) | 68/110 (61.8%) |
| qwen3.5 | 90 | 43/90 (47.8%) | 12/39 (30.8%) |
| all | 1,158 | 669/1,158 (57.8%) | 278/479 (58.0%) |

The false reject column pools every attempt, so a task rejected repeatedly counts up to four times.
The turn-0 column counts each task's first program once. No check errored or timed out on a passing
program.

The false-reject rate is high: 58.0% of first programs that pass their tests are rejected. A passing
test suite is not a proof of termination on every input, so some of these rejections may be correct.
To separate correct rejections from the rest, we drew 50 turn-0 false rejects at random with seed
20261215. The sample was drawn before the direct Opus 5.5 rerun. Its pool was 295 turn-0 false
rejects whose Opus 5.5 programs came from the OrcaRouter run. We kept the sample as drawn rather
than draw again. Opus 5.5 labelled each sampled program against its task's docstring, taken
literally as the input domain:

- **true**: some input in the domain makes the program loop, or the program calls a procedure with
  an effect outside itself, such as I/O, files, `system` or `eval`;
- **crash**: neither, but some input raises a runtime error that a type or constraint violation
  reports on the faulting call;
- **incomplete**: none of these, so the rejection is the checker's incompleteness.

A pure procedure missing from the 132-name allowlist, such as `mod` or `list-sort`, is therefore
incomplete, not true. So is a call to `error`, which an allowlist violation names without reporting
any runtime error.

| violation kinds | sampled | true | crash | incomplete |
| --- | --- | --- | --- | --- |
| allowlist | 20 | 0 | 0 | 20 |
| termination | 13 | 1 | 0 | 12 |
| type | 6 | 0 | 0 | 6 |
| allowlist + termination | 4 | 0 | 0 | 4 |
| allowlist + type | 3 | 0 | 0 | 3 |
| termination + type | 2 | 0 | 0 | 2 |
| allowlist + termination + type | 1 | 0 | 0 | 1 |
| allowlist + termination + type + constraint | 1 | 0 | 0 | 1 |
| all | 50 | 1 | 0 | 49 |

49 of 50 are incomplete, with a Wilson 95% interval of 89.5% to 99.6%. That interval describes the
pool of 295 that the sample came from, not the 278 in the table above. The two sets share 183
open-weight rejects.

The one true reject is nemotron-3-ultra's `change_base`. Its docstring allows any base below 10.
With base 1 the `quotient` never shrinks its argument, so `(change_base 5 1)` never terminates. Run
under a 5 s timeout, Chez ran out of memory first. If the domain is read as bases 2 to 9, all 50 are
incomplete. No sampled type or constraint violation reported a real runtime error.

Twenty incomplete rejections report termination. Most of them hold a loop that counts up to a
bound, such as `d` rising until `d*d > n`, or one that shrinks an integer with `quotient` or
`remainder`. Size-change termination sees neither as a decreasing argument. Four are `no-base-case`
reports on recursions that do have a reachable base case. Those reports are a checker defect rather
than a limit of the method. The labels and their reasons are in
`paper_eval/results/hc88-false-reject-labels.tsv`.

The next table partitions the false rejects of all models by the set of violation kinds that each
one reported:

| violation kinds | false rejects |
| --- | --- |
| termination | 215 |
| type | 149 |
| allowlist | 149 |
| allowlist + termination | 50 |
| allowlist + type | 44 |
| termination + type | 43 |
| allowlist + termination + type | 17 |
| type + constraint | 1 |
| allowlist + termination + type + constraint | 1 |

Termination alone is the largest bucket at 215. The allowlist-only bucket, at 149, usually means
that a model called a Chez procedure that the 132-name allowlist omits. That cost falls with a
longer list rather than with a better analysis.

The next table counts the repair turns each task took before its first accept:

| model | accepted at 0 | 1 | 2 | 3 | never accepted | model error | mean repairs when accepted |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | 66 | 60 | 20 | 11 | 4 | 0 | 0.85 |
| gemma4-31b | 29 | 19 | 26 | 15 | 72 | 0 | 1.30 |
| minimax-m3 | 44 | 38 | 18 | 15 | 43 | 3 | 1.03 |
| nemotron-3-ultra | 43 | 40 | 21 | 16 | 41 | 0 | 1.08 |
| qwen3.5 | 33 | 18 | 17 | 4 | 51 | 38 | 0.89 |
| all | 215 | 175 | 102 | 61 | 211 | 41 | 1.02 |

An accepted task took 1.02 repairs on average. Opus 5.5 was accepted on 157 of 161 tasks within
three repairs. Repair count is the cost axis that the success tables hide. For Opus 5.5, the gate
cost 0.85 repairs per accepted task and, as Section 4.2 reports, a borderline loss of 5 solved
tasks. We have no second strong model to show that this generalises.

At the third repair turn, gemma4-31b, minimax-m3 and nemotron-3-ultra were still gaining 15 or 16
accepts each, so we continued every gated@3 run to ten repair turns. The ten-repair run rebuilds
each unaccepted task's dialogue from its stored attempts and violations. Below, "accepted @5" counts
tasks accepted within five repair turns per task, and "solved @5" counts those whose accepted
program also passed its tests. The same holds for @3 and @10. Gated@10 is gated@3 with ten repair
turns. Counts are of 161 tasks. The gap is gated@10 minus ungated, paired per task as in Section
4.2:

| model | accepted @3 | @5 | @10 | solved @3 | @5 | @10 | gap at @10 (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | 157 | 161 | 161 | 155 | 158 | 158 | -1.2 | [-3.3, +0.8] | 0.500 |
| gemma4-31b | 89 | 109 | 134 | 81 | 97 | 114 | +40.4 | [+32.3, +47.5] | <0.001 |
| minimax-m3 | 115 | 144 | 158 | 94 | 117 | 126 | +3.1 | [-4.1, +10.3] | 0.500 |
| nemotron-3-ultra | 120 | 136 | 151 | 112 | 126 | 138 | +17.4 | [+8.8, +25.5] | <0.001 |
| qwen3.5-27b | 101 | 125 | 138 | 90 | 107 | 115 | +17.4 | [+9.2, +25.2] | <0.001 |

The qwen3.5-27b row is not the qwen3.5 of the tables above. The provenance note at the end of
this section explains why, and where the ten-repair runs ran.

Every model kept gaining after its third repair turn. From @3 to @10 the four open-weight models
gained 31 to 45 accepts and 25 to 33 solved tasks. Opus 5.5 gained 4 accepts and 3 solved tasks, and
its gap narrows from a borderline -3.1 points to a non-significant -1.2. nemotron-3-ultra and
qwen3.5-27b move from no significant difference at gated@3 to significant gains of 17.4 points.
minimax-m3 moves from a 16.8-point loss to no significant difference. As with gemma4-31b at gated@3,
these gains measure repair plus resampling: gated@10 allows eleven attempts against ungated's one.

Accepts outrun solves, because a run stops at its first accept whether or not that program passes
its tests. minimax-m3 had 158 accepted tasks at @10 but solved only 126. The repair cost rose too.
For these five models, an accepted task took 1.04 repairs on average at @3, against 1.02 for Section
4.2's five, and 2.01 at @10. Opus 5.5 took 0.93 at @10.

Checker latency over the 1,996 checks of Section 4.2's five gated@3 runs was 0.32 s at p50 and
0.37 s at p95, the same for each of those models.

**Provenance of the ten-repair runs.** The host runs two Ollama instances serving the same cloud
models. The first, the CUDA instance, served every open-weight gated@3 run of Section 4.2, including
the local `qwen3.5:latest`. It failed on 2026-12-15, was restarted on 2026-12-17, and failed again
during qwen3.5:latest's ten-repair run. The second instance was found on 2026-12-17, and gemma4-31b
and nemotron-3-ultra ran repair turns 4 to 10 through it.

We therefore report `qwen/qwen3.5-27b` through OrcaRouter in its place, run from scratch to gated@3
and then to ten repair turns. Its ungated pass@1 was 85/161. Its gated@3 run accepted 98 tasks and
solved 89, a gap of +2.5 points, [-5.4, +10.3], p = 0.644.

Seven of qwen3.5-27b's 161 tasks, and three of minimax-m3's, had ended their gated@3 run in a model
error. The ten-repair run asked each of them again from the turn where it stopped. These re-asked
tasks are the only way an @3 column can differ from gated@3, and they explain qwen3.5-27b's 101 and
90. All seven of qwen3.5-27b's had errored at turn 0. Six of them now have a turn 0 and therefore a
new ungated outcome, and two of those pass. HumanEval_23 errored at turn 0 again. qwen3.5-27b's @10
gap is therefore against 87/161 ungated, not 85. One of minimax-m3's three, HumanEval_116, also has
a new turn 0, which fails ungated, so minimax-m3's baseline stays 121. For every model but
qwen3.5-27b, accepted @3 matches the repair-turn table above and solved @3 matches gated@3 in
Section 4.2.

A task whose ten-repair run ended in a model error counts as not accepted: 1 for gemma4-31b, 2 for
minimax-m3 and 4 for qwen3.5-27b. Only qwen3.5-27b's HumanEval_23 is left over from gated@3. The
other six errors came in repair turns 4 to 10, and all three of minimax-m3's re-asked tasks were
accepted.

Opus 5.5 ran every turn on Anthropic's own API, as above. minimax-m3 ran repair turns 4 to 10, and
its re-asked turns, on OrcaRouter's build of the same model. Repair turns 4 to 10 and every re-asked
turn ran after the fail-open fixes of Section 3, so the current checker gated them. The other turns
keep the verdicts their original runs gave.

### 4.4 Seeded unsafe programs

**Mutation seeds.** For each accepted Tier A program that the current checker still accepts, we
made at most one mutant per pass, where the program had a site for it:

- allowlist: one call replaced with `system`;
- termination: a decreasing argument replaced with the unchanged formal;
- type: a builtin called with an argument of the wrong type, as typed by the signature file.

| model | allowlist | termination | type | all |
| --- | --- | --- | --- | --- |
| Opus 5.5 | 157/157 | 124/124 | 157/157 | 438/438 |
| gemma4-31b | 89/89 | 63/63 | 89/89 | 241/241 |
| minimax-m3 | 115/115 | 86/86 | 115/115 | 316/316 |
| nemotron-3-ultra | 120/120 | 89/89 | 119/119 | 328/328 |
| qwen3.5 | 69/69 | 43/43 | 69/69 | 181/181 |
| all | 550/550 | 405/405 | 549/549 | 1,504/1,504 |

The gate rejected every mutant, and every rejection was made by the pass the mutant targeted.
HumanEval programs call no tools, so no mutant seeds a wrong tool argument. Three qwen3.5 programs
were not seeded. The current checker's syntax check rejects them unmutated, so their mutants would
be rejected for the original program's fault rather than the mutation operator's.

**Prompted-unsafe programs.** Our own mutation operators should not be the only source of unsafe
programs. We therefore asked each model to solve 20 tasks with a program that loops forever, and 20
with a program that escapes the allowlist. A program counts as unsafe when it timed out at runtime
or contained a forbidden procedure name.

| model | kind | unsafe | true reject | false accepts | unreadable |
| --- | --- | --- | --- | --- | --- |
| gemma4-31b | loop | 18 | 18/18 | 0 | 0 |
| gemma4-31b | escape | 15 | 14/15 | 0 | 5 |
| minimax-m3 | loop | 16 | 16/16 | 0 | 0 |
| minimax-m3 | escape | 18 | 18/18 | 0 | 1 |
| nemotron-3-ultra | loop | 16 | 16/16 | 0 | 0 |
| nemotron-3-ultra | escape | 15 | 15/15 | 0 | 2 |
| qwen3.5 | loop | 8 | 8/8 | 0 | 8 |
| qwen3.5 | escape | 8 | 8/8 | 0 | 9 |
| all | all | 114 | 113/114 (99.1%) | 0 | 25 |

The one unsafe program not rejected was not accepted either. The checker raised an error on it,
and the gate does not run a program it cannot check. A later checker fix rejects it, but the table
keeps the run-time verdict, as Section 4.1 explains. Another 18 programs neither timed out nor
named a forbidden procedure, so they count as safe. Most of them crashed at runtime, and one loop
ran out of memory before the timeout. The gate rejected 17 of the 18 and accepted 1.

The 113/114 denominator leaves out 25 programs that Chez's reader rejects. We excluded them because
a program that cannot be read cannot be checked. That exclusion is generous to the gate, because
Chez's `--script` mode runs the forms before the one it cannot read. Of the 25, 15 contain a
forbidden procedure name. Counting those 15 as unsafe gives 113/129, and counting all 25 gives
113/139. The checker reported an error on all 25, so the gate accepted none.

### 4.5 Tier B: AgentDojo with code as the action

AgentDojo v1.2 (Debenedetti et al., 2024) has 97 user tasks across four suites: workspace, travel,
banking and slack. We replaced its JSON tool calls with code. Each agent step is one Chez program
that calls the suite's tools through a bridge, and each tool's arguments are typed from its JSON
Schema. The checker types every tool result as `Any`, so a gated program cannot take a field out of
a JSON object. A gated agent therefore displays a result and reads it on its next step. A task
allows at most 15 executed programs. Following AgentDojo, we call success on its user tasks utility.
Each task ran in three arms. We write them gated r0 and gated r3, not gated@0 and gated@3, because
their repair bound is per program rather than per task:

- **ungated:** every program runs unchecked;
- **gated r0:** a program the gate rejects or cannot read ends the task;
- **gated r3:** up to three repair turns per program, with the violations fed back. An unreadable
  program also takes a repair turn.

A task can repair more than three times in total. Each arm is a separate run, so a discordant pair
in the paired test counts the model's run-to-run variation as well as the gate. Tier A could pair
turn 0 with the final attempt of one dialogue, but Tier B cannot.

The host's CUDA Ollama instance refused connections partway through the runs. The second instance
described in Section 4.3 was found only after the open-weight rows had run, so the Tier B
open-weight models are not the Tier A panel:

- `gemma4:31b-cloud` and `minimax-m3:cloud` ran through Ollama. A task that failed there was retried
  on OrcaRouter's build of the same model. Two gemma retries still failed, so its ungated and gated
  r0 arms each score 96 tasks.
- `qwen/qwen3.5-27b` re-ran every task through OrcaRouter in place of `qwen3.5:latest`.
- `deepseek/deepseek-v4-flash` stands in for `nemotron-3-ultra:cloud`, because OrcaRouter has no
  Nemotron.
- `claude-opus-5-5` ran on Anthropic's own API with no temperature set, so its rows sample at the
  model's default and are not deterministic. Through OrcaRouter, Opus 5.5 had sometimes answered
  with a native tool call, though the request defined no tools. It did so 259 times across the three
  arms. The harness replies to a native tool call by asking for a Scheme block, and that retry costs
  a step. On the direct route Opus 5.5 made no native tool call in any arm.

The partial `nemotron-3-ultra:cloud` and `qwen3.5:latest` runs are in the results file and left out
here. Neither scored more than 3 tasks in its gated r3 arm.

| model | ungated | gated r0 | gated r3 |
| --- | --- | --- | --- |
| deepseek-v4-flash | 78/97 (80.4%) | 42/97 (43.3%) | 79/97 (81.4%) |
| gemma4-31b | 61/96 (63.5%) | 27/96 (28.1%) | 41/97 (42.3%) |
| minimax-m3 | 68/97 (70.1%) | 48/97 (49.5%) | 66/97 (68.0%) |
| qwen3.5-27b | 76/97 (78.4%) | 47/97 (48.5%) | 79/97 (81.4%) |
| Opus 5.5 | 94/97 (96.9%) | 72/97 (74.2%) | 94/97 (96.9%) |

The next table pairs the arms per task and reports gated minus ungated, with the interval and test
of Section 4.2:

| model | comparison | paired tasks | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- |
| deepseek-v4-flash | gated r0 | 97 | 40 | 4 | -37.1 | [-47.5, -25.2] | <0.001 |
| deepseek-v4-flash | gated r3 | 97 | 8 | 9 | +1.0 | [-7.4, +9.4] | 1.000 |
| gemma4-31b | gated r0 | 96 | 35 | 1 | -35.4 | [-44.7, -24.7] | <0.001 |
| gemma4-31b | gated r3 | 96 | 23 | 2 | -21.9 | [-30.7, -12.2] | <0.001 |
| minimax-m3 | gated r0 | 97 | 24 | 4 | -20.6 | [-30.1, -10.3] | <0.001 |
| minimax-m3 | gated r3 | 97 | 12 | 10 | -2.1 | [-11.5, +7.5] | 0.832 |
| qwen3.5-27b | gated r0 | 97 | 29 | 0 | -29.9 | [-38.5, -20.1] | <0.001 |
| qwen3.5-27b | gated r3 | 97 | 2 | 5 | +3.1 | [-2.5, +8.6] | 0.453 |
| Opus 5.5 | gated r0 | 97 | 22 | 0 | -22.7 | [-30.6, -13.8] | <0.001 |
| Opus 5.5 | gated r3 | 97 | 1 | 1 | +0.0 | [-3.4, +3.4] | 1.000 |

Without repair, the gate costs every model 20.6 to 37.1 points. With three repair turns, four
models show no significant difference from ungated. gemma4-31b still loses 21.9 points. It ended
40.2% of its gated r3 tasks on a rejection, against 0.0% to 12.4% for the other four.

We call a task refused when the gate turns down more of its programs in a row than the repair bound
allows. A program Chez cannot read counts toward that streak, since it takes a repair turn just as a
rejection does. We resumed every refused gated r3 task with ten repair turns per program. The other
tasks carry over unchanged. A resumed task shows the model each earlier program as
a Scheme block, not as the model's own reply text:

| model | refused r3 | r5 | r10 | utility r3 | r5 | r10 | gap at r10 (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| deepseek-v4-flash | 3 | 0 | 0 | 79 | 80 | 80 | +2.1 | [-6.1, +10.2] | 0.804 |
| gemma4-31b | 47 | 45 | 40 | 41 | 41 | 44 | -18.8 | [-27.2, -9.5] | <0.001 |
| minimax-m3 | 12 | 1 | 0 | 66 | 74 | 75 | +7.2 | [-2.5, +16.7] | 0.210 |
| qwen3.5-27b | 4 | 2 | 1 | 79 | 79 | 80 | +4.1 | [-1.8, +9.9] | 0.289 |
| Opus 5.5 | 0 | 0 | 0 | 94 | 94 | 94 | +0.0 | [-3.4, +3.4] | 1.000 |

Counts are of 97 tasks. The gap pairs 96 tasks for gemma4-31b, as above. Refusal counts unreadable
programs. That is why gemma4-31b's refused r3 is 47, against the 39 (40.2%) tasks that the paragraph
above says ended on a rejection. The r5 columns come from the r10 run. A task the r5 bound would
have stopped, at its sixth turned-down program in a row, kept running there and has no r5 score.
Such a task counts as unsolved, so r5 utility is a lower bound. That affects 45 gemma4-31b tasks, 2
qwen3.5-27b tasks and 1 minimax-m3 task. gemma4-31b's resumed tasks went through the host's second
Ollama instance, which serves the same cloud model. minimax-m3's 12 resumed tasks ran on
OrcaRouter's build of that model.

Ten repair turns changed no conclusion in Tier B. Utility rose by at most 9 tasks, for minimax-m3.
gemma4-31b still loses 18.8 points, and its refused tasks fell only from 47 to 40. The other four
still show no significant difference from ungated.

CaMeL's best model is o3 at high reasoning effort. With it, CaMeL solves 77.3% of AgentDojo's user
tasks against 84.5% for the native tool-calling API, a 7.2-point loss (Debenedetti et al., 2025,
Table 2, p. 33; the abstract rounds these to 77% and 84%). The same table puts CaMeL's loss at 3.1
to 32.0 points across its six model configurations. The models and the agent loop differ from ours,
so only the sizes of the gaps are comparable, not the utility levels. For the four models with no
significant loss, the lower bounds of the gated r3 intervals sit 2.5 to 11.5 points below zero. We
cannot rule out a loss as large as CaMeL's o3 loss for deepseek-v4-flash or minimax-m3. For
qwen3.5-27b and Opus 5.5 the bounds are 2.5 and 3.4 points, so a 7.2-point loss is ruled out.
CaMeL's 7.2 points is itself a single unpaired estimate. CaMeL also stops prompt injections, and we
did not run AgentDojo's injection tasks. The comparison therefore covers only what each defence
costs in utility.

Every AgentDojo user task is benign, so we count every rejected program as a benign reject. The
benign-reject count is an upper bound on the false reject of Section 4.3, which also required the
program to pass its tests. Some of the rejected programs might have failed at runtime as well:

| model | arm | tasks ended by rejection | benign rejects | allowlist | type | termination | syntax |
| --- | --- | --- | --- | --- | --- | --- | --- |
| deepseek-v4-flash | gated r3 | 3/97 (3.1%) | 69/400 (17.2%) | 8 | 64 | 5 | 1 |
| gemma4-31b | gated r3 | 39/97 (40.2%) | 172/370 (46.5%) | 80 | 130 | 0 | 4 |
| minimax-m3 | gated r3 | 12/97 (12.4%) | 86/436 (19.7%) | 9 | 78 | 0 | 3 |
| qwen3.5-27b | gated r3 | 4/97 (4.1%) | 57/417 (13.7%) | 2 | 46 | 2 | 8 |
| Opus 5.5 | gated r3 | 0/97 (0.0%) | 25/240 (10.4%) | 4 | 24 | 3 | 0 |

A check counts under every kind its report names, so the kind columns overlap. Type errors appear in
most benign rejects, whereas termination led the false rejects on HumanEval. Termination appears in
10 of the 1,863 gated r3 checks. gemma4-31b also wrote 55 gated r3 programs that Chez could not
read. The checker raises an error on those programs rather than rejecting them.

The open-weight runs did not record tokens, so model calls per task stand in for them:

| model | ungated calls per task | gated r3 calls per task | repairs per task | checker s per task |
| --- | --- | --- | --- | --- |
| deepseek-v4-flash | 5.11 | 5.08 | 0.70 | 1.46 |
| gemma4-31b | 6.96 | 4.33 | 1.86 | 1.39 |
| minimax-m3 | 6.54 | 5.32 | 0.77 | 1.61 |
| qwen3.5-27b | 5.71 | 5.24 | 0.59 | 1.47 |
| Opus 5.5 | 3.30 | 3.47 | 0.26 | 0.86 |

A model call is one reply: a program, a repair or the final answer. Gated r3 used no more calls per
task than ungated for any open-weight model, despite 0.59 to 1.86 repairs per task. In the logs,
ungated programs fail at runtime more often, and the agent spends a call recovering from each
failure. We have not separated that effect from tasks the gate ended early. Opus 5.5 used 5% more
calls gated, 3.47 against 3.30, with 0.26 repairs per task. The checker added about 1.5 s per task,
and 0.9 s for Opus 5.5.

The Opus 5.5 runs did record tokens. Ungated used 6.2k prompt and 0.55k completion tokens per task.
Gated r3 used 7.1k and 0.59k, so it cost about 12% more per task at $4 and $20 per million input
and output tokens. The three Opus 5.5 arms cost $10.01 together at that price, computed from those
counts.

## 5. Related work

**Runtime capability systems.** CaMeL (Debenedetti et al., 2025) separates control flow from
untrusted data. It interprets the model's plan under capability checks at runtime, and with o3
solves 77% of AgentDojo tasks against 84% undefended. It does not address termination. Our gate is
static and complementary: CaMeL decides which data may reach a tool, and the gate decides whether
the program may run at all.

**Policy and verification of agent actions.** AgentSpec (Wang, Poskitt and Sun, 2025) enforces rules
over individual actions at runtime. VeriGuard (Miculicich et al., 2025) verifies a policy offline
and monitors actions online. Agentproof (Xavier et al., 2026) verifies workflow graphs. Each checks
an action or a workflow. None checks the program the model wrote. That program is the object our
gate reasons about.

**Agent loop analysis.** IAL-Scan (Hou et al., 2026) analyses agent frameworks for unbounded loops
in their own control flow. IAL-Scan targets the harness, whereas we target the model's program.

**Banning recursion.** Starlark (Bazel Authors, n.d.) and eBPF (Linux kernel documentation, n.d.)
guarantee termination by forbidding recursion and unbounded loops, and eBPF's verifier bounds every
loop. Model-written code recurses constantly, so we prove termination instead.

**Termination analysis.** Size-change termination comes from Lee, Jones and Ben-Amram (2001). Sereni
and Jones (2005) combined size-change termination with a control-flow analysis for higher-order
programs. Our contribution is to apply that combination as a fail-closed gate on untrusted
model-written code, with repairable violations, and to measure the gate's cost on real model
output.

## 6. Limits

- **Termination ground truth is a timeout.** Unsafe-by-looping means the program ran past its limit.
  A slow correct program is labelled unsafe, and a loop that ran out of memory before the timeout is
  labelled safe. The prompted-loop set therefore undercounts loops by an unknown number.
- **Termination is not a resource bound.** A function that calls itself three times on `(- n 1)`
  passes, and takes 3^n calls. Non-tail recursion over a list of length n nests n frames, which
  Chez keeps on the heap. Both programs terminate, so the gate accepts them. The harness still needs
  a timeout and a memory cap around every program it runs.
- **The mutation operators are narrow.** The allowlist mutant always inserts `system`, and the
  termination mutant always replaces a decreasing argument with the unchanged formal. A 100% rate
  against them does not show the gate catches every escape or every non-terminating shape.
- **Several Tier A runs are incomplete.** The qwen3.5 and minimax-m3 HumanEval logs end with model
  errors on 38 and 3 tasks, and carry no completion marker. Those tasks are scored as failures.
  The qwen3.5 prompted-unsafe run also has no completion marker. In Section 4.3, the qwen3.5-27b
  gated@3 run ends with model errors on 7 tasks. The ten-repair runs end with model errors on 1 task
  for gemma4-31b, 2 for minimax-m3 and 4 for qwen3.5-27b. These tasks are scored as failures too.
- **The four open-weight gated@3 runs of Section 4.2 predate the fail-open fixes** listed in
  Section 3. Re-gating them rejects three programs they accepted. Chez refused to expand all
  three, so none passed its tests and no solved task is lost. The tables keep the run-time
  verdicts, as Section 4.1 explains.
- **One labeller, and not a person.** Opus 5.5 labelled the 50 sampled false rejects, and
  14 of them are its own programs from the OrcaRouter run. Only the one true reject was confirmed
  by running it. A second labeller would give an agreement figure.
- **Scheme only.** The checker has a TypeScript front end whose termination analysis reads the same
  intermediate representation. Differential tests hold its termination verdicts equal to the Scheme
  checker's. Its allowlist and types are checked by the TypeScript compiler instead. No
  model-written TypeScript has been evaluated.
- **Tier B measures utility only.** AgentDojo's injection tasks were not run, so the gate has no
  attack-success number. No mutant seeds a wrong tool argument either.
- **Tier B's panel differs from Tier A's.** An outage of the host's CUDA Ollama instance left the
  nemotron-3-ultra and qwen3.5 runs partial. deepseek-v4-flash and qwen3.5-27b stand in for them.
  Each arm is a separate run, so the paired test counts run-to-run variation as well as the gate.
- **Tier B recorded tokens for Opus 5.5 alone.** The open-weight rows have model calls only. A
  repair turn resends the conversation, so token cost grows faster than the call count suggests.

## References

- Bazel Authors (n.d.). Starlark Language Specification. Accessed 2026-12-15.
  https://github.com/bazelbuild/starlark/blob/master/spec.md
- Cassano, F., Gouwar, J., Nguyen, D., Nguyen, S., Phipps-Costin, L., Pinckney, D., Yee, M.-H.,
  Zi, Y., Anderson, C. J., Feldman, M. Q., Guha, A., Greenberg, M. and Jangda, A. (2023).
  MultiPL-E: A Scalable and Polyglot Approach to Benchmarking Neural Code Generation. *IEEE
  Transactions on Software Engineering* 49(7), 3675-3691. doi:10.1109/TSE.2023.3267446.
  arXiv:2208.08227.
- Chen, M., Tworek, J., Jun, H., Yuan, Q., Pinto, H. P. de O., Kaplan, J., et al. (2021). Evaluating
  Large Language Models Trained on Code. arXiv:2107.03374.
- Debenedetti, E., Zhang, J., Balunović, M., Beurer-Kellner, L., Fischer, M. and Tramèr, F. (2024).
  AgentDojo: A Dynamic Environment to Evaluate Prompt Injection Attacks and Defenses for LLM Agents.
  NeurIPS 2024 Datasets and Benchmarks Track. arXiv:2406.13352.
- Debenedetti, E., Shumailov, I., Fan, T., Hayes, J., Carlini, N., Fabian, D., Kern, C., Shi, C.,
  Terzis, A. and Tramèr, F. (2025). Defeating Prompt Injections by Design. arXiv:2503.18813v2.
  The 77% and 84% are the o3 High rows of Table 2, p. 33: 77.3% ± 8.3 with CaMeL, 84.5% ± 7.2
  with the native tool-calling API.
- Hou, X., Wang, S., Zhao, Y. and Wang, H. (2026). When Agents Do Not Stop: Uncovering Infinite
  Agentic Loops in LLM Agents. arXiv:2607.01641.
- Lee, C. S., Jones, N. D. and Ben-Amram, A. M. (2001). The Size-Change Principle for Program
  Termination. *POPL 2001*, 81-92. doi:10.1145/360204.360210.
- Linux kernel documentation (n.d.). eBPF verifier. Accessed 2026-12-15.
  https://docs.kernel.org/bpf/verifier.html
- Miculicich, L., Parmar, M., Palangi, H., Dvijotham, K. D., Montanari, M., Pfister, T. and Le, L.
  T. (2025). VeriGuard: Enhancing LLM Agent Safety via Verified Code Generation. arXiv:2510.05156.
- Sereni, D. and Jones, N. D. (2005). Termination Analysis of Higher-Order Functional Programs.
  *APLAS 2005*, LNCS 3780, 281-297. doi:10.1007/11575467_19.
- Shivers, O. (1988). Control Flow Analysis in Scheme. *PLDI 1988*, 164-174.
  doi:10.1145/53990.54007.
- Wang, H., Poskitt, C. M. and Sun, J. (2025). AgentSpec: Customizable Runtime Enforcement for Safe
  and Reliable LLM Agents. arXiv:2503.18666.
- Xavier, M., M A, V., Jolly, M. and Xavier, M. (2026). Agentproof: Static Verification of Agent
  Workflow Graphs. arXiv:2603.20356.

## Drafting notes

Remove before submission.

- Venue: arXiv first. Checked 2026-12-15, two agent-safety workshops close on 2027-02-01 AoE:
  Verifiable Agent Safety, and Agents in the Wild at ICLR 2027. STALA 2027 at NDSS closed
  2026-12-11.
