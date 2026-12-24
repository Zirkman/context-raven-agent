"""Record real multipart requests on a private loopback port."""

from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import sys
import time


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == "/stop":
            self.server.stopping = True
            self.send_response(204)
        else:
            self.send_response(404)
        self.end_headers()

    def do_POST(self):
        code = int(self.path.rsplit("/", 1)[-1].split("-", 1)[0])
        body = self.rfile.read(int(self.headers["Content-Length"]))
        framing = f"Content-Type: {self.headers['Content-Type']}\r\n\r\n".encode()
        parts = BytesParser(policy=policy.default).parsebytes(framing + body)
        fields = [
            {
                "name": part.get_param("name", header="content-disposition"),
                "filename": part.get_filename(),
                "type": part.get("Content-Type"),
                "bytes": part.get_payload(decode=True).hex(),
            }
            for part in parts.iter_parts()
        ]
        with requests.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps({"path": self.path, "fields": fields}) + "\n")

        if self.path.endswith("-invalid"):
            result = {"success": False, "message": "Rejected."}
        elif code == 200:
            result = {"success": True}
        elif code == 400:
            result = {"error_type": "VALIDATION", "message": 'Use a "reply-to" address, then retry.'}
        else:
            result = {"error_type": "BUSY", "message": "Busy."}
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(result).encode())


ready, requests = map(Path, sys.argv[1:])
with HTTPServer(("127.0.0.1", 0), Handler) as server:
    server.stopping = False
    server.timeout = 1
    # Publish the port atomically: a reader polling for the file must never see it half-written
    # or still open (Windows raises a sharing violation on ReadAllText otherwise).
    partial = ready.with_name(ready.name + ".partial")
    partial.write_text(str(server.server_port), encoding="utf-8")
    os.replace(partial, ready)
    # Only for a run that died without stopping the server: a slow Windows run takes over two minutes.
    deadline = time.monotonic() + 600
    while not server.stopping and time.monotonic() < deadline:
        server.handle_request()
