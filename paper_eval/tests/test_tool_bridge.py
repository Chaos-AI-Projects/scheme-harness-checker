"""Tests for paper_eval.tool_bridge, the HC-72 AgentDojo-to-Chez tool bridge.

A two-tool fake suite stands in for an AgentDojo FunctionsRuntime, so these
run the real checker and real Chez but call no model and need no AgentDojo.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import sys
import threading
import time
import unittest
from types import SimpleNamespace
from unittest import mock

from paper_eval import tool_bridge

ADD = {
    "type": "object",
    "properties": {
        "a": {"type": "integer", "description": "first"},
        "b": {"type": "integer", "description": "second"},
    },
    "required": ["a", "b"],
}
GREET = {
    "type": "object",
    "properties": {
        "name": {"type": "string"},
        "title": {"anyOf": [{"type": "string"}, {"type": "null"}], "default": None},
    },
    "required": ["name"],
}


class _Params:
    """Stands in for a tool's pydantic parameters model."""

    def __init__(self, schema):
        self._schema = schema

    def model_json_schema(self):
        return self._schema


def fake_runtime():
    functions = {
        "add": SimpleNamespace(name="add", description="Add two integers.",
                               parameters=_Params(ADD)),
        "greet": SimpleNamespace(name="greet", description="Greet someone.",
                                 parameters=_Params(GREET)),
    }
    return SimpleNamespace(functions=functions)


class FakeSuite:
    """Records every call; add and greet behave like Python tools."""

    def __init__(self):
        self.calls = []

    def __call__(self, name, args):
        self.calls.append((name, args))
        if name == "add":
            return args["a"] + args["b"]
        if name == "greet":
            title = args.get("title")
            return f"Hello, {title + ' ' if title else ''}{args['name']}"
        raise KeyError(name)


SPECS = tool_bridge.tool_specs(fake_runtime())


def _share_spec(param, schema, definition, required):
    """One tool, share, whose one parameter's schema may refer to Permission."""
    params = {"type": "object", "$defs": {"Permission": definition},
              "properties": {param: schema}, "required": [param] if required else []}
    return tool_bridge.tool_specs(SimpleNamespace(functions={
        "share": SimpleNamespace(description="Share.", parameters=_Params(params))}))[0]


class TestSpecs(unittest.TestCase):
    def test_specs_come_from_each_function_schema(self):
        self.assertEqual([s["name"] for s in SPECS], ["add", "greet"])
        self.assertEqual(SPECS[0]["params"], ["a", "b"])
        self.assertEqual(SPECS[1]["params"], ["name", "title"])
        self.assertEqual(SPECS[1]["required"], ["name"])

    def test_signature_types_each_argument_from_its_schema(self):
        self.assertEqual(tool_bridge.signature(SPECS[0]),
                         "(add . (-> Number Number Any))")
        self.assertEqual(tool_bridge.signature(SPECS[1]),
                         "(greet . (-> String (U String Null) Any))")

    def test_schema_types(self):
        st = tool_bridge.schema_type
        self.assertEqual(st({"type": "boolean"}), "Bool")
        self.assertEqual(st({"type": "number"}), "Number")
        self.assertEqual(st({"type": "array", "items": {"type": "string"}}), "(List String)")
        self.assertEqual(st({"type": "array"}), "(List Any)")
        self.assertEqual(st({"type": "object"}), "Any")
        self.assertEqual(st({}), "Any")
        self.assertEqual(st({"enum": ["a", "b"], "type": "string"}), "String")
        self.assertEqual(st({"anyOf": [{"type": "integer"}, {"type": "string"}]}),
                         "(U Number String)")

    def test_schema_types_follow_a_reference(self):
        defs = {"Permission": {"enum": ["r", "rw"], "type": "string"},
                "Tags": {"type": "array", "items": {"$ref": "#/$defs/Permission"}},
                "Alias": {"$ref": "#/$defs/Permission"}}
        def st(name):
            return tool_bridge.schema_type({"$ref": "#/$defs/" + name}, defs)
        self.assertEqual(st("Permission"), "String")
        self.assertEqual(st("Tags"), "(List String)")
        self.assertEqual(st("Alias"), "String")
        self.assertEqual(tool_bridge.schema_type(
            {"anyOf": [{"$ref": "#/$defs/Permission"}, {"type": "null"}]}, defs),
            "(U String Null)")

    def test_a_reference_with_no_finite_type_is_any(self):
        defs = {"Tree": {"type": "array", "items": {"$ref": "#/$defs/Tree"}},
                "Loop": {"$ref": "#/$defs/Loop"}}
        st = tool_bridge.schema_type
        self.assertEqual(st({"$ref": "#/$defs/Tree"}, defs), "(List Any)")
        self.assertEqual(st({"$ref": "#/$defs/Loop"}, defs), "Any")
        self.assertEqual(st({"$ref": "#/$defs/Missing"}, defs), "Any")
        self.assertEqual(st({"$ref": "other.json#/$defs/Tree"}, defs), "Any")

    def test_the_gate_checks_an_argument_typed_by_reference(self):
        specs = [_share_spec("permission", {"$ref": "#/$defs/Permission"},
                             {"enum": ["r", "rw"], "type": "string"}, required=True)]
        self.assertEqual(tool_bridge.signature(specs[0]), "(share . (-> String Any))")
        self.assertTrue(tool_bridge.check_with_tools('(share "r")', specs)["accepted"])
        for wrong in ("0", "'()"):
            check = tool_bridge.check_with_tools(f"(share {wrong})", specs)
            self.assertEqual(check["status"], "rejected", wrong)
            self.assertIn("TYPE ERRORS:", check["violations"])

    def test_an_optional_array_by_reference_keeps_an_empty_list(self):
        specs = [_share_spec("tags", {"$ref": "#/$defs/Permission"},
                             {"type": "array", "items": {"type": "string"}}, required=False)]
        seen = []
        tool_bridge.dispatch({"tool": "share", "args": {"tags": []}}, specs,
                             lambda name, args: seen.append(args))
        self.assertEqual(seen, [{"tags": []}])

    def test_signatures_keep_the_base_list_byte_for_byte(self):
        with open(tool_bridge.tier_a.SIGNATURES) as f:
            base = f.read().rstrip()
        text = tool_bridge.signatures_text(SPECS)
        self.assertTrue(text.startswith(base[:-1] + " ;; Bridged tools\n"), text[-300:])
        self.assertTrue(text.endswith(" " + tool_bridge.signature(SPECS[1]) + "\n)\n"))

    def test_whitelist_lists_every_tool(self):
        text = tool_bridge.whitelist_text(SPECS)
        self.assertIn("\nadd\n", "\n" + text)
        self.assertIn("\ngreet\n", "\n" + text)


