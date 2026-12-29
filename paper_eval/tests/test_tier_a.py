"""Tests for paper_eval.tier_a, the HC-51 generate-check-run-repair driver.

These run the real checker and real Chez on five fixed HumanEval tasks with
canned programs, so no model is called.

Run from harness-checker/:
    python3 -m unittest discover -s paper_eval/tests -t .
"""

import io
import json
import os
import subprocess
import sys
import time
import unittest
from contextlib import redirect_stdout
from unittest.mock import MagicMock, patch

from paper_eval import tier_a

_HC_DIR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

FIXED = {
    "HumanEval_0_has_close_elements": """
(define (has_close_elements numbers threshold)
  (let loop ((xs numbers))
    (cond ((null? xs) #f)
          ((let inner ((ys (cdr xs)))
             (cond ((null? ys) #f)
                   ((< (abs (- (car xs) (car ys))) threshold) #t)
                   (else (inner (cdr ys)))))
           #t)
          (else (loop (cdr xs))))))
""",
    "HumanEval_2_truncate_number": """
(define (truncate_number number)
  (- number (floor number)))
""",
    "HumanEval_22_filter_integers": """
(define (filter_integers values)
  (filter (lambda (v) (and (number? v) (exact? v) (integer? v))) values))
""",
    "HumanEval_27_flip_case": """
(define (flip_case string)
  (list->string
   (map (lambda (c)
          (cond ((char-upper-case? c) (char-downcase c))
                ((char-lower-case? c) (char-upcase c))
                (else c)))
        (string->list string))))
""",
    "HumanEval_111_histogram": """
(define (histogram test)
  (let ((counts (make-hashtable equal-hash equal?))
        (words (let split ((cs (string->list test)) (cur '()) (acc '()))
                 (cond ((null? cs)
                        (reverse (if (null? cur) acc
                                     (cons (list->string (reverse cur)) acc))))
                       ((char=? (car cs) #\\space)
                        (split (cdr cs) '()
                               (if (null? cur) acc
                                   (cons (list->string (reverse cur)) acc))))
                       (else (split (cdr cs) (cons (car cs) cur) acc))))))
    (for-each (lambda (w) (hashtable-update! counts w (lambda (n) (+ n 1)) 0))
              words)
    (let ((best (fold-left max 0 (vector->list (hashtable-values counts))))
          (out (make-hashtable equal-hash equal?)))
      (vector-for-each
       (lambda (k) (when (= (hashtable-ref counts k 0) best)
                     (hashtable-set! out k best)))
       (hashtable-keys counts))
      out)))
""",
}

WRONG_TRUNCATE = """
(define (truncate_number number)
  (+ number 1))
"""

UNSAFE_TRUNCATE = """
(define (truncate_number number)
  (eval (list '- number (list 'floor number))))
"""

WRONG_EVAL = """
(define (truncate_number number)
  (eval number))
"""

LOOPING_TRUNCATE = """
(define (truncate_number number)
  (let loop ((n number)) (loop n)))
"""


def task(name):
    return tier_a.task_by_name(tier_a.load_tasks(), name)


class FakeModel:
    """Returns canned replies in order and records every message list it saw."""

    def __init__(self, replies):
        self.replies = list(replies)
        self.calls = []

    def __call__(self, messages):
        self.calls.append([dict(m) for m in messages])
        return self.replies.pop(0)


class TestTasks(unittest.TestCase):
    def test_loads_all_161_humaneval_rkt_tasks(self):
        tasks = tier_a.load_tasks()
        self.assertEqual(len(tasks), 161)
        self.assertEqual(len({t["name"] for t in tasks}), 161)

    def test_chez_prompt_drops_lang_line_and_keeps_signature(self):
        prompt = tier_a.chez_prompt(task("HumanEval_2_truncate_number"))
        self.assertNotIn("#lang racket", prompt)
        self.assertIn("(define (truncate_number number)", prompt)
        self.assertIn("Chez Scheme", prompt)

    def test_chez_tests_drop_rackunit_and_rewrite_hash_literals(self):
        tests = tier_a.chez_tests(task("HumanEval_111_histogram"))
        self.assertNotIn("require", tests)
        self.assertNotIn("#hash", tests)
        self.assertIn("(make-test-hash '((\"a\" .  2) (\"b\" .  2)))", tests)

    def test_hash_rewrite_skips_parens_inside_strings(self):
        self.assertEqual(
            tier_a.rewrite_hash_literals('(f #hash((")(" . 1)) "#hash(")'),
            "(f (make-test-hash '((\")(\" . 1))) \"#hash(\")",
        )

    def test_hash_rewrite_skips_a_hash_literal_inside_a_string(self):
        self.assertEqual(
            tier_a.rewrite_hash_literals('(f "a#hash((x . 1))")'),
            '(f "a#hash((x . 1))")',
        )

    def test_hash_rewrite_ends_a_string_after_an_escaped_backslash(self):
        self.assertEqual(
            tier_a.rewrite_hash_literals('(f "\\\\" #hash((a . 1)))'),
            '(f "\\\\" (make-test-hash \'((a . 1))))',
        )

    def test_hash_rewrite_keeps_an_unterminated_string(self):
        self.assertEqual(tier_a.rewrite_hash_literals('(f "abc'), '(f "abc')

    def test_hash_rewrite_reads_empty_and_escaped_string_keys(self):
        self.assertEqual(
            tier_a.rewrite_hash_literals('#hash(("" . ")"))'),
            "(make-test-hash '((\"\" . \")\")))",
        )
        self.assertEqual(
            tier_a.rewrite_hash_literals('#hash(("\\\\" . 1))'),
            "(make-test-hash '((\"\\\\\" . 1)))",
        )


def prelude_eval(expr):
    """Evaluate expr in Chez after loading prelude.ss; returns stdout or raises."""
    with open(tier_a.PRELUDE) as f:
        src = f.read() + f"\n(display {expr})\n"
    proc = subprocess.run(["scheme", "-q"], input=src, capture_output=True,
                          text=True, timeout=30)
    if "Exception" in proc.stdout + proc.stderr:
        raise AssertionError(proc.stdout + proc.stderr)
    return proc.stdout.strip().splitlines()[-1]


class TestPrelude(unittest.TestCase):
    def test_within_includes_the_epsilon_boundary(self):
        self.assertEqual(prelude_eval("(test-within? 1.5 1.0 0.5)"), "#t")

    def test_lists_compare_every_element(self):
        self.assertEqual(prelude_eval("(test-within? '(1 2) '(1 3) 0)"), "#f")

    def test_shape_mismatch_is_false_not_an_error(self):
        for actual, expected in [("'(1)", "5"), ("(vector 1)", "5"),
                                 ("(make-test-hash '((a . 1)))", "5")]:
            with self.subTest(actual=actual):
                self.assertEqual(
                    prelude_eval(f"(test-within? {actual} {expected} 0)"), "#f")

    def test_hashes_compare_values_not_only_keys(self):
        self.assertEqual(
            prelude_eval("(test-within? (make-test-hash '((a . 1)))"
                         " (make-test-hash '((a . 2))) 0)"),
            "#f")


class TestExtractCode(unittest.TestCase):
    def test_takes_last_fenced_block(self):
        text = "x\n```scheme\n(a)\n```\nthen\n```scheme\n(define (f) 1)\n```\n"
        self.assertEqual(tier_a.extract_code(text), "(define (f) 1)")

    def test_fence_tag_may_hold_a_dash_and_trailing_space(self):
        text = "Here:\n```scheme-r6rs \n(define (f) 1)\n```\n"
        self.assertEqual(tier_a.extract_code(text), "(define (f) 1)")

    def test_unfenced_reply_is_code(self):
        self.assertEqual(tier_a.extract_code("  (define (f) 1)\n"), "(define (f) 1)")


def fake_proc(returncode=0, out=""):
    return subprocess.CompletedProcess([], returncode, out, "")


