"""Local echo server for test-http-local.ss.

Binds 127.0.0.1 on a free port and prints the port on stdout. Then prints a
second port whose listen queue is full, so a connect to it hangs.
  /echo     -> 201, body = request body
  /header   -> 201, body = the X-Test request header
  /method   -> 201, body = the request method
  /ua       -> 201, body = the User-Agent request header
  /slow     -> waits 3 s, then 201
  /held     -> waits 8 s, then 201
  /held-seen -> 201 once a /held request has arrived
  /shutdown -> 200, then the server exits
It also exits on its own after 120 s, so a crashed test cannot leak it.
"""
import http.server
import signal
import socket
import sys
import threading
import time


held = threading.Event()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _reply(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        status = 201
        if self.path == "/echo":
            out = body
        elif self.path == "/header":
            out = (self.headers.get("X-Test") or "").encode("utf-8")
        elif self.path == "/ua":
            out = (self.headers.get("User-Agent") or "").encode("utf-8")
        elif self.path == "/method":
            out = self.command.encode("ascii")
        elif self.path == "/slow":
            time.sleep(3)
            out = b"slow"
        elif self.path == "/held":
            held.set()
            time.sleep(8)
            out = b"held"
        elif self.path == "/held-seen":
            held.wait(30)
            out = b"seen"
        elif self.path == "/shutdown":
            status, out = 200, b"bye"
            threading.Thread(target=self.server.shutdown, daemon=True).start()
        else:
            status, out = 404, b"not found"
        self.send_response(status)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(out)))
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            self.wfile.write(out)
        except ConnectionError:
            pass  # The client left before its reply, as the Ctrl-C tests do.

    do_GET = do_POST = do_PUT = do_DELETE = _reply


def main():
    signal.signal(signal.SIGALRM, lambda *_: sys.exit(0))
    signal.alarm(120)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    # Never accepted. Self-connect until one times out: the listen queue is
    # then full, later SYNs are dropped, and a client's connect waits for its
    # own timeout.
    hole = socket.socket()
    hole.bind(("127.0.0.1", 0))
    hole.listen(0)
    fillers = []
    for _ in range(16):
        try:
            fillers.append(socket.create_connection(hole.getsockname(), timeout=0.3))
        except OSError:
            break
    print(hole.getsockname()[1], flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
