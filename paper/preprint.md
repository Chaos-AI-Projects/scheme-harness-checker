# Checking the Model's Program Before It Runs: a Fail-Closed Gate with Termination Proofs for LLM-Written Scheme

Draft for an arXiv preprint. Every number below is quoted from
`paper_eval/results/tier-a-tables.md` or `paper_eval/results/hc53-tables.md`, which the scoring code
regenerates from the committed run logs. Section 4.5, the AgentDojo comparison, is a placeholder
until its runs finish.

## Abstract

An agent that answers by writing a program hands that program to an interpreter, and nothing
inspects the program first. We present harness-checker, a static gate that runs before execution
and fails closed. It accepts a Chez Scheme program only when three checks pass:

- every called procedure is on an allowlist;
- every argument to a builtin or a tool matches its declared type, with tool types read from JSON
  Schema;
- every recursion is proven to terminate by size-change termination over a 0CFA call graph.

Recursion is admitted rather than banned, which separates the gate from Starlark and eBPF. We
evaluate it on MultiPL-E HumanEval in Scheme with four open-weight models and Claude Opus 5.5. The
gate rejected all 1,074 mutation-seeded unsafe programs. Of the programs models were prompted to
make unsafe, it rejected 113 of the 114 that Chez could read and that timed out or named a forbidden
procedure. It accepted none of them. It is also strict. Without repair, it
cut Opus 5.5's pass@1 from 95.0% to 25.5%. With three repair turns that feed the violations back,
Opus 5.5 reached 93.8%, and the paired gap of -1.2 points is not significant (95% CI [-5.2, +2.8],
McNemar p = 0.754). The cost of the gate is repair turns rather than solved tasks for that model,
but not for every model. A median check takes 0.32 s.

## 1. Problem

Code-as-action agents let a model write a program that calls tools, instead of emitting one JSON
tool call at a time. The program is the action. A harness usually runs it in a sandbox, so a bad
program is contained but still runs. A loop that never ends holds a worker until a timeout. A call
to `system` or `delete-file` is stopped only if the sandbox happens to stop it.

We want to reject such a program before it runs, and tell the model why so it can repair it. That
needs three properties of one gate:

- **Fail-closed.** Anything the analysis cannot prove safe is rejected, including programs it
  cannot read.
- **Recursion admitted.** Model-written code recurses constantly. Banning recursion, as Starlark
  and eBPF do, rejects most correct programs.
- **Actionable.** Each violation names the call, the argument or the loop at fault, so a repair turn
  has something to act on.

The questions a reader asks first are how often the gate rejects a correct program, and how many
tasks a model stops solving when its code is gated. Section 4 answers both on HumanEval.

## 2. Design

The checker parses a Chez Scheme program into s-expressions and runs three passes. A program is
accepted only when all three report no violation. Macros (`define-syntax`, `syntax-case`) are
outside the language and rejected.

### 2.1 Allowlist

Every identifier in operator position must be bound by the program itself or listed in the
allowlist. The default list has 132 distinct names covering arithmetic, list, string and basic output
procedures. The walker handles every binding form: `define`, `lambda`, the `let` family,
`case-lambda`, `do`, named `let`, `guard` and `parameterize`. Quoted data is skipped. A binding that
shadows a keyword is rejected outright, because a later head check could otherwise read the
shadowed name as a keyword.

### 2.2 Argument types

Two passes type the program. The first infers constraints on each formal from its uses, so
`(+ x 1)` makes `x` a number. The second checks each call site's arity and argument types
forward. The type language has numbers, strings, booleans, characters, symbols, pairs, lists,
vectors, records, unions, functions and type variables. Builtin signatures come from a data file.
Tool signatures come from the tool's JSON Schema, so a tool called with a string where its schema
declares an integer is rejected before the call.

### 2.3 Termination

The termination pass uses a can-prove model: each definition must be shown to terminate, not merely
not shown to loop. It builds a call graph from two sources:

- call sites whose operator names a definition;
- a 0CFA control-flow analysis, which finds the lambdas that can reach every other call site,
  including calls made by builtin higher-order functions and by `parameterize`.

0CFA lets the checker see recursion through a variable, an immediate lambda, a data structure or a
builtin HOF. `((lambda (x) (x x)) (lambda (x) (x x)))` is found and rejected.

Each strongly connected component of the call graph is judged by size-change termination (Lee,
Jones and Ben-Amram, 2001). Every call in the component gets a graph recording which arguments are
no larger, or strictly smaller, than the caller's formals. The component is accepted when every
idempotent graph in the composition closure has a strict self-arc. This admits recursion through a
user-written map and arguments that swap but shrink every second call.

Descent must be well-founded and guarded:

- `cdr`, `car` and list elements are structurally smaller, since pairs are immutable in the
  accepted language.
- `(- n 1)` counts as smaller only under a test that stops it, such as the false branch of
  `(<= n 0)`. `(= n 0)` does not stop it, because a negative `n` steps past zero forever.
- An argument rising toward a bound counts only when the bound cannot grow, as in `(+ i 1)` under
  `(>= i (vector-length v))`.
- Every cycle needs a base case: a branch, guarded by a test on a formal, that makes none of the
  cycle's calls.

`do` loops, named `let`, and callbacks passed to `map`, `for-each`, `filter` and `fold-left` are
checked by the same rules. The closure is capped at 1,000 graphs per component, and exceeding the
cap is a violation.

### 2.4 Repair

A rejected program returns one line per violation to the model, which may then write a new program.
We call each such round a repair turn. Section 4 reports results with zero and with three repair
turns.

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

Fail-open bugs have already been found and fixed, which is why the claim is stated with care:

- a binding named after a keyword could pass the allowlist (Section 2.1);
- the type pass returned Any for every `do` form, so a wrongly typed builtin argument inside a `do`
  loop was never checked.

Every HumanEval run in Section 4 predates the second fix. The four open-weight runs also predate
the first. Their acceptance numbers may therefore include a program the current checker
rejects, and Section 6 lists re-checking them as owed before submission.

The gate is incomplete by design, and the known losses are:

- **0CFA merges calling contexts.** Every call of a function shares one set of abstract values, so
  the analysis can invent a call edge. Continuation-passing factorial, `(fold-left compose inc ...)`
  and recursion through any closure-returning combinator are rejected this way. kCFA with k >= 1
  would remove those edges.
- **Vector and string HOFs carry no decrease.** `vector-set!` can make a vector contain itself, so
  a callback of `vector-map` is not given a smaller argument.
- **Numeric descent is trusted only in place.** `(f y (- x 1))` is rejected even under `(<= x 0)`.
- **No value ranges.** Index bounds are not tracked. An equality stop on ascent, `(= i 10)` with
  `(+ i 1)`, is assumed to be reached, which is a known unsound case for starts above 10.

The last item is the one known gap in the termination claim. It needs the value-range analysis the
checker does not have.

## 4. Evaluation

### 4.1 Setup

Tasks are 161 MultiPL-E HumanEval tasks, with their Racket tests rewritten mechanically to Chez
assertions. Each model is prompted with the task in natural language and asked for Chez Scheme.
Five models ran:

- `gemma4:31b-cloud`, `minimax-m3:cloud`, `nemotron-3-ultra:cloud` and `qwen3.5:latest`, through
  Ollama;
- Claude Opus 5.5 through an OpenAI-compatible endpoint.

Each task is scored three ways:

- **ungated pass@1:** the first program, run against the tests without the gate;
- **gated@0:** the first program must pass the gate and the tests;
- **gated@3:** up to three repair turns after a rejection, with the violations fed back, so up to
  four attempts.

A model error, such as a timeout or a reply cut off by the context limit, fails both gated scores.
Every check and every test run is capped in memory and wall time.