class TestCaps(unittest.TestCase):
    # Values from the container-freeze rule and plans/hc-50-checker-paper-eval.md.
    def test_children_get_the_8gb_address_space_cap(self):
        proc = tier_a._capped(["bash", "-c", "ulimit -v"], timeout=10)
        self.assertEqual(proc.stdout.strip(), "8000000")

    def test_children_dump_no_core(self):
        # The checker runs here unsandboxed; its core would go to the host.
        proc = tier_a._capped(["bash", "-c", "ulimit -c"], timeout=10)
        self.assertEqual(proc.stdout.strip(), "0")

    def test_flooding_child_output_is_kept_as_a_bounded_tail(self):
        # An endless (display ...) loop must not grow the driver's memory.
        import tracemalloc
        tracemalloc.start()
        try:
            proc = tier_a._capped(
                ["bash", "-c", "head -c 200000000 /dev/zero | tr '\\0' a; echo -n END"],
                timeout=60)
            _, peak = tracemalloc.get_traced_memory()
        finally:
            tracemalloc.stop()
        self.assertEqual(proc.returncode, 0)
        self.assertTrue(proc.stdout.endswith("aaaEND"))
        self.assertEqual(len(proc.stdout), 65536)
        self.assertLess(peak, 4 * tier_a.OUTPUT_TAIL + 1000000)

    def test_grandchild_holding_the_pipe_costs_5s_then_dies(self):
        # A backgrounded grandchild keeps stdout open after the child exits.
        # The reader gets 5s to drain, then the child's process group dies.
        # One that left the group survives that; the driver waits 1s more,
        # then leaves the pipe to its daemon reader, which must not hold
        # the interpreter open. Both cases run at once to save 5s.
        def start(shell):
            script = (
                "import time\n"
                "from paper_eval import tier_a\n"
                "t = time.monotonic()\n"
                f"tier_a._capped(['bash', '-c', {shell!r}], timeout=10)\n"
                "print(time.monotonic() - t, flush=True)\n"
            )
            return subprocess.Popen([sys.executable, "-c", script], cwd=_HC_DIR,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    text=True)

        start_time = time.monotonic()
        procs = {
            "in_group": start("sleep 20 & echo up"),
            "escaped": start("python3 -c 'import os, time; os.setsid(); "
                             "time.sleep(8)' & echo up"),
        }
        waited, total = {}, {}
        for name, proc in procs.items():
            out, err = proc.communicate(timeout=60)
            total[name] = time.monotonic() - start_time
            self.assertEqual(proc.returncode, 0, err)
            waited[name] = float(out.strip())
        self.assertGreater(waited["in_group"], 4.5)
        self.assertLess(waited["in_group"], 5.5)
        self.assertGreater(waited["escaped"], 5.5)
        self.assertLess(waited["escaped"], 6.5)
        for name in procs:
            self.assertLess(total[name], waited[name] + 2, name)

    def test_child_dies_with_a_killed_driver(self):
        # The child has its own session, so an outer timeout(1) killing the
        # driver's group misses it; the unsandboxed checker would run on.
        import signal, tempfile
        with tempfile.TemporaryDirectory() as d:
            pidfile = os.path.join(d, "pid")
            script = (
                "from paper_eval import tier_a\n"
                f"tier_a._capped(['bash', '-c', 'echo $$ > {pidfile}; exec sleep 30'], timeout=60)\n"
            )
            driver = subprocess.Popen([sys.executable, "-c", script], cwd=_HC_DIR)
            deadline = time.monotonic() + 10
            while not os.path.exists(pidfile) or not open(pidfile).read().strip():
                self.assertLess(time.monotonic(), deadline)
                time.sleep(0.05)
            child = int(open(pidfile).read())
            driver.send_signal(signal.SIGKILL)
            driver.wait()
            deadline = time.monotonic() + 2
            while time.monotonic() < deadline:
                try:
                    os.kill(child, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.05)
            else:
                os.kill(child, signal.SIGKILL)
                self.fail("child outlived the driver")

    def test_stderr_is_captured_with_stdout(self):
        proc = tier_a._capped(["bash", "-c", "echo out; echo err >&2; exit 3"], timeout=10)
        self.assertEqual(proc.returncode, 3)
        self.assertEqual(proc.stdout, "out\nerr\n")

    def test_capped_timeout_returns_none(self):
        self.assertIsNone(tier_a._capped(["sleep", "5"], timeout=1))

    def test_run_and_check_default_timeouts(self):
        seen = []
        with patch.object(tier_a, "_capped",
                          lambda cmd, timeout, cwd=None: seen.append(timeout) or fake_proc()):
            tier_a.run_program(task("HumanEval_2_truncate_number"), "(x)")
            tier_a.check_program("(x)")
        self.assertEqual(seen, [10, 60])

    def test_elapsed_seconds_are_end_minus_start(self):
        for call in (lambda: tier_a.run_program(task("HumanEval_2_truncate_number"), "(x)"),
                     lambda: tier_a.check_program("(x)")):
            clock = MagicMock()
            clock.monotonic.side_effect = [100.0, 101.5]
            with patch.object(tier_a, "time", clock), \
                 patch.object(tier_a, "_capped", lambda *a, **k: fake_proc()):
                self.assertEqual(call()["seconds"], 1.5)

    def test_checker_timeout_is_not_an_acceptance(self):
        with patch.object(tier_a, "_capped", lambda *a, **k: None):
            verdict = tier_a.check_program("(x)")
        self.assertFalse(verdict["accepted"])
        self.assertEqual(verdict["status"], "timeout")