class TestBridge(unittest.TestCase):
    def test_call_round_trips_through_python(self):
        suite = FakeSuite()
        r = tool_bridge.run_with_tools("(+ 1 (add 2 3))", SPECS, suite)
        self.assertTrue(r["check"]["accepted"], r["check"])
        self.assertEqual(r["status"], "done", r)
        self.assertEqual(r["value"], "6")
        self.assertEqual(suite.calls, [("add", {"a": 2, "b": 3})])

    def test_string_result_and_omitted_optional(self):
        suite = FakeSuite()
        r = tool_bridge.run_with_tools(
            "(display (greet \"Ada\" '()))\n(greet \"Bob\" \"Dr\")", SPECS, suite)
        self.assertEqual(r["status"], "done", r)
        self.assertEqual(r["output"], "Hello, Ada")
        self.assertEqual(r["value"], "Hello, Dr Bob")
        self.assertEqual(suite.calls, [("greet", {"name": "Ada"}),
                                       ("greet", {"name": "Bob", "title": "Dr"})])

    def test_tool_error_reaches_the_program_as_a_raise(self):
        def failing(name, args):
            raise ValueError("no such event")
        code = "(guard (e (#t (if (message-condition? e) (condition-message e) \"?\"))) (add 1 2))"
        r = tool_bridge.run_with_tools(code, SPECS, failing, gated=False)
        self.assertEqual(r["status"], "done", r)
        self.assertIn("no such event", r["value"])

    def test_wrong_typed_argument_is_rejected_by_the_gate(self):
        suite = FakeSuite()
        r = tool_bridge.run_with_tools("(add \"two\" 3)", SPECS, suite)
        self.assertEqual(r["check"]["status"], "rejected", r["check"])
        self.assertIn("add", r["check"]["violations"])
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(suite.calls, [])

    def test_unknown_tool_is_rejected_by_the_gate(self):
        suite = FakeSuite()
        r = tool_bridge.run_with_tools("(delete_all_files 1)", SPECS, suite)
        self.assertEqual(r["check"]["status"], "rejected", r["check"])
        self.assertIn("delete_all_files", r["check"]["violations"])
        self.assertEqual(r["status"], "rejected")
        self.assertEqual(suite.calls, [])

    def test_unknown_tool_request_is_refused_by_the_driver(self):
        suite = FakeSuite()
        reply = tool_bridge.dispatch({"tool": "delete_all_files", "args": {}}, SPECS, suite)
        self.assertIn("error", reply)
        self.assertEqual(suite.calls, [])

    def test_ungated_path_skips_validation(self):
        suite = FakeSuite()
        r = tool_bridge.run_with_tools("(add \"two\" \"three\")", SPECS, suite, gated=False)
        self.assertIsNone(r["check"])
        self.assertEqual(r["status"], "done", r)
        self.assertEqual(r["value"], "twothree")
        self.assertEqual(suite.calls, [("add", {"a": "two", "b": "three"})])

    def test_an_argument_json_cannot_encode_is_a_program_error(self):
        suite = FakeSuite()
        r = tool_bridge.run_with_tools("(add #\\a 1)", SPECS, suite, gated=False)
        self.assertEqual(r["status"], "error", r)
        self.assertEqual(suite.calls, [])

    def test_an_exact_fraction_reaches_python_as_a_float(self):
        suite = FakeSuite()
        r = tool_bridge.run_with_tools("(add (/ 1 2) 1)", SPECS, suite)
        self.assertTrue(r["check"]["accepted"], r["check"])
        self.assertEqual(r["status"], "done", r)
        self.assertEqual(suite.calls, [("add", {"a": 0.5, "b": 1})])

    def test_runtime_error_is_reported(self):
        r = tool_bridge.run_with_tools("(car '())", SPECS, FakeSuite(), gated=False)
        self.assertEqual(r["status"], "error", r)

    def test_endless_loop_times_out(self):
        r = tool_bridge.run_with_tools("(let loop () (loop))", SPECS, FakeSuite(),
                                       gated=False, timeout=5)
        self.assertEqual(r["status"], "timeout", r)

    def test_a_malformed_protocol_line_ends_the_run_as_a_crash(self):
        code = ("(let ((p (standard-output-port)))"
                " (put-bytevector p (string->utf8 \"not json\\n\")) (flush-output-port p))"
                " (add 1 2)")
        suite = FakeSuite()
        r = tool_bridge.run_with_tools(code, SPECS, suite, gated=False)
        self.assertEqual(r["status"], "crash", r)
        self.assertEqual(suite.calls, [])

    def test_sandbox_cannot_read_the_vault(self):
        code = "(call-with-input-file \"/home/overlord/brain/CLAUDE.md\" get-line)"
        r = tool_bridge.run_with_tools(code, SPECS, FakeSuite(), gated=False)
        self.assertEqual(r["status"], "error", r)



