#!/usr/bin/env python3
"""GitHub's OIDC token endpoint and the OpenBao endpoints image-build.yml calls.

GET /token answers {"value": "the-jwt"}. POST /v1/auth/github-actions/login
answers a client token. GET /v1/<path> answers {"data": {"data": <fields>}}
from <state>/secrets.json, which maps each path to its fields, and 403 for a
path it does not hold. POST /v1/auth/token/revoke-self answers 204. Every
request appends "METHOD PATH-AND-QUERY CREDENTIAL" to <state>/requests, and a
login's body to <state>/logins. The port it bound is written to <state>/port
once it is listening.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

STATE = Path(sys.argv[1])


class Handler(BaseHTTPRequestHandler):
    def record(self):
        credential = self.headers.get("X-Vault-Token") or self.headers.get("Authorization")
        with (STATE / "requests").open("a") as f:
            f.write(f"{self.command} {self.path} {credential}\n")

    def answer(self, status, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.record()
        if self.path.startswith("/token?"):
            self.answer(200, {"value": "the-jwt"})
            return
        secrets = json.loads((STATE / "secrets.json").read_text())
        fields = secrets.get(self.path.removeprefix("/v1/"))
        if fields is None:
            self.answer(403, {"errors": ["permission denied"]})
        else:
            self.answer(200, {"data": {"data": fields}})

    def do_POST(self):
        self.record()
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path == "/v1/auth/github-actions/login":
            with (STATE / "logins").open("ab") as f:
                f.write(body + b"\n")
            self.answer(200, {"auth": {"client_token": "the-openbao-token"}})
        elif self.path == "/v1/auth/token/revoke-self":
            self.answer(204)
        else:
            self.answer(404, {"errors": ["no handler"]})

    def log_message(self, format, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), Handler)
(STATE / "port.tmp").write_text(str(server.server_port))
(STATE / "port.tmp").rename(STATE / "port")
server.serve_forever()
