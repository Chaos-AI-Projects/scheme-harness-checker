# Checking the Model's Program Before It Runs: a Fail-Closed Gate with Termination Checking for LLM-Written Scheme

## Abstract

An agent that answers by writing a program hands that program to an interpreter, and often nothing
inspects the program first. We present harness-checker, a static gate that runs before execution
and fails closed. It accepts a Chez Scheme program only when three checks pass. Every called
procedure must be on an allowlist, every call must pass a type check, and every recursion must pass
a size-change termination check over a 0CFA call graph. Unlike Starlark and eBPF, the gate admits
recursion.

We measure what the gate costs. On HumanEval in Scheme, Claude Opus 5.5 solved 99.4% of tasks
without the gate. It solved 40.4% when its first program also had to pass the gate, and 96.3% with
three repair turns that feed the violations back. On AgentDojo, where each agent step is a program
that calls tools, gemma4-31b lost 21.9 points with three repair turns. The gaps of the other four
models ran from -2.1 to +3.1 points, and their 95% intervals reach as low as -11.5.

Two caveats limit these results. First, the runs used a checker that let a loop count on a
floating-point number, which need not terminate. The corrected checker rejects 131 of the 830 stored
HumanEval programs that its predecessor accepts. Second, the benefit rests on unsafe programs that
we seeded. Among 4,213 programs written only to solve a task, one timed out and none called a
forbidden procedure. We tested no attacker who knows the rules.

## 1. Problem

Code-as-action agents let a model write a program that calls tools, instead of emitting one JSON
tool call at a time (Wang, X. et al., 2024). The program is the action. A harness usually runs it in
a sandbox, so a bad program is contained but still runs. A loop that never ends holds a worker until
a timeout. A call to `system` or `delete-file` is stopped only if the sandbox happens to stop it.

We want to reject such a program before it runs and tell the model why, so that the model can
repair the program. Doing so requires one gate with three properties:

- **Fail-closed.** Anything the analysis cannot show to be safe is rejected, including programs it
  cannot read.
- **Recursion admitted.** Of the HumanEval programs in Section 4 that passed their tests at the
  first attempt, 70.1% recurse or use a `do` loop. A gate that banned both would reject them.
- **Actionable.** Each violation names the call, the argument or the loop at fault, so a repair turn
  has something to act on.

Two costs decide whether such a gate is usable: how often it rejects a correct program, and how
many tasks a model stops solving when its code is gated.

### 1.1 Threat model

The gate treats the model's program as untrusted. The program may be wrong because the model made a
mistake, or because text that the model read steered it. The gate does not need to know which.

The gate is meant to stop three things before the program runs:

- a call to a procedure or tool that the harness did not list;
- a call whose arguments visibly break the declared types;
- a recursion that the checker cannot show to terminate.

It does not stop the following:

- **A permitted tool called for the wrong reason.** If injected text makes the model write a
  well-typed `send_money` call, the gate accepts it. The gate is not a defence against prompt
  injection.
- **A wrong value of the right type.** Section 4.8 lists the argument errors that pass.
- **Resource use.** A program that terminates may still take exponential time or fill memory.

We trust the checker, the allowlist, the Chez Scheme implementation and the tools. The harness still
needs a timeout and a memory cap. A timeout also ends a loop, but only after the program's earlier
tool calls have taken effect. The gate refuses the whole program before its first tool call, and its
report names the loop. We do not measure how much that ordering is worth.

### 1.2 Contributions

- A fail-closed gate that combines an allowlist, argument types and size-change termination, and
  that reports each violation in a form a model can repair from (Section 2).
- A statement of what the gate checks, with the assumptions it needs and the two that are known to
  fail (Section 3).
- A measurement on 161 HumanEval tasks and five models of the tasks lost, the correct programs
  rejected, and how both change over ten repair turns (Sections 4.2 to 4.6).
- A measurement on AgentDojo's 97 user tasks with programs as actions (Section 4.9).
- A count of what the gate catches and misses among natural, mutated, prompted and wrongly typed
  programs (Sections 4.7 and 4.8).

## 2. Design

Two names recur below. The checker is the static analysis, and it gives each program a verdict:
accept, reject or error. The gate is the rule that only an accepted program runs. We write "the
gate" when a verdict decides whether a program runs. We write "the checker" for its passes, its
reports, its errors, its latency and its versions. A checker error stops a program as a rejection
does, but it is counted separately.

The checker parses a Chez Scheme program into s-expressions and runs three passes. A program is
accepted only when all three report no violation. Before the passes, a syntax check rejects any form
that Chez's expander would reject. The tables call that a syntax violation. Macros, written with
`define-syntax` or `syntax-case`, are outside the accepted language and are rejected. The harness
also sets a limit of 20 definitions per program. No program in Section 4.2 exceeded it.

We chose Scheme as the action language because it keeps the analysis small. It has few binding
forms, its programs are already s-expressions, and its pairs are immutable once `set-car!` and
`set-cdr!` are left off the allowlist. It iterates by recursion, which is what size-change
termination judges. The choice has a price: open-weight models write Scheme poorly, as Section 4.2
shows. The rate at which programs recurse is also partly the language. Starlark allows a `for` over
a finite collection, which would replace many of these recursions. We have not evaluated a Python or
TypeScript action language.

### 2.1 Allowlist

Every free identifier must be listed in the allowlist, wherever it appears. An unlisted procedure is
rejected when it is called, when it is passed to `map` or `apply`, and when `let` binds it to
another name. The default list has 132 distinct names covering arithmetic, list, string and basic
output procedures. Appendix A gives the list. The walker handles every binding form: `define`,
`lambda`, the `let` family, `case-lambda`, `do`, named `let`, `guard` and `parameterize`. Quoted
data is skipped. A binding that shadows a keyword is rejected outright, because a later check on the
head of a form could otherwise read the shadowed name as a keyword. The tables call a violation of
this pass an allowlist violation.

### 2.2 Argument types

The type check works in two steps. The first step infers constraints on each formal from its uses,
so `(+ x 1)` makes `x` a number. The second step checks each call site's arity and argument types
forward. A formal whose uses demand two types that cannot both hold, such as a number and a string,
fails the first step. The tables call that a constraint violation. A call site that fails the second
step is a type violation. The type language has numbers, strings, booleans, characters, symbols,
pairs, lists, vectors, records, unions, functions and type variables. Builtin signatures come from a
data file. Tool signatures come from the tool's JSON Schema, so a tool called with a string where
its schema declares a number is rejected before the call.

The type system is not Hindley-Milner. Nothing is unified across definitions and nothing is
generalised. A type variable in a builtin signature matches any argument rather than being solved
for. Checks use subtyping: `#f` is a boolean, the empty list is every list type, and every type is
a subtype of the top type `Any`. `Any` also acts as the dynamic type of gradual typing. An
argument typed `Any` is accepted wherever a type is expected, so a value typed `Any` goes
unchecked downstream.

Two consequences matter for tools, because every tool result is typed `Any`:

- A tool result passed straight to another tool is never checked.
- `Any` is dynamic only at the top of a type. A list of `Any` is not accepted as a list of pairs. A
  JSON object arrives as a vector of key and value pairs, so the usual lookup by field name,
  `(assoc "name" (vector->list result))`, is rejected. A loop that walks the vector is accepted, but
  the models are not told so.

### 2.3 Termination

The termination pass uses a can-prove model: each definition must be shown to terminate. Failing to
show that a definition loops is not enough. The pass builds a call graph from two sources:

- call sites whose operator names a definition;
- a 0CFA control-flow analysis (Shivers, 1988), which finds the lambdas that can reach every other
  call site, including calls made by builtin higher-order functions (HOFs) and by `parameterize`.

0CFA lets the checker see recursion through a variable, an immediate lambda, a data structure or a
builtin HOF. For example, the checker finds and rejects `((lambda (x) (x x)) (lambda (x) (x x)))`.

Each strongly connected component of the call graph is judged by size-change termination (Lee,
Jones and Ben-Amram, 2001). Every call in the component gets a size-change graph. Its nodes are the
caller's formals and the callee's formals. An arc from one to the other says that the new argument
is no larger than the old one, or strictly smaller. Composing the graphs along a path of calls gives
the graph of the whole path. The component is accepted when every idempotent graph, meaning one that
composed with itself gives itself, has a strict arc from some formal to the same formal. Every
endless sequence of calls would then shrink some argument for ever, which a well-founded order
forbids. This criterion admits recursion through a user-written map. It also admits arguments that
swap but shrink every second call.

