"""Development-only HTTP bridge for the iOS simulator.

Run from the repository: python3 backend/server.py [--mock]
This is intentionally bound to the Mac's loopback address, not a public service.
"""
import argparse
from collections import deque
import getpass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
import os
import sys
import threading
import time

from recipe_service import (
    DEFAULT_MODEL, MockRecipeService, OpenAIRecipeService, RecipeError, clean_recipe_request
)


HOST = "127.0.0.1"
PORT = 42647
MAX_BODY_BYTES = 16 * 1024
MAX_REQUESTS_PER_MINUTE = 8


class RecipeHTTPServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, service):
        super().__init__((HOST, port), RecipeHandler)
        self.service = service
        self.active_recipe = threading.BoundedSemaphore(1)
        self.rate_lock = threading.Lock()
        self.recent_requests = deque()
        self.upstream_blocked_until = 0.0

    def take_request_slot(self):
        now = time.monotonic()
        with self.rate_lock:
            while self.recent_requests and now - self.recent_requests[0] >= 60:
                self.recent_requests.popleft()
            if now < self.upstream_blocked_until:
                return RecipeError(429, "OpenAI requested a pause before more recipes.",
                                   code="openai_cooldown",
                                   retry_after=max(1, math.ceil(self.upstream_blocked_until - now)))
            if len(self.recent_requests) >= MAX_REQUESTS_PER_MINUTE:
                return RecipeError(429, "Fit Pantry's local recipe limit was reached.",
                                   code="local_rate_limit",
                                   retry_after=max(1, math.ceil(60 - (now - self.recent_requests[0]))))
            self.recent_requests.append(now)
            return None

    def respect_upstream_limit(self, seconds):
        with self.rate_lock:
            self.upstream_blocked_until = max(self.upstream_blocked_until, time.monotonic() + seconds)


class RecipeHandler(BaseHTTPRequestHandler):
    # Avoid logging ingredients, upstream errors, headers or credentials.
    def log_message(self, format, *args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def _json(self, status, payload):
        content = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Content-Length", str(len(content)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(content)
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            pass
        self.close_connection = True

    def _error(self, status, message, *, code=None, retry_after=None):
        payload = {"error": message}
        if code:
            payload["code"] = code
        if retry_after is not None:
            payload["retry_after_seconds"] = retry_after
        self._json(status, payload)

    def _is_local_native_request(self):
        port = self.server.server_port
        hosts = self.headers.get_all("Host", [])
        if len(hosts) != 1 or hosts[0].lower() not in {
            f"127.0.0.1:{port}", f"localhost:{port}"
        }:
            self._error(403, "Use the local Fit Pantry backend address.")
            return False
        # A browser origin is not needed by the native iOS client. Reject
        # browser-origin requests and never enable CORS for this local bridge.
        if self.headers.get("Origin") is not None:
            self._error(403, "This development backend accepts local native clients only.")
            return False
        return True

    def do_GET(self):
        if not self._is_local_native_request():
            return
        if self.path != "/health":
            self._error(404, "Route not found.")
            return
        self._json(200, {"status": "ok", "mode": self.server.service.mode,
                         "model": self.server.service.model})

    def do_POST(self):
        if not self._is_local_native_request():
            return
        if self.path != "/generate-recipe":
            self._error(404, "Route not found.")
            return
        if self.headers.get_content_type() != "application/json":
            self._error(415, "Send application/json.")
            return
        lengths = self.headers.get_all("Content-Length", [])
        if self.headers.get("Transfer-Encoding") or len(lengths) != 1:
            self._error(400, "A single Content-Length is required.")
            return
        try:
            length = int(lengths[0])
        except ValueError:
            self._error(400, "Invalid request length.")
            return
        if not 0 < length <= MAX_BODY_BYTES:
            self._error(413, "Recipe request is too large or empty.")
            return
        try:
            raw = self.rfile.read(length)
            if len(raw) != length:
                raise ValueError("Incomplete request")
            payload = json.loads(raw.decode("utf-8"))
            ingredients, previous_recipes = clean_recipe_request(payload)
        except (ValueError, UnicodeError, TimeoutError):
            self._error(400, "Invalid or incomplete JSON request.")
            return
        except RecipeError as exc:
            self._error(exc.status, exc.message)
            return

        if not self.server.active_recipe.acquire(blocking=False):
            self._error(429, "A recipe is already generating. Try again shortly.",
                        code="local_busy", retry_after=3)
            return
        try:
            limit = self.server.take_request_slot()
            if limit:
                self._error(limit.status, limit.message, code=limit.code, retry_after=limit.retry_after)
                return
            recipe = self.server.service.generate(ingredients, previous_recipes=previous_recipes)
            self._json(200, {"recipe": recipe})
        except RecipeError as exc:
            if exc.retry_after is not None:
                self.server.respect_upstream_limit(exc.retry_after)
            self._error(exc.status, exc.message, code=exc.code, retry_after=exc.retry_after)
        except Exception:
            # Do not reveal stack traces or secrets to the client.
            self._error(500, "The local recipe service encountered an unexpected error.")
        finally:
            self.server.active_recipe.release()

    def do_OPTIONS(self):
        self._error(403, "Browser requests are not supported.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mock", action="store_true", help="Test connectivity without an OpenAI API call.")
    args = parser.parse_args()

    if args.mock:
        service = MockRecipeService()
    else:
        key = os.environ.get("OPENAI_API_KEY", "").strip()
        if not key:
            if not sys.stdin.isatty():
                parser.error("Set OPENAI_API_KEY in the server environment or run in a terminal.")
            try:
                key = getpass.getpass("OpenAI API key (input is hidden): ").strip()
            except (EOFError, KeyboardInterrupt):
                return 1
        if not key:
            parser.error("An OpenAI API key is required.")
        model = os.environ.get("FIT_PANTRY_MODEL", DEFAULT_MODEL).strip() or DEFAULT_MODEL
        service = OpenAIRecipeService(key, model=model)

    try:
        with RecipeHTTPServer(PORT, service) as server:
            print(f"Fit Pantry backend: http://{HOST}:{PORT} ({service.mode}, {service.model})", flush=True)
            print("Press Ctrl+C to stop. This is local development only.", flush=True)
            server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    except OSError:
        print(f"Could not start the backend on {HOST}:{PORT}. Check whether the port is already in use.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
