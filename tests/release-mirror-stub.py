#!/usr/bin/env python3
"""Stands in for a runner's release mirror in fixtures.yml's release-downloads job.

Usage: release-mirror-stub.py <port file> <served log>

It answers GET /github.com/<owner>/<repo>/releases/download/<tag>/<file> with
the bytes of https://github.com/<owner>/<repo>/releases/download/<tag>/<file>,
as a pull-through cache does, and 404 for any other path. The path passes on
as the request sent it, so a tag's %2F stays encoded. Each path it serves is
appended to the served log. It listens on 127.0.0.1 at a free port, and writes
that port to the port file once it accepts connections.
"""

import http.server
import re
import shutil
import sys
import urllib.error
import urllib.request

RELEASE_PATH = re.compile(r'^/github\.com/[^/?]+/[^/?]+/releases/download/[^/?]+/[^/?]+$')


class Handler(http.server.BaseHTTPRequestHandler):
    served_log = ''

    def do_GET(self) -> None:
        if not RELEASE_PATH.match(self.path):
            self.send_error(404)
            return
        try:
            upstream = urllib.request.urlopen('https://' + self.path[1:], timeout=120)
        except (urllib.error.URLError, TimeoutError) as error:
            self.send_error(502, f'github.com did not answer: {error}')
            return
        with upstream:
            self.send_response(200)
            length = upstream.headers.get('Content-Length')
            if length:
                self.send_header('Content-Length', length)
            self.end_headers()
            shutil.copyfileobj(upstream, self.wfile)
        with open(self.served_log, 'a', encoding='utf-8') as log:
            log.write(self.path + '\n')


def main() -> None:
    port_file, Handler.served_log = sys.argv[1], sys.argv[2]
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    with open(port_file, 'w', encoding='utf-8') as port:
        port.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == '__main__':
    main()
