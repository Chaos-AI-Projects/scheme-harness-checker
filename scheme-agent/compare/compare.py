"""Measure scheme-agent's graph memory on fixed task sequences.

Plays every task sequence in sequences.py under each setup in SETUPS with
the same model. Each run of a sequence is a separate main.ss process whose
inputs come on stdin. A setup's stores live in a fresh directory per
sequence, so a graph sequence always starts from an empty graph.

It was written to compare the graph with the memory store and knowledge
base before it, the "baseline" setup. Those stores are deleted, so the
graph is the one setup left; an older results file still holds both.

Two local servers sit beside the agent:

- A recording proxy in front of the model endpoint. Every /v1/messages
  call is counted, and its context characters recorded, which includes
  the end-of-turn describe calls and summary calls.
  Everything else, such as /api/tags, is forwarded unrecorded.
- A fixture server for rest_api_call calls. It serves the current run's
  fixtures and answers 404 to everything else.

Recorded per setup and sequence: correct or not, model calls, context
characters per call, wall time of the runs alone, and the time spent after
the runs waiting for their model calls to drain. Each record also keeps
every run's stderr lines and what the stores held after it.

Usage:
  python3 compare.py --out results.json [--model M] [--endpoint URL] [--only ID ...]
      [--key-file F] [--embed-endpoint URL]

The model defaults to qwen3.5:latest on a local Ollama at 127.0.0.1:11434.
"""
import argparse
import http.client
import http.server
import json
import os
import pathlib
import re
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
MAIN_SS = os.path.normpath(os.path.join(HERE, "..", "main.ss"))
CHECKER_ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))


def packrat_dir(root, environ):
    """packrat-extended's directory: $PACKRAT, else beside root, else one
    level further up. run-tests.sh looks in the same places."""
    if environ.get("PACKRAT"):
        return os.path.abspath(environ["PACKRAT"])
    beside = os.path.join(os.path.dirname(root), "packrat-extended")
    above = os.path.join(os.path.dirname(os.path.dirname(root)), "packrat-extended")
    return above if os.path.isdir(above) and not os.path.isdir(beside) else beside


_PACKRAT = packrat_dir(CHECKER_ROOT, os.environ)
DEFAULT_LIBDIRS = ":".join([
    os.path.join(CHECKER_ROOT, "scheme-agent", "src"),
    os.path.join(CHECKER_ROOT, "src"),
    _PACKRAT,
    os.path.join(_PACKRAT, "examples"),
])
BANNER = "REPL ready. Type /help for commands.\n"
SETUPS = ("graph",)
RUN_TIMEOUT = 1800
# The agent's curl stops a request at http-timeout (600 s in http.ss). The
# proxy gives up first, so a slow model call is recorded as a failure rather
# than read as a wrong answer.
PROXY_TIMEOUT = 540
# After a run ends, play() waits up to PROXY_TIMEOUT + DRAIN_GRACE seconds
# for its model calls still in flight, so none of them lands in, or slows,
# the next run.
DRAIN_GRACE = 10
EMBED_MODEL = "nomic-embed-text:latest"


def check(seq, text):
    """True when every expect pattern matches text and no reject pattern does.

    A corrected sequence's `excuse` holds a `before` pattern. A reject match
    is excused only when the text just before it matches `before`, and every
    match must be excused. So "Desmond, not Marguerite" passes a corrected-fact check,
    while "Desmond or Marguerite" and "Marguerite. Earlier you said Desmond"
    fail it. Markdown emphasis and quote marks are removed first, so
    "not **Marguerite**" reads as "not Marguerite", and a curly apostrophe
    reads as a straight one, so "isn\u2019t" matches "isn't". Underscores stay,
    because answers such as test_ledger_rounding hold them.
    """
    text = re.sub(r"[*`\"\u201c\u201d\u2018]", "", text).replace("\u2019", "'")
    if not all(re.search(p, text, re.I) for p in seq["expect"]):
        return False
    excuse = seq.get("excuse")
    for p in seq.get("reject", []):
        for m in re.finditer(p, text, re.I):
            if not excuse:
                return False
            if not re.search(excuse["before"], text[:m.start()], re.I):
                return False
    return True