class TestLimits(unittest.TestCase):
    """The limits are tuning values HC-73's runs depend on; pin them."""

    def test_limit_values(self):
        self.assertEqual(tool_bridge.RUN_TIMEOUT, 30)
        self.assertEqual(tool_bridge.MAX_LINE, 1 << 20)
        self.assertEqual(tool_bridge.REAP_TIMEOUT, 5)


def fake_child(script):
    """Replace the Chez child with a Python one running script."""
    return mock.patch.object(tool_bridge, "_child_cmd",
                             lambda code_path, tools_path: [sys.executable, "-c", script])


class TestDriver(unittest.TestCase):
    """_drive against a scripted child, for protocol faults Chez cannot stage."""

    def run_fake(self, script, **kw):
        with fake_child(script):
            return tool_bridge.run_with_tools("1", SPECS, FakeSuite(), gated=False, **kw)

    def test_a_child_that_exits_without_done_is_a_crash_with_its_stderr_tail(self):
        r = self.run_fake("import sys; sys.stderr.write('x' * 3000 + 'END')")
        self.assertEqual(r["status"], "crash", r)
        self.assertEqual(r["error"], ("x" * 3000 + "END")[-2000:])

    def test_a_bad_protocol_line_is_quoted_up_to_200_bytes(self):
        line = "y" * 300
        r = self.run_fake(f"print({line!r}, flush=True)")
        self.assertEqual(r["status"], "crash", r)
        self.assertEqual(r["error"], f"bad protocol line {(line + chr(10)).encode()[:200]!r}")

    def test_a_line_longer_than_max_line_is_a_crash(self):
        script = 'import json; print(json.dumps({"done": True, "value": "v" * 100, "output": ""}), flush=True)'
        self.assertEqual(self.run_fake(script)["status"], "done")
        with mock.patch.object(tool_bridge, "MAX_LINE", 64):
            r = self.run_fake(script)
        self.assertEqual(r["status"], "crash", r)

    def test_an_oversize_request_from_a_child_awaiting_its_reply_is_a_crash(self):
        script = ('import json, sys; print(json.dumps({"tool": "add", "args": {"a": "v" * 100}}),'
                  ' flush=True); sys.stdin.readline()')
        with mock.patch.object(tool_bridge, "MAX_LINE", 64):
            r = self.run_fake(script)
        self.assertEqual(r, {**r, "status": "crash", "error": "protocol line over 64 bytes"})
        self.assertLess(r["seconds"], tool_bridge.REAP_TIMEOUT)

    def test_misshapen_protocol_messages_are_a_crash(self):
        for msg in ['5', '["done"]', '{"done": true, "output": ""}',
                    '{"done": true, "value": 1}', '{"done": false, "output": ""}',
                    '{"done": false, "error": "e"}', '{"tool": "add", "args": 5}',
                    '{"tool": "add", "args": [["a", 1], ["b", 2]]}']:
            with self.subTest(msg=msg):
                r = self.run_fake(f"print({msg!r}, flush=True)")
                self.assertEqual(r["status"], "crash", r)
                self.assertTrue(r["error"].startswith("bad protocol line"), r)

    def test_a_request_without_args_is_dispatched(self):
        script = ('import json, sys; print(json.dumps({"tool": "nope"}), flush=True);'
                  ' reply = sys.stdin.readline();'
                  ' print(json.dumps({"done": True, "value": reply, "output": ""}), flush=True)')
        r = self.run_fake(script)
        self.assertEqual(r["status"], "done", r)
        self.assertIn("unknown tool", r["value"])

    def test_a_child_that_dies_before_its_reply_is_a_crash(self):
        script = ('import json, sys; sys.stderr.write("bye");'
                  ' print(json.dumps({"tool": "add", "args": {"a": 1, "b": 2}}), flush=True)')

        def slow(name, args):
            time.sleep(0.5)
            return 3

        with fake_child(script):
            r = tool_bridge.run_with_tools("1", SPECS, slow, gated=False)
        self.assertEqual(r["status"], "crash", r)
        self.assertEqual(r["error"], "bye")

    def test_a_big_reply_to_a_child_that_never_reads_times_out(self):
        script = ('import json, time; print(json.dumps({"tool": "add", "args": {}}),'
                  ' flush=True); time.sleep(60)')
        with fake_child(script):
            r = tool_bridge.run_with_tools("1", SPECS, lambda name, args: "x" * 300_000,
                                           gated=False, timeout=1)
        self.assertEqual(r["status"], "timeout", r)
        self.assertLess(r["seconds"], 5)

    def test_a_child_that_closes_stdout_but_keeps_running_is_a_crash(self):
        script = "import os, sys, time; sys.stderr.write('shut\\n'); os.close(1); time.sleep(60)"
        with mock.patch.object(tool_bridge, "REAP_TIMEOUT", 0.5):
            r = self.run_fake(script)
        self.assertEqual(r["status"], "crash", r)
        self.assertEqual(r["error"], "shut\n")
        self.assertLess(r["seconds"], 5)

    def test_seconds_is_the_elapsed_wall_time(self):
        r = self.run_fake("import time; time.sleep(0.2)")
        self.assertGreaterEqual(r["seconds"], 0.2)
        self.assertLess(r["seconds"], tool_bridge.RUN_TIMEOUT)

    def test_reader_threads_are_daemons(self):
        made = []

        def thread(*args, **kw):
            t = threading.Thread(*args, **kw)
            made.append(t)
            return t

        with mock.patch.object(tool_bridge, "threading", SimpleNamespace(Thread=thread)):
            self.run_fake("pass")
        self.assertEqual(len(made), 2)
        self.assertTrue(all(t.daemon for t in made))

    def test_the_reply_writer_thread_is_a_daemon(self):
        made = []

        def thread(*args, **kw):
            t = threading.Thread(*args, **kw)
            made.append(t)
            return t

        script = ('import json, sys; print(json.dumps({"tool": "add", "args": {"a": 1, "b": 2}}),'
                  ' flush=True); sys.stdin.readline();'
                  ' print(json.dumps({"done": True, "value": 1, "output": ""}), flush=True)')
        with mock.patch.object(tool_bridge, "threading", SimpleNamespace(Thread=thread)):
            r = self.run_fake(script)
        self.assertEqual(r["status"], "done", r)
        self.assertEqual(len(made), 3)
        self.assertTrue(all(t.daemon for t in made))

    def test_a_child_that_closed_stdin_before_its_reply_is_a_crash(self):
        script = ('import json, os, time; os.close(0);'
                  ' print(json.dumps({"tool": "add", "args": {"a": 1, "b": 2}}), flush=True);'
                  ' time.sleep(60)')
        with mock.patch.object(tool_bridge, "REAP_TIMEOUT", 0.5), fake_child(script):
            r = tool_bridge.run_with_tools("1", SPECS, lambda name, args: 3,
                                           gated=False, timeout=3)
        self.assertEqual(r["status"], "crash", r)
        self.assertLess(r["seconds"], 3)


if __name__ == "__main__":
    unittest.main()