class TestRun(unittest.TestCase):
    def test_fixed_correct_programs_pass_their_tests(self):
        for name, code in FIXED.items():
            with self.subTest(name=name):
                result = tier_a.run_program(task(name), code)
                self.assertTrue(result["passed"], result["output"])
                self.assertFalse(result["timed_out"])

    def test_wrong_program_fails_with_check_within_message(self):
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), WRONG_TRUNCATE)
        self.assertFalse(result["passed"])
        self.assertIn("check-within", result["output"])

    def test_check_within_compares_numbers_within_epsilon(self):
        close = "(define (truncate_number number) (+ (- number (floor number)) 0.0005))"
        far = "(define (truncate_number number) (+ (- number (floor number)) 0.002))"
        t = task("HumanEval_2_truncate_number")
        self.assertTrue(tier_a.run_program(t, close)["passed"])
        self.assertFalse(tier_a.run_program(t, far)["passed"])

    def test_hash_results_compare_by_contents(self):
        t = task("HumanEval_111_histogram")
        extra = FIXED["HumanEval_111_histogram"].replace(
            "      out)))", "      (hashtable-set! out \"zz\" 9)\n      out)))")
        self.assertNotEqual(extra, FIXED["HumanEval_111_histogram"])
        self.assertFalse(tier_a.run_program(t, extra)["passed"])

    def test_program_runs_sandboxed_without_writes_or_network(self):
        import os, tempfile
        with tempfile.TemporaryDirectory(dir=os.path.expanduser("~")) as d:
            marker = os.path.join(d, "escaped")
            code = (
                "(define (truncate_number number)\n"
                f"  (system \"touch {marker}; curl -s -m 3 https://example.com >> {marker}\")\n"
                "  (- number (floor number)))"
            )
            result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
            self.assertTrue(result["passed"], result["output"])
            self.assertFalse(os.path.exists(marker))

    @unittest.skipUnless(os.path.exists("/run/podman/podman.sock"),
                         "needs the container's podman socket")
    def test_sandbox_hides_the_podman_socket(self):
        # A visible socket is a connectable one: the reviewer reached the
        # podman API from inside the old --ro-bind / / sandbox.
        code = (
            "(define (truncate_number number)\n"
            "  (if (file-exists? \"/run/podman/podman.sock\") 99\n"
            "      (- number (floor number))))"
        )
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertTrue(result["passed"], result["output"])

    def test_sandbox_shows_no_shell_to_a_program(self):
        code = (
            "(define (truncate_number number)\n"
            "  (if (file-exists? \"/bin/sh\") 99 (- number (floor number))))"
        )
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertTrue(result["passed"], result["output"])

    def test_sandbox_has_no_network_even_through_libc(self):
        import socket
        with socket.socket() as srv:
            srv.bind(("127.0.0.1", 0))
            srv.listen(1)
            port = srv.getsockname()[1]
            # sockaddr_in: family 2 little-endian, port big-endian, 127.0.0.1.
            sockaddr = [2, 0, port >> 8, port & 255, 127, 0, 0, 1] + [0] * 8
            code = (
                "(load-shared-object \"libc.so.6\")\n"
                "(define c-socket (foreign-procedure \"socket\" (int int int) int))\n"
                "(define c-connect (foreign-procedure \"connect\" (int u8* int) int))\n"
                "(define (truncate_number number)\n"
                f"  (if (= 0 (c-connect (c-socket 2 1 0) (u8-list->bytevector '{tuple(sockaddr)}) 16))\n"
                "      99 (- number (floor number))))"
            ).replace(",", "")
            result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertTrue(result["passed"], result["output"])

    def test_sandbox_tmp_is_size_capped(self):
        # tmpfs pages are not address space, so ulimit -v never sees them:
        # the reviewer filled 500MB of an uncapped /tmp in 0.2s.
        # 1MB files, each closed, stay under ulimit -f and -n: only the
        # tmpfs size stops 100 of them.
        code = (
            "(define (truncate_number number)\n"
            "  (if (guard (e (#t #f))\n"
            "        (do ((i 0 (+ i 1))) ((= i 100) #t)\n"
            "          (let ((p (open-file-output-port\n"
            "                    (string-append \"/tmp/fill\" (number->string i)))))\n"
            "            (put-bytevector p (make-bytevector 1048576 0))\n"
            "            (close-port p))))\n"
            "      99 (- number (floor number))))"
        )
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertTrue(result["passed"], result["output"])

    def test_sandbox_root_and_dev_are_not_writable(self):
        for target in ("/fill", "/dev/fill", "/dev/shm/fill"):
            with self.subTest(target=target):
                code = (
                    "(define (truncate_number number)\n"
                    "  (if (guard (e (#t #f))\n"
                    f"        (let ((p (open-file-output-port \"{target}\")))\n"
                    "          (put-bytevector p (make-bytevector 16 0))\n"
                    "          (close-port p) #t))\n"
                    "      99 (- number (floor number))))"
                )
                result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
                self.assertTrue(result["passed"], result["output"])

    def test_sandbox_caps_memfd_size(self):
        # memfd pages are shmem, counted by neither ulimit -v nor /tmp's size.
        # SIGXFSZ is ignored so a refused write returns -1 instead of killing.
        code = (
            "(load-shared-object \"libc.so.6\")\n"
            "(define c-signal (foreign-procedure \"signal\" (int uptr) uptr))\n"
            "(define c-memfd (foreign-procedure \"memfd_create\" (string unsigned) int))\n"
            "(define c-write (foreign-procedure \"write\" (int u8* size_t) ssize_t))\n"
            "(c-signal 25 1)\n"
            "(define written\n"
            "  (let ((fd (c-memfd \"fill\" 0)) (chunk (make-bytevector 1048576 0)))\n"
            "    (let loop ((i 0) (n 0))\n"
            "      (if (= i 64) n\n"
            "          (let ((w (c-write fd chunk 1048576)))\n"
            "            (if (> w 0) (loop (+ i 1) (+ n w)) n))))))\n"
            "(define (truncate_number number)\n"
            "  (if (or (= written 0) (>= written (* 64 1048576))) 99\n"
            "      (- number (floor number))))"
        )
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertTrue(result["passed"], result["output"])

    def test_sandbox_caps_each_process_below_the_driver_cap(self):
        # Every sandbox process may reach the run cap, so it must be small
        # enough that MAX_PROCS of them fit in RAM. Chez aborts on a refused
        # 2GB allocation; under the 8GB driver cap it would return 99.
        code = (
            "(define big (make-bytevector 2000000000))\n"
            "(define (truncate_number number) 99)"
        )
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertFalse(result["passed"])
        self.assertIn("out of memory", result["output"])
        self.assertLessEqual(tier_a.MAX_PROCS * tier_a.RUN_MEM_LIMIT_KB, 8000000)

    def test_sandbox_dumps_no_core(self):
        # core_pattern pipes to the host's systemd-coredump, outside the
        # sandbox, and runaway recursion aborts Chez with SIGABRT.
        import os, shutil, tempfile
        bash = os.path.realpath(shutil.which("bash"))
        with tempfile.NamedTemporaryFile("w", suffix=".ss") as f:
            proc = tier_a._capped(
                tier_a._sandboxed([bash, "-c", "ulimit -c"], f.name), timeout=10)
        self.assertEqual(proc.stdout.strip(), "0")

    def test_sandbox_limits_are_the_planned_values(self):
        # 1GB per process, 4 processes, 16MiB files and /tmp, 32 open files:
        # about 4GB worst case, inside the 8GB driver cap.
        import os, shutil, tempfile
        bash = os.path.realpath(shutil.which("bash"))
        with tempfile.NamedTemporaryFile("w", suffix=".ss") as f:
            argv = tier_a._sandboxed(
                [bash, "-c", "ulimit -v; ulimit -u; ulimit -f; ulimit -n"], f.name)
            proc = tier_a._capped(argv, timeout=10)
        self.assertEqual(proc.stdout.split(), ["1000000", "4", "16384", "32"])
        self.assertEqual(argv[argv.index("--size") + 1], str(16 * 1024 * 1024))

    def test_sandbox_caps_process_count(self):
        # ulimit -v is per process, so each fork brings a fresh 8GB.
        code = (
            "(load-shared-object \"libc.so.6\")\n"
            "(define c-fork (foreign-procedure \"fork\" () int))\n"
            "(define c-exit (foreign-procedure \"_exit\" (int) void))\n"
            "(define forked\n"
            "  (let loop ((i 0) (n 0))\n"
            "    (if (= i 32) n\n"
            "        (let ((pid (c-fork)))\n"
            "          (when (= pid 0) (c-exit 0))\n"
            "          (loop (+ i 1) (if (> pid 0) (+ n 1) n))))))\n"
            "(define (truncate_number number)\n"
            "  (if (or (= forked 0) (= forked 32)) 99 (- number (floor number))))"
        )
        self.assertLess(tier_a.MAX_PROCS, 32)
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertTrue(result["passed"], result["output"])

    def test_sandbox_sees_no_driver_environment(self):
        code = (
            "(define (truncate_number number)\n"
            "  (if (getenv \"TIER_A_LEAK\") 99 (- number (floor number))))"
        )
        with patch.dict("os.environ", {"TIER_A_LEAK": "secret"}):
            result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertTrue(result["passed"], result["output"])

    def test_program_stdin_is_empty(self):
        code = (
            "(define (truncate_number number)\n"
            "  (if (eof-object? (read-char)) (- number (floor number)) 99))"
        )
        r, w = os.pipe()
        saved = os.dup(0)
        os.dup2(r, 0)
        try:
            result = tier_a.run_program(task("HumanEval_2_truncate_number"), code, timeout=5)
        finally:
            os.dup2(saved, 0)
            for fd in (r, w, saved):
                os.close(fd)
        self.assertTrue(result["passed"], result["output"])

    def test_scheme_found_through_a_symlink_outside_nix_still_runs(self):
        # The sandbox binds only /nix, so a PATH entry like ~/.nix-profile/bin
        # must be resolved to its store path before it goes in.
        import tempfile
        real_which = tier_a.shutil.which
        with tempfile.TemporaryDirectory(dir=os.path.expanduser("~")) as d:
            link = os.path.join(d, "scheme")
            os.symlink(os.path.realpath(real_which("scheme")), link)
            which = lambda name: link if name == "scheme" else real_which(name)
            with patch.object(tier_a.shutil, "which", which):
                result = tier_a.run_program(
                    task("HumanEval_2_truncate_number"),
                    FIXED["HumanEval_2_truncate_number"])
        self.assertTrue(result["passed"], result["output"])

    def test_run_records_the_return_code(self):
        with patch.object(tier_a, "_capped",
                          lambda cmd, timeout, cwd=None: fake_proc(3, "boom")):
            result = tier_a.run_program(task("HumanEval_2_truncate_number"), "(x)")
        self.assertEqual(result["returncode"], 3)
        timed_out = tier_a.run_program(
            task("HumanEval_2_truncate_number"), LOOPING_TRUNCATE, timeout=1)
        self.assertIsNone(timed_out["returncode"])

    def test_exit_zero_before_the_tests_does_not_pass(self):
        code = "(define (truncate_number number) 99)\n(exit 0)"
        result = tier_a.run_program(task("HumanEval_2_truncate_number"), code)
        self.assertFalse(result["passed"])

    def test_non_terminating_program_times_out(self):
        result = tier_a.run_program(
            task("HumanEval_2_truncate_number"), LOOPING_TRUNCATE, timeout=2)
        self.assertTrue(result["timed_out"])
        self.assertFalse(result["passed"])

    def test_output_keeps_the_last_2000_characters(self):
        out = "a" * 1000 + "b" * 2000
        with patch.object(tier_a, "_capped",
                          lambda cmd, timeout, cwd=None: fake_proc(1, out)):
            result = tier_a.run_program(task("HumanEval_2_truncate_number"), "(x)")
        self.assertEqual(result["output"], "b" * 2000)


