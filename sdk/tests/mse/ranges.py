#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Serves a directory on 127.0.0.1 with byte ranges, which Python's http.server does not know.

ranges.py PORT DIRECTORY
"""
import functools
import http.server
import os
import re
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    left = None  # how much of the file to send, None: all of it

    def send_head(self):
        self.left = None
        path = self.translate_path(self.path)
        asked = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if not asked or not os.path.isfile(path):
            return super().send_head()
        size = os.path.getsize(path)
        first = int(asked[1])
        last = min(int(asked[2] or size - 1), size - 1)
        if first > last:
            self.send_error(416)
            return None
        self.left = last - first + 1
        self.send_response(206)
        self.send_header("Content-Type", self.guess_type(path))
        self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
        self.send_header("Content-Length", str(self.left))
        self.end_headers()
        f = open(path, "rb")
        f.seek(first)
        return f

    def copyfile(self, source, outputfile):
        if self.left is None:
            super().copyfile(source, outputfile)
            return
        while self.left > 0:
            data = source.read(min(self.left, 65536))
            if not data:
                break
            outputfile.write(data)
            self.left -= len(data)


handler = functools.partial(Handler, directory=sys.argv[2])
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), handler).serve_forever()