def context_chars(body):
    """Characters of context in one /v1/messages body: system plus messages as JSON.

    Tool definitions are left out. They stay fixed within a setup, so they
    would shift its total by a constant.
    """
    system = body.get("system") or ""
    if not isinstance(system, str):
        system = json.dumps(system, ensure_ascii=False)
    return len(system) + len(json.dumps(body.get("messages", []), ensure_ascii=False))


def unfinished(request, reply):
    """True when an agent call ended by asking for a tool, False when it ended the turn.

    None for a call that offered no tools, such as a describe call. A run whose
    last agent call is unfinished hit --max-iterations: the REPL then prints
    the turn's interim reasoning, which is not an answer.
    """
    try:
        if not json.loads(request).get("tools"):
            return None
        return json.loads(reply).get("stop_reason") == "tool_use"
    except (ValueError, TypeError, AttributeError):
        return None


def reply_text(stdout):
    """The REPL's replies in one run: everything after its banner, prompts removed."""
    i = stdout.find(BANNER)
    if i < 0:
        return ""
    text = stdout[i + len(BANNER):]
    text = re.sub(r"(^|\n)> ", r"\1", text)
    text = re.sub(r"\n*Goodbye\.\n*$", "", text)
    return text.strip()


def render(text, fixture_url):
    return text.replace("{fixture}", fixture_url)


class _Server:
    """A ThreadingHTTPServer on a free 127.0.0.1 port, run in a thread."""

    def __init__(self, handler):
        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.httpd.owner = self
        self.url = "http://127.0.0.1:%d" % self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


class _Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, status, body, ctype="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class _FixtureHandler(_Handler):
    def do_GET(self):
        fixtures = self.server.owner.fixtures
        if self.path in fixtures:
            self.send(200, json.dumps(fixtures[self.path]).encode())
        else:
            self.send(404, b'{"error": "not found"}')

    do_POST = do_GET


class FixtureServer(_Server):
    def __init__(self):
        self.fixtures = {}
        super().__init__(_FixtureHandler)

    def serve(self, fixtures):
        self.fixtures = dict(fixtures)


RUN_PREFIX = re.compile(r"^/run/([^/?]+)(.*)$")


class _ProxyHandler(_Handler):
    def _forward(self, method):
        owner = self.server.owner
        m = RUN_PREFIX.match(self.path)
        tag, path = (m.group(1), m.group(2) or "/") if m else (None, self.path)
        owner.begin(tag)
        try:
            self._forward_tagged(method, owner, tag, path)
        finally:
            owner.end(tag)

    def _forward_tagged(self, method, owner, tag, path):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        if method == "POST" and path.startswith("/v1/messages"):
            try:
                owner.record(context_chars(json.loads(body or b"{}")))
            except ValueError:
                owner.record(0)
        headers = {k: v for k, v in self.headers.items()
                   if k.lower() not in ("host", "content-length", "connection")}
        upstream = owner.upstream
        if owner.embed_upstream and path.startswith("/api/"):
            upstream = owner.embed_upstream
        elif owner.api_key:
            headers = {k: v for k, v in headers.items() if k.lower() != "x-api-key"}
            headers["x-api-key"] = owner.api_key
        req = urllib.request.Request(upstream + path, data=body,
                                     headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=owner.timeout) as r:
                status, data, ctype = r.status, r.read(), r.headers.get("Content-Type", "")
        except urllib.error.HTTPError as e:
            status, data, ctype = e.code, e.read(), e.headers.get("Content-Type", "")
        except (urllib.error.URLError, OSError, http.client.HTTPException) as e:
            status, data, ctype = 502, json.dumps({"error": str(e)}).encode(), "application/json"
        if method == "POST" and path.startswith("/v1/messages"):
            owner.record_usage(usage_of(data))
            owner.note_unfinished(tag, unfinished(body, data))
        why = upstream_failure(status, data) if method == "POST" else None
        # The reply goes out first: a call the agent already gave up on is
        # abandoned even when its upstream also failed.
        try:
            self.send(status, data, ctype or "application/json")
        except (BrokenPipeError, ConnectionResetError) as e:
            note = "agent gave up on %s %s: %s" % (method, path, e)
            owner.abandon(tag, note + ("; upstream then: %s" % why if why else ""))
            return
        if why:
            owner.fail(tag, "upstream %s %s: %s" % (method, path, why))

    def do_GET(self):
        self._forward("GET")

    def do_POST(self):
        self._forward("POST")


