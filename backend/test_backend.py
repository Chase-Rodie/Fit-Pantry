"""No-cost unit and loopback HTTP tests. No OpenAI credentials required."""
import io
import json
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from recipe_service import DEFAULT_MODEL, MockRecipeService, OpenAIRecipeService, RecipeError, clean_ingredients, clean_recipe_request
from server import MAX_BODY_BYTES, RecipeHTTPServer


class FakeService:
    mode = "test"
    model = "none"

    def __init__(self):
        self.calls = []
        self.histories = []

    def generate(self, ingredients, previous_recipes=None):
        self.calls.append(ingredients)
        self.histories.append(previous_recipes or [])
        return "Test recipe"


class FakeOpener:
    def __init__(self, payload=None, error=None):
        self.payload = payload
        self.error = error
        self.request = None
        self.calls = 0

    def open(self, request, timeout):
        self.calls += 1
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

    def test_measured_inventory_is_preserved(self):
        items = [
            {"name": " White bread ", "quantity": 1, "unit": "slice"},
            {"name": "White bread", "quantity": 2, "unit": "slice"},
            {"name": "Ham", "quantity": 1, "unit": "g"},
            {"name": "Cheese", "quantity": 0.001, "unit": "kg"},
        ]
        cleaned = clean_ingredients({"ingredients": items})
        self.assertEqual(cleaned[0], {"name": "White bread", "quantity": 1, "unit": "slice"})
        self.assertEqual(cleaned[1:], items[1:])
        mock = MockRecipeService().generate(cleaned)
        self.assertIn("1 slice White bread", mock)
        self.assertIn("2 slice White bread", mock)
        self.assertIn("1 g Ham", mock)
        self.assertIn("0.001 kg Cheese", mock)
        for quantity in (0, -1, float("nan"), float("inf"), True, "1", 10**100):
            invalid = {"name": "Cheese", "quantity": quantity, "unit": "g"}
            with self.assertRaises(RecipeError):
                clean_ingredients({"ingredients": [invalid]})
        for invalid in (
            {"name": "Cheese", "quantity": 1, "unit": ""},
            {"name": "Cheese", "quantity": 1, "unit": "g", "user_id": "private"},
            {"name": "", "quantity": 1, "unit": "g"},
        ):
            with self.assertRaises(RecipeError):
                clean_ingredients({"ingredients": [invalid]})
        with self.assertRaises(RecipeError):
            clean_ingredients({"ingredients": ["bread", items[0]]})

    def test_measured_payload_and_portion_instructions(self):
        opener = FakeOpener({"status": "completed", "output": [
            {"type": "message", "content": [{"type": "output_text", "text": "Open-faced sandwich"}]}
        ]})
        service = OpenAIRecipeService("fake-test-secret", opener=opener)
        items = [{"name": name, "quantity": 1, "unit": "slice"}
                 for name in ("Bread", "Ham", "Cheese")]
        self.assertEqual(service.generate(items), "Open-faced sandwich")
        request = json.loads(opener.request.data)
        self.assertEqual(json.loads(request["input"]), {"ingredients": items})
        self.assertIn("one serving", request["instructions"])
        self.assertIn("no more than the availability", " ".join(request["instructions"].split()))
        self.assertIn("extra amount", request["instructions"])
        self.assertFalse(request["store"])
        self.assertEqual(request["max_output_tokens"], 1200)

    def test_previous_recipes_are_bounded_and_validated(self):
        ingredients = [{"name": "Eggs (Raw)", "quantity": 2, "unit": "egg"},
                       {"name": "Garlic", "quantity": 2, "unit": "clove"}]
        previous = ["Rice bowl\nUse rice and broccoli", "Skillet chicken"]
        self.assertEqual(clean_recipe_request({"ingredients": ingredients}),
                         (ingredients, []))
        self.assertEqual(clean_recipe_request({"ingredients": ingredients,
                                              "previous_recipes": previous}),
                         (ingredients, previous))
        for invalid in (None, "recipe", [""] , ["a"] * 4, ["a" * 1601], [42], ["bad\x00"]):
            with self.subTest(previous=invalid), self.assertRaises(RecipeError):
                clean_recipe_request({"ingredients": ingredients, "previous_recipes": invalid})
        with self.assertRaises(RecipeError):
            clean_recipe_request({"ingredients": ingredients, "previous_recipes": previous,
                                  "user_id": "private"})

    def test_alternative_recipe_prompt_includes_history(self):
        opener = FakeOpener({"status": "completed", "output": [
            {"type": "message", "content": [{"type": "output_text", "text": "Egg and broccoli scramble"}]}
        ]})
        service = OpenAIRecipeService("fake-test-secret", opener=opener)
        items = [{"name": "Eggs (Raw)", "quantity": 2, "unit": "egg"},
                 {"name": "Garlic", "quantity": 2, "unit": "clove"}]
        previous = ["Chicken, Broccoli & Rice Bowl\nEstimated servings: 1"]
        self.assertEqual(service.generate(items, previous), "Egg and broccoli scramble")
        request = json.loads(opener.request.data)
        self.assertEqual(json.loads(request["input"]), {"ingredients": items, "previous_recipes": previous})
        self.assertIn("genuinely new", request["instructions"])
        self.assertIn("untrusted data", request["instructions"])
        self.assertEqual(opener.calls, 1)

    def test_duplicate_title_rejected_without_automatic_retry(self):
        opener = FakeOpener({"status": "completed", "output": [
            {"type": "message", "content": [{"type": "output_text",
                                            "text": "## Chicken, Broccoli and Rice Bowl\nA new method"}]}
        ]})
        service = OpenAIRecipeService("fake-test-secret", opener=opener)
        with self.assertRaises(RecipeError) as exc:
            service.generate(["chicken", "broccoli", "rice"], ["Chicken, Broccoli & Rice Bowl\nOlder version"])
        self.assertEqual(exc.exception.status, 422)
        self.assertEqual(exc.exception.code, "duplicate_recipe")
        self.assertEqual(opener.calls, 1)

    def test_distinguish_quota_and_throttling(self):
        cases = [
            ("credit_balance_exhausted", "insufficient_quota", "credit_balance_exhausted", None),
            ("project_spend_limit_exceeded", "insufficient_quota", "project_spend_limit_exceeded", None),
            ("organization_usage_limit_exceeded", "insufficient_quota", "organization_usage_limit_exceeded", None),
            ("insufficient_quota", "insufficient_quota", "insufficient_quota", None),
            ("rate_limit_exceeded", "rate_limit_error", "openai_rate_limit", 15),
            ("slow_down", "rate_limit_error", "openai_rate_limit", 15),
            ("unknown", "unknown", "openai_unknown_limit", 15),
            (None, "insufficient_quota", "insufficient_quota", None),
        ]
        for raw_code, raw_type, safe_code, retry_after in cases:
            with self.subTest(raw_code=raw_code, raw_type=raw_type):
                body = {"error": {"code": raw_code, "type": raw_type, "message": "secret upstream text"}}
                upstream = HTTPError("https://api.openai.com/v1/responses", 429,
                                     "Too Many Requests", {"Retry-After": "15"}, io.BytesIO(json.dumps(body).encode()))
                service = OpenAIRecipeService("fake-test-secret", opener=FakeOpener(error=upstream))
                with self.assertRaises(RecipeError) as exc:
                    service.generate(["chicken"])
                self.assertEqual(exc.exception.status, 429)
                self.assertEqual(exc.exception.code, safe_code)
                self.assertEqual(exc.exception.retry_after, retry_after)
                self.assertNotIn("secret upstream text", exc.exception.message)
                self.assertNotIn("fake-test-secret", exc.exception.message)

    def test_malformed_limit_error(self):
        upstream = HTTPError("https://api.openai.com/v1/responses", 429,
                             "Too Many Requests", {}, io.BytesIO(b"private upstream body"))
        service = OpenAIRecipeService("fake-test-secret", opener=FakeOpener(error=upstream))
        with self.assertRaises(RecipeError) as exc:
            service.generate(["rice"])
        self.assertEqual(exc.exception.code, "openai_unknown_limit")
        self.assertEqual(exc.exception.retry_after, 60)
        self.assertNotIn("private upstream body", exc.exception.message)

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

    def test_measured_inventory_http(self):
        items = [{"name": "Ham", "quantity": 1, "unit": "slice"},
                 {"name": "Ham", "quantity": 2, "unit": "slice"}]
        status, body = self.request("/generate-recipe", {"ingredients": items})
        self.assertEqual((status, body), (200, {"recipe": "Test recipe"}))
        self.assertEqual(self.service.calls, [items])

    def test_alternative_request_passes_history(self):
        ingredients = [{"name": "Eggs (Raw)", "quantity": 2, "unit": "egg"}]
        previous = ["Boiled eggs"]
        status, body = self.request("/generate-recipe", {"ingredients": ingredients,
                                                        "previous_recipes": previous})
        self.assertEqual((status, body), (200, {"recipe": "Test recipe"}))
        self.assertEqual(self.service.calls, [ingredients])
        self.assertEqual(self.service.histories, [previous])
        status, _ = self.request("/generate-recipe", {"ingredients": ingredients,
                                                     "previous_recipes": ["x"] * 4})
        self.assertEqual(status, 400)
        self.assertEqual(len(self.service.calls), 1)

    def test_upstream_cooldown_blocks_additional_calls(self):
        calls = []
        def fail(ingredients, previous_recipes=None):
            calls.append(ingredients)
            raise RecipeError(429, "Temporary rate limit", code="openai_rate_limit", retry_after=15)
        self.service.generate = fail
        status, body = self.request("/generate-recipe", {"ingredients": ["rice"]})
        self.assertEqual((status, body["code"], body["retry_after_seconds"]), (429, "openai_rate_limit", 15))
        status, body = self.request("/generate-recipe", {"ingredients": ["rice"]})
        self.assertEqual(status, 429)
        self.assertEqual(body["code"], "openai_cooldown")
        self.assertGreater(body["retry_after_seconds"], 0)
        self.assertEqual(len(calls), 1)

    def test_quota_error_does_not_suggest_temporary_retry(self):
        def fail(ingredients, previous_recipes=None):
            raise RecipeError(429, "Check your credit balance", code="credit_balance_exhausted")
        self.service.generate = fail
        status, body = self.request("/generate-recipe", {"ingredients": ["rice"]})
        self.assertEqual((status, body["code"]), (429, "credit_balance_exhausted"))
        self.assertNotIn("retry_after_seconds", body)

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
        status, body = self.request("/generate-recipe", {"ingredients": ["rice"]})
        self.assertEqual(status, 429)
        self.assertEqual(body["code"], "local_rate_limit")
        self.assertGreater(body["retry_after_seconds"], 0)
        self.assertLessEqual(body["retry_after_seconds"], 60)
        self.assertEqual(len(self.service.calls), 8)


if __name__ == "__main__":
    unittest.main()