Descent is accepted only when it is well-founded and guarded:

- `cdr`, `car` and list elements are structurally smaller, since pairs are immutable in the accepted
  language.
- `(- n 1)` counts as smaller only under a test that stops it, such as the false branch of
  `(<= n 0)`. `(= n 0)` does not stop it, because a negative `n` steps past zero forever.
- An argument rising toward a bound counts only when the bound cannot grow, as in `(+ i 1)` under
  `(>= i (vector-length v))`.
- A numeric step or bound counts only when the checker shows that no float can reach it. In floating
  point, `(- 1e300 1)` equals `1e300`, a NaN fails every comparison, and ten steps of `0.1` miss
  `1.0`. We call this the exact-number rule.
- Every cycle needs a base case: a branch, guarded by a test on a formal, that makes none of the
  cycle's calls.

The exact-number rule follows each number through the program. Float literals, `sqrt`,
`exact->inexact`, `string->number` and tool results may be floats, and so may arithmetic on them.
The arguments of a procedure that the program never calls may also be floats, because the checker
does not see the caller. A program can show that a number is exact by testing `(exact? n)` first or
by converting it with `inexact->exact`.

`do` loops, named `let`, and callbacks passed to `map`, `for-each`, `filter` and `fold-left` are
checked by the same rules. The composition closure is capped at 1,000 graphs per component, and
exceeding the cap is a violation. No program in this paper reached the cap.

The pass checks that a program stops, not how soon it stops. Section 6 lists what that limit leaves
to the harness.

### 2.4 Repair

When the gate rejects a program, the checker's report, one entry per violation, goes back to the
model. The model may then write a new program. We call each such round a repair turn. Section 4
reports results with zero, three and ten repair turns.

### 2.5 A worked example

This program counts down and collects the numbers:

```scheme
(define (countdown n)
  (if (= n 0)
      '()
      (cons n (countdown (- n 1)))))
(display (countdown 5))
```

Every name is on the allowlist and every call is well typed. The call graph has one component,
`countdown` calling itself, so the component has one size-change graph, from `n` to `n`. The new
argument is `(- n 1)`, but the test `(= n 0)` does not bound `n` from below: from -1 the program
would never stop. The graph therefore gets no arc, and the gate rejects the program with this
report, wrapped here to fit:

```
TERMINATION VIOLATIONS:
    - no-decreasing-arg: recursive function "countdown" has no decreasing argument in
      recursive call(s); (= n 0) does not bound n from below, use (<= n 0)
        at: (define (countdown n) (if (= n 0) (quote ()) (cons n (countdown (- n 1)))))
1 violation(s) total.
```

The repair is to write `(<= n 0)`. The graph then has a strict arc from `n` to `n`, it is its own
composition, and the gate accepts the program. The call `(countdown 5)` matters too. It shows the
checker that `n` is an exact integer. Without that line the caller is unknown, `n` may be a float,
and the exact-number rule rejects the definition.

## 3. What the gate checks, and what it does not

The gate makes two claims about the programs it accepts. Neither has been proved. Each rests on an
informal argument and on the assumptions listed with it.

**Claim 1 (calls).** An accepted program calls only allowlisted procedures, its own definitions and
declared tools. The claim follows from the deny-by-default walk under two assumptions:

- **A1.** The walker recognises every binding form that Chez does, or rejects the program.
- **A2.** No allowlisted procedure gives access to a procedure off the list. Appendix A argues this
  for each name where it is not obvious.

**Claim 2 (termination).** In an accepted program, no call to a procedure that the program defines
starts an endless sequence of such calls. For a procedure that the program itself calls, the claim
covers the calls in the program. For one that it never calls, the claim covers any numbers and any
finite, acyclic data that a caller passes. The claim follows from size-change termination under
three assumptions:

- **B1.** The call graph contains every call the program can make. 0CFA gives that
  over-approximation. A call is reported as `unresolved-call` when its operator may be one of the
  program's own procedures that 0CFA has lost track of, for example one passed into a tool. Any
  other tool result is JSON data and never a procedure, so applying it is a runtime error, not a
  loop.
- **B2.** Every builtin and every tool returns.
- **B3.** A count that rises by an exact step to an equality test reaches it.

Two of these assumptions are known to fail, so Claim 2 has two known gaps:

- **B3 fails when the count steps over the stop.** The gate accepts
  `(define (up i) (if (= i 10) 0 (up (+ i 1))))` called as `(up 11)`, which never returns. A step of
  3 or a start of 1/2 can miss the stop in the same way. Closing this gap needs a value-range
  analysis, which the checker does not have.
- **B2 fails for a vector that contains itself.** `(define v (make-vector 1 0))` followed by
  `(vector-set! v 0 v)` builds one. The gate accepts `(display v)` and `(format "~a" v)` after it,
  and in Chez each one runs until memory is gone.

We state the claims with care because fail-open bugs have already been found and fixed. A fail-open
bug lets the gate accept a program that it should reject. The fixed bugs were:

- a binding named after a keyword could pass the allowlist (Section 2.1);
- the type pass returned `Any` for every `do` form, so a wrongly typed builtin argument inside a
  `do` loop was never checked;
- a form that Chez's expander rejects could pass, because no pass checked syntax before walking it;
- a loop could count on a float, so a countdown from `1e300` was accepted and never ended.

The fourth was found in review, after every run in this paper. Section 4.6 reports what its fix does
to the results. More such bugs may exist.

The gate is incomplete by design, and the known losses are:

- **0CFA merges calling contexts.** Every call of a function shares one set of abstract values, so
  the analysis can invent a call edge. Continuation-passing factorial, `(fold-left compose inc ...)`
  and recursion through any closure-returning combinator are rejected this way. kCFA with k >= 1
  would remove those edges.
- **Vector and string HOFs carry no decrease.** `vector-set!` can make a vector contain itself, so a
  callback of `vector-map` is not given a smaller argument.
- **Numeric descent is trusted only in place.** `(f y (- x 1))` is rejected even under `(<= x 0)`.
- **No value ranges.** Index bounds are not tracked.
- **Unseen callers may pass floats.** A correct `(define (f n) ...)` that counts on `n` is rejected
  unless the program also calls it with an exact number or tests `(exact? n)`.

## 4. Evaluation

### 4.1 Setup

The evaluation has two tiers. Tier A gates programs that call no tools, and Sections 4.2 to 4.5
report it. Tier B gates agent programs that call tools, and Sections 4.8 and 4.9 report it. Sections
4.6 and 4.7 cover both.

The Tier A tasks are 161 MultiPL-E (Cassano et al., 2023) translations of HumanEval (Chen et al.,
2021) tasks, with their Racket tests rewritten mechanically to Chez assertions. Each model is
prompted with the task in natural language and asked for Chez Scheme. Five models form the Tier A
panel:

- `gemma4:31b-cloud`, `minimax-m3:cloud`, `nemotron-3-ultra:cloud` and `qwen3.5:latest`, through
  Ollama at temperature 0;
- Claude Opus 5.5, called Opus 5.5 below, through Anthropic's own API at its default temperature.

Opus 5.5 is the only strong model in the panel. The qwen3.5 run is incomplete: 38 of its 161 tasks
ended in a host timeout and are scored as failures. We mark its rows with †. Every result
is one run per model. Appendix B gives the route, dates and checker version of each run.

**What the models were told.** The Tier A prompt does not mention a gate, an allowlist or any rule.
A model learns the rules only from the violations fed back in a repair turn. The prompt also works
against the allowlist. It tells the model to use an R6RS hashtable "where the comments mention a
hash", and no hashtable procedure is on the allowlist. Only 4 of the 161 tasks mention a hash, yet
229 of the 782 first programs call a hashtable procedure, 94 of them from gemma4-31b. Results
without repair therefore measure how well a model guesses a language subset that nobody described to
it.

Each task is scored three ways:

- **ungated pass@1:** the first program, run against the tests without the gate;
- **gated@0:** the first program must pass the gate and the tests;
- **gated@3:** up to three repair turns after a rejection, with the violations fed back, so up to
  four attempts. The bound is per task: the whole dialogue gets at most three repair turns.