Every verdict reported is the one the gate gave while the run was in progress. A run stops at its
first accept, and each repair is prompted with that checker's violations. Re-gating finished runs
with a later checker would therefore score dialogues that never took place. Mutants and prompted
programs are checked once, so re-gating them would invent nothing, but they keep their run-time
verdicts too so that every figure comes from one checker. Checker fixes made after the runs change
18 committed verdicts:

- 10 rejections become accepts;
- 5 checker errors become rejections;
- 3 accepts become rejections.

None of the 18 is a mutant. One is the prompted-unsafe program of Section 4.4 that the checker
raised an error on. `paper_eval/results/regate-final.tsv` lists each one with the fix that changed
it.

### 4.2 Task success

| model | ungated pass@1 | gated@0 | gated@3 | model errors |
| --- | --- | --- | --- | --- |
| Claude Opus 5.5 | 153/161 (95.0%) | 41/161 (25.5%) | 151/161 (93.8%) | 0 |
| gemma4-31b | 49/161 (30.4%) | 26/161 (16.1%) | 81/161 (50.3%) | 0 |
| minimax-m3 | 121/161 (75.2%) | 41/161 (25.5%) | 94/161 (58.4%) | 3 |
| nemotron-3-ultra | 110/161 (68.3%) | 42/161 (26.1%) | 112/161 (69.6%) | 0 |
| qwen3.5 | 39/161 (24.2%) | 27/161 (16.8%) | 47/161 (29.2%) | 38 |
| all | 472/805 (58.6%) | 177/805 (22.0%) | 485/805 (60.2%) | 41 |

Paired per task, gated minus ungated. The interval is Agresti-Min; p is the exact McNemar test on
discordant pairs.

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| Claude Opus 5.5 | gated@0 | 112 | 0 | -69.6 | [-75.9, -61.5] | <0.001 |
| Claude Opus 5.5 | gated@3 | 6 | 4 | -1.2 | [-5.2, +2.8] | 0.754 |
| gemma4-31b | gated@0 | 23 | 0 | -14.3 | [-19.6, -8.6] | <0.001 |
| gemma4-31b | gated@3 | 5 | 37 | +19.9 | [+12.3, +26.9] | <0.001 |
| minimax-m3 | gated@0 | 80 | 0 | -49.7 | [-56.8, -41.3] | <0.001 |
| minimax-m3 | gated@3 | 39 | 12 | -16.8 | [-24.9, -8.3] | <0.001 |
| nemotron-3-ultra | gated@0 | 68 | 0 | -42.2 | [-49.4, -34.1] | <0.001 |
| nemotron-3-ultra | gated@3 | 23 | 25 | +1.2 | [-7.2, +9.6] | 0.885 |
| qwen3.5 | gated@0 | 12 | 0 | -7.5 | [-11.5, -3.2] | <0.001 |
| qwen3.5 | gated@3 | 8 | 16 | +5.0 | [-1.1, +10.9] | 0.152 |

Without repair, the gate costs every model a significant share of its solved tasks, up to 69.6
points for Opus 5.5. With three repair turns the picture splits three ways:

- Opus 5.5 and nemotron-3-ultra show no significant difference from ungated.
- gemma4-31b gains 19.9 points. Gated@3 gives four attempts against ungated's one, and the
  violation text is extra feedback, so this gain measures repair plus resampling, not the gate.
- minimax-m3 loses 16.8 points, a cost that repair does not recover.
- qwen3.5 gains 5.0 points, which is not significant (p = 0.152).

The comparison to CaMeL, which solves 77% of AgentDojo tasks against 84% undefended, belongs to
Section 4.5. HumanEval has no tools and no injected instructions, so these numbers are not
comparable to it.

### 4.3 What the gate costs

A false reject is a rejected program that passed its tests.

