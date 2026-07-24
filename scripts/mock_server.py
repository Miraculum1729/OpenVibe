from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import time


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/health":
            self.send_error(404)
            return
        self._json({"ok": True, "model": "mock", "mock": True})

    def do_POST(self):
        if self.path != "/v1/dictate":
            self.send_error(404)
            return
        length = int(self.headers.get("Content-Length", "0"))
        if length:
            self.rfile.read(length)
        self._json(
            {
                "text": "[mock] OpenVibe server is connected. Start the Gemma server for real dictation.",
                "language": None,
                "latencyMs": 1,
            }
        )

    def log_message(self, fmt, *args):
        print("%s - %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), fmt % args), flush=True)

    def _json(self, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 8765), Handler).serve_forever()