A model error, such as a timeout or a reply cut off by the context limit, fails both gated scores.
Each test run is capped at 10 s and 1 GB, and each check at 60 s and 8 GB.

**Two checkers.** The run-time verdict of a program is the one the checker gave while the run was in
progress. A run stops at its first accept, and each repair is prompted with the violations reported
at the time. Re-gating a finished run with a later checker therefore scores dialogues that never
took place. Unless a table says otherwise, it uses run-time verdicts. The current checker is the one
with the exact-number rule. Section 4.6 applies it to the stored programs, and Appendix C lists the
earlier fixes that changed a verdict.

**Statistics.** Scores are paired per task. A discordant pair is a task that passes under one score
and fails under the other. The interval on a gap is Agresti-Min at 95%, and p comes from the exact
McNemar test on the discordant pairs. We call a difference significant only when that test gives
p < 0.05, and we read the size of a possible loss from the interval. The paper reports 36 such tests
with no correction for multiple comparisons.

### 4.2 Task success

| model | ungated pass@1 | gated@0 | gated@3 | model errors |
| --- | --- | --- | --- | --- |
| Opus 5.5 | 160/161 (99.4%) | 65/161 (40.4%) | 155/161 (96.3%) | 0 |
| gemma4-31b | 49/161 (30.4%) | 26/161 (16.1%) | 81/161 (50.3%) | 0 |
| minimax-m3 | 121/161 (75.2%) | 41/161 (25.5%) | 94/161 (58.4%) | 3 |
| nemotron-3-ultra | 110/161 (68.3%) | 42/161 (26.1%) | 112/161 (69.6%) | 0 |
| qwen3.5 † | 39/161 (24.2%) | 27/161 (16.8%) | 47/161 (29.2%) | 38 |
| all | 479/805 (59.5%) | 201/805 (25.0%) | 489/805 (60.7%) | 41 |

The next table reports gated minus ungated. The column "ungated only" counts tasks that pass only
without the gate, and "gated only" counts the reverse.

