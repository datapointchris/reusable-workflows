#!/usr/bin/env python3
"""The GitHub endpoints the workflows' steps call, served from a directory.

A lookup of releases/tags/<tag> answers 200 when <state>/releases/<tag> exists,
and 404 otherwise. The 200's body is that file, or {} when it is empty.
<state>/lookup-status, when present, overrides every lookup's
status. A POST to releases appends its body to <state>/created.

A list of actions/workflows/<file>/runs answers the runs in the JSON array
<state>/runs/<file>, filtered by the query's head_sha, branch and status,
newest run_number first, a page at a time. A list of actions/runs/<id>/jobs
answers the jobs in the JSON array <state>/jobs/<id>, or 404 where there is
none.

A POST to hooks/<name> stands in for a deploy webhook. It writes the body, byte
for byte, to <state>/delivered, and its X-Hub-Signature-256 header to
<state>/signature, and answers 200.

Every request appends "METHOD PATH AUTHORIZATION" to <state>/requests. The port
it bound is written to <state>/port once it is listening.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

STATE = Path(sys.argv[1])


class Handler(BaseHTTPRequestHandler):
    def record(self):
        with (STATE / "requests").open("a") as f:
            f.write(f"{self.command} {self.path} {self.headers.get('Authorization')}\n")

    def answer(self, status, body=b"{}"):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def answer_json(self, value):
        self.answer(200, json.dumps(value).encode())

    def do_GET(self):
        self.record()
        url = urlsplit(self.path)
        parts = url.path.strip("/").split("/")
        _, _, tag = url.path.partition("/releases/tags/")
        if parts[-4:-2] == ["actions", "workflows"] and parts[-1] == "runs":
            self.workflow_runs(parts[-2], {k: v[0] for k, v in parse_qs(url.query).items()})
        elif parts[-4:-2] == ["actions", "runs"] and parts[-1] == "jobs":
            self.jobs(parts[-2])
        elif not tag:
            self.answer(404)
        elif (STATE / "lookup-status").exists():
            self.answer(int((STATE / "lookup-status").read_text()))
        elif (release := STATE / "releases" / tag).exists():
            self.answer(200, release.read_bytes() or b"{}")
        else:
            self.answer(404)

    def workflow_runs(self, workflow, query):
        listed = STATE / "runs" / workflow
        runs = json.loads(listed.read_text()) if listed.exists() else []
        for field, key in (("head_sha", "head_sha"), ("branch", "head_branch"), ("status", "status")):
            if field in query:
                runs = [run for run in runs if run.get(key) == query[field]]
        runs.sort(key=lambda run: -run["run_number"])
        per_page, page = int(query.get("per_page", 30)), int(query.get("page", 1))
        shown = runs[(page - 1) * per_page : page * per_page]
        self.answer_json({"total_count": len(runs), "workflow_runs": shown})

    def jobs(self, run_id):
        listed = STATE / "jobs" / run_id
        if not listed.exists():
            self.answer(404)
            return
        jobs = json.loads(listed.read_text())
        self.answer_json({"total_count": len(jobs), "jobs": jobs})

    def do_POST(self):
        self.record()
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path.startswith("/hooks/"):
            (STATE / "delivered").write_bytes(body)
            (STATE / "signature").write_text(self.headers.get("X-Hub-Signature-256", ""))
            self.answer(200, b'{"deployed": true}')
            return
        with (STATE / "created").open("ab") as f:
            f.write(body + b"\n")
        self.answer(201, b'{"id": 1}')

    def log_message(self, format, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), Handler)
(STATE / "port.tmp").write_text(str(server.server_port))
(STATE / "port.tmp").rename(STATE / "port")
server.serve_forever()