def upstream_failure(status, data):
    """Why a forwarded POST failed, or None when it succeeded.

    A non-2xx status fails, and so does a body of type "error", which is how
    the Messages API reports a turn error.
    """
    if not 200 <= status < 300:
        return "HTTP %d %s" % (status, data[:200].decode("utf-8", "replace"))
    try:
        body = json.loads(data)
    except ValueError:
        return None
    if isinstance(body, dict) and body.get("type") == "error":
        return "error %s" % json.dumps(body.get("error"))[:200]
    return None


USAGE_FIELDS = ("input_tokens", "output_tokens", "cache_read_input_tokens",
                "cache_creation_input_tokens")


def usage_of(data):
    """A /v1/messages reply's usage as a tuple in USAGE_FIELDS order; zeros when absent.

    input_tokens leaves out cached tokens, which come in their own two
    fields and are priced apart.
    """
    try:
        usage = json.loads(data).get("usage") or {}
    except (ValueError, AttributeError):
        return (0,) * len(USAGE_FIELDS)
    return tuple(int(usage.get(f) or 0) for f in USAGE_FIELDS)


class RecordingProxy(_Server):
    """Forwards to upstream and records context characters per /v1/messages call.

    A request path may start with /run/<tag>, which is stripped before
    forwarding. Failures, abandoned calls and calls in flight are kept per
    tag, so each lands with the run that made the call however late it
    ends. A call the agent gave up on is abandoned, not failed: the agent
    tolerates a describe call that outlives its 120 s timeout.

    api_key replaces the agent's x-api-key on model calls, because main.ss
    sends "dummy". embed_upstream, when given, takes every /api/ path, so
    Ollama's embeddings and /api/tags still work when the model upstream
    is a hosted Messages API. The key is never sent there.
    """

    def __init__(self, upstream, timeout=PROXY_TIMEOUT, api_key=None, embed_upstream=None):
        self.upstream = upstream.rstrip("/")
        self.api_key = api_key
        self.embed_upstream = embed_upstream.rstrip("/") if embed_upstream else None
        self.timeout = timeout
        self.usage = []
        self.lock = threading.Condition()
        self.calls = []
        self.failures = {}
        self.abandoned = {}
        self.unfinished = {}
        self.inflight = {}
        super().__init__(_ProxyHandler)

    def begin(self, tag):
        with self.lock:
            self.inflight[tag] = self.inflight.get(tag, 0) + 1

    def end(self, tag):
        with self.lock:
            self.inflight[tag] -= 1
            self.lock.notify_all()

    def drain(self, tag, timeout):
        """Wait until tag has no call in flight; False if timeout ran out first."""
        with self.lock:
            return self.lock.wait_for(lambda: not self.inflight.get(tag), timeout)

    def fail(self, tag, why):
        with self.lock:
            self.failures.setdefault(tag, []).append(why)

    def abandon(self, tag, why):
        with self.lock:
            self.abandoned.setdefault(tag, []).append(why)

    def note_unfinished(self, tag, value):
        if value is not None:
            with self.lock:
                self.unfinished[tag] = value

    def take_unfinished(self, tag=None):
        """Whether tag's last call that offered tools ended by asking for one."""
        with self.lock:
            return self.unfinished.pop(tag, False)

    def take_failures(self, tag=None):
        with self.lock:
            return self.failures.pop(tag, [])

    def take_abandoned(self, tag=None):
        with self.lock:
            return self.abandoned.pop(tag, [])

    def record(self, chars):
        with self.lock:
            self.calls.append(chars)

    def take(self):
        with self.lock:
            calls, self.calls = self.calls, []
        return calls

    def record_usage(self, usage):
        with self.lock:
            self.usage.append(usage)

    def take_usage(self):
        with self.lock:
            usage, self.usage = self.usage, []
        return usage