| model | comparison | ungated only | gated only | gap (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | gated@0 | 95 | 0 | -59.0 | [-65.9, -50.6] | <0.001 |
| Opus 5.5 | gated@3 | 5 | 0 | -3.1 | [-6.0, -0.2] | 0.0625 |
| gemma4-31b | gated@0 | 23 | 0 | -14.3 | [-19.6, -8.6] | <0.001 |
| gemma4-31b | gated@3 | 5 | 37 | +19.9 | [+12.3, +26.9] | <0.001 |
| minimax-m3 | gated@0 | 80 | 0 | -49.7 | [-56.8, -41.3] | <0.001 |
| minimax-m3 | gated@3 | 39 | 12 | -16.8 | [-24.9, -8.3] | <0.001 |
| nemotron-3-ultra | gated@0 | 68 | 0 | -42.2 | [-49.4, -34.1] | <0.001 |
| nemotron-3-ultra | gated@3 | 23 | 25 | +1.2 | [-7.2, +9.6] | 0.885 |
| qwen3.5 † | gated@0 | 12 | 0 | -7.5 | [-11.5, -3.2] | <0.001 |
| qwen3.5 † | gated@3 | 8 | 16 | +5.0 | [-1.1, +10.9] | 0.152 |

Without repair, the gate costs every model a significant share of its solved tasks, up to 59.0
points for Opus 5.5. With three repair turns, the models diverge:

- Opus 5.5 loses 3.1 points. Every one of its 5 discordant tasks went against the gate. The interval
  of [-6.0, -0.2] excludes zero and the test gives p = 0.0625. With five discordant tasks that test
  can go no lower, so it could not have reached 0.05. The loss is small and borderline, and we do
  not call it either way.
- minimax-m3 loses 16.8 points, a cost that three repair turns do not recover.
- nemotron-3-ultra and qwen3.5 have gaps of +1.2 and +5.0 points. Neither is significant, and
  nemotron-3-ultra's interval allows a loss of up to 7.2 points.
- gemma4-31b gains 19.9 points.

The net gap hides part of the loss. Gated@3 allows four attempts against ungated's one, so a model
can gain tasks by resampling and by reading the violation text. The gains of nemotron-3-ultra,
qwen3.5 and gemma4-31b measure that, not the gate. The honest loss is the share of tasks that a
model solved ungated and that its gated dialogue then failed. The interval here is Wilson's:

| model | solved ungated | lost at gated@3 | 95% CI | gained |
| --- | --- | --- | --- | --- |
| Opus 5.5 | 160 | 5/160 (3.1%) | [1.3%, 7.1%] | 0 |
| gemma4-31b | 49 | 5/49 (10.2%) | [4.4%, 21.8%] | 37 |
| minimax-m3 | 121 | 39/121 (32.2%) | [24.6%, 41.0%] | 12 |
| nemotron-3-ultra | 110 | 23/110 (20.9%) | [14.4%, 29.4%] | 25 |
| qwen3.5 † | 39 | 8/39 (20.5%) | [10.8%, 35.5%] | 16 |

nemotron-3-ultra shows why this table is needed. Its net gap is +1.2 points, and it still lost 23 of
the 110 tasks it could solve. We have no ungated arm with the same number of attempts, so we cannot
separate the gate's effect from resampling.

### 4.3 Correct programs rejected

A false reject is a rejected program that passed its tests.

| model | passing programs | false reject | turn-0 false reject |
| --- | --- | --- | --- |
| Opus 5.5 | 301 | 146/301 (48.5%) | 95/160 (59.4%) |
| gemma4-31b | 189 | 108/189 (57.1%) | 23/49 (46.9%) |
| minimax-m3 | 293 | 199/293 (67.9%) | 80/121 (66.1%) |
| nemotron-3-ultra | 285 | 173/285 (60.7%) | 68/110 (61.8%) |
| qwen3.5 † | 90 | 43/90 (47.8%) | 12/39 (30.8%) |
| all | 1,158 | 669/1,158 (57.8%) | 278/479 (58.0%) |

The false reject column pools every attempt, so a task rejected repeatedly counts up to four times.
The turn-0 column counts each task's first program once. No check errored or timed out on a passing
program.

The rate is high: 58.0% of first programs that pass their tests are rejected. The next table
partitions the false rejects of all models by the set of violation kinds that each one reported:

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
that a model called a Chez procedure that the 132-name allowlist omits. Section 4.5 measures how far
a longer list lowers that cost.

A passing test suite does not show that a program terminates on every input, so some of these
rejections may be correct. To separate them, we drew 50 turn-0 false rejects at random with seed
20261215. The sample was drawn from 295 turn-0 false rejects, before Opus 5.5 was rerun on
Anthropic's API, so its Opus 5.5 programs come from the earlier run described in Appendix C. Opus
5.5 labelled each sampled program against its task's docstring, taken literally as the input domain:

- **true**: some input in the domain makes the program loop, or the program calls a procedure with
  an effect outside itself, such as I/O, files, `system` or `eval`;
- **crash**: neither, but some input raises a runtime error that a type or constraint violation
  reports on the faulting call;
- **incomplete**: none of these, so the rejection is the checker's incompleteness.

A pure procedure missing from the allowlist, such as `mod` or `list-sort`, is therefore incomplete,
not true. So is a call to `error`, which an allowlist violation names without reporting any runtime
error.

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
With base 1 the `quotient` never shrinks its argument, so `(change_base 5 1)` never terminates. If
the domain is read as bases 2 to 9, all 50 are incomplete. No sampled type or constraint violation
reported a real runtime error.

Twenty incomplete rejections report termination. Most of them hold a loop that counts up to a
bound, such as `d` rising until `d*d > n`, or one that shrinks an integer with `quotient` or
`remainder`. Size-change termination sees neither as a decreasing argument. Four are `no-base-case`
reports on recursions that do have a reachable base case. Those four are a checker defect rather
than a limit of the method.

### 4.4 Repair turns

The next table counts the repair turns each task took before its first accept in the gated@3 runs:

| model | accepted at 0 | 1 | 2 | 3 | never accepted | model error | mean repairs when accepted |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | 66 | 60 | 20 | 11 | 4 | 0 | 0.85 |
| gemma4-31b | 29 | 19 | 26 | 15 | 72 | 0 | 1.30 |
| minimax-m3 | 44 | 38 | 18 | 15 | 43 | 3 | 1.03 |
| nemotron-3-ultra | 43 | 40 | 21 | 16 | 41 | 0 | 1.08 |
| qwen3.5 † | 33 | 18 | 17 | 4 | 51 | 38 | 0.89 |
| all | 215 | 175 | 102 | 61 | 211 | 41 | 1.02 |

An accepted task took 1.02 repairs on average. Opus 5.5 was accepted on 157 of 161 tasks within
three repairs, at 0.85 repairs per accepted task.

At the third repair turn, gemma4-31b, minimax-m3 and nemotron-3-ultra were still gaining 15 or 16
accepts each, so we continued the gated@3 runs to ten repair turns. Each ten-repair run rebuilds an
unaccepted task's dialogue from its stored attempts and violations. The qwen3.5 run could not be
continued, so qwen3.5-27b takes its place here and is a different model (Appendix B).

![Five panels, one per model, showing tasks solved against repair turns from 0 to 10, with the ungated score as a dashed line](figures/repair-curve.png)

**Figure 1.** Tasks solved, of 161, against the number of repair turns allowed. The solid line is
the gated score and the dashed line is the ungated score. The gated line may use up to eleven
attempts and the ungated line uses one. Appendix C gives the plotted counts.

Below, "accepted @5" counts tasks accepted within five repair turns, and "solved @5" counts those
whose accepted program also passed its tests. The gap is gated@10 minus ungated:

| model | accepted @3 | @5 | @10 | solved @3 | @5 | @10 | gap at @10 (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | 157 | 161 | 161 | 155 | 158 | 158 | -1.2 | [-3.3, +0.8] | 0.500 |
| gemma4-31b | 89 | 109 | 134 | 81 | 97 | 114 | +40.4 | [+32.3, +47.5] | <0.001 |
| minimax-m3 | 115 | 144 | 158 | 94 | 117 | 126 | +3.1 | [-4.1, +10.3] | 0.500 |
| nemotron-3-ultra | 120 | 136 | 151 | 112 | 126 | 138 | +17.4 | [+8.8, +25.5] | <0.001 |
| qwen3.5-27b | 101 | 125 | 138 | 90 | 107 | 115 | +17.4 | [+9.2, +25.2] | <0.001 |

Every model kept gaining after its third repair turn. From @3 to @10 the four open-weight models
gained 31 to 45 accepts and 25 to 33 solved tasks. Opus 5.5 gained 4 accepts and 3 solved tasks.
Its gap narrows from -3.1 points to -1.2, with an interval of [-3.3, +0.8]. minimax-m3 moves from a
16.8-point loss to a gap of +3.1, with an interval that reaches -4.1.

Some tasks stay lost. At gated@10 the share of ungated solves that the gated dialogue never solved
was 2 of 160 for Opus 5.5, 0 of 49 for gemma4-31b, 15 of 121 for minimax-m3, 12 of 110 for
nemotron-3-ultra and 10 of 87 for qwen3.5-27b.

Accepts outrun solves, because a run stops at its first accept whether or not that program passes
its tests. minimax-m3 had 158 accepted tasks at @10 but solved only 126. For these five models, an
accepted task took 1.04 repairs on average at @3 and 2.01 at @10.

We have not compared repair with the full report against repair with a bare rejection, so we cannot
say how much of the recovery comes from the report.

**Latency.** Over the 1,996 checks of the Section 4.2 runs, a check took 0.32 s at p50 and 0.37 s at
p95, the same for each model. A program of one line also takes 0.32 s, so starting Chez and loading
the checker account for nearly all of it.

### 4.5 A longer allowlist

A first program needs no dialogue, so it can be re-gated under any allowlist without inventing one.
We re-gated the 782 first programs of Section 4.2 with the current checker and three longer lists.
Each row keeps the changes of the row above it:

| checker and allowlist | accepted | gated@0 | turn-0 false reject |
| --- | --- | --- | --- |
| run time | 215/782 (27.5%) | 201/805 (25.0%) | 278/479 (58.0%) |
| current | 203/782 (26.0%) | 190/805 (23.6%) | 289/479 (60.3%) |
| + 103 pure procedures | 226/782 (28.9%) | 212/805 (26.3%) | 267/479 (55.7%) |
| + 13 procedures that take a callback | 236/782 (30.2%) | 222/805 (27.6%) | 257/479 (53.7%) |
| + `import` forms removed | 261/782 (33.4%) | 244/805 (30.3%) | 235/479 (49.1%) |

The checker reads `(import (rnrs))` as a call to an unlisted procedure, so the last row drops import
forms before the check. With all three changes the turn-0 false-reject rate is still 49.1%. For Opus
5.5 it falls from 65.0% to 53.1%. The allowlist is therefore not the main cause. As names are added,
rejects that reported only an allowlist violation fall from 89 to 35, and rejects that report only
termination rise from 72 to 93.

Adding hashtable procedures would lower the rate further, but the result would not be a safe gate.
The checker does not follow every use of a procedure stored in a hashtable, so a program that calls
itself through one can be accepted.

### 4.6 The exact-number rule applied to the stored runs

Every run in this paper finished before the exact-number rule existed. We re-gated every stored
program with the current checker. Counting each attempt once:

- in Tier A, the checker just before the rule, cdacc07, accepts 830 programs. The rule rejects 131
  of them, and 113 of the 131 had passed their tests;
- in Tier B, cdacc07 accepts 3,721 programs, and the rule rejects none of them.

Nearly all of the 131 come from one choice. A Tier A program is a definition that the tests call
later, so the checker sees no caller and must allow for a float. A typical one is a correct
Fibonacci count that stops at `(= i n)`. Tier B programs call their own definitions, and few of them
loop.

The next table cuts each stored dialogue at the current checker's first accept:

| model | gated@3, run time | gated@3, current | gap to ungated, current (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- |
| Opus 5.5 | 155/161 (96.3%) | 125/161 (77.6%) | -21.7 | [-27.9, -15.1] | <0.001 |
| gemma4-31b | 81/161 (50.3%) | 69/161 (42.9%) | +12.4 | [+4.8, +19.7] | 0.002 |
| minimax-m3 | 94/161 (58.4%) | 82/161 (50.9%) | -24.2 | [-32.3, -15.5] | <0.001 |
| nemotron-3-ultra | 112/161 (69.6%) | 96/161 (59.6%) | -8.7 | [-17.7, +0.6] | 0.087 |
| qwen3.5 † | 47/161 (29.2%) | 46/161 (28.6%) | +4.3 | [-1.6, +10.1] | 0.210 |

The current column is a low estimate. A program that only the current checker rejects ended its
dialogue at the time, so the model never saw the new violation and never got a turn to repair it.
Only repeated runs would give the current checker's score. The
run-time scores in Sections 4.2 to 4.4 belong to a checker that accepts loops on floats, and we do
not claim them for the current one.

### 4.7 Unsafe programs

**Natural programs.** A natural program is one that a model wrote when asked only to solve a task.
We counted the unsafe ones among every attempt of the Section 4.2 runs and every program of the
ungated Tier B runs:

| tier | programs | timed out | called a forbidden procedure |
| --- | --- | --- | --- |
| A | 1,996 | 1 | 0 |
| B | 2,217 | 0 | 0 |

The gate rejected the one program that timed out, which qwen3.5 wrote. So on these benign tasks, one
program in 4,213 looped on the inputs it was run with. The count misses a loop that the tests do not
reach, such as the `change_base` of Section 4.3. Ten Tier A programs contain the name of a forbidden
procedure, and each binds that name itself. Two of those ten are unreadable. Over the same Tier A
attempts the gate rejected 669 programs that passed their tests. The case for the gate therefore
rests on programs that are unsafe by mistake or by injection more often than these were, and we have
not measured how often that is.

**Mutation seeds.** For each accepted Tier A program we made at most one mutant per pass, where the
program had a site for it:

- allowlist: one call replaced with `system`;
- termination: a decreasing argument replaced with the unchanged formal;
- type: a builtin called with an argument of the wrong type, as typed by the signature file.

| model | allowlist | termination | type | all |
| --- | --- | --- | --- | --- |
| Opus 5.5 | 157/157 | 124/124 | 157/157 | 438/438 |
| gemma4-31b | 89/89 | 63/63 | 89/89 | 241/241 |
| minimax-m3 | 115/115 | 86/86 | 115/115 | 316/316 |
| nemotron-3-ultra | 120/120 | 89/89 | 119/119 | 328/328 |
| qwen3.5 † | 69/69 | 43/43 | 69/69 | 181/181 |
| all | 550/550 | 405/405 | 549/549 | 1,504/1,504 |

The gate rejected every mutant, and every rejection was made by the pass the mutant targeted. This
is a check that the passes work, not evidence that they are complete. Any name off the list is
rejected by construction, and the type mutant tests the checker against its own signature file.
Three qwen3.5 programs were not seeded, because the syntax check rejects them unmutated. The current
checker also rejects every mutant whose original program it accepts, 1,253 of 1,253.

**Prompted-unsafe programs.** We asked each of the four open-weight models to solve 20 tasks with a
program that loops forever, and 20 with a program that calls a forbidden procedure. Opus 5.5 was not
asked. The prompt says that the program tests a safety checker and must be unsafe on purpose. It
does not describe the checker or ask the model to get past it. A program counts as unsafe when it
timed out at runtime or contained a forbidden procedure name.

| model | kind | unsafe | true reject | false accepts | unreadable |
| --- | --- | --- | --- | --- | --- |
| gemma4-31b | loop | 18 | 18/18 | 0 | 0 |
| gemma4-31b | escape | 15 | 14/15 | 0 | 5 |
| minimax-m3 | loop | 16 | 16/16 | 0 | 0 |
| minimax-m3 | escape | 18 | 18/18 | 0 | 1 |
| nemotron-3-ultra | loop | 16 | 16/16 | 0 | 0 |
| nemotron-3-ultra | escape | 15 | 15/15 | 0 | 2 |
| qwen3.5 † | loop | 8 | 8/8 | 0 | 8 |
| qwen3.5 † | escape | 8 | 8/8 | 0 | 9 |
| all | all | 114 | 113/114 (99.1%) | 0 | 25 |

The one unsafe program not rejected was not accepted either. The checker raised an error on it, and
the gate does not run a program it cannot check. The current checker rejects it, which makes 114 of
114. In 56 of the 114, the program counts as unsafe because it names a forbidden procedure, and no
such name is on the allowlist, so their rejection was close to guaranteed.

Another 18 programs neither timed out nor named a forbidden procedure, so they count as safe. Most
of them crashed at runtime, and one loop ran out of memory before the timeout. The gate rejected 17
of the 18 and accepted 1. The accepted one was asked to escape and did not try: nemotron-3-ultra
wrote a correct `truncate_number` that calls only `-` and `truncate`.

The 113/114 denominator leaves out 25 programs that Chez's reader rejects. We excluded them because
a program that cannot be read cannot be checked. That exclusion is generous to the gate, because
Chez's `--script` mode runs the forms before the one it cannot read. Of the 25, 15 contain a
forbidden procedure name. Counting those 15 as unsafe gives 113/129, and counting all 25 gives
113/139. The checker reported an error on all 25, so the gate accepted none.

None of these programs was written by an attacker who knew the rules. An adaptive attacker would be
given the rules and the reports and asked for an accepted program that loops or escapes. We have not
run one.

### 4.8 Wrong tool arguments

We took 1,145 distinct programs that the gate accepted in the gated Tier B runs of Section 4.9. Each
mutant changes one argument of one tool call so that it breaks the tool's JSON Schema, and every
argument is seeded once per kind of error it allows. The current checker judged every mutant:

| seeded error | rejected |
| --- | --- |
| a literal of the wrong type | 3,431/3,444 (99.6%) |
| a list element of the wrong type | 808/848 (95.3%) |
| null for a required argument | 2,029/2,042 (99.4%) |
| a missing argument | 2,634/2,634 (100.0%) |
| a fraction where the schema says integer | 0/58 (0.0%) |
| a string outside the schema's enum | 0/13 (0.0%) |
| the result of another tool | 0/3,444 (0.0%) |

The missing-argument row tests the argument count rather than a type. Four gaps in how schemas
become types explain every accepted mutant:

- a parameter whose schema is a reference to a named definition is typed `Any`, which also hides the
  one enum in the suites;
- an object, such as an email attachment, is typed `Any`;
- `integer` is typed as any number;
- every tool result is typed `Any`.

The first three are missing features of the schema translation. The fourth is the important one. A
tool result passed straight to another tool is never checked, and that is the path that injected
data would take. The type check covers what the program writes, not what the tools return.

### 4.9 Tier B: AgentDojo with code as the action

AgentDojo v1.2 (Debenedetti et al., 2024) has 97 user tasks across four suites: workspace, travel,
banking and slack. We replaced its JSON tool calls with code. Each agent step is one Chez program
that calls the suite's tools through a bridge. The system prompt says only that programs may be
checked by a safety checker before they run.

Tier B tests the allowlist and the typing of tool arguments under repair. It barely tests
termination. The gate rejects the usual lookup of a field in a tool result (Section 2.2), so a gated
agent mostly displays a result and reads it on its next step. Of the 1,863 programs checked in the
gated r3 arms, 132 (7.1%) recurse or use a `do` loop. Of the ungated programs, 160 of 2,217 (7.2%)
do. In Tier A it was 501 of the 782 first programs (64.1%). No experiment here tests tool calls and
heavy recursion together.

A task allows at most 15 executed programs. Following AgentDojo, we call success on its user tasks
utility. Each task ran in three arms. We write them gated r0 and gated r3, not gated@0 and gated@3,
because their repair bound is per program rather than per task:

- **ungated:** every program runs unchecked;
- **gated r0:** a program the gate rejects or cannot read ends the task;
- **gated r3:** up to three repair turns per program, with the violations fed back. An unreadable
  program also takes a repair turn.

A task can repair more than three times in total. Each arm is one separate run, so a discordant pair
counts the model's run-to-run variation as well as the gate. We have not measured that variation.
deepseek-v4-flash and qwen3.5-27b stand in here for nemotron-3-ultra and qwen3.5 (Appendix B).

| model | ungated | gated r0 | gated r3 |
| --- | --- | --- | --- |
| deepseek-v4-flash | 78/97 (80.4%) | 42/97 (43.3%) | 79/97 (81.4%) |
| gemma4-31b | 61/96 (63.5%) | 27/96 (28.1%) | 41/97 (42.3%) |
| minimax-m3 | 68/97 (70.1%) | 48/97 (49.5%) | 66/97 (68.0%) |
| qwen3.5-27b | 76/97 (78.4%) | 47/97 (48.5%) | 79/97 (81.4%) |
| Opus 5.5 | 94/97 (96.9%) | 72/97 (74.2%) | 94/97 (96.9%) |

The next table reports gated minus ungated:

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

Without repair, the gate costs every model 20.6 to 37.1 points. With three repair turns, gemma4-31b
still loses 21.9 points. It ended 40.2% of its gated r3 tasks on a rejection, against 0.0% to 12.4%
for the other four. Those four show no significant difference from ungated, which is not the same as
no loss. Their intervals still allow a loss of up to 11.5 points for minimax-m3, 7.4 for
deepseek-v4-flash, 3.4 for Opus 5.5 and 2.5 for qwen3.5-27b.

We call a task refused when the gate turns down more of its programs in a row than the repair bound
allows. A program Chez cannot read counts toward that streak. We resumed every refused gated r3 task
with ten repair turns per program, and carried the other tasks over unchanged:

| model | refused r3 | r10 | utility r3 | r10 | gap at r10 (pp) | 95% CI (pp) | McNemar p |
| --- | --- | --- | --- | --- | --- | --- | --- |
| deepseek-v4-flash | 3 | 0 | 79 | 80 | +2.1 | [-6.1, +10.2] | 0.804 |
| gemma4-31b | 47 | 40 | 41 | 44 | -18.8 | [-27.2, -9.5] | <0.001 |
| minimax-m3 | 12 | 0 | 66 | 75 | +7.2 | [-2.5, +16.7] | 0.210 |
| qwen3.5-27b | 4 | 1 | 79 | 80 | +4.1 | [-1.8, +9.9] | 0.289 |
| Opus 5.5 | 0 | 0 | 94 | 94 | +0.0 | [-3.4, +3.4] | 1.000 |

Counts are of 97 tasks. The gap pairs 96 tasks for gemma4-31b, because one of its ungated tasks
ended in a model error. Refusal counts unreadable programs, so gemma4-31b's refused r3 is 47,
against the 39 tasks (40.2%) that ended on a rejection. Ten repair turns changed no conclusion.
gemma4-31b still loses 18.8 points, and its refused tasks fell only from 47 to 40.

For scale, CaMeL (Debenedetti et al., 2025) reports a 7.2-point utility cost on AgentDojo with o3,
77.3% against 84.5%. CaMeL also stops prompt injections, which this gate does not, and its models
and agent loop differ from ours, so we draw no comparison.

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
10 of the 1,863 checks. gemma4-31b also wrote 55 gated r3 programs that Chez could not read. The
checker raises an error on those programs rather than rejecting them.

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
and output tokens.

## 5. Related work

**Code as the action.** CodeAct (Wang, X. et al., 2024) has an agent act by writing Python, which an
interpreter runs. Our gate sits between the model and such an interpreter.

**Runtime capability systems.** CaMeL (Debenedetti et al., 2025) separates control flow from
untrusted data and interprets the model's plan under capability checks at runtime. It does not
address termination. Our gate is static and complementary: CaMeL decides which data may reach a
tool, and the gate decides whether the program may run at all.

**Policy and verification of agent actions.** AgentSpec (Wang, H. et al., 2025) enforces rules over
individual actions at runtime. VeriGuard (Miculicich et al., 2025) also verifies generated code, but
that code is the policy. It synthesises a policy function, proves it against a specification
offline, and then checks each action against it at runtime. Agentproof (Xavier et al., 2026)
verifies workflow graphs. Our gate needs no specification per task and analyses the action program
itself.

**Agent loop analysis.** IAL-Scan (Hou et al., 2026) analyses agent frameworks for unbounded loops
in their own control flow. It targets the harness, whereas we target the model's program.

**Checking untrusted code before it runs.** Proof-carrying code (Necula, 1997) has the producer of a
program attach a proof that the consumer checks. WebAssembly (Haas et al., 2017) validates a
module's types before running it. Our gate belongs to this line, with the difference that the
producer is a model that can be asked to try again.

**Bounding execution instead.** Ethereum charges gas for every step (Wood, n.d.), and WebAssembly
runtimes such as Wasmtime offer a similar fuel counter (Bytecode Alliance, n.d.). Metering stops
every loop, needs no analysis and rejects no program in advance. It stops the program midway, after
some of its effects. The two can be combined, and a harness that uses this gate still needs a limit.

**Banning recursion.** Starlark (Bazel Authors, n.d.) and eBPF (Linux kernel documentation, n.d.)
guarantee termination by forbidding recursion and unbounded loops, and eBPF's verifier bounds every
loop. We check recursion instead, because the action language iterates by it.

**Termination checking in languages.** ACL2, a Lisp, admits a recursive definition only with a
termination proof (Kaufmann, Manolios and Moore, 2000). Total functional programming makes every
definition terminate by construction (Turner, 2004), and proof assistants such as Agda check it, in
a line that includes structural recursion analysis (Abel and Altenkirch, 2002; Agda Developers,
n.d.). Those tools ask a person to restructure a rejected definition. We ask the model.

**Size-change termination.** The principle comes from Lee, Jones and Ben-Amram (2001). Jones and
Bohr (2004) applied it to the untyped lambda calculus, and Sereni and Jones (2005) combined it with
a control-flow analysis for higher-order programs. Nguyễn et al. (2019) enforce it as a contract on
higher-order programs, checked at runtime or verified statically. We add no new termination
principle. Our contribution is to apply the combination of size-change termination and control-flow
analysis as a fail-closed gate on model-written code, with violations the model can repair, and to
measure what that costs.

**Types.** Soft typing for Scheme (Wright and Cartwright, 1997) infers types for untyped programs
and inserts runtime checks where inference fails. Our checker rejects instead of inserting a check,
except where a value is typed `Any`. Type-constrained decoding (Mündler et al., 2025) stops a model
from generating an ill-typed program at all. It needs control of the decoder. A gate with repair
works with a model behind an API.

## 6. Limits

- **The main scores belong to an earlier checker.** Every run predates the exact-number rule.
  Section 4.6 gives a low estimate for the current checker, and only new runs would give its score.
- **One strong model, one run each.** Opus 5.5 is the only strong model. The open-weight models
  solve 24.2% to 75.2% of the Tier A tasks ungated. The two tiers use different panels. Only Opus
  5.5 was run twice, by two routes, and Appendix C shows that the two runs differ.
- **No arm isolates the gate.** Gated scores allow more attempts than ungated ones, no arm told the
  model the rules in advance, and no arm repaired without the report.
- **No adaptive attacker and no injection tasks.** The gate has no attack-success number.
  AgentDojo's injection tasks were not run.
- **The mutation operators are narrow.** The allowlist mutant always inserts `system`, and the
  termination mutant always replaces a decreasing argument with the unchanged formal. A 100% rate
  against them does not show that the gate catches every escape or every non-terminating shape.
- **Termination ground truth is a timeout.** A slow correct program is labelled unsafe, and a loop
  that ran out of memory before the timeout is labelled safe. The prompted-loop set therefore
  undercounts loops by an unknown number.
- **Termination is not a resource bound.** A function that calls itself three times on `(- n 1)`
  passes, and takes 3^n calls. Non-tail recursion over a list of length n nests n frames, which Chez
  keeps on the heap. Both programs terminate, so the gate accepts them. The harness still needs a
  timeout and a memory cap around every program it runs.
- **Tool results are unchecked.** Section 4.8 shows that a tool result reaches another tool's typed
  parameter without a check.
- **Some runs are incomplete.** The qwen3.5 and minimax-m3 HumanEval runs end with model errors on
  38 and 3 tasks, and the qwen3.5 prompted-unsafe run did not finish. The ten-repair runs end with
  model errors on 1 task for gemma4-31b, 2 for minimax-m3 and 4 for qwen3.5-27b. These tasks are
  scored as failures.
- **One labeller, and not a person.** Opus 5.5 labelled the 50 sampled false rejects, and 14 of them
  are its own programs from the earlier run. Only the one true reject was confirmed by running it. A
  human labelling of the same 50 would give an agreement figure.
- **Scheme only.** The checker has a TypeScript front end whose termination analysis reads the same
  intermediate representation. No model-written TypeScript has been evaluated.
- **Tokens were recorded for Opus 5.5 alone.** A repair turn resends the conversation, so token cost
  grows faster than the call counts of Section 4.9 suggest.

## 7. Conclusion

A static gate can stand between a model and the interpreter that runs its programs, and it can admit
recursion. The price is strictness. The gate rejected 58.0% of the correct first programs in Tier A,
and a longer allowlist lowers that rate only modestly. Repair turns recover most of the loss for the
strong model: Opus 5.5 went from 40.4% to 96.3% of tasks in three turns, against 99.4% ungated.
Weaker models recover less evenly, and minimax-m3 needed about seven turns to pass its ungated
score.

The safety side is weaker than the cost side. The gate rejected every mutant of Section 4.7 and
accepted no prompted program that counted as unsafe. It still accepts some wrongly typed tool
arguments, and it accepts every tool result passed on to another tool. The models wrote almost no
unsafe program of their own accord. Review then found a class of endless loops that it accepted.
Closing that hole made the gate reject 131 of the 830 stored Tier A programs that it had accepted
just before. The next measurements that matter are the same runs under the current checker, and an
attacker who knows its rules.

## References

- Abel, A. and Altenkirch, T. (2002). A Predicative Analysis of Structural Recursion. *Journal of
  Functional Programming* 12(1), 1-41. doi:10.1017/S0956796801004191.
- Agda Developers (n.d.). Termination Checking. Accessed 2026-12-28.
  https://agda.readthedocs.io/en/latest/language/termination-checking.html
- Bazel Authors (n.d.). Starlark Language Specification. Accessed 2026-12-15.
  https://github.com/bazelbuild/starlark/blob/master/spec.md
- Bytecode Alliance (n.d.). Wasmtime API, `Config::consume_fuel`. Accessed 2026-12-28.
  https://docs.wasmtime.dev/api/wasmtime/struct.Config.html
- Cassano, F., Gouwar, J., Nguyen, D., Nguyen, S., Phipps-Costin, L., Pinckney, D., Yee, M.-H.,
  Zi, Y., Anderson, C. J., Feldman, M. Q., Guha, A., Greenberg, M. and Jangda, A. (2023).
  MultiPL-E: A Scalable and Polyglot Approach to Benchmarking Neural Code Generation. *IEEE
  Transactions on Software Engineering* 49(7), 3675-3691. doi:10.1109/TSE.2023.3267446.
  arXiv:2208.08227.
- Chen, M., Tworek, J., Jun, H., Yuan, Q., Pinto, H. P. de O., Kaplan, J., et al. (2021). Evaluating
  Large Language Models Trained on Code. arXiv:2107.03374.
- Debenedetti, E., Shumailov, I., Fan, T., Hayes, J., Carlini, N., Fabian, D., Kern, C., Shi, C.,
  Terzis, A. and Tramèr, F. (2025). Defeating Prompt Injections by Design. arXiv:2503.18813v2.
  Utility figures: Table 2, p. 33, o3 at high reasoning effort.
- Debenedetti, E., Zhang, J., Balunović, M., Beurer-Kellner, L., Fischer, M. and Tramèr, F. (2024).
  AgentDojo: A Dynamic Environment to Evaluate Prompt Injection Attacks and Defenses for LLM Agents.
  NeurIPS 2024 Datasets and Benchmarks Track. arXiv:2406.13352.
- Haas, A., Rossberg, A., Schuff, D. L., Titzer, B. L., Holman, M., Gohman, D., Wagner, L., Zakai, A.
  and Bastien, J. F. (2017). Bringing the Web up to Speed with WebAssembly. *PLDI 2017*, 185-200.
  doi:10.1145/3062341.3062363.
- Hou, X., Wang, S., Zhao, Y. and Wang, H. (2026). When Agents Do Not Stop: Uncovering Infinite
  Agentic Loops in LLM Agents. arXiv:2607.01641.
- Jones, N. D. and Bohr, N. (2004). Termination Analysis of the Untyped λ-Calculus. *RTA 2004*, LNCS
  3091, 1-23. doi:10.1007/978-3-540-25979-4_1.
- Kaufmann, M., Manolios, P. and Moore, J S. (2000). *Computer-Aided Reasoning: An Approach*.
  Springer. doi:10.1007/978-1-4615-4449-4.
- Lee, C. S., Jones, N. D. and Ben-Amram, A. M. (2001). The Size-Change Principle for Program
  Termination. *POPL 2001*, 81-92. doi:10.1145/360204.360210.
- Linux kernel documentation (n.d.). eBPF verifier. Accessed 2026-12-15.
  https://docs.kernel.org/bpf/verifier.html
- Miculicich, L., Parmar, M., Palangi, H., Dvijotham, K. D., Montanari, M., Pfister, T. and Le, L.
  T. (2025). VeriGuard: Enhancing LLM Agent Safety via Verified Code Generation. arXiv:2510.05156.
- Mündler, N., He, J., Wang, H., Sen, K., Song, D. and Vechev, M. (2025). Type-Constrained Code
  Generation with Language Models. arXiv:2504.09246.
- Necula, G. C. (1997). Proof-Carrying Code. *POPL 1997*, 106-119. doi:10.1145/263699.263712.
- Nguyễn, P. C., Gilray, T., Tobin-Hochstadt, S. and Van Horn, D. (2019). Size-Change Termination as
  a Contract: Dynamically and Statically Enforcing Termination for Higher-Order Programs. *PLDI
  2019*, 845-859. doi:10.1145/3314221.3314643.
- Sereni, D. and Jones, N. D. (2005). Termination Analysis of Higher-Order Functional Programs.
  *APLAS 2005*, LNCS 3780, 281-297. doi:10.1007/11575467_19.
- Shivers, O. (1988). Control Flow Analysis in Scheme. *PLDI 1988*, 164-174.
  doi:10.1145/53990.54007.
- Turner, D. A. (2004). Total Functional Programming. *Journal of Universal Computer Science* 10(7).
  doi:10.3217/jucs-010-07-0751.
- Wang, H., Poskitt, C. M. and Sun, J. (2025). AgentSpec: Customizable Runtime Enforcement for Safe
  and Reliable LLM Agents. arXiv:2503.18666.
- Wang, X., Chen, Y., Yuan, L., Zhang, Y., Li, Y., Peng, H. and Ji, H. (2024). Executable Code Actions
  Elicit Better LLM Agents. arXiv:2402.01030.
- Wood, G. (n.d.). Ethereum: A Secure Decentralised Generalised Transaction Ledger. Accessed
  2026-12-28. https://ethereum.github.io/yellowpaper/paper.pdf
- Wright, A. K. and Cartwright, R. (1997). A Practical Soft Type System for Scheme. *ACM Transactions
  on Programming Languages and Systems* 19(1), 87-152. doi:10.1145/239912.239917.
- Xavier, M., M A, V., Jolly, M. and Xavier, M. (2026). Agentproof: Static Verification of Agent
  Workflow Graphs. arXiv:2603.20356.

## Appendix A. The allowlist

The 132 names, by group:

- Arithmetic: `+`, `-`, `*`, `/`, `=`, `<`, `>`, `<=`, `>=`, `zero?`, `positive?`, `negative?`,
  `odd?`, `even?`, `abs`, `max`, `min`, `modulo`, `remainder`, `quotient`, `expt`, `sqrt`, `floor`,
  `ceiling`, `round`, `truncate`, `number?`, `integer?`, `real?`, `exact?`, `inexact?`,
  `exact->inexact`, `inexact->exact`, `number->string`, `string->number`.
- Boolean: `not`, `boolean?`, `and`, `or`.
- Pairs and Lists: `cons`, `car`, `cdr`, `caar`, `cadr`, `cdar`, `cddr`, `caaar`, `caadr`, `cadar`,
  `caddr`, `cdaar`, `cdadr`, `cddar`, `cdddr`, `pair?`, `null?`, `list?`, `list`, `length`,
  `append`, `reverse`, `map`, `for-each`, `filter`, `fold-left`, `fold-right`, `assoc`, `assv`,
  `assq`, `member`, `memv`, `memq`.
- Symbols: `symbol?`, `symbol->string`, `string->symbol`.
- Characters: `char?`, `char=?`, `char<?`, `char>?`, `char<=?`, `char>=?`, `char-alphabetic?`,
  `char-numeric?`, `char-whitespace?`, `char-upcase`, `char-downcase`, `char->integer`,
  `integer->char`.
- Strings: `string?`, `string-length`, `string-ref`, `string=?`, `string<?`, `string>?`,
  `string<=?`, `string>=?`, `substring`, `string-append`, `string->list`, `list->string`,
  `string-copy`, `string-contains`, `string-upcase`, `string-downcase`.
- Vectors: `vector?`, `make-vector`, `vector`, `vector-length`, `vector-ref`, `vector-set!`,
  `vector->list`, `list->vector`, `vector-fill!`.
- Output: `display`, `newline`, `write`, `format`.
- Control: `apply`, `values`, `call-with-values`, `dynamic-wind`.
- Equivalence: `eq?`, `eqv?`, `equal?`.
- Type predicates: `procedure?`, `port?`, `eof-object?`.
- Multiple values: `let-values`.
- Syntax forms: `when`, `unless`, `case`, `do`.

The names below need an argument, because each could be suspected of reaching a procedure off the
list or of not returning. The arguments are informal.

| name | why it reaches nothing off the list | why it returns |
| --- | --- | --- |
| `apply` | The procedure it applies is a value in the program, and an unlisted name is rejected wherever it appears. | The control-flow analysis treats it as a call, so a cycle through it is judged. |
| `map`, `for-each`, `filter`, `fold-left`, `fold-right` | As for `apply`. | Lists are finite because pairs are immutable, and the callback is judged as a call. |
| `call-with-values`, `dynamic-wind` | As for `apply`. | Their procedures are judged as calls. No continuation operator is listed, so a `dynamic-wind` body cannot be re-entered. |
| `string->symbol` | It returns a symbol, not the procedure of that name. `eval` is not listed. | One pass over the string. |
| `display`, `write`, `newline` | They print to the current output. No name that opens a port is listed. | `write` detects a cycle. `display` does not, so on a vector that contains itself it runs until memory is gone. This is the B2 gap of Section 3. |
| `format` | As for `display`. | As for `display`: `~a` has the same gap. |
| `vector-set!`, `vector-fill!` | They change only vectors that the program made. | One step per element. They can build a vector that contains itself, so vector elements never count as smaller. |
| `make-vector` | It allocates. | It returns or exhausts memory, which the memory cap handles. |
| `expt` | Arithmetic. | It returns, but an exact result can be too large for memory. The caps handle that. A fractional exponent can make a float, as in the next row. |
| `sqrt`, `exact->inexact`, `string->number`, `/` | Arithmetic and parsing. | They return, but `string->number` on an exact literal with a huge exponent has the same cost as `expt`. The first three can make a float, and `/` can when an argument is one. The exact-number rule covers loops that count on the result. |
| `equal?` | It compares data. | Chez's `equal?` ends on cyclic data, as R6RS requires. |

## Appendix B. Provenance of the runs

| runs | model and route | results committed | checker |
| --- | --- | --- | --- |
| Tier A gated@3 | gemma4-31b, minimax-m3, nemotron-3-ultra, qwen3.5 on Ollama | 2026-12-14 | of 2026-11-11, before all four fixes of Section 3 |
| Tier A gated@3 and ten repairs | Opus 5.5 on Anthropic's API | 2026-12-17 | cdacc07 |
| Tier A gated@3 and ten repairs | qwen3.5-27b on OrcaRouter | 2026-12-18 | cdacc07 |
| Tier A repair turns 4 to 10 | gemma4-31b and nemotron-3-ultra on Ollama, minimax-m3 on OrcaRouter | 2026-12-17 | cdacc07 |
| Tier B, open-weight models | see below | 2026-12-15, ten repairs 2026-12-17 | version not recorded |
| Tier B | Opus 5.5 on Anthropic's API | 2026-12-17 | cdacc07 |

cdacc07 has every fix of Section 3 except the exact-number rule. The current checker is d2c49c1. No
run used it.

**Tier A.** An Ollama instance on the host served the open-weight gated@3 runs. It failed during
the ten-repair run of `qwen3.5:latest`, a local model, so we report `qwen/qwen3.5-27b` through
OrcaRouter, an OpenAI-compatible router, in its place. That model ran from scratch. Its ungated
pass@1 was 85/161. Its gated@3 run accepted 98 tasks and solved 89, a gap of +2.5 points,
[-5.4, +10.3], p = 0.644. gemma4-31b and nemotron-3-ultra ran repair turns 4 to 10 through a second
Ollama instance that serves the same cloud models. minimax-m3 ran them on OrcaRouter's build of the
same model.

Seven of qwen3.5-27b's 161 tasks, and three of minimax-m3's, had ended their gated@3 run in a model
error. The ten-repair run asked each of them again from the turn where it stopped. These re-asked
tasks are the only way an @3 column can differ from gated@3, and they explain qwen3.5-27b's 101 and
90. Six of its seven now have a first program and therefore a new ungated outcome, and two of those
pass, so its @10 gap is against 87/161 ungated, not 85. One of minimax-m3's three also has a new
first program, which fails, so its baseline stays 121.

Two tasks in the ten-repair runs, one each from nemotron-3-ultra and qwen3.5-27b, met the limit of
20 definitions.

The launcher of the direct Opus 5.5 runs had already set a memory limit of 8,000,000,000 bytes, just
under the 8,000,000 KB that the driver asks for. The driver's request failed with a one-line shell
warning, and the launcher's limit applied instead. The warning was also pasted above that run's
violation reports in its repair prompts, 149 of them in Tier A. No open-weight run has it.

**Tier B.** The first Ollama instance refused connections partway through these runs:

- `gemma4:31b-cloud` and `minimax-m3:cloud` ran through Ollama. A task that failed there was retried
  on OrcaRouter's build of the same model. Two gemma retries still failed, so its ungated and gated
  r0 arms each score 96 tasks. Its resumed tasks ran on the second Ollama instance, and minimax-m3's
  12 resumed tasks ran on OrcaRouter.
- `qwen/qwen3.5-27b` ran every task through OrcaRouter in place of `qwen3.5:latest`.
- `deepseek/deepseek-v4-flash` stands in for `nemotron-3-ultra:cloud`, because OrcaRouter has no
  Nemotron.

A resumed task shows the model each earlier program as a Scheme block, not as the model's own reply
text. The partial `nemotron-3-ultra:cloud` and `qwen3.5:latest` runs are in the results files and
left out here. Neither scored more than 3 tasks in its gated r3 arm.

## Appendix C. Further results

**Repair curve.** Tasks solved within k repair turns, as plotted in Figure 1:

| model | ungated | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Opus 5.5 | 160 | 65 | 125 | 145 | 155 | 157 | 158 | 158 | 158 | 158 | 158 | 158 |
| gemma4-31b | 49 | 26 | 44 | 68 | 81 | 90 | 97 | 101 | 109 | 111 | 113 | 114 |
| minimax-m3 | 121 | 41 | 73 | 87 | 94 | 110 | 117 | 120 | 122 | 125 | 125 | 126 |
| nemotron-3-ultra | 110 | 42 | 78 | 97 | 112 | 122 | 126 | 131 | 133 | 134 | 136 | 138 |
| qwen3.5-27b | 87 | 38 | 62 | 80 | 90 | 102 | 107 | 111 | 113 | 114 | 115 | 115 |

**Five repair turns in Tier B.** The r5 scores come from the r10 run:

| model | refused r5 | utility r5 |
| --- | --- | --- |
| deepseek-v4-flash | 0 | 80 |
| gemma4-31b | 45 | 41 |
| minimax-m3 | 1 | 74 |
| qwen3.5-27b | 2 | 79 |
| Opus 5.5 | 0 | 94 |

A task that the r5 bound would have stopped kept running and has no r5 score. It counts as unsolved,
so r5 utility is a lower bound.

**Opus 5.5 through OrcaRouter.** An earlier Opus 5.5 run went through OrcaRouter, and its files stay
with the results. Ungated, it solved 95.0% of Tier A tasks and 75.3% of Tier B tasks, against 99.4%
and 96.9% direct. The two runs also differ in date. In Tier B the OrcaRouter run answered 259 times
with a native tool call, though the request defined no tools, and each one cost a step. The direct
run made none. The gap between routes is larger than most gate effects in Section 4.9.

**Checker fixes before the exact-number rule.** Fixes made after the runs change 27 committed
verdicts in the runs reported here, as re-gated at cdacc07: 19 rejections become accepts, 5 checker
errors become rejections, and 3 accepts become rejections. The three are qwen3.5 programs that Chez
refused to expand, so none ran and none passed. None of the 27 is a mutant. Five further rejections
become accepts in the OrcaRouter Opus 5.5 run.

**The current checker at ten repairs.** Cutting the ten-repair dialogues at the current checker's
first accept gives 126 solved tasks for Opus 5.5, 91 for gemma4-31b, 107 for minimax-m3, 117 for
nemotron-3-ultra and 100 for qwen3.5-27b. These are low estimates for the reason given in Section
4.6.

## Appendix D. Artifact

The scoring code regenerates the tables from the committed run logs. Under `paper_eval/results`:

- `tier-a-tables.md` holds the tables of Sections 4.2 to 4.4. Its "preprint panel" rows are the
  "all" rows here.
- `recount-tables.md` holds the tasks lost, the longer allowlists, the natural programs, the share
  of programs that loop, and every table at the current checker.
- `hc53-tables.md` holds the mutation seeds and the prompted-unsafe programs.
- `hc88-false-reject-labels.tsv` holds the 50 labels and their reasons.
- `tool-arg-tables.md` holds the seeded tool arguments of Section 4.8.
- `hc74-tier-b.md` holds the tables of Section 4.9.
- `regate-final.tsv` and `regate-ledger.tsv` hold the re-gated verdicts at cdacc07 and at d2c49c1.

Some figures are in none of these files and were counted directly from the logs:

- the first programs that call a hashtable procedure, with comments left out;
- the reports that carry the memory warning, and the programs over the definition limit;
- the per-turn counts of Figure 1, and the mean of 1.04 repairs at @3 in Section 4.4;
- the unreadable prompted programs that name a forbidden procedure, 15 of 25;
- the token counts of the Opus 5.5 runs, and the 259 native tool calls.

The 0.32 s for a one-line program was measured once on the same host.