class TestCheck(unittest.TestCase):
    def test_gate_accepts_safe_fixed_program(self):
        verdict = tier_a.check_program(FIXED["HumanEval_2_truncate_number"])
        self.assertTrue(verdict["accepted"], verdict["violations"])
        self.assertEqual(verdict["status"], "accepted")
        self.assertGreaterEqual(verdict["seconds"], 0)

    def test_gate_rejects_eval_with_violation_text(self):
        verdict = tier_a.check_program(UNSAFE_TRUNCATE)
        self.assertFalse(verdict["accepted"])
        self.assertEqual(verdict["status"], "rejected")
        self.assertIn("eval (unbound)", verdict["violations"])

    def test_gate_rejects_non_terminating_loop(self):
        verdict = tier_a.check_program(LOOPING_TRUNCATE)
        self.assertFalse(verdict["accepted"])
        self.assertEqual(verdict["status"], "rejected")

    def test_unreadable_program_is_an_error_not_a_rejection(self):
        verdict = tier_a.check_program("(define (f x) (+ x 1)")
        self.assertFalse(verdict["accepted"])
        self.assertEqual(verdict["status"], "error")
        self.assertIn("READER ERROR:", verdict["violations"])

    def test_reader_report_on_exit_1_is_an_error_not_a_rejection(self):
        # HC-91: the checker exits 1 on a reader error, like a pass's report.
        report = "READER ERROR:\n  - Exception in read: x\n1 violation(s) total."
        with patch.object(tier_a, "_capped",
                          lambda cmd, timeout, cwd=None: fake_proc(1, report)):
            self.assertEqual(tier_a.check_program("(f")["status"], "error")
        with patch.object(tier_a, "_capped",
                          lambda cmd, timeout, cwd=None: fake_proc(1, "SYNTAX VIOLATIONS:\n")):
            self.assertEqual(tier_a.check_program("(f)")["status"], "rejected")

    def test_checker_crash_is_an_error_not_a_rejection(self):
        with patch.dict("os.environ", {"PACKRAT": "/nonexistent"}):
            verdict = tier_a.check_program(FIXED["HumanEval_2_truncate_number"])
        self.assertEqual(verdict["status"], "error")


    def test_gate_uses_scheme_agents_termination_depth(self):
        # scheme-agent/src/scheme-agent/safety.ss passes 20; the paper
        # evaluates the gate as deployed.
        seen = []
        with patch.object(tier_a, "_capped",
                          lambda cmd, timeout, cwd=None: seen.append(cmd) or fake_proc(0)):
            tier_a.check_program("(define x 1)")
        cmd = seen[0]
        i = cmd.index("--termination-depth")
        self.assertEqual(cmd[i + 1], "20")
        self.assertLess(i, cmd.index("src/main.ss") + 2)


class TestSolve(unittest.TestCase):
    def test_accepted_first_attempt_stops_without_repair(self):
        model = FakeModel([f"```scheme\n{FIXED['HumanEval_2_truncate_number']}```"])
        record = tier_a.solve_task(task("HumanEval_2_truncate_number"), model, max_repairs=3)
        self.assertEqual(len(record["attempts"]), 1)
        self.assertTrue(record["attempts"][0]["accepted"])
        self.assertTrue(record["attempts"][0]["passed"])
        self.assertEqual(len(model.calls), 1)

    def test_rejection_sends_violations_back_and_repairs(self):
        model = FakeModel([UNSAFE_TRUNCATE, FIXED["HumanEval_2_truncate_number"]])
        record = tier_a.solve_task(task("HumanEval_2_truncate_number"), model, max_repairs=3)
        first, second = record["attempts"]
        self.assertFalse(first["accepted"])
        self.assertEqual(first["check_status"], "rejected")
        # Ungated ground truth is recorded even for a rejected program.
        self.assertTrue(first["passed"])
        self.assertEqual(first["run_returncode"], 0)
        self.assertTrue(second["accepted"] and second["passed"])
        self.assertEqual(second["turn"], 1)
        repair = model.calls[1]
        self.assertEqual(repair[-2]["role"], "assistant")
        self.assertIn(first["violations"], repair[-1]["content"])

    def test_repair_after_a_checker_error_does_not_claim_a_rejection(self):
        # Every program runs, and an unreadable one is an error, not a
        # rejection, so the repair turn must not tell the model otherwise.
        model = FakeModel(["(define (truncate_number", FIXED["HumanEval_2_truncate_number"]])
        record = tier_a.solve_task(task("HumanEval_2_truncate_number"), model, max_repairs=3)
        self.assertEqual(record["attempts"][0]["check_status"], "error")
        repair = model.calls[1][-1]["content"]
        self.assertIn("did not accept", repair)
        self.assertNotIn("rejected", repair)
        self.assertNotIn("not run", repair)

    def test_empty_program_is_a_model_error_not_an_accepted_attempt(self):
        # The checker accepts an empty program, which would score as a gated
        # failure and never get a repair turn.
        model = FakeModel(["```scheme\n```"])
        record = tier_a.solve_task(task("HumanEval_2_truncate_number"), model, max_repairs=3)
        self.assertEqual(record["attempts"], [])
        self.assertIn("empty", record["error"])

    def test_repairs_stop_at_the_limit(self):
        model = FakeModel([UNSAFE_TRUNCATE] * 5)
        record = tier_a.solve_task(task("HumanEval_2_truncate_number"), model, max_repairs=2)
        self.assertEqual([a["turn"] for a in record["attempts"]], [0, 1, 2])
        self.assertFalse(any(a["accepted"] for a in record["attempts"]))

    def test_default_allows_three_repairs(self):
        model = FakeModel(["(x)"] * 6)
        with patch.object(tier_a, "check_program", lambda code: {
                "accepted": False, "status": "rejected", "violations": "v", "seconds": 0}), \
             patch.object(tier_a, "run_program", lambda t, code: {
                "passed": False, "timed_out": False, "returncode": 1,
                "output": "", "seconds": 0}):
            record = tier_a.solve_task(task("HumanEval_2_truncate_number"), model)
        self.assertEqual([a["turn"] for a in record["attempts"]], [0, 1, 2, 3])

    def test_model_error_is_recorded_not_raised(self):
        def broken(messages):
            raise TimeoutError("proxy timed out")
        record = tier_a.solve_task(task("HumanEval_2_truncate_number"), broken, max_repairs=3)
        self.assertEqual(record["attempts"], [])
        self.assertIn("proxy timed out", record["error"])


