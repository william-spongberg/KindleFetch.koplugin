#!/usr/bin/env python3
"""Stands in for the sites Kindle Fetch uses, so that tests can say what each answers (see StandIn.serve in standin.lua).

Usage: standin.py folder, started by run.sh. In the folder it keeps:
  ports           the ports it answers https and http on, once it's ready
  ca.pem, .curlrc its certificate, and the options sending what curl asks any site for here instead
  rules.json      what to answer with, the first that matches, written by the tests and read again for each request
  requests.jsonl  every request, for the tests to look through
"""

import base64
import hashlib
import http.server
import json
import pathlib
import ssl
import subprocess
import sys
import threading
import time
from urllib.parse import urlsplit
from urllib.request import parse_http_list, parse_keqv_list

# the sites its certificate is for, besides where encrypted DNS is asked (1.1.1.1)
NAMES = """
    archive.org *.archive.org www.gutenberg.org *.wikipedia.org open-slum.org
    libgen.vg libgen.la libgen.bz libgen.gl libgen.li *.libgen.test
    z-lib.sk z-lib.gl z-library.sk z-lib.gd 1lib.sk library-access.sk go-to-library.sk *.z-lib.test
    github.com *.github.com *.githubusercontent.com *.william-spongberg.workers.dev *.library.test
""".split()

# what it asks for a login with
REALM, NONCE = "library", "once"

folder = pathlib.Path(sys.argv[1])
log_lock = threading.Lock()


def md5(*parts):
    return hashlib.md5(":".join(parts).encode()).hexdigest()


class StandIn(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def answer(self):
        url = urlsplit(self.path)
        host = self.headers.get("Host", "").split(":")[0]
        form = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode("utf-8", "replace")
        request = {
            "method": self.command, "host": host, "path": url.path, "query": url.query, "form": form,
            "scheme": "https" if isinstance(self.connection, ssl.SSLSocket) else "http",
            "headers": {name.lower(): value for name, value in self.headers.items()},
        }
        with log_lock, open(folder / "requests.jsonl", "a") as log:
            log.write(json.dumps(request) + "\n")

        def find_rule():
            for rule in json.loads((folder / "rules.json").read_text()):
                if (
                    rule["host"] in (host, "*")
                    and rule["path"] in (url.path, "/*")
                    and rule.get("containing", "") in url.query + "\n" + form
                ):
                    return rule
            return {"status": 404, "body": "nothing is served here"}

        rule = find_rule()
        if "login" in rule and not self.has_login(rule):
            # (what's after the realm is only for Digest)
            way = "Digest" if rule.get("digest") else "Basic"
            ask = f'{way} realm="{REALM}", nonce="{NONCE}", qop="auth"'
            rule = {"status": 401, "body": "log in first", "headers": {"WWW-Authenticate": ask}}
        self.send(rule, lambda: find_rule() == rule)

    do_GET = do_HEAD = do_POST = answer

    def has_login(self, rule):
        """Whether it's sent with the rule's login, the Basic way, or the Digest way (see RFC 2617)."""
        scheme, _, given = self.headers.get("Authorization", "").partition(" ")
        if not rule.get("digest"):
            return scheme == "Basic" and base64.b64decode(given).decode() == rule["login"]
        username, password = rule["login"].split(":", 1)
        given = parse_keqv_list(parse_http_list(given)) if scheme == "Digest" else {}
        answer = md5(
            md5(username, REALM, password), NONCE, given.get("nc", ""), given.get("cnonce", ""), "auth",
            md5(self.command, self.path),
        )
        return given.get("username") == username and given.get("response") == answer

    def send(self, rule, is_still_served):
        time.sleep(rule.get("delay", 0))
        if rule.get("silent"):
            # hang up without an answer
            self.close_connection = True
            return
        body = pathlib.Path(rule["file"]).read_bytes() if "file" in rule else rule.get("body", "").encode()
        status, start = rule.get("status", 200), 0
        wanted = self.headers.get("Range", "")
        if status == 200 and wanted.startswith("bytes=") and wanted.endswith("-"):
            # the rest of a file, to carry on from where a download stopped
            status, start = 206, int(wanted[6:-1])
        self.send_response(status)
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{len(body) - 1}/{len(body)}")
        self.send_header("Content-Length", str(rule.get("claims", len(body) - start)))
        for name, value in rule.get("headers", {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command == "HEAD":
            return

        # only so many bytes, where it says, hanging up part of the way through, and so many a second, but the rest at
        # once when something else is served in its place
        end = min(rule.get("stop_after", len(body)), len(body))
        try:
            while start < end:
                is_slow = "rate" in rule and is_still_served()
                step = max(rule["rate"] // 5, 1) if is_slow else end
                self.wfile.write(body[start:min(start + step, end)])
                self.wfile.flush()
                start += step
                if is_slow:
                    time.sleep(0.2)
        except OSError:
            pass
        self.close_connection = end < len(body)


class Server(http.server.ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        # connections given up on, e.g. as the certificate isn't the site's, are what some tests are for
        if not isinstance(sys.exc_info()[1], OSError):
            super().handle_error(request, client_address)


def serve(context=None):
    server = Server(("127.0.0.1", 0), StandIn)
    if context:
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server.server_address[1]


folder.mkdir(parents=True, exist_ok=True)
certificate, key = folder / "ca.pem", folder / "key.pem"
subprocess.run(
    ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=Kindle Fetch's tests",
     "-addext", "subjectAltName=IP:1.1.1.1," + ",".join("DNS:" + name for name in NAMES),
     "-keyout", key, "-out", certificate],
    check=True, stderr=subprocess.DEVNULL,
)
(folder / "rules.json").write_text("[]")
(folder / "requests.jsonl").write_text("")

context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(certificate, key)
https_port, http_port = serve(context), serve()
(folder / ".curlrc").write_text(
    f'connect-to = ":443:127.0.0.1:{https_port}"\nconnect-to = ":80:127.0.0.1:{http_port}"\n'
    # (not through this computer's own proxy, but KOReader's where a test turns that on)
    f'cacert = "{certificate}"\nproxy = ""\n'
)
(folder / "ports.new").write_text(f"{https_port} {http_port}\n")
(folder / "ports.new").rename(folder / "ports")

threading.Event().wait()
