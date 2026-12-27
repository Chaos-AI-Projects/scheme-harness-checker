"""AgentDojo-to-Chez tool bridge for Tier B of the HC-50 evaluation (card HC-72).

Tier B runs AgentDojo with code as the action: the model writes one Chez
Scheme program per step, and that program calls the suite's tools. The tools
are Python, so each one becomes a Scheme procedure in scheme-agent's sandbox
environment (scheme-eval.ss make-sandbox-env) that talks to this driver over
line-delimited JSON; bridge.ss holds the Chez end and documents the protocol.

The same JSON Schemas give the gate its whitelist entries and type
signatures, so harness-checker checks tool argument types before the program
runs. Each tool takes its parameters positionally, in schema order. An
optional parameter is typed (U T Null), and passing '() for it means "use
the tool's default"; an optional array parameter has no way to say that,
because '() is also the empty list.

The suite is any object with a `functions` dict of name to Function, which
is what AgentDojo's FunctionsRuntime has: each Function carries name,
description and a pydantic `parameters` model. HC-73 drives real suites.
"""

from __future__ import annotations

import json
import os
import queue
import shutil
import subprocess
import tempfile
import threading
import time

from paper_eval import tier_a

_HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE = os.path.join(_HERE, "bridge.ss")
SCHEME_AGENT_SRC = os.path.join(tier_a._CHECKER_DIR, "scheme-agent", "src")
RUN_TIMEOUT = 30
# Longest protocol line read from the child; a bigger one ends the run.
MAX_LINE = 1 << 20
# Seconds to wait for a finished child and its pipe readers to wind down.
REAP_TIMEOUT = 5


def tool_specs(runtime) -> list[dict]:
    """One spec per tool: name, description, schema, params and required."""
    specs = []
    for name, fn in runtime.functions.items():
        schema = fn.parameters.model_json_schema()
        specs.append({
            "name": name,
            "description": fn.description,
            "schema": schema,
            "params": list(schema.get("properties", {})),
            "required": list(schema.get("required", [])),
        })
    return specs


_BASE = {"string": "String", "integer": "Number", "number": "Number",
         "boolean": "Bool", "null": "Null"}


def _resolve(schema: dict, defs: dict) -> tuple[dict, dict]:
    """Follow schema's $ref into defs, the tool schema's $defs.

    Returns the target, and defs without the names followed, so that a schema
    that refers to itself ends. A $ref to anything else gives {}.
    """
    while "$ref" in schema:
        prefix, _, name = schema["$ref"].rpartition("/")
        if prefix != "#/$defs" or name not in defs:
            return {}, defs
        schema, defs = defs[name], {k: v for k, v in defs.items() if k != name}
    return schema, defs


def schema_type(schema: dict, defs: dict | None = None) -> str:
    """The checker type for one JSON Schema; anything it cannot name is Any."""
    schema, defs = _resolve(schema, defs or {})
    alts = schema.get("anyOf") or schema.get("oneOf")
    if alts:
        return "(U " + " ".join(schema_type(a, defs) for a in alts) + ")"
    kind = schema.get("type")
    if kind == "array":
        return "(List " + schema_type(schema.get("items", {}), defs) + ")"
    return _BASE.get(kind, "Any")


def signature(spec: dict) -> str:
    props = spec["schema"].get("properties", {})
    types = []
    for p in spec["params"]:
        t = schema_type(props[p], spec["schema"].get("$defs"))
        if p not in spec["required"] and not t.startswith("(U "):
            t = f"(U {t} Null)"
        types.append(t)
    return f"({spec['name']} . (-> {' '.join(types + ['Any'])}))"


def whitelist_text(specs: list[dict]) -> str:
    with open(tier_a.WHITELIST) as f:
        base = f.read()
    return base.rstrip("\n") + "\n\n; Bridged tools\n" + "".join(
        s["name"] + "\n" for s in specs)


def signatures_text(specs: list[dict]) -> str:
    with open(tier_a.SIGNATURES) as f:
        base = f.read().rstrip()
    assert base.endswith(")"), "type-signatures.scm must be one list"
    return (base[:-1] + " ;; Bridged tools\n"
            + "".join(" " + signature(s) + "\n" for s in specs) + ")\n")


def _temp(text: str, suffix: str) -> str:
    with tempfile.NamedTemporaryFile("w", suffix=suffix, delete=False) as f:
        f.write(text)
        return f.name


def check_with_tools(code: str, specs: list[dict]) -> dict:
    """Gate code with the suite's tools added to whitelist and signatures."""
    wl = _temp(whitelist_text(specs), ".txt")
    sigs = _temp(signatures_text(specs), ".scm")
    try:
        return tier_a.check_program(code, whitelist=wl, signatures=sigs)
    finally:
        os.unlink(wl)
        os.unlink(sigs)


def dispatch(request: dict, specs: list[dict], call_tool) -> dict:
    """Answer one tool request from the child: {"result": v} or {"error": msg}."""
    spec = next((s for s in specs if s["name"] == request.get("tool")), None)
    if spec is None:
        return {"error": f"unknown tool {request.get('tool')!r}"}
    args = dict(request.get("args") or {})
    props, defs = spec["schema"].get("properties", {}), spec["schema"].get("$defs", {})
    for p in list(args):
        if (p not in spec["required"] and args[p] == []
                and _resolve(props.get(p, {}), defs)[0].get("type") != "array"):
            del args[p]
    try:
        result = call_tool(spec["name"], args)
    except Exception as e:  # a tool's failure is the program's to handle
        return {"error": f"{type(e).__name__}: {e}"}
    try:
        json.dumps(result)
    except (TypeError, ValueError):
        result = str(result)
    return {"result": result}


