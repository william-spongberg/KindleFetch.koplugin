#!/usr/bin/env python3
"""A torrent tracker on this computer alone, for e2e/torrent_e2e.lua: over HTTP (BEP 3, 23), it gives every torrent
the peers named, whatever is asked.

Usage: python3 e2e/tracker.py <port> <host:port>...
"""

import socket
import struct
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT = int(sys.argv[1])
PEERS = b"".join(
    socket.inet_aton(host) + struct.pack(">H", int(port)) for host, port in (p.rsplit(":", 1) for p in sys.argv[2:])
)


class Tracker(BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"d8:intervali1800e5:peers%d:%se" % (len(PEERS), PEERS)
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        print(self.path.split("&")[0], flush=True)


HTTPServer(("127.0.0.1", PORT), Tracker).serve_forever()