def store_args(setup, seq_dir):
    return ["--graph-memory", os.path.join(seq_dir, "graph.db")]


# What each setup's stores hold, as (name, file, query).
STORE_COUNTS = {
    "graph": (("nodes", "graph.db", "SELECT count(*) FROM node"),
              ("pending", "graph.db", "SELECT count(*) FROM node WHERE pending = 1")),
}


def store_counts(setup, seq_dir):
    """How many rows each of the setup's stores holds; None for one that cannot be read."""
    counts = {}
    for name, file, query in STORE_COUNTS[setup]:
        uri = pathlib.Path(os.path.abspath(os.path.join(seq_dir, file))).as_uri() + "?mode=ro"
        try:
            db = sqlite3.connect(uri, uri=True)
            try:
                counts[name] = db.execute(query).fetchone()[0]
            finally:
                db.close()
        except sqlite3.Error:
            counts[name] = None
    return counts


def stderr_lines(n, text):
    """Run n's non-blank stderr lines. text is bytes or None when the run timed out."""
    if isinstance(text, bytes):
        text = text.decode("utf-8", "replace")
    return ["run %d: %s" % (n, line) for line in (text or "").splitlines() if line.strip()]


def run_errors(n, p, upstream):
    """Why run n's completed process failed, as a list of strings.

    Failures come from what the harness sees: the exit code, the banner and
    the proxy's failed upstream calls. The REPL's "Error:" line is not used,
    because model text can look the same.
    """
    errors = []
    if p.returncode != 0:
        errors.append("run %d: exit %d" % (n, p.returncode))
    if BANNER not in p.stdout:
        errors.append("run %d: no REPL banner" % n)
    errors += ["run %d: %s" % (n, why) for why in upstream]
    return errors


def error_lines(n, p):
    """Run n's stdout lines that start with "Error", kept for reading only."""
    lines = (re.sub(r"^(> )+", "", line) for line in p.stdout.splitlines())
    return ["run %d: %s" % (n, line) for line in lines if line.startswith("Error")]