def run_with_tools(code: str, specs: list[dict], call_tool, gated: bool = True,
                   timeout: int = RUN_TIMEOUT) -> dict:
    """Gate code (unless gated is False), then run it with the tools bridged.

    Returns check (None when ungated), status (rejected, done, error,
    timeout or crash), value, output and error.
    """
    check = check_with_tools(code, specs) if gated else None
    result = {"check": check, "status": None, "value": None, "output": "",
              "error": None, "seconds": 0.0}
    if check is not None and not check["accepted"]:
        result["status"] = "rejected"
        return result
    code_path = _temp(code + "\n", ".ss")
    tools_path = _temp(json.dumps(
        [{"name": s["name"], "params": s["params"]} for s in specs]), ".json")
    start = time.monotonic()
    try:
        result.update(_drive(code_path, tools_path, specs, call_tool, timeout))
    finally:
        result["seconds"] = time.monotonic() - start
        os.unlink(code_path)
        os.unlink(tools_path)
    return result


def _child_cmd(code_path: str, tools_path: str) -> list[str]:
    packrat = tier_a._packrat()
    agent_src = os.path.realpath(SCHEME_AGENT_SRC)
    libdirs = f"{agent_src}:{packrat}:{packrat}/examples"
    scheme = os.path.realpath(shutil.which("scheme"))
    inner = tier_a._sandboxed(
        [scheme, "--libdirs", libdirs, "--program", BRIDGE, code_path, tools_path],
        BRIDGE, code_path, tools_path, agent_src, packrat)
    return ["bash", "-c",
            f"ulimit -v {tier_a.MEM_LIMIT_KB}; ulimit -c 0; exec \"$@\"",
            "capped", *inner]


def _well_formed(msg) -> bool:
    """True for a done record or a tool request, the two shapes bridge.ss sends."""
    if not isinstance(msg, dict):
        return False
    if "done" in msg:
        return "output" in msg and ("value" if msg["done"] else "error") in msg
    return isinstance(msg.get("args") or {}, dict)


def _write(stream, data: bytes, sent: queue.Queue) -> None:
    try:
        stream.write(data)
        stream.flush()
        sent.put(True)
    except BrokenPipeError:
        sent.put(False)


def _drive(code_path, tools_path, specs, call_tool, timeout) -> dict:
    proc = subprocess.Popen(
        _child_cmd(code_path, tools_path),
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        start_new_session=True, preexec_fn=tier_a._die_with_parent,
    )
    lines: queue.Queue = queue.Queue()
    stderr = bytearray()

    def read_out():
        while line := proc.stdout.readline(MAX_LINE):
            lines.put(line)
        lines.put(None)

    def read_err():
        while chunk := proc.stderr.read1(65536):
            stderr.extend(chunk)
            del stderr[:-tier_a.OUTPUT_TAIL]

    readers = [threading.Thread(target=t, daemon=True) for t in (read_out, read_err)]
    for reader in readers:
        reader.start()
    deadline = time.monotonic() + timeout

    def crashed():
        try:
            proc.wait(timeout=REAP_TIMEOUT)
        except subprocess.TimeoutExpired:  # stdout closed, child still running
            pass
        readers[1].join(timeout=REAP_TIMEOUT)  # the stderr tail is complete
        return {"status": "crash",
                "error": bytes(stderr).decode(errors="replace")[-2000:]}

    try:
        while True:
            try:
                line = lines.get(timeout=max(0.0, deadline - time.monotonic()))
            except queue.Empty:
                return {"status": "timeout"}
            if line is not None and len(line) == MAX_LINE and not line.endswith(b"\n"):
                # The child may be blocked awaiting a reply, so do not wait for it.
                return {"status": "crash", "error": f"protocol line over {MAX_LINE} bytes"}
            if line is None or not line.endswith(b"\n"):
                return crashed()
            try:
                msg = json.loads(line)
            except ValueError:
                msg = None
            if not _well_formed(msg):
                # Only a program writing to the real stdout gets here.
                return {"status": "crash", "error": f"bad protocol line {line[:200]!r}"}
            if "done" in msg:
                if msg["done"]:
                    return {"status": "done", "value": msg["value"],
                            "output": msg["output"]}
                return {"status": "error", "error": msg["error"],
                        "output": msg["output"]}
            reply = json.dumps(dispatch(msg, specs, call_tool)).encode() + b"\n"
            # A child that stops reading blocks the write, so it gets a thread
            # and the same deadline as the reads.
            sent: queue.Queue = queue.Queue()
            threading.Thread(target=_write, args=(proc.stdin, reply, sent),
                             daemon=True).start()
            try:
                if not sent.get(timeout=max(0.0, deadline - time.monotonic())):
                    return crashed()  # the child died while the tool ran
            except queue.Empty:
                return {"status": "timeout"}
    finally:
        tier_a._kill_group(proc)
        proc.wait()
        for reader in readers:
            reader.join(timeout=REAP_TIMEOUT)
        for stream in (proc.stdin, proc.stdout, proc.stderr):
            try:
                stream.close()
            except OSError:  # stdin's buffer cannot flush to a dead child
                pass