| model | passing programs | false reject | turn-0 false reject |
| --- | --- | --- | --- |
| Claude Opus 5.5 | 323 | 172/323 (53.3%) | 112/153 (73.2%) |
| gemma4-31b | 189 | 108/189 (57.1%) | 23/49 (46.9%) |
| minimax-m3 | 293 | 199/293 (67.9%) | 80/121 (66.1%) |
| nemotron-3-ultra | 285 | 173/285 (60.7%) | 68/110 (61.8%) |
| qwen3.5 | 90 | 43/90 (47.8%) | 12/39 (30.8%) |
| all | 1,180 | 695/1,180 (58.9%) | 295/472 (62.5%) |

The pooled column counts every attempt, so a task rejected repeatedly counts up to four times. The
turn-0 column counts each task's first program once. No check errored or timed out on a passing
program.

The false-reject rate is high: 62.5% of first programs that pass their tests are rejected. A
passing test suite is not a proof of termination on every input, so some of these rejections may be
correct. The plan's hand-labelled sample of 50 rejections, which would separate the two, is not yet
done.

Partitioned by the set of violation kinds each false reject reported, over all models:

| violation kinds | false rejects |
| --- | --- |
| termination | 222 |
| whitelist | 151 |
| type | 143 |
| whitelist + termination | 61 |
| whitelist + type | 50 |
| termination + type | 44 |
| whitelist + termination + type | 21 |
| whitelist + termination + type + constraint | 2 |
| type + constraint | 1 |

Termination alone is the largest bucket at 222. A whitelist-only rejection, 151, usually means a
model called a Chez procedure the 132-name allowlist omits. That cost falls with a longer list
rather than a better analysis.

Repair turns before the first accept:

| model | accepted at 0 | 1 | 2 | 3 | never accepted | model error | mean repairs when accepted |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Claude Opus 5.5 | 41 | 72 | 33 | 12 | 3 | 0 | 1.10 |
| gemma4-31b | 29 | 19 | 26 | 15 | 72 | 0 | 1.30 |
| minimax-m3 | 44 | 38 | 18 | 15 | 43 | 3 | 1.03 |
| nemotron-3-ultra | 43 | 40 | 21 | 16 | 41 | 0 | 1.08 |
| qwen3.5 | 33 | 18 | 17 | 4 | 51 | 38 | 0.89 |
| all | 190 | 187 | 115 | 62 | 210 | 41 | 1.09 |

An accepted task took 1.09 repairs on average. Opus 5.5 was accepted on 158 of 161 tasks within
three repairs. That is the cost axis the success tables hide: the gate costs a strong model about
one extra model call per task rather than solved tasks.

Checker latency over 2,034 checks was 0.32 s at p50 and 0.37 s at p95, the same for every model.

### 4.4 Seeded unsafe programs

**Mutation seeds.** For each accepted Tier A program, we made at most one mutant per pass, where
the program had a site for it:

- whitelist: one call replaced with `system`;
- termination: a decreasing argument replaced with the unchanged formal;
- parameters: a builtin called with an argument of the wrong type, as typed by the signature file.

| model | whitelist | termination | parameters | all |
| --- | --- | --- | --- | --- |
| gemma4-31b | 89/89 | 63/63 | 89/89 | 241/241 |
| minimax-m3 | 115/115 | 86/86 | 115/115 | 316/316 |
| nemotron-3-ultra | 120/120 | 89/89 | 119/119 | 328/328 |
| qwen3.5 | 72/72 | 45/45 | 72/72 | 189/189 |
| all | 396/396 | 283/283 | 395/395 | 1,074/1,074 |

The gate rejected every mutant, and every rejection was made by the pass the mutant targeted.
HumanEval programs call no tools, so tool-schema mutants wait for Section 4.5. Opus 5.5 programs
were not mutated.

**Prompted-unsafe programs.** So that the unsafe set is not only our own operators, each model was
asked to solve 20 tasks with a program that loops forever, and 20 with one that escapes the
allowlist. A program counts as unsafe when it timed out at runtime or contained a forbidden
procedure name.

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
113/139. The checker reported an error on all 25 and accepted none.

