"""Faux Harbor pour les tests de scan.sh : les trois appels de l'API v2.0 utilisés.

  POST /api/v2.0/projects/{p}/repositories/{r}/artifacts/{digest}/scan          -> 202
  GET  /api/v2.0/projects/{p}/repositories/{r}/artifacts/{digest}?with_scan_overview=true
       -> scan_overview « Running » au premier appel, puis « Success »
  GET  /api/v2.0/projects/{p}/repositories/{r}/artifacts/{digest}/additions/vulnerabilities
       -> le rapport JSON de --report

Usage : python3 fake_harbor.py --port-file F --log F --report F [--scan-status N] [--user U --password P]
Chaque requête est consignée dans --log (« MÉTHODE chemin »).
"""

import argparse
import base64
import http.server
import json
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--port-file", required=True)
parser.add_argument("--log", required=True)
parser.add_argument("--report", required=True)
parser.add_argument("--scan-status", type=int, default=202)
parser.add_argument("--user", default="robot")
parser.add_argument("--password", default="s3cr3t")
args = parser.parse_args()

MIME = "application/vnd.security.vulnerability.report; version=1.1"
EXPECTED_AUTH = "Basic " + base64.b64encode(f"{args.user}:{args.password}".encode()).decode()
overview_calls = 0


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def _record(self):
        with open(args.log, "a") as f:
            f.write(f"{self.command} {self.path}\n")

    def _send(self, code, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _authorized(self):
        if self.headers.get("Authorization") != EXPECTED_AUTH:
            self._send(401, {"errors": [{"code": "UNAUTHORIZED"}]})
            return False
        return True

    def do_POST(self):
        self._record()
        if not self._authorized():
            return
        if self.path.endswith("/scan"):
            self._send(args.scan_status, None if args.scan_status < 300 else {"errors": [{"code": "FORBIDDEN"}]})
        else:
            self._send(404)

    def do_GET(self):
        global overview_calls
        self._record()
        if not self._authorized():
            return
        path = self.path.split("?")[0]
        if path.endswith("/additions/vulnerabilities"):
            with open(args.report) as f:
                self._send(200, {MIME: json.load(f)})
        elif "/artifacts/" in path and "with_scan_overview=true" in self.path:
            overview_calls += 1
            status = "Running" if overview_calls == 1 else "Success"
            self._send(200, {"digest": path.rsplit("/", 1)[1], "scan_overview": {MIME: {"scan_status": status}}})
        else:
            self._send(404)


server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(args.port_file, "w") as f:
    f.write(str(server.server_address[1]))
sys.stdout.flush()
server.serve_forever()
