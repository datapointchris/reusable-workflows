#!/usr/bin/env python3
"""A registry that serves a cache archive's manifest and then never finishes sending its layer.

GET /v2/<repository>/manifests/<tag> answers a manifest naming one zstd tar
layer. GET /v2/<repository>/blobs/<digest> sends the status, the headers and
the first KiB of a layer far larger, then holds the connection open with
nothing more. A restore must stop on its own deadline. The port it bound is
written to <state>/port once it is listening.
"""

import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

STATE = Path(sys.argv[1])
DIGEST = "sha256:" + "ab" * 32
SIZE = 512 * 1024 * 1024


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if "/manifests/" in self.path:
            body = json.dumps(
                {
                    "schemaVersion": 2,
                    "mediaType": "application/vnd.oci.image.manifest.v1+json",
                    "config": {"mediaType": "application/vnd.oci.empty.v1+json", "digest": DIGEST, "size": 2},
                    "layers": [{"mediaType": "application/vnd.oci.image.layer.v1.tar+zstd", "digest": DIGEST, "size": SIZE}],
                }
            ).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/vnd.oci.image.manifest.v1+json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(SIZE))
        self.end_headers()
        self.wfile.write(b"\0" * 1024)
        self.wfile.flush()
        while True:
            time.sleep(60)

    def log_message(self, format, *args):
        pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
(STATE / "port.tmp").write_text(str(server.server_port))
(STATE / "port.tmp").rename(STATE / "port")
server.serve_forever()