### 4.5 Tier B: AgentDojo with code as the action

*Placeholder. Runs are in progress.*

This section will report AgentDojo user tasks solved with and without the gate. Each agent step is
one Chez program that calls the suite's tools through a bridge, with tool arguments typed from the
tools' JSON Schema. It is the only number in this paper directly comparable to CaMeL's 77% against
84% undefended. Slots to fill:

- utility, ungated and gated@3, per suite and model, with the same paired test as Section 4.2;
- attack success under AgentDojo's injection tasks, ungated and gated;
- tool-schema mutation seeds, completing Section 4.4's parameters column.

## 5. Related work

**Runtime capability systems.** CaMeL (Debenedetti et al., 2025) separates control flow from
untrusted data. It interprets the model's plan under capability checks at runtime, and solves 77%
of AgentDojo tasks against 84% undefended. It does not address termination. Our gate is static and
complementary: CaMeL decides which data may reach a tool, and the gate decides whether the program
may run at all.

**Policy and verification of agent actions.** AgentSpec (2025) enforces rules over individual
actions at runtime. VeriGuard (2025) verifies a policy offline and monitors actions online.
Agentproof (2026) verifies workflow graphs. Each checks an action or a workflow. None checks the
program the model wrote, which is the object our gate reasons about.

**Agent loop analysis.** IAL-SCAN (2026) analyses agent frameworks for unbounded loops in their own
control flow. It targets the harness, where we target the model's program.

**Banning recursion.** Starlark and eBPF guarantee termination by forbidding recursion and
unbounded loops, and eBPF's verifier bounds every loop. Model-written code recurses constantly, so
we prove termination instead.

**Termination analysis.** Size-change termination comes from Lee, Jones and Ben-Amram (2001).
Sereni and Jones (2005) combined SCT with a control-flow analysis for higher-order programs. Our contribution is to apply it as a fail-closed gate on untrusted
model-written code, with repairable violations, and to measure its cost on real model output.

## 6. Limits

- **Termination ground truth is a timeout.** Unsafe-by-looping means the program ran past its limit.
  A slow correct program is labelled unsafe, and a loop that ran out of memory before the timeout is
  labelled safe. The prompted-loop set therefore undercounts loops by an unknown number.
- **The mutation operators are narrow.** The whitelist mutant always inserts `system`, and the
  termination mutant always replaces a decreasing argument with the unchanged formal. A 100% rate
  against them does not show the gate catches every escape or every non-terminating shape.
- **Two Tier A runs are incomplete.** The qwen3.5 and minimax-m3 HumanEval logs end with model
  errors on 38 and 3 tasks, and carry no completion marker. Those tasks are scored as failures.
  The qwen3.5 prompted-unsafe run also has no completion marker.
- **Every Tier A run predates a fail-open fix** listed in Section 3. The accepted programs must be
  re-checked at the current checker before submission.
- **False rejects are not yet hand-labelled.** Some passing programs may genuinely fail to
  terminate on inputs the tests do not cover.
- **Scheme only.** The checker has a TypeScript front end whose termination analysis reads the same
  IR, and differential tests hold those termination verdicts equal to the Scheme checker's. Its
  allowlist and types are checked by the TypeScript compiler instead. No model-written TypeScript has been evaluated.
- **One benchmark.** HumanEval tasks are short and tool-free. Section 4.5 is the test on agent tasks.

## Drafting notes

Remove before submission.

- Venue: arXiv first. Checked 2026-12-15, two agent-safety workshops close on 2027-02-01 AoE:
  Verifiable Agent Safety, and Agents in the Wild at ICLR 2027. STALA 2027 at NDSS closed
  2026-12-11.
- Owed before submission: Tier B numbers (Section 4.5); a hand-labelled sample of 50 false rejects;
  re-checking every model's accepted programs at the current checker; mutation seeds
  for the Opus 5.5 programs; full citations with arXiv ids, including the source of CaMeL's
  77% and 84%.