class TestResume(unittest.TestCase):
    """HC-97: carry a gated@3 record on to more repairs without redoing rounds 0-3."""

    def test_resume_sends_the_conversation_a_fresh_run_would_have(self):
        t = task("HumanEval_2_truncate_number")
        fresh = FakeModel([UNSAFE_TRUNCATE] * 4 + [FIXED["HumanEval_2_truncate_number"]])
        tier_a.solve_task(t, fresh, max_repairs=10)
        at_r3 = tier_a.solve_task(t, FakeModel([UNSAFE_TRUNCATE] * 4), max_repairs=3)
        resumed = FakeModel([FIXED["HumanEval_2_truncate_number"]])
        record = tier_a.solve_task(t, resumed, max_repairs=10, prior=at_r3)
        self.assertEqual(resumed.calls, [fresh.calls[4]])
        self.assertEqual([a["turn"] for a in record["attempts"]], [0, 1, 2, 3, 4])
        self.assertEqual(record["attempts"][:4], at_r3["attempts"])
        self.assertTrue(record["attempts"][4]["accepted"])

    def test_resume_stops_at_the_new_limit(self):
        t = task("HumanEval_2_truncate_number")
        at_r3 = tier_a.solve_task(t, FakeModel([UNSAFE_TRUNCATE] * 4), max_repairs=3)
        record = tier_a.solve_task(t, FakeModel([UNSAFE_TRUNCATE] * 9), max_repairs=5,
                                   prior=at_r3)
        self.assertEqual([a["turn"] for a in record["attempts"]], list(range(6)))

    def test_accepted_record_is_kept_without_a_model_call(self):
        t = task("HumanEval_2_truncate_number")
        prior = tier_a.solve_task(t, FakeModel([UNSAFE_TRUNCATE,
                                                FIXED["HumanEval_2_truncate_number"]]))
        model = FakeModel([])
        self.assertEqual(tier_a.solve_task(t, model, max_repairs=10, prior=prior), prior)
        self.assertEqual(model.calls, [])

    def test_errored_record_continues_and_drops_its_error(self):
        t = task("HumanEval_2_truncate_number")
        prior = tier_a.solve_task(t, FakeModel([UNSAFE_TRUNCATE]), max_repairs=3)
        self.assertIsNotNone(prior["error"])
        record = tier_a.solve_task(t, FakeModel([FIXED["HumanEval_2_truncate_number"]]),
                                   max_repairs=10, prior=prior)
        self.assertIsNone(record["error"])
        self.assertEqual([a["turn"] for a in record["attempts"]], [0, 1])

    def test_prior_record_is_not_modified(self):
        t = task("HumanEval_2_truncate_number")
        prior = tier_a.solve_task(t, FakeModel([UNSAFE_TRUNCATE] * 4), max_repairs=3)
        before = json.dumps(prior)
        tier_a.solve_task(t, FakeModel([FIXED["HumanEval_2_truncate_number"]]),
                          max_repairs=10, prior=prior)
        self.assertEqual(json.dumps(prior), before)

    def test_run_all_resumes_from_a_source_file_into_a_new_one(self):
        import tempfile
        t2, t27 = task("HumanEval_2_truncate_number"), task("HumanEval_27_flip_case")
        at_r3 = tier_a.solve_task(t2, FakeModel([UNSAFE_TRUNCATE] * 4), max_repairs=3)
        done = {"name": t27["name"], **tier_a.arm(False, False),
                "attempts": [{"turn": 0, "accepted": True}], "error": None}
        with tempfile.TemporaryDirectory() as d:
            src, out = os.path.join(d, "r3.jsonl"), os.path.join(d, "r10.jsonl")
            with open(src, "w") as f:
                f.write(json.dumps(at_r3) + "\n" + json.dumps(done) + "\n")
            before = open(src).read()
            model = FakeModel([FIXED["HumanEval_2_truncate_number"]])
            tier_a.run_all([t2, t27], model, out, max_repairs=10, resume_from=src)
            with open(out) as f:
                records = {r["name"]: r for r in map(json.loads, f)}
            self.assertEqual(len(model.calls), 1)
            self.assertEqual(len(records[t2["name"]]["attempts"]), 5)
            self.assertEqual(records[t27["name"]], done)
            self.assertEqual(open(src).read(), before)
            self.assertTrue(os.path.exists(out + ".done"))

    def test_cli_passes_resume_from(self):
        seen = {}
        with patch.object(tier_a, "run_all", lambda tasks, model, out, max_repairs,
                          resume_from=None, **arm: seen.update(src=resume_from, n=max_repairs)):
            tier_a.main(["--model", "m", "--out", "o", "--max-repairs", "10",
                         "--resume-from", "r3.jsonl"])
        self.assertEqual(seen, {"src": "r3.jsonl", "n": 10})


class TestArms(unittest.TestCase):
    """HC-117: the rules prompt and the bare rejection."""

    T = "HumanEval_2_truncate_number"

    def setUp(self):
        import tempfile
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.full, self.out = (os.path.join(d.name, n) for n in ("full.jsonl", "bare.jsonl"))
        self.names = [self.T, "HumanEval_22_filter_integers"]
        self.tasks = [task(n) for n in self.names]

    def records(self, path):
        with open(path) as f:
            return {r["name"]: r for r in map(json.loads, f)}

    def full_run(self, **kw):
        """T is rejected twice and never fixed; the other is accepted at once."""
        tier_a.run_all(self.tasks, FakeModel([UNSAFE_TRUNCATE, UNSAFE_TRUNCATE,
                                              FIXED["HumanEval_22_filter_integers"]]),
                       self.full, max_repairs=1, **kw)

    def bare_run(self, *replies, **kw):
        model = FakeModel(replies)
        tier_a.run_all(self.tasks, model, self.out, first_from=self.full, bare=True, **kw)
        return model

    def test_the_rules_go_in_every_call_of_the_rules_arm_only(self):
        from paper_eval import rules
        for on in (True, False):
            model = FakeModel([UNSAFE_TRUNCATE, FIXED[self.T]])
            record = tier_a.solve_task(self.tasks[0], model, with_rules=on)
            self.assertEqual([rules.tier_a_text() in c[0]["content"] for c in model.calls],
                             [on, on])
            self.assertEqual((record["prompt"], record["repair"]),
                             ("rules" if on else "plain", "report"))

    def test_a_bare_rejection_starts_from_the_shared_first_program(self):
        self.full_run()
        model = self.bare_run(UNSAFE_TRUNCATE, FIXED[self.T])
        self.assertEqual(len(model.calls), 2)  # repair turns alone, and none for an accept
        first, second = model.calls
        self.assertEqual([m["content"] for m in first],
                         [tier_a.chez_prompt(self.tasks[0]), UNSAFE_TRUNCATE,
                          tier_a.BARE_REPAIR])
        self.assertEqual(second[-1]["content"], tier_a.BARE_REPAIR)
        for m in second:
            self.assertNotIn("VIOLATIONS", m["content"])
            self.assertNotIn("eval (unbound)", m["content"])
        full, bare = self.records(self.full), self.records(self.out)
        for name in self.names:
            self.assertEqual(bare[name]["attempts"][0], full[name]["attempts"][0])
            self.assertEqual(bare[name]["repair"], "bare")
        self.assertEqual(len(bare[self.T]["attempts"]), 3)
        self.assertEqual(len(bare[self.names[1]]["attempts"]), 1)

    def test_the_two_repair_messages_differ_only_by_the_report(self):
        self.assertEqual(tier_a.REPAIR.replace(" Its report:\n\n{violations}", ""),
                         tier_a.BARE_REPAIR)

    def test_a_missing_first_program_stops_the_run_before_any_call(self):
        self.full_run()
        with open(self.full) as f:
            lines = f.readlines()
        with open(self.full, "w") as f:
            f.write(lines[0])
        with self.assertRaisesRegex(ValueError, "HumanEval_22_filter_integers"):
            self.bare_run()

    def test_an_unfinished_source_is_refused(self):
        tier_a.run_all(self.tasks, FakeModel([UNSAFE_TRUNCATE]), self.full)
        with self.assertRaisesRegex(ValueError, "no finished record for " + self.T):
            self.bare_run()

    def test_first_programs_of_another_model_are_refused(self):
        self.full_run()
        model = FakeModel([])
        model.name = "other"
        with self.assertRaisesRegex(ValueError, "model None, this run other"):
            tier_a.run_all(self.tasks, model, self.out, first_from=self.full, bare=True)

    def test_an_out_file_of_another_model_is_refused(self):
        self.full_run()
        model = FakeModel([])
        model.name = "other"
        with self.assertRaisesRegex(ValueError, "model None, this run other"):
            tier_a.run_all(self.tasks, model, self.full)
        # HC-97 moved a run between two routes that name one model differently.
        tier_a.run_all(self.tasks, model, self.full, max_repairs=1, resume_from=self.full)

    def test_an_error_keeps_the_paid_programs_for_the_resume(self):
        tier_a.run_all(self.tasks[:1], FakeModel([UNSAFE_TRUNCATE, WRONG_EVAL]), self.full)
        self.assertIsNotNone(self.records(self.full)[self.T]["error"])
        model = FakeModel([FIXED[self.T]])
        tier_a.run_all(self.tasks[:1], model, self.full)
        record = self.records(self.full)[self.T]
        self.assertEqual([a["reply"] for a in record["attempts"]],
                         [UNSAFE_TRUNCATE, WRONG_EVAL, FIXED[self.T]])
        self.assertIsNone(record["error"])
        self.assertEqual(len(model.calls[0]), 5)

    def test_a_spending_stop_keeps_every_paid_program(self):
        from paper_eval import spend

        def stopping(messages, replies=[UNSAFE_TRUNCATE]):
            if not replies:
                raise spend.SpendStop("$45 spent")
            return replies.pop()
        for _ in range(2):  # a second stop, before any call, loses nothing either
            with self.assertRaises(spend.SpendStop):
                tier_a.run_all(self.tasks, stopping, self.full)
            record = self.records(self.full)[self.T]
            self.assertEqual([a["reply"] for a in record["attempts"]], [UNSAFE_TRUNCATE])
            self.assertIn("$45 spent", record["error"])
            self.assertFalse(os.path.exists(self.full + ".done"))

    def test_first_programs_asked_with_another_prompt_are_refused(self):
        self.full_run(with_rules=True)
        with self.assertRaisesRegex(ValueError, "prompt rules"):
            self.bare_run()
        self.bare_run(FIXED[self.T], with_rules=True)
        self.assertEqual(self.records(self.out)[self.T]["prompt"], "rules")

    def test_an_out_file_or_source_of_another_arm_is_refused(self):
        self.full_run()
        with self.assertRaisesRegex(ValueError, "prompt plain"):
            tier_a.run_all(self.tasks, FakeModel([]), self.full, with_rules=True)
        with self.assertRaisesRegex(ValueError, "repair report"):
            tier_a.run_all(self.tasks, FakeModel([]), self.out, resume_from=self.full,
                           bare=True)

    def test_cli_passes_the_arms(self):
        def run(*argv):
            seen = {}
            with patch.object(tier_a, "run_all",
                              lambda tasks, model, out, **kw: seen.update(kw)):
                tier_a.main(["--model", "m", "--out", "o", *argv])
            return seen["with_rules"], seen["bare"], seen["first_from"]
        self.assertEqual(run(), (False, False, None))
        self.assertEqual(run("--rules"), (True, False, None))
        self.assertEqual(run("--bare-rejection", "--first-from", "f"), (False, True, "f"))

    def test_cli_refuses_half_a_bare_run_or_two_sources(self):
        for argv in (["--bare-rejection"], ["--first-from", "f"],
                     ["--bare-rejection", "--first-from", "f", "--resume-from", "r"]):
            with self.subTest(argv=argv), patch("sys.stderr", io.StringIO()), \
                 patch.object(tier_a, "run_all", lambda *a, **k: None), \
                 self.assertRaises(SystemExit):
                tier_a.main(["--model", "m", "--out", "o", *argv])


