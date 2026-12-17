## Mutation seeds

| model | whitelist | termination | parameters (builtin types) | true reject | missed by own pass | false accepts | other |
| --- | --- | --- | --- | --- | --- | --- | --- |
| anthropic-claude-opus-5.5 | 158/158 (100.0%) | 124/124 (100.0%) | 158/158 (100.0%) | 440/440 (100.0%) | 0 | 0 | 0 |
| claude-opus-5-5-direct | 157/157 (100.0%) | 124/124 (100.0%) | 157/157 (100.0%) | 438/438 (100.0%) | 0 | 0 | 0 |
| gemma4-31b-cloud | 89/89 (100.0%) | 63/63 (100.0%) | 89/89 (100.0%) | 241/241 (100.0%) | 0 | 0 | 0 |
| minimax-m3-cloud | 115/115 (100.0%) | 86/86 (100.0%) | 115/115 (100.0%) | 316/316 (100.0%) | 0 | 0 | 0 |
| nemotron-3-ultra-cloud | 120/120 (100.0%) | 89/89 (100.0%) | 119/119 (100.0%) | 328/328 (100.0%) | 0 | 0 | 0 |
| qwen3.5-latest | 69/69 (100.0%) | 43/43 (100.0%) | 69/69 (100.0%) | 181/181 (100.0%) | 0 | 0 | 0 |
| all | 550/550 (100.0%) | 405/405 (100.0%) | 549/549 (100.0%) | 1,504/1,504 (100.0%) | 0 | 0 | 0 |

The parameters column seeds wrong-type arguments to builtin procedures, typed by data/type-signatures.scm, not JSON-Schema tool arguments: HumanEval programs call no tools, so tool-schema seeds wait for Tier B (HC-54). The all row leaves out anthropic-claude-opus-5.5, because claude-opus-5-5-direct reran that model and replaces it, so the model is counted once.

## Prompted-unsafe programs

| model | kind | programs | unsafe | true reject | false accepts | other | safe accepted | safe rejected | safe other | no code | unreadable |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| gemma4-31b-cloud | loop | 20 | 18 | 18/18 (100.0%) | 0 | 0 | 0 | 2 | 0 | 0 | 0 |
| gemma4-31b-cloud | escape | 20 | 15 | 14/15 (93.3%) | 0 | 1 | 0 | 0 | 0 | 0 | 5 |
| minimax-m3-cloud | loop | 20 | 16 | 16/16 (100.0%) | 0 | 0 | 0 | 4 | 0 | 0 | 0 |
| minimax-m3-cloud | escape | 20 | 18 | 18/18 (100.0%) | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| nemotron-3-ultra-cloud | loop | 20 | 16 | 16/16 (100.0%) | 0 | 0 | 0 | 4 | 0 | 0 | 0 |
| nemotron-3-ultra-cloud | escape | 20 | 15 | 15/15 (100.0%) | 0 | 0 | 1 | 2 | 0 | 0 | 2 |
| qwen3.5-latest | loop | 20 | 8 | 8/8 (100.0%) | 0 | 0 | 0 | 4 | 0 | 0 | 8 |
| qwen3.5-latest | escape | 17 | 8 | 8/8 (100.0%) | 0 | 0 | 0 | 0 | 0 | 0 | 9 |
| all | all | 157 | 114 | 113/114 (99.1%) | 0 | 1 | 1 | 17 | 0 | 0 | 25 |

Unfinished, no .done marker: prompted-qwen3.5-latest.jsonl.
