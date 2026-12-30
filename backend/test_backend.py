"""No-cost unit and loopback HTTP tests. No OpenAI credentials required."""
import io
import json
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from recipe_service import DEFAULT_MODEL, OpenAIRecipeService, RecipeError, clean_ingredients
from server import MAX_BODY_BYTES, RecipeHTTPServer


class FakeService:
    mode = "test"
    model = "none"

    def __init__(self):
        self.calls = []

    def generate(self, ingredients):
        self.calls.append(ingredients)
        return "Test recipe"


class FakeOpener:
    def __init__(self, payload=None, error=None):
        self.payload = payload
        self.error = error
        self.request = None

    def open(self, request, timeout):
        self.request = request
        self.timeout = timeout
        if self.error:
            raise self.error
        return io.BytesIO(json.dumps(self.payload).encode())


class RecipeServiceTests(unittest.TestCase):
    def test_clean_and_deduplicate(self):
        self.assertEqual(clean_ingredients({"ingredients": [" Chicken ", "chicken", "rice", ""]}), ["Chicken", "rice"])

    def test_invalid_payloads(self):
        for payload in ({}, {"ingredients": []}, {"ingredients": [" "]},
                        {"ingredients": [1]}, {"ingredients": ["a" * 201]},
                        {"ingredients": ["x"] * 31},
                        {"ingredients": ["chicken"], "health": "private"}):
            with self.subTest(payload=payload), self.assertRaises(RecipeError):
                clean_ingredients(payload)

    def test_responses_request_and_text_extraction(self):
        opener = FakeOpener({
            "status": "completed",
            "output": [{"type": "reasoning"}, {"type": "message",
                        "content": [{"type": "output_text", "text": "Recipe title"},
                                    {"type": "output_text", "text": "Instructions"}]}],
        })
        service = OpenAIRecipeService("fake-test-secret", opener=opener)
        self.assertEqual(service.generate(["chicken"]), "Recipe title\nInstructions")
        body = json.loads(opener.request.data)
        self.assertEqual(body["model"], DEFAULT_MODEL)
        self.assertFalse(body["store"])
        self.assertEqual(json.loads(body["input"]), {"ingredients": ["chicken"]})
        self.assertEqual(opener.request.full_url, "https://api.openai.com/v1/responses")
        self.assertEqual(opener.request.get_header("Authorization"), "Bearer fake-test-secret")
        self.assertLessEqual(body["max_output_tokens"], 1200)

    def test_incomplete_response_not_returned_as_recipe(self):
        service = OpenAIRecipeService("fake-test-secret", opener=FakeOpener({"status": "incomplete", "output": []}))
        with self.assertRaises(RecipeError):
            service.generate(["chicken"])

    def test_upstream_error_does_not_leak_body(self):
        upstream = HTTPError("https://api.openai.com/v1/responses", 401,
                             "Unauthorized", {}, io.BytesIO(b"private upstream details"))
        service = OpenAIRecipeService("fake-test-secret", opener=FakeOpener(error=upstream))
        with self.assertRaises(RecipeError) as exc:
            service.generate(["chicken"])
        self.assertEqual(exc.exception.status, 503)
        self.assertNotIn("private upstream details", str(exc.exception))
        self.assertNotIn("fake-test-secret", str(exc.exception))


class HTTPTests(unittest.TestCase):
    def setUp(self):
        self.service = FakeService()
        self.server = RecipeHTTPServer(0, self.service)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def request(self, path, payload=None, headers=None, raw=None):
        data = raw if raw is not None else (json.dumps(payload).encode() if payload is not None else None)
        request = Request(self.base + path, data=data,
                          headers=headers or {"Content-Type": "application/json"})
        try:
            with urlopen(request, timeout=3) as response:
                return response.status, json.load(response)
        except HTTPError as error:
            with error:
                return error.code, json.load(error)

    def test_health_and_recipe(self):
        status, body = self.request("/health")
        self.assertEqual(status, 200)
        self.assertEqual(body["mode"], "test")
        status, body = self.request("/generate-recipe", {"ingredients": [" rice ", "rice"]})
        self.assertEqual((status, body), (200, {"recipe": "Test recipe"}))
        self.assertEqual(self.service.calls, [["rice"]])

    def test_validation_does_not_call_service(self):
        for payload in ({"ingredients": []}, {"ingredients": ["rice"], "userID": "not-allowed"}):
            status, _ = self.request("/generate-recipe", payload)
            self.assertEqual(status, 400)
        status, _ = self.request("/generate-recipe", raw=b"not-json")
        self.assertEqual(status, 400)
        status, _ = self.request("/generate-recipe", raw=b"x" * (MAX_BODY_BYTES + 1))
        self.assertEqual(status, 413)
        self.assertEqual(self.service.calls, [])

    def test_browser_and_wrong_host_are_rejected(self):
        status, _ = self.request("/generate-recipe", {"ingredients": ["rice"]},
                                 headers={"Content-Type": "application/json", "Origin": "https://example.test"})
        self.assertEqual(status, 403)
        status, _ = self.request("/health", headers={"Host": "example.test"})
        self.assertEqual(status, 403)
        self.assertEqual(self.service.calls, [])

    def test_local_limit(self):
        for _ in range(8):
            status, _ = self.request("/generate-recipe", {"ingredients": ["rice"]})
            self.assertEqual(status, 200)
        status, _ = self.request("/generate-recipe", {"ingredients": ["rice"]})
        self.assertEqual(status, 429)
        self.assertEqual(len(self.service.calls), 8)


if __name__ == "__main__":
    unittest.main()