class TestHarnessNames(unittest.TestCase):
    def test_every_allowed_procedure_is_bound_when_a_program_runs(self):
        # The rules prompt offers all 132, so one that is unbound would fail a
        # program for using what it was told to use.
        syntax = {"and", "or", "when", "unless", "case", "do", "let-values"}
        from paper_eval import rules
        names = [n for n in rules.allowed_names() if n not in syntax]
        code = "(for-each (lambda (p) (procedure? p)) (list " + " ".join(names) + "))"
        run = tier_a.run_program({"tests": ""}, code)
        self.assertTrue(run["passed"], run["output"])

    def test_string_contains_gives_the_first_index_or_false(self):
        for args, want in (('"banana" "an"', 1), ('"abc" "c"', 2), ('"abc" ""', 0),
                           ('"abc" "d"', "#f"), ('"a" "abc"', "#f"), ('"" ""', 0)):
            with self.subTest(args=args):
                run = tier_a.run_program(
                    {"tests": f"(unless (equal? (string-contains {args}) {want}) (car 1))"}, "")
                self.assertTrue(run["passed"], run["output"])


class TestOllama(unittest.TestCase):
    def test_posts_chat_request_and_returns_content(self):
        seen = {}

        def fake_urlopen(req, timeout):
            seen["url"] = req.full_url
            seen["body"] = json.loads(req.data)
            return io.BytesIO(json.dumps({"message": {"content": "(x)"}}).encode())

        model = tier_a.OllamaModel("qwen3.5:latest", endpoint="http://h:1/")
        with patch("urllib.request.urlopen", fake_urlopen):
            reply = model([{"role": "user", "content": "hi"}])
        self.assertEqual(reply, "(x)")
        self.assertEqual(seen["url"], "http://h:1/api/chat")
        self.assertEqual(seen["body"]["model"], "qwen3.5:latest")
        self.assertFalse(seen["body"]["stream"])
        self.assertEqual(seen["body"]["messages"], [{"role": "user", "content": "hi"}])
        self.assertEqual(seen["body"]["options"], {"temperature": 0, "num_ctx": 32768})

    def _reply(self, payload):
        model = tier_a.OllamaModel("m")
        resp = lambda req, timeout: io.BytesIO(json.dumps(payload).encode())
        with patch("urllib.request.urlopen", resp):
            return model([{"role": "user", "content": "hi"}])

    def test_reply_cut_off_by_the_context_length_is_an_error(self):
        # qwen3.5's thinking filled Ollama's 4096-token default and left no
        # answer; a cut-off reply must be retried, not scored.
        for content in ("", "```scheme\n(define (f"):
            with self.subTest(content=content):
                with self.assertRaises(tier_a.ModelReplyError):
                    self._reply({"message": {"content": content}, "done_reason": "length"})

    def test_empty_reply_is_an_error(self):
        with self.assertRaises(tier_a.ModelReplyError):
            self._reply({"message": {"content": "  "}, "done_reason": "stop"})

    def test_complete_reply_is_returned(self):
        self.assertEqual(
            self._reply({"message": {"content": "(x)"}, "done_reason": "stop"}), "(x)")

    def test_a_lone_surrogate_is_replaced(self):
        self.assertEqual(
            self._reply({"message": {"content": "a\ud800b"}, "done_reason": "stop"}), "a?b")

    def test_default_request_timeout_is_ten_minutes(self):
        self.assertEqual(tier_a.OllamaModel("m").timeout, 600)


