"""Fake Ollama server for the tests: /api/embed and /v1/messages.

Binds 127.0.0.1 on a free port and prints the port on stdout. Every POST to
/api/embed answers {"embeddings": [[1.0, 0.0, 0.0]]}, whatever the input. POST /v1/messages
records its body and answers one end_turn text block, "ok"; GET /last
returns the last /v1/messages body, so a test can read what the model was
sent, and GET /sent a list of all bodies since the last /script. POST /script takes a JSON list of /v1/messages replies; each later
/v1/messages call answers the next one, then "ok" once the list is spent.
A scripted reply carrying "_delay" sleeps that many seconds before answering.
/shutdown exits.
It also exits when its stdin reaches end of file. Its starter must
pass a pipe and hold the write end open: the kernel closes that end however
the starter dies, SIGKILL included, so a killed test cannot leak the server.
It still exits on its own after 120 s as a backstop.
"""
import http.server
import json
import os
import sys
import threading
import time


LAST = {"body": b"{}"}
SENT = []
SCRIPT = []


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        if self.path == "/v1/messages":
            LAST["body"] = body
            SENT.append(json.loads(body))
            reply = SCRIPT.pop(0) if SCRIPT else {
                "content": [{"type": "text", "text": "ok"}],
                "stop_reason": "end_turn"}
            if "_delay" in reply:
                time.sleep(reply.pop("_delay"))
            self._send(200, json.dumps(reply).encode())
            return
        if self.path == "/script":
            SCRIPT[:] = json.loads(body)
            SENT.clear()
            self._send(200, b"{}")
            return
        if self.path == "/shutdown":
            self._send(200, b"bye")
            threading.Thread(target=self.server.shutdown).start()
            return
        self._send(200, json.dumps({"embeddings": [[1.0, 0.0, 0.0]]}).encode())

    def do_GET(self):
        if self.path == "/last":
            self._send(200, LAST["body"])
        elif self.path == "/sent":
            self._send(200, json.dumps(SENT).encode())
        else:
            self._send(404, b"not found")

    def _send(self, status, body):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def shutdown_at_eof():
    # os.read takes no buffer lock. A thread blocked in sys.stdin.buffer.read()
    # holds one, and interpreter exit then aborts on it (SIGABRT, core dump)
    # whenever the server stops with stdin still open.
    while os.read(0, 65536):
        pass
    server.shutdown()


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
threading.Thread(target=shutdown_at_eof, daemon=True).start()
backstop = threading.Timer(120, server.shutdown)
backstop.daemon = True
backstop.start()
server.serve_forever()
sys.exit(0)