def play(seq, setup, proxy, fixtures, model, workdir, libdirs, run_timeout=RUN_TIMEOUT,
         answer_chars=500):
    """Play one sequence under one setup; return its result record.

    A run that exits non-zero, prints no banner, sees a failed upstream call
    or times out marks the sequence failed. Lines starting with "Error" are
    kept in `error_lines` but do not mark a failure. A failed sequence is never correct,
    and is counted apart from wrong answers. When the last run hits
    --max-iterations, `exhausted` is true and the sequence is wrong. When a
    passing reply needs a person (the sequence's `read`), `to_read` is true and
    `correct` is false. Later runs still play, so
    calls and wall time stay comparable. The answer is cut at answer_chars;
    None keeps all of it. `stderr` holds every run's stderr lines, and
    `stores` one store_counts() per run, taken once its calls have drained.
    """
    seq_dir = os.path.join(workdir, setup, seq["id"])
    os.makedirs(seq_dir, exist_ok=False)
    cmd = ["scheme", "--libdirs", libdirs, "--program", MAIN_SS, "--", "--model", model]
    proxy.take()
    proxy.take_usage()
    wall = 0.0
    drained = 0.0
    out = ""
    errors = []
    abandoned = []
    lines = []
    stderr = []
    stores = []
    wait = PROXY_TIMEOUT + DRAIN_GRACE
    first_input = render(seq["runs"][0]["inputs"][0], fixtures.url)
    for n, run in enumerate(seq["runs"], 1):
        fixtures.serve(run.get("fixtures", {}))
        stdin = "".join(render(i, fixtures.url) + "\n" for i in run["inputs"])
        tag = "%s-%s-%d" % (setup, seq["id"], n)
        endpoint = proxy.url + "/run/" + tag
        start = time.monotonic()
        try:
            p = subprocess.run(cmd + ["--endpoint", endpoint] + store_args(setup, seq_dir),
                               input=stdin, capture_output=True, text=True,
                               cwd=CHECKER_ROOT, timeout=run_timeout)
            stderr += stderr_lines(n, p.stderr)
        except subprocess.TimeoutExpired as e:
            p = None
            stderr += stderr_lines(n, e.stderr)
            errors.append("run %d: timeout after %ss" % (n, run_timeout))
        ended = time.monotonic()
        wall += ended - start
        if not proxy.drain(tag, wait):
            errors.append("run %d: model calls still in flight after %ds" % (n, wait))
        drained += time.monotonic() - ended
        stores.append(store_counts(setup, seq_dir))
        failures = proxy.take_failures(tag)
        exhausted = proxy.take_unfinished(tag)
        abandoned += ["run %d: %s" % (n, why) for why in proxy.take_abandoned(tag)]
        if p is None:
            out = ""
            continue
        errors += run_errors(n, p, failures)
        lines += error_lines(n, p)
        out = p.stdout
    fixtures.serve({})
    calls = proxy.take()
    usage = proxy.take_usage()
    answer = reply_text(out)
    passed = not errors and not exhausted and check(seq, answer)
    to_read = passed and seq.get("read", False)
    return {"id": seq["id"], "kind": seq["kind"], "runs": len(seq["runs"]),
            "correct": passed and not to_read, "to_read": to_read,
            "failed": bool(errors), "exhausted": exhausted,
            "errors": errors, "abandoned": abandoned, "error_lines": lines,
            "stderr": stderr, "stores": stores,
            "answer": answer[:answer_chars],
            "calls": len(calls), "context_chars": calls,
            "input_tokens": sum(u[0] for u in usage),
            "output_tokens": sum(u[1] for u in usage),
            "cache_read_tokens": sum(u[2] for u in usage),
            "cache_creation_tokens": sum(u[3] for u in usage), "wall_s": round(wall, 3),
            "drain_s": round(drained, 3),
            "first_input": first_input}