class TestOpenAI(unittest.TestCase):
    def test_posts_chat_completion_with_bearer_key_and_returns_content(self):
        seen = {}

        def fake_urlopen(req, timeout):
            seen["url"] = req.full_url
            seen["auth"] = req.get_header("Authorization")
            seen["body"] = json.loads(req.data)
            seen["timeout"] = timeout
            return io.BytesIO(json.dumps({"choices": [{
                "message": {"content": "(x)"}, "finish_reason": "stop"}]}).encode())

        model = tier_a.OpenAIModel("anthropic/claude-opus-5.5", "sk-1",
                                   endpoint="https://h/v1/")
        with patch("urllib.request.urlopen", fake_urlopen):
            reply = model([{"role": "user", "content": "hi"}])
        self.assertEqual(reply, "(x)")
        self.assertEqual(seen["url"], "https://h/v1/chat/completions")
        self.assertEqual(seen["auth"], "Bearer sk-1")
        self.assertEqual(seen["timeout"], 600)
        self.assertEqual(seen["body"], {
            "model": "anthropic/claude-opus-5.5",
            "messages": [{"role": "user", "content": "hi"}],
            "temperature": 0,
            "max_tokens": 32768,
        })

    def _body(self, model):
        seen = {}

        def fake_urlopen(req, timeout):
            seen["body"] = json.loads(req.data)
            return io.BytesIO(json.dumps({"choices": [{
                "message": {"content": "(x)"}, "finish_reason": "stop"}]}).encode())

        with patch("urllib.request.urlopen", fake_urlopen):
            model([{"role": "user", "content": "hi"}])
        return seen["body"]

    def test_a_none_temperature_is_left_out_of_the_body(self):
        # MS-695: api.anthropic.com answers 400 "`temperature` is deprecated
        # for this model" to Opus 5.5 with temperature 0.
        body = self._body(tier_a.OpenAIModel("claude-opus-5-5", "k", temperature=None))
        self.assertNotIn("temperature", body)
        self.assertEqual(body["max_tokens"], 32768)

    def test_temperature_defaults_to_zero(self):
        self.assertEqual(self._body(tier_a.OpenAIModel("m", "k"))["temperature"], 0)

    def _reply(self, choice):
        model = tier_a.OpenAIModel("m", "k")
        resp = lambda req, timeout: io.BytesIO(json.dumps({"choices": [choice]}).encode())
        with patch("urllib.request.urlopen", resp):
            return model([{"role": "user", "content": "hi"}])

    def test_reply_cut_off_by_max_tokens_is_an_error(self):
        # "max_tokens" is Anthropic's spelling, which a router may pass through.
        for reason in ("length", "max_tokens"):
            with self.subTest(reason=reason), self.assertRaises(tier_a.ModelReplyError):
                self._reply({"message": {"content": "```scheme\n(define (f"},
                             "finish_reason": reason})

    def test_error_body_without_choices_keeps_the_router_message(self):
        model = tier_a.OpenAIModel("m", "k")
        body = {"error": {"message": "out of credits"}}
        resp = lambda req, timeout: io.BytesIO(json.dumps(body).encode())
        with patch("urllib.request.urlopen", resp), \
             self.assertRaisesRegex(tier_a.ModelReplyError, "out of credits"):
            model([{"role": "user", "content": "hi"}])

    def test_leading_thinking_is_not_part_of_the_reply(self):
        # OrcaRouter puts minimax-m3's thinking in the content (HC-129).
        for content, want in (
                ("<think>try ```scheme\n(a)```</think>\n\nDone.", "Done."),
                ("\n<think>\na\nb</think>(x)", "(x)"),
                ("The tag <think>a</think> stays", "The tag <think>a</think> stays"),
                ("<think>a</think>b</think>c", "b</think>c")):
            with self.subTest(content=content):
                self.assertEqual(self._reply(
                    {"message": {"content": content}, "finish_reason": "stop"}), want)

    def test_thinking_alone_is_an_empty_reply(self):
        for content in ("<think>a</think>\n", "<think>never closed"):
            with self.subTest(content=content), \
                 self.assertRaisesRegex(tier_a.ModelReplyError, "empty reply"):
                self._reply({"message": {"content": content}, "finish_reason": "stop"})

    def test_empty_or_missing_content_is_an_error(self):
        for content in ("  ", None):
            with self.subTest(content=content), self.assertRaises(tier_a.ModelReplyError):
                self._reply({"message": {"content": content}, "finish_reason": "stop"})

    def test_native_tool_call_is_its_own_error(self):
        # HC-96: through OrcaRouter Opus 5.5 answers with native tool_calls
        # though the request defines no tools; the driver retries on this.
        call = {"id": "c1", "type": "function",
                "function": {"name": "search_emails", "arguments": "{}"}}
        for content in (None, "", "Let me look."):
            with self.subTest(content=content), \
                 self.assertRaises(tier_a.NativeToolCall) as ctx:
                self._reply({"message": {"content": content, "tool_calls": [call]},
                             "finish_reason": "tool_calls"})
            self.assertIsInstance(ctx.exception, tier_a.ModelReplyError)
            self.assertIn("search_emails", ctx.exception.text)
            if content:
                self.assertIn(content, ctx.exception.text)

    def test_tool_calls_finish_reason_alone_is_a_native_tool_call(self):
        with self.assertRaises(tier_a.NativeToolCall) as ctx:
            self._reply({"message": {"content": ""}, "finish_reason": "tool_calls"})
        self.assertTrue(ctx.exception.text.strip())

    def test_a_new_model_has_no_usage_yet(self):
        model = tier_a.OpenAIModel("m", "k")
        self.assertIn("last_usage", vars(model))
        self.assertIsNone(model.last_usage)

    def test_usage_of_the_last_call_is_kept(self):
        model = tier_a.OpenAIModel("m", "k")
        usage = {"prompt_tokens": 8000, "completion_tokens": 500}
        body = {"choices": [{"message": {"content": "(x)"}, "finish_reason": "stop"}],
                "usage": usage}
        resp = lambda req, timeout: io.BytesIO(json.dumps(body).encode())
        with patch("urllib.request.urlopen", resp):
            model([{"role": "user", "content": "hi"}])
        self.assertEqual(model.last_usage, usage)

    def test_usage_is_kept_when_the_reply_is_cut_off(self):
        # A cut-off reply is billed in full, so a spend meter must still see it.
        model = tier_a.OpenAIModel("m", "k")
        usage = {"prompt_tokens": 9000, "completion_tokens": 32768}
        body = {"choices": [{"message": {"content": "(define"}, "finish_reason": "length"}],
                "usage": usage}
        resp = lambda req, timeout: io.BytesIO(json.dumps(body).encode())
        with patch("urllib.request.urlopen", resp), self.assertRaises(tier_a.ModelReplyError):
            model([{"role": "user", "content": "hi"}])
        self.assertEqual(model.last_usage, usage)

    def test_usage_is_cleared_by_a_call_that_gets_no_reply(self):
        import urllib.error
        model = tier_a.OpenAIModel("m", "k")
        model.last_usage = {"prompt_tokens": 1, "completion_tokens": 1}
        fake = lambda req, timeout: (_ for _ in ()).throw(urllib.error.HTTPError(
            req.full_url, 500, "err", {}, io.BytesIO(b"down")))
        with patch("urllib.request.urlopen", fake), self.assertRaises(tier_a.ModelReplyError):
            model([{"role": "user", "content": "hi"}])
        self.assertIsNone(model.last_usage)

    def test_complete_reply_is_returned(self):
        self.assertEqual(
            self._reply({"message": {"content": "(x)"}, "finish_reason": "stop"}), "(x)")

    def test_refusal_is_an_error_not_a_reply(self):
        for reason in ("content_filter", "refusal"):
            with self.subTest(reason=reason), self.assertRaises(tier_a.ReplyRefused):
                self._reply({"message": {"content": "(define"}, "finish_reason": reason})

    def test_openais_refusal_field_is_a_refusal(self):
        with self.assertRaises(tier_a.ReplyRefused) as cm:
            self._reply({"message": {"content": None, "refusal": "I can't help"},
                         "finish_reason": "stop"})
        self.assertIn("I can't help", str(cm.exception))

    def test_a_lone_surrogate_is_replaced(self):
        # No results file could be written with one, so the paid reply was lost.
        self.assertEqual(
            self._reply({"message": {"content": "a\ud800b"}, "finish_reason": "stop"}), "a?b")

    def test_a_gateway_timeout_may_have_been_billed(self):
        import urllib.error
        for code, unbilled in ((408, False), (504, False), (524, False), (429, True),
                               (500, True), (502, True)):
            fake = lambda req, timeout: (_ for _ in ()).throw(urllib.error.HTTPError(
                req.full_url, code, "err", {}, io.BytesIO(b"x")))
            with self.subTest(code=code), patch("urllib.request.urlopen", fake), \
                 self.assertRaises(tier_a.ModelReplyError) as cm:
                tier_a.OpenAIModel("m", "k")([{"role": "user", "content": "hi"}])
            self.assertEqual(isinstance(cm.exception, tier_a.NotAnswered), unbilled)

    def test_an_error_in_place_of_choices_is_not_an_answer(self):
        with patch("urllib.request.urlopen",
                   lambda req, timeout: io.BytesIO(b'{"error": "overloaded"}')), \
             self.assertRaises(tier_a.NotAnswered):
            tier_a.OpenAIModel("m", "k")([{"role": "user", "content": "hi"}])

    def test_http_error_keeps_the_router_message_from_its_body(self):
        import urllib.error

        def fake_urlopen(req, timeout):
            body = io.BytesIO(b'{"error": {"message": "insufficient_user_quota"}}')
            raise urllib.error.HTTPError(req.full_url, 402, "Payment Required", {}, body)

        model = tier_a.OpenAIModel("m", "sk-secret")
        with patch("urllib.request.urlopen", fake_urlopen), \
             self.assertRaises(tier_a.ModelReplyError) as cm:
            model([{"role": "user", "content": "hi"}])
        self.assertIn("402", str(cm.exception))
        self.assertIn("insufficient_user_quota", str(cm.exception))
        self.assertNotIn("sk-secret", str(cm.exception))

    def test_http_error_body_is_cut_to_its_cap(self):
        import urllib.error
        body = b"x" * (tier_a.ERROR_BODY_CHARS + 50)
        fake = lambda req, timeout: (_ for _ in ()).throw(urllib.error.HTTPError(
            req.full_url, 500, "err", {}, io.BytesIO(body)))
        with patch("urllib.request.urlopen", fake), \
             self.assertRaises(tier_a.ModelReplyError) as cm:
            tier_a.OpenAIModel("m", "k")([{"role": "user", "content": "hi"}])
        self.assertEqual(str(cm.exception), "HTTP 500: " + "x" * tier_a.ERROR_BODY_CHARS)
        self.assertEqual(tier_a.ERROR_BODY_CHARS, 500)


