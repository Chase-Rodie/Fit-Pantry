# Local recipe backend

This development-only Python service connects Fit Pantry in the Xcode iOS simulator to the OpenAI Responses API. It uses Python 3's standard library: no dependencies to install.

## First test without an API key

From the repository root on your Mac:

```sh
python3 backend/server.py --mock
```

Keep that terminal running. In another terminal, optionally check:

```sh
curl http://127.0.0.1:42647/health
curl -sS http://127.0.0.1:42647/generate-recipe \
  -H 'Content-Type: application/json' \
  -d '{"ingredients":[{"name":"bread","quantity":1,"unit":"slice"},{"name":"ham","quantity":1,"unit":"slice"},{"name":"cheese","quantity":1,"unit":"slice"}]}'
```

Build and run the app in the simulator, select ingredients in Meal Planning, and tap Generate Recipe. The result should start with "Mock connectivity check" and list the selected ingredients with their actual available quantities and units. Mock results are not recipes and cannot be saved from the generated recipe screen. The Try Another button should work. No paid API calls are made in mock mode.

## Generate a real recipe

1. Stop the mock backend with Ctrl+C.
2. Create a new project API key in the [OpenAI API dashboard](https://platform.openai.com/api-keys) if you do not already have one. API usage is billed separately from a ChatGPT subscription.
3. Run:

```sh
python3 backend/server.py
```

4. Enter your API key at the hidden terminal prompt (or provide it in the server's `OPENAI_API_KEY` environment variable securely). Do not put the key in Swift, GitHub, shell commands/history, screenshots, or chat.
5. Keep the backend running while testing the simulator. Select ingredients and generate a recipe. Check that the Save Recipe button works only after a successful response.

The default model is `gpt-6-luna`. Override it with `FIT_PANTRY_MODEL` if needed. See [OpenAI pricing](https://platform.openai.com/docs/pricing) for current rates. The pantry recipe screen sends selected ingredient names, amounts and units; on Try Another, it also sends short excerpts of up to the three most recent successful generated recipes from the current screen. These are not permanent AI memory. The standalone manual generator still accepts names without measured amounts. The recipe prompt aims for one serving where feasible, asks the model not to exceed pantry quantities, and requires missing ingredients to be labeled separately. The AI is instructed to propose a meaningfully different dish rather than merely renaming it or changing the cooking method. A repeated normalized title returns a duplicate error without a second paid call; semantically similar recipes with different titles are still possible. Quantity and semantic variety guidance is not a deterministic guarantee: verify the recipe before cooking. Generating or saving recipes never deducts inventory. The service limits input and output, permits one generation at a time and eight generations per minute, and does not retry paid requests automatically. These local limits are not a billing cap.

The service uses `store: false` for Responses API storage. This does not guarantee zero retention; normal [API data handling](https://platform.openai.com/docs/guides/your-data) still applies. No user profile, HealthKit data, pantry document IDs or journal history are sent by this integration. Previous AI suggestions are untrusted context, capped to keep extra input costs low.

## Run tests

```sh
python3 -m unittest discover -s backend -v
```

Tests run against a mock service and fake OpenAI transport, without real API calls or an API key.

## Scope

The server binds to IPv4 loopback only on port 42647. The app's default connection is enabled only in the iOS simulator. If a physical iPhone requires support later, use an authenticated HTTPS backend with verified Firebase identity, per-user quotas and secure server-side secrets. Do not expose this development server to the public internet or change the bind address to 0.0.0.0. It does not authenticate other native processes on your Mac. Stop it when finished.

If connection fails, verify the server is still running and that the app is running in the simulator. If a recipe request fails, the app should display the service's error message and keep the previous successful recipe if there is one. Temporary API throttling and local rate limits give a retry delay; the server also pauses further calls for the upstream delay. Billing or quota errors are distinguished using allowlisted upstream codes and do not trigger paid retries. Check the key's paying organization, credit balance, and project/key/organization limits before adding funds. Unknown limit errors remain generic. Restarting the server in mock mode can help distinguish connectivity issues from OpenAI account or API errors.
