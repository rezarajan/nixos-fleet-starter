"""Stands in for Tailscale's API (tests/authkey.sh): api.py <requests log> <port file>."""
import http.server
import json
import sys
import urllib.parse

log, port = sys.argv[1:]


class Api(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        with open(log, "a") as f:
            print("POST", self.path, body.replace("\n", " "), file=f)
        form = dict(urllib.parse.parse_qsl(body))
        if self.path == "/api/v2/oauth/token":
            ok = form.get("client_secret") == "tskey-client-good"
            self.answer(ok, {"access_token": "granted"})
        elif self.path == "/api/v2/oauth/token-exchange":
            self.answer(form.get("jwt") == "good.jwt", {"access_token": "granted"})
        elif self.path == "/api/v2/tailnet/-/keys":
            ok = self.headers["Authorization"] == "Bearer granted"
            self.answer(ok, {"id": "k1", "key": "tskey-auth-issued"})
        else:
            self.answer(False, {})

    def answer(self, ok, body):
        self.send_response(200 if ok else 401)
        self.end_headers()
        self.wfile.write(json.dumps(body if ok else {"message": "API token invalid"}).encode())


server = http.server.HTTPServer(("127.0.0.1", 0), Api)
with open(port, "w") as f:
    f.write(str(server.server_port))
server.serve_forever()