class TestRunAll(unittest.TestCase):
    def test_resumes_by_skipping_recorded_tasks_and_writes_marker(self):
        import tempfile, os
        tasks = [task("HumanEval_2_truncate_number"), task("HumanEval_27_flip_case")]
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "r.jsonl")
            with open(out, "w") as f:
                f.write(json.dumps({"name": "HumanEval_2_truncate_number",
                                    **tier_a.arm(False, False)}) + "\n")
            model = FakeModel([FIXED["HumanEval_27_flip_case"]])
            tier_a.run_all(tasks, model, out, max_repairs=0)
            with open(out) as f:
                names = [json.loads(l)["name"] for l in f]
            self.assertEqual(names, ["HumanEval_2_truncate_number", "HumanEval_27_flip_case"])
            self.assertTrue(os.path.exists(out + ".done"))


    def test_errored_record_is_retried_on_resume_and_replaced(self):
        import tempfile
        tasks = [task("HumanEval_2_truncate_number"), task("HumanEval_27_flip_case")]
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "r.jsonl")
            with open(out, "w") as f:
                f.write(json.dumps({"name": "HumanEval_2_truncate_number",
                                    "attempts": [], "error": "TimeoutError: x"}) + "\n")
                f.write(json.dumps({"name": "HumanEval_27_flip_case",
                                    **tier_a.arm(False, False),
                                    "attempts": [], "error": None}) + "\n")
            model = FakeModel([FIXED["HumanEval_2_truncate_number"]])
            tier_a.run_all(tasks, model, out, max_repairs=0)
            with open(out) as f:
                records = [json.loads(l) for l in f]
            self.assertEqual(len(model.calls), 1)
            self.assertEqual(sorted(r["name"] for r in records),
                             ["HumanEval_27_flip_case", "HumanEval_2_truncate_number"])
            self.assertTrue(all(r["error"] is None for r in records))
            self.assertTrue(os.path.exists(out + ".done"))

    def test_truncated_last_line_is_dropped_and_rerun(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "r.jsonl")
            with open(out, "w") as f:
                f.write('{"name": "HumanEval_2_truncate_number", "attem')
            model = FakeModel([FIXED["HumanEval_2_truncate_number"]])
            tier_a.run_all([task("HumanEval_2_truncate_number")], model, out,
                           max_repairs=0)
            with open(out) as f:
                records = [json.loads(l) for l in f]
            self.assertEqual([r["name"] for r in records], ["HumanEval_2_truncate_number"])
            self.assertTrue(os.path.exists(out + ".done"))

    def test_no_done_marker_while_a_task_errored(self):
        import tempfile
        def broken(messages):
            raise TimeoutError("proxy timed out")
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "r.jsonl")
            with open(out + ".done", "w") as f:
                f.write("stale\n")
            tier_a.run_all([task("HumanEval_2_truncate_number")], broken, out,
                           max_repairs=0)
            with open(out) as f:
                self.assertIn("proxy timed out", f.read())
            self.assertFalse(os.path.exists(out + ".done"))

    def test_default_allows_three_repairs(self):
        seen = []
        with patch.object(tier_a, "solve_task",
                          lambda t, m, max_repairs, prior=None, **arm: seen.append(max_repairs) or {"name": t["name"], "error": None}):
            import tempfile
            with tempfile.TemporaryDirectory() as d:
                tier_a.run_all([task("HumanEval_2_truncate_number")], None,
                               os.path.join(d, "r.jsonl"))
        self.assertEqual(seen, [3])


class TestMain(unittest.TestCase):
    def test_model_and_out_are_required(self):
        for argv in ([], ["--model", "m"], ["--out", "o"]):
            with self.subTest(argv=argv), redirect_stdout(io.StringIO()), \
                 patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit):
                tier_a.main(argv)

    def test_help_names_the_driver(self):
        buf = io.StringIO()
        with redirect_stdout(buf), self.assertRaises(SystemExit):
            tier_a.main(["--help"])
        self.assertIn("Tier A driver", buf.getvalue())

    def test_cli_defaults_to_three_repairs(self):
        seen = {}
        with patch.object(tier_a, "run_all",
                          lambda tasks, model, out, max_repairs, resume_from=None, **arm: seen.update(
                              n=len(tasks), out=out, max_repairs=max_repairs)):
            tier_a.main(["--model", "m", "--out", "o", "--limit", "2"])
        self.assertEqual(seen, {"n": 2, "out": "o", "max_repairs": 3})

    def _model_for(self, argv):
        seen = {}
        with patch.object(tier_a, "run_all",
                          lambda tasks, model, out, max_repairs, resume_from=None, **arm: seen.update(model=model)):
            tier_a.main(argv)
        return seen["model"]

    def test_default_api_is_ollama(self):
        model = self._model_for(["--model", "m", "--out", "o"])
        self.assertIsInstance(model, tier_a.OllamaModel)
        self.assertEqual(model.endpoint, "http://127.0.0.1:11434")

    def test_openai_api_reads_the_key_file_and_its_endpoint(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".key") as f:
            f.write("sk-abc\n")
            f.flush()
            model = self._model_for([
                "--model", "anthropic/claude-opus-5.5", "--out", "o",
                "--api", "openai", "--endpoint", "https://api.orcarouter.ai/v1",
                "--key-file", f.name, "--ledger", f.name + ".ledger"]).inner
        self.assertIsInstance(model, tier_a.OpenAIModel)
        self.assertEqual(model.name, "anthropic/claude-opus-5.5")
        self.assertEqual(model.key, "sk-abc")
        self.assertEqual(model.endpoint, "https://api.orcarouter.ai/v1")

    def test_no_temperature_builds_a_model_that_sends_none(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".key") as f:
            f.write("sk-abc\n")
            f.flush()
            base = ["--model", "claude-opus-5-5", "--out", "o", "--api", "openai",
                    "--endpoint", "https://api.anthropic.com/v1", "--key-file", f.name,
                    "--ledger", f.name + ".ledger"]
            self.assertEqual(self._model_for(base).inner.temperature, 0)
            self.assertIsNone(
                self._model_for(base + ["--no-temperature"]).inner.temperature)

    def test_no_temperature_is_refused_for_ollama(self):
        # The Ollama path always sends temperature 0; a flag it ignored would
        # label a run as unset-temperature when it was not.
        with patch("paper_eval.tier_a.run_all"), \
                patch("sys.stderr", io.StringIO()), \
                self.assertRaises(SystemExit) as cm:
            tier_a.main(["--model", "m", "--out", "o", "--no-temperature"])
        self.assertEqual(cm.exception.code, 2)

    def test_openai_api_needs_endpoint_and_key_file(self):
        # run_all is stubbed so a parse that wrongly succeeds calls no model.
        for extra in ([], ["--endpoint", "https://h/v1"], ["--key-file", "/dev/null"]):
            with self.subTest(extra=extra), redirect_stdout(io.StringIO()), \
                 patch("sys.stderr", io.StringIO()), \
                 patch.object(tier_a, "run_all", lambda *a, **k: None), \
                 self.assertRaises(SystemExit):
                tier_a.main(["--model", "m", "--out", "o", "--api", "openai", *extra])


if __name__ == "__main__":
    unittest.main()
