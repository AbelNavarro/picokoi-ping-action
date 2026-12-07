"""Throwaway ping sink for the action's tests.

Usage: python3 server.py <hits-log> <port-file>
Binds 127.0.0.1 on a free port, writes the port to <port-file>, and appends
"METHOD PATH" to <hits-log> for every request. A POST's body goes to
<hits-log>.body and its Idempotency-Key header to <hits-log>.key (each
replaced per request). Paths under /500/ answer 500, everything else answers
200 "ok".
"""
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

hits_log, port_file = sys.argv[1], sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def _handle(self):
        with open(hits_log, "a") as f:
            f.write(f"{self.command} {self.path}\n")
        if self.command == "POST":
            n = int(self.headers.get("Content-Length") or 0)
            with open(hits_log + ".body", "wb") as f:
                f.write(self.rfile.read(n))
            with open(hits_log + ".key", "w") as f:
                f.write(self.headers.get("Idempotency-Key") or "")
        code = 500 if self.path.startswith("/500/") else 200
        body = b"ok\n" if code == 200 else b"error\n"
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = do_POST = do_HEAD = _handle

    def log_message(self, *args):
        pass  # keep test output quiet


server = HTTPServer(("127.0.0.1", 0), Handler)
with open(port_file + ".tmp", "w") as f:
    f.write(str(server.server_address[1]))
os.replace(port_file + ".tmp", port_file)
server.serve_forever()
