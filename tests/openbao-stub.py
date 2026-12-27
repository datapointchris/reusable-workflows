#!/usr/bin/env python3
"""GitHub's OIDC token endpoint and the OpenBao endpoints image-build.yml calls.

GET /token answers {"value": "the-jwt"}, or where <state>/claims.json exists,
an unsigned JWT carrying its claims. POST /v1/auth/github-actions/login answers
a client token. Where <state>/roles.json names the login's role, it answers 400
unless each claim the role binds equals the JWT's, as a role's bound_claims
refuse a job it does not name. GET /v1/<path> answers {"data": {"data": <fields>}}
from <state>/secrets.json, which maps each path to its fields, and 403 for a
path it does not hold. POST /v1/auth/token/revoke-self answers 204. Every
request appends "METHOD PATH-AND-QUERY CREDENTIAL" to <state>/requests, and a
login's body to <state>/logins. The port it bound is written to <state>/port
once it is listening.
"""

import base64
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

STATE = Path(sys.argv[1])


def encoded(part):
    return base64.urlsafe_b64encode(json.dumps(part).encode()).rstrip(b"=").decode()


def minted():
    claims = STATE / "claims.json"
    if not claims.exists():
        return "the-jwt"
    return ".".join([encoded({"alg": "none"}), encoded(json.loads(claims.read_text())), ""])


def refusal(login):
    """Why a role in roles.json refuses the login's JWT, or None where it admits it."""
    roles = STATE / "roles.json"
    if not roles.exists():
        return None
    bound = json.loads(roles.read_text()).get(login.get("role"))
    if bound is None:
        return None
    try:
        payload = login["jwt"].split(".")[1]
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    except (KeyError, IndexError, ValueError):
        return "the token is no JWT"
    for claim, value in bound.items():
        if claims.get(claim) != value:
            return f"error validating claims: claim {claim!r} does not match any associated bound claim values"
    return None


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
            self.answer(200, {"value": minted()})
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
            refused = refusal(json.loads(body or b"{}"))
            if refused:
                self.answer(400, {"errors": [refused]})
            else:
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