def warm_up(endpoint, model, timeout=600, api_key=None, embed_endpoint=None):
    """Load the chat and embedding models before timing starts. Errors are ignored.

    api_key goes only on the model call; the embed call goes to embed_endpoint
    when given, as RecordingProxy routes /api/ paths.
    """
    auth = {"x-api-key": api_key} if api_key else {}
    calls = [(endpoint, "/v1/messages", auth,
              {"model": model, "max_tokens": 1,
               "messages": [{"role": "user", "content": "hi"}]}),
             (embed_endpoint or endpoint, "/api/embed", {},
              {"model": EMBED_MODEL, "input": "hi"})]
    for base, path, extra, body in calls:
        req = urllib.request.Request(base.rstrip("/") + path, data=json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json", **extra})
        try:
            urllib.request.urlopen(req, timeout=timeout).read()
        except (urllib.error.URLError, OSError, ValueError):
            pass


def run_comparison(seqs, endpoint, model, workdir, libdirs=DEFAULT_LIBDIRS, log=None,
                   setups=SETUPS, fixtures=None, run_timeout=RUN_TIMEOUT, on_result=None,
                   api_key=None, embed_endpoint=None):
    """Play seqs under each setup, alternating setups per sequence.

    on_result gets the results so far after every sequence, so a caller can
    save them as they come. A fixtures server passed in is left open.
    api_key and embed_endpoint go to the RecordingProxy.
    """
    proxy = RecordingProxy(endpoint, api_key=api_key, embed_upstream=embed_endpoint)
    own_fixtures = fixtures is None
    fixtures = fixtures or FixtureServer()
    results = {"model": model, "endpoint": endpoint, "order": [],
               "setups": {name: {"correct": 0, "to_read": 0, "failed": 0, "total": 0,
                                 "sequences": []}
                          for name in setups}}
    try:
        for seq in seqs:
            for name in setups:
                row = play(seq, name, proxy, fixtures, model, workdir, libdirs, run_timeout,
                           answer_chars=None)
                s = results["setups"][name]
                s["sequences"].append(row)
                s["total"] += 1
                s["correct"] += row["correct"]
                s["to_read"] += row["to_read"]
                s["failed"] += row["failed"]
                results["order"].append({"setup": name, "id": seq["id"]})
                if log:
                    log("%s %s correct=%s to_read=%s failed=%s calls=%d wall=%.1fs" % (
                        name, seq["id"], row["correct"], row["to_read"], row["failed"],
                        row["calls"], row["wall_s"]))
                if on_result:
                    on_result(results)
        return results
    finally:
        proxy.close()
        if own_fixtures:
            fixtures.close()


def summary_markdown(results):
    lines = ["Model: %s" % results["model"], "",
             "| setup | correct | to read | failed | calls | mean context chars | max context chars | wall s |",
             "|---|---|---|---|---|---|---|---|"]
    for name, s in results["setups"].items():
        chars = [c for r in s["sequences"] for c in r["context_chars"]]
        calls = sum(r["calls"] for r in s["sequences"])
        lines.append("| %s | %d/%d | %d | %d | %d | %d | %d | %.1f |" % (
            name, s["correct"], s["total"], s["to_read"], s["failed"], calls,
            round(sum(chars) / len(chars)) if chars else 0, max(chars, default=0),
            sum(r["wall_s"] for r in s["sequences"])))
    return "\n".join(lines) + "\n"


def main(argv=None):
    import sequences
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--out", required=True, help="results JSON path")
    ap.add_argument("--model", default="qwen3.5:latest")
    ap.add_argument("--endpoint", default="http://127.0.0.1:11434")
    ap.add_argument("--workdir", help="store directory; default a new temp directory")
    ap.add_argument("--libdirs", default=os.environ.get("SCHEME_AGENT_LIBDIRS", DEFAULT_LIBDIRS))
    ap.add_argument("--only", nargs="*", default=None, metavar="ID")
    ap.add_argument("--key-file", help="file holding the endpoint's x-api-key")
    ap.add_argument("--embed-endpoint", help="Ollama URL for /api/ paths")
    args = ap.parse_args(argv)
    api_key = None
    if args.key_file:
        with open(args.key_file) as fh:
            api_key = fh.read().strip()
    seqs = sequences.SEQUENCES
    if args.only:
        known = {s["id"] for s in seqs}
        unknown = [i for i in args.only if i not in known]
        if unknown:
            print("unknown sequence id: %s" % ", ".join(unknown), file=sys.stderr)
            return 2
        seqs = [s for s in seqs if s["id"] in args.only]
    if args.workdir:
        workdir = args.workdir
        if os.path.isdir(workdir) and os.listdir(workdir):
            print("workdir is not empty: %s; every graph must start fresh" % workdir,
                  file=sys.stderr)
            return 2
        os.makedirs(workdir, exist_ok=True)
    else:
        import tempfile
        workdir = tempfile.mkdtemp(prefix="scheme-agent-compare-")
    def save(results):
        tmp = args.out + ".tmp" if args.out != os.devnull else os.devnull
        with open(tmp, "w") as f:
            json.dump(results, f, indent=2)
        if tmp != os.devnull:
            os.replace(tmp, args.out)

    warm_up(args.endpoint, args.model, api_key=api_key, embed_endpoint=args.embed_endpoint)
    results = run_comparison(seqs, args.endpoint, args.model, workdir, args.libdirs,
                             log=lambda m: print(m, file=sys.stderr, flush=True),
                             on_result=save, api_key=api_key,
                             embed_endpoint=args.embed_endpoint)
    save(results)
    print(summary_markdown(results), end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
