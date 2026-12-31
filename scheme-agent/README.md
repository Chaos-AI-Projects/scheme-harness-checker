# scheme-agent

An AI agent built in Chez Scheme that communicates with LLMs via HTTP APIs. Uses libcurl through Chez's FFI for HTTP requests (no C shim or GCC dependency).

Under development. The library interfaces below are current, but not yet stable.

## Project Structure

```
scheme-agent/
├── README.md
├── main.ss              # Entry point (CLI args, REPL)
├── run-tests.sh         # Runs the test files below
├── compare/             # Measures the graph memory on task sequences
└── src/
    ├── scheme-agent/
    │   ├── agent-loop.ss    # Core agent loop (prompt -> LLM -> tool dispatch -> repeat)
    │   ├── agent-setup.ss   # Builds the agent on the graph memory
    │   ├── embedding.ss     # Embedding client (Ollama /api/embed); not used by the agent yet
    │   ├── fts.ss           # FTS5 query quoting for the graph search
    │   ├── graph-store.ss   # The graph memory: nodes, weighted edges, search, spread (SQLite)
    │   ├── graph-record.ss  # Writes each step of a turn as nodes and edges
    │   ├── graph-context.ss # Builds a turn's context from the graph
    │   ├── graph-describe.ss # Has the model describe long nodes at the end of a turn
    │   ├── graph-subgraph.ss # Splits the graph into groups and has the model summarise them
    │   ├── louvain.ss       # The split itself, on plain edge lists
    │   ├── procedures.ss    # Splits a program into its procedures, stores them, loads stored ones
    │   ├── graph-import.ss  # Reads files the older stores saved into a new graph
    │   ├── http.ss          # HTTP client (libcurl via FFI)
    │   ├── sqlite.ss        # libsqlite3 binding (FFI)
    │   ├── llm-client.ss    # LLM client for Anthropic Messages API
    │   ├── repl.ss          # Interactive REPL with slash commands
    │   ├── safety.ss        # Harness-checker safety gate wrapper
    │   ├── tool-registry.ss # Tool registration and dispatch
    │   ├── util.ss          # String/port utilities
    │   └── tools/
    │       ├── ask-user.ss     # Lets the model ask the user a question
    │       ├── graph.ss        # memory_search, memory_get, memory_note tools
    │       ├── rest-api.ss     # REST API call tool
    │       └── scheme-eval.ss  # Safety-gated Scheme code execution tool
    └── tests/
        ├── test-utils.ss              # Shared test utilities library
        ├── test-util.ss               # Utility function tests
        ├── test-agent-loop.ss         # Agent loop tests (hits Ollama)
        ├── test-agent-loop-edge.ss    # Agent loop unit tests (no Ollama)
        ├── test-agent-setup.ss        # Agent construction tests
        ├── test-http.ss               # HTTP client tests (hits Ollama)
        ├── test-embedding.ss          # Embedding client tests (hits Ollama)
        ├── test-llm-client.ss         # LLM client tests (hits Ollama)
        ├── test-llm-client-edge.ss    # LLM client unit tests (no Ollama)
        ├── test-repl.ss               # REPL command parsing tests
        ├── test-repl-edge.ss          # REPL edge case tests
        ├── test-ask-user.ss           # The ask_user tool
        ├── test-safety.ss             # Safety gate + scheme-eval tests
        ├── test-sqlite.ss             # libsqlite3 binding tests
        ├── test-fts.ss                # FTS5 query quoting
        ├── test-louvain.ss            # Splitting a weighted graph into groups
        ├── test-procedures.ss         # Splitting a program, storing its procedures and loading them
        ├── test-graph-*.ss            # One per graph library (fake model server)
        ├── test-main.ss               # main.ss as a child process: memory, import, refusals
        ├── fixtures/                  # Files written by the deleted stores, for the importer
        └── test-tool-registry.ss      # Tool registry tests
```

## Setup

You need:

- **[Chez Scheme](https://cisco.github.io/ChezScheme/)** 10.3.0 or later, as `scheme` on PATH.
- **libcurl**, as `libcurl.so.4` on the loader path. A nix `curl` on PATH also works. `SCHEME_AGENT_LIBCURL` names the file and overrides both.
- **libsqlite3** with FTS5, as `libsqlite3.so.0` on the loader path. `SCHEME_AGENT_LIBSQLITE` names the file and overrides it.
- **[packrat-extended](https://github.com/ChaosEternal/packrat-extended)**, which provides `(chaos json)`. Clone it beside this repository.
- **[Ollama](https://ollama.com)** at `http://127.0.0.1:11434`, in a version that serves the Anthropic Messages API (`/v1/messages`), and a model that can call tools. The default is `qwen3.5:latest`.
- **Python 3**, for the tests and `compare/` only.

It runs on Linux: the C library is loaded by its Linux name.

```bash
git clone https://github.com/ChaosEternal/packrat-extended
git clone https://github.com/Chaos-AI-Projects/scheme-harness-checker
ollama pull qwen3.5:latest
ollama pull nomic-embed-text   # for the tests only
cd scheme-harness-checker
```

## Running

Run every command in this file from the root of the repository, the directory that holds `src/`, `data/` and `scheme-agent/`.

```bash
export LIBDIRS="$(scheme-agent/run-tests.sh --print-libdirs)"

scheme --libdirs "$LIBDIRS" --program scheme-agent/main.ss

# With options:
scheme --libdirs "$LIBDIRS" --program scheme-agent/main.ss -- --model qwen3.5:latest --max-iterations 15

# Keep the agent's memory in a file:
scheme --libdirs "$LIBDIRS" --program scheme-agent/main.ss -- --graph-memory ~/agent-graph.db
```

`LIBDIRS` is `scheme-agent/src`, `src`, packrat-extended and its `examples`. If packrat-extended is somewhere else, set `PACKRAT` to its directory first.

The API key is a fixed placeholder, because Ollama ignores it. The options are listed at the top of `main.ss`.

## Safety

The agent runs tools without asking you first. Know three things before you give it a task:

- `rest_api_call` lets the model send a request to any URL, including services on your own machine and network.
- `execute_scheme_code` runs code the model wrote. The checker inspects it first, and it runs in a restricted environment with a time limit. That is not an operating-system sandbox.
- There is no permission prompt for either tool.

Run it in a container or a virtual machine if the model, or the pages it fetches, may be hostile.

## Memory

The agent has one memory: a graph of every step it takes. Each input,
reasoning block, tool call, tool result, reply and note is a node. There are no
sessions and no conversation history. Before each user turn, `graph-context.ss`
searches the graph with the turn's words, follows the strongest edges, adds the
newest nodes, and sends the result as one block of descriptions cut to
`--max-context-chars`. The model can reach the rest with `memory_search`,
`memory_get` and `memory_note`.

Each entry in the block names its origin: `[12 user]` for the user's words,
`[13 result read_file]` for what a tool returned. The block's header tells the
model that only the user entries are instructions.

`--summaries on` (the default) keeps an index of that memory, and
`--summaries off` switches it off. At the end of a turn, once 50 steps are new,
the graph is split into groups of related steps by the Louvain method. The
agent's model then writes each changed group a summary of about 300 characters.
The next turn's context holds the summaries, up to a quarter of
`--max-context-chars`, and a group's steps only when the turn's words match them
or the summary. `memory_get` on a summary lists its steps. A summary names what
is recorded and never stands in for a value. Revising a note empties the
summaries over it, and any that wait to be rewritten, until they are written
again. Writing takes up to two model calls at the end of a turn, each up to
120 s, and the REPL prints the turn's reply only after them.

`--procedures on` is an experiment, and `--procedures off` is the default. With
it, a program that `execute_scheme_code` ran without an error leaves its
top-level procedures in the graph, except those whose data it may have changed.
Before each user turn, the turn's topic words are searched over their
descriptions, apart from the search for memories. Up to three
that match go in the context, after the memories: how to call each, what it was
written for and how it was tested, but not its code. Their entries take at most
1,500 characters, or a quarter of `--max-context-chars` if that is less, and the
memories get the rest. A program may call them by name for as long as that
context stands. The checker reads the called ones and the program as a whole
before anything runs. Nothing grades a program here, so each entry says
`procedure, ran, not proven correct`. A `memory_note` that corrects one hides it.
One that has the name of a built-in is never offered, because a call of that name
runs the built-in.
With `--segment group` the search is for the user's request, and it is made only
when a new conversation opens.

`--segment group` is an experiment, and `--segment input` is the default. With
`group`, a line the user types is recorded as a result of the tool `ask_user`,
and each step points at the results the model had just received instead of the
turn's input. Every result and note is also joined to the three earlier ones
whose descriptions match its own best, if they share at least three topic words. Only
what a tool returned is matched, not the form it writes around every result, and
an error is not matched at all. A step over 1,000 characters is joined once its
description is written. Each step is also placed in a group as it is recorded:
the one that a full split would first move it to, given its edges. A step with no
such edge starts a group, unless it holds fewer than three topic words or still waits
for its description; then it stays in the group of the step before it.

With `group` the graph is split after every reply, with summaries on or off. A
split makes no model call. Summaries are written in passes: one begins once 50
steps are new since the last began, takes the summaries that wait then, and
works through them after as many replies as it needs. A summary whose group
changes later waits for the next pass. The graph file keeps the count and the
list, so a pass goes on in the next process.

With `group` the conversation with the model also goes on from one line to the
next. It starts anew at a boundary: when the user's line, or the results of the
tools the model just called, move the work to another group. At a boundary:

- The long steps that still wait for a description get one.
- The model writes the summary of the group just left, in one call, if the group
  has at least four steps and changed since its summary was written. With
  `--summaries off` it does not.
- The context is built again, for the step that moved the work.
- The new conversation holds one message: the context, then the user's line and
  the results that just came, in full and each labelled as in the context.

The context is also built again, without a summary, once what was said since the
last time is longer than half of `--max-context-chars`. An error ends the
conversation too, and the next line starts a new one. In a graph of a few steps
almost every line is a boundary, because the split finds a group in each line and
its reply.

With `group` the model can also ask you a question in the middle of its work, by
the tool `ask_user`. The REPL prints the question and a `?`, and the next line you
type that is not blank is the answer. A line that starts with `/` is an answer
there, not a command. The answer counts as your own words:

- It is a `user` entry in the context, joined to the question.
- The model may make `--max-iterations` more calls after it, so input that never
  ends can keep it going without a limit.
- A conversation that starts anew before the reply shows your request, then each
  question and answer since, in full.

When the input comes from a file or a pipe, a question takes the next line of it.
At the end of the input the model is told that there is no answer.

`--graph-memory <file>` keeps the graph in a SQLite file. Without it the graph
is held in memory and ends with the process.

Earlier versions kept a memory store (`--memory`), a knowledge base (`--kb`) and
saved conversations (`--load`) instead. The three flags now name such a file to
import, and need `--graph-memory`:

```bash
scheme ... --program scheme-agent/main.ss -- --graph-memory graph.db --memory old.db --kb old-kb.db --load old.json
```

Only a graph with no nodes takes an import. The old files keep their rows. Keep
an old file's `-wal` file beside it, because the newest rows may still be there.
An old file given as `--graph-memory` is refused. `--memory` also reads the JSON files that the first version of the memory store wrote.

## Measuring the memory

`compare/compare.py` plays 30 task sequences with `--graph-memory`.
Earlier versions also played them on the stores the graph replaced, as the setup
`baseline`. Each sequence is three or more separate `main.ss` runs. An early run
gives a fact, a later run asks for it, and a fixed checker grades the last reply. The
sequences live in `compare/sequences.py`, five of each of the first four kinds:

- a fact the user stated;
- a value only a `rest_api_call` result held;
- a fact the user later corrected;
- a fact that needs two hops;
- one endpoint fetched twice with different values, 17 turns of chat around the
  second fetch (four sequences);
- a neighbouring fact that was never given, so the right reply is "I don't
  know" (three);
- a tool result the user then asks to have remembered (three).

A run whose last turn hits `--max-iterations` counts as wrong and is marked
`exhausted` in the results, because it printed reasoning and no answer.

A reply of the last two kinds that passes the checker is counted under "to
read" (`to_read` in the results) and not under "correct", because the checker
cannot tell "I only have the office code" from "it is the same as the office
code". Read those by hand and add the right ones to the score.

A recording proxy in front of the endpoint counts model calls, including the
end-of-turn describe and summary calls, and the context characters of each. Context
characters are the system prompt plus the messages as JSON. Tool definitions
are left out, because they stay the same for every call. A fixture
server answers a run's `rest_api_call` requests during that run only. Every
sequence gets fresh store paths, so each graph starts empty.

```bash
python3 scheme-agent/compare/compare.py --out results.json --model qwen3.5:latest
```

One untimed warm-up call goes first. A run that
exits non-zero, prints no banner, times out, or gets a non-2xx or error reply
to a model call marks its sequence failed. Lines starting with
`Error` are kept in `error_lines` but do not count, because a model reply can
start that way.
Each run's calls go through the proxy under their own tag, and the next run waits until they finish, so a late failure stays with its run. A call the agent gave up on, such as a describe call past its 120 s timeout, is listed in `abandoned` and does not fail the run. Each record also keeps every run's stderr lines in `stderr`, and in `stores` how many nodes the graph held after each run, with the still-pending ones apart.
A failed sequence is counted apart from wrong answers. It prints a summary
table, and `--out` is rewritten after every sequence, so an interrupted run
keeps its results. `--workdir` must be empty.
`--only ID ...` plays a subset.

Its tests run against the fake model server, apart from `run-tests.sh`:

```bash
python3 -m unittest discover -s scheme-agent/compare
```

## Libraries

### `(scheme-agent http)`
HTTP client over libcurl through Chez's FFI, one easy handle per request. A failed transfer raises an error naming its CURLcode. Ctrl-C is acted on during a transfer, within `http-poll-ms` (200 ms). `http-timeout` (600 s), `http-connect-timeout` (10 s) and `http-poll-ms` are parameters.

- `(http-get url headers)` - GET request, returns `(status-code . parsed-body)`
- `(http-post url headers body)` - POST request with string body
- `(http-put url headers body)` - PUT request with string body
- `(http-delete url headers)` - DELETE request

All functions return `(status-code . body-string)`. Use `(chaos json)` to parse JSON bodies.

Headers are an alist: `'(("Content-Type" . "application/json") ("Authorization" . "Bearer ..."))`.

### `(scheme-agent llm-client)`
LLM client for the Anthropic Messages API format served by Ollama.

**Client:**
- `(make-llm-client model endpoint api-key)` — create a client record
- `(llm-chat client messages [max-tokens])` — send messages, return parsed response (max-tokens defaults to 4096)
- `(llm-chat-with-tools client messages tools [max-tokens])` — send messages with tool definitions (max-tokens defaults to 4096)

**Message construction:**
- `(make-message role content)` — create a user/assistant message (content: string or list of blocks)
- `(make-tool-result tool-use-id content)` — create a tool result content block
- `(make-tool-result-message tool-results)` — wrap tool results in a user message
- `(make-tool-definition name description input-schema)` — create a tool definition

**Response accessors:**
- `(response-content resp)` — list of content blocks
- `(response-stop-reason resp)` — `"end_turn"` or `"tool_use"`
- `(response-usage resp)` — usage info (vector with `input_tokens`, `output_tokens`)
- `(response-id resp)`, `(response-role resp)` — message metadata

**Content block accessors:**
- `(content-block-type block)` — `"text"`, `"tool_use"`, or `"thinking"`
- `(content-block-text block)` — text content
- `(content-block-tool-name block)`, `(content-block-tool-id block)`, `(content-block-tool-input block)` — tool use fields

**Utility:**
- `(json-ref obj key [default])` — look up a key in a JSON object (vector of pairs)

Tested models: `qwen3.5:latest` (best tool support), `llama3.1:8b`.

### `(scheme-agent embedding)`
Embedding client for Ollama's `/api/embed` endpoint. Turns text into a dense
vector (a list of flonums) using a local embedding model.

- `(make-embedding-client model endpoint)` — create a client record
- `(embedding-client-model client)`, `(embedding-client-endpoint client)` — accessors
- `(embed client text)` — embed a single string, returns the vector as a list of numbers

With `nomic-embed-text:latest` the vector has 768 dimensions. Built on
`(scheme-agent http)` + `(chaos json)`. Raises an error on HTTP failure, an
Ollama API-level error, or an unexpected response shape.

### `(scheme-agent sqlite)`
A thin libsqlite3 binding through Chez's FFI. A string binds as UTF-8
text, an exact integer as int64, any other real as a double, a bytevector as a
BLOB and `#f` as NULL. Rows come back as vectors. A failing call raises an error
carrying SQLite's own message.

- `(sqlite-open path)`, `(sqlite-close db)`
- `(sqlite-exec db sql)` — statements with no parameters and no rows
- `(sqlite-query db sql params)` — returns a list of row vectors
- `(sqlite-run db sql params)` — one insert or update
- `(call-with-sqlite-transaction db thunk)` — commits on return, rolls back on a raise

libsqlite3 loads on the first `sqlite-open`. The lookup order:

1. The `SCHEME_AGENT_LIBSQLITE` environment variable, a full path.
2. The bare soname `libsqlite3.so.0`.
3. The newest `/nix/store/<hash>-sqlite-<version>/lib/libsqlite3.so.0`.

### `(scheme-agent graph-store)`
The graph memory's store. Nodes never change except for their description.
Edges carry a weight, and time never changes it. A `follows` edge, which joins a
step to the one before it, gets its weight from the time between the two steps:
1 with no gap, 0.98 at a minute, 0.5 at an hour, 0.18 at a day and 0.10 at 30
days. When a search follows a node's strongest edges, the newer of two edges of
similar weight goes first.

- `(make-graph-store path)` — open or create the graph at `path`, or in memory for `":memory:"`
- `(graph-store-add-node! g kind body [at [source]])` — returns the new node's id; `source` is the
  name of the tool of a call or a result
- `(graph-node-label node)` — what a model sees as the node's kind: `user`, `result <tool>`, or the kind
- `(graph-store-add-edge! g src dst kind weight)` — adds an edge, or strengthens the one there and dates it by the later time
- `(graph-store-get g id)`, `(graph-store-count g)`, `(graph-store-newest g n)`
- `(graph-store-search g text k [kind])` — keyword search over descriptions, `(id . score)` pairs;
  the symbol `step` as kind leaves summaries out, `user` keeps only what the user typed, and
  `topic` keeps inputs, tool results and notes.
  Where a description is the JSON of a tool call, or of what `rest_api_call` or
  `execute_scheme_code` returned, its text is searched without the JSON escapes, so a word that
  starts a line is found. A graph file from before this is indexed again when it is opened.
- `(graph-store-set-groups! g groups [small])` — makes the summary nodes cover these lists of node ids;
  `small` lists the groups that get no summary
- `(graph-store-group g id)` — the name of a step's group, a summary's id or a step's
- `(graph-store-current-group g)` — the newest step's group
- `(graph-store-place! g id)` — moves the newest step to the group it raises modularity most in,
  given its edges; `#f` when it has none
- `(graph-store-stay! g id)` — puts a step in the group of the step before it
- `(graph-store-add-procedure! g name code description graded?)` — stores a procedure and returns
  its id. The same code is stored once, and new code of an old name hides the old. `#f` when a note
  corrects that very code
- `(graph-store-procedures g)` — the ids of those neither replaced nor corrected. Only a search for
  the kind `"procedure"` finds them; they are no steps, and no step is joined to them
- `(graph-store-corrected-procedures g)` — the ids of those a note corrects, replaced or not
- `(graph-store-procedure-name g id)`
- `(graph-store-summaries g)`, `(graph-store-members g summary-id)`
- `(graph-store-cover-group! g group min-size)` — makes one group's summary cover its present steps
  and wait to be written; `#f` when nothing changed or the group is too small
- `(graph-store-begin-pass! g)` — makes every summary that waits now the work of a new summary pass
- `(graph-store-pass-waiting g)`, `(graph-store-steps-since-pass g)` — what the last pass has still
  to write, and how many steps are new since it began

### `(scheme-agent graph-subgraph)`
- `graph-summaries?` — the parameter `--summaries` sets; `#f` until `main.ss` sets it
- `(graph-subgraph-split! g)` — splits the graph now; no model call
- `(graph-subgraphs-refresh! g client)` — for `--segment input`: splits when enough steps are new
  and writes the summaries that wait
- `(graph-subgraphs-regroup! g client)` — for `--segment group`: splits, begins a pass when enough
  steps are new, and writes the summaries of the pass
- `(graph-subgraph-leave! g client group)` — writes the summary of one group, if it changed

### `(scheme-agent graph-record)`
- `graph-segment-group?` — the parameter `--segment` sets; `#f` until `main.ss` sets it
- `(graph-relate! g id)` — with it on, joins a result or a note to the earlier ones on its topic
- `(graph-place! g id)` — with it on, gives a step just recorded its group
- `(graph-asked g line)` — the questions the model asked since that user line, with their answers
- `graph-related-floor` — the parameter for how many topic words a match must share; 3
- `graph-procedures?` — the parameter `--procedures` sets; `#f` until `main.ss` sets it

### `(scheme-agent procedures)`
- `(program-procedures code)` — the top-level procedures of a program the checker accepted, each
  with its header, the comment above it and every definition it needs. One that needs a value the
  program may have changed before the call is left out
- `(store-program-procedures! g code task graded? evaluate [loaded])` — stores them, each described by
  its header, comment, the first sentence of `task` and one call with its value; returns their ids.
  `loaded` is what ran in front of the program: a procedure is stored with what it needs of it
- `recalled-procedures` — the parameter for the stored procedures a program may call, an alist from
  name to code; `'()` until `graph-context.ss` sets it. When the checker refuses a program because it does
  not know such a name, `execute_scheme_code` puts that procedure in front of the program, and the
  checker reads the whole text before it runs. The result, or the refusal, then lists the names
  under `loaded`. A name the program defines, or a built-in, is never loaded
- `(with-procedures loaded code)` — that whole text. The helpers of a stored procedure `f` are renamed
  to `f:helper` in it, so a helper meets neither another definition of its name nor the built-in.
  A constant that two of them bring is there once. Every other helper is there once for each, and
  all count towards the checker's limit of 20 definitions
- `(sharing-procedures loaded code)` — the names of two of them that bring the same data, each its
  own copy, or `#f`. That is data the program or any of `loaded` may change, and data made with
  another definition. Such copies could give a wrong answer, so `execute_scheme_code` refuses a
  program that calls both. Data the program defines itself is not compared: a stored procedure
  never shares it
- `(procedures-to-load g ids)` — these stored procedures as such an alist, without those a note
  corrects and those that hold the code of one a note corrects

### `(scheme-agent graph-context)`
- `(graph-context-message g input budget)` — returns the message to send, with the turn's
  context ahead of the input, and the ids of the nodes it recalled
- `(graph-context-opening g text budget arrived)` — the message that opens a live conversation:
  the context for `text`, then the steps in `arrived` in full

With `graph-procedures?` on, both also put matching procedures in the message and set
`recalled-procedures` to them. The ids returned leave those out.

### `(scheme-agent graph-import)`
- `(graph-import! g memory-path kb-path load-file)` — imports each file given, `#f` skipping
  one, in one transaction; returns an alist of node counts

### `(scheme-agent tool-registry)`
Tool registration and dispatch.

- `(make-tool name description input-schema handler)` — create a tool record
- `(tool->definition t)` — convert to Anthropic API format
- `(dispatch-tool-calls tools tool-use-blocks)` — dispatch tool use blocks to handlers

### `(scheme-agent agent-loop)`
Core agent loop: prompt -> LLM -> tool dispatch -> repeat.

- `(make-agent client system-prompt tools max-iterations [graph-store])` — create an agent; with a graph store, the loop records every step in it
- `(agent-run agent user-message)` — run the loop, return final text
- `(agent-run-with-history agent messages)` — run with pre-built messages list, returns `(values text updated-messages)`
- `(agent-run-live agent live line budget)` — for `--segment group`: runs one line the user typed in the live
  conversation `live`, made by `(make-live-conversation)`, and returns the text
- `graph-boundary-min-gap` — the parameter for how many model calls must lie between two boundaries; 1

### `(scheme-agent repl)`
Interactive REPL with slash commands.

- `(run-repl agent max-context-chars)` — start the REPL loop
- `(read-input prompt)` — shows the prompt and returns the line typed, `#f` at the end of the input
- `(parse-command input)` — parse `/command arg` input, returns `(values cmd arg)` or `(values #f input)`
- `(parse-cli-args args)` — parse CLI args into alist with defaults
- `(default-system-prompt)` — built-in system prompt string
- `(help-text)` — help text for REPL commands

### `(scheme-agent safety)`
Harness-checker safety gate. Validates Scheme code before execution.

- `(validate-scheme-code code)` — validate with default config, returns `(ok)` or `(violations . "output")`
- `(validate-scheme-code code config)` — validate with custom config
- `(make-safety-config libdirs program whitelist signatures depth)` — custom config
- `(default-safety-config)` — default config: the checker in this repository

### `(scheme-agent tools ask-user)`
- `(ask-user-tool read-input)` — the tool `ask_user`; `read-input` is as in `(scheme-agent repl)`

### `(scheme-agent tools rest-api)`
Built-in REST API tool: `rest_api_call`.

### `(scheme-agent tools scheme-eval)`
Safety-gated Scheme code execution tool: `execute_scheme_code`.

- Validates code via harness-checker (whitelist, type, termination checks)
- Evaluates approved code in a sandboxed environment with engine-based timeout
- Returns JSON with `result` and `output` fields, or `error` on violations/runtime errors
- A result over about 100000 characters is an `error` too, found before it is written out
- `(names-to-load names)` — those of the names that the checker does not know, so that a call of one loads
  the stored procedure and does not run a built-in

### `(scheme-agent util)`
String and port utilities.

## Testing

```bash
# The full suite. Tests that need Ollama are skipped when it is not running:
scheme-agent/run-tests.sh

# One test file:
scheme --libdirs "$LIBDIRS" --program scheme-agent/src/tests/test-safety.ss

# The comparison harness, against a fake model server:
python3 -m unittest discover -s scheme-agent/compare
```
