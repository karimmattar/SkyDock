# LLM Gateway

One OpenAI-compatible address on your Mac, in front of your own AI provider accounts. Point
any app, script or tool that speaks the OpenAI API at it, and it can use every provider you
added: when one is busy, at a limit you set, or down, the request goes to the next one.

**Why you'll love it**
- One base URL and one key for every provider, instead of a key in every app.
- Named models such as `skydock/fast` or `skydock/smart` that try several providers in order.
- Limits and budgets per provider, so a script can't run up a bill or burn a free tier.
- Works with local models (Ollama, LM Studio) too, and `skydock/local` keeps a request on your Mac.

The gateway runs in SkyDock's agent service, so turn on the [Agent Hub](agent-hub.md) first.
Its address is off until you turn it on in **Settings → LLM Gateway**. SkyDock's own
[chats with a model](agent-hub.md#start-a-chat) (no folder) use your providers, routes and
limits either way, without the address or its key.

<p align="center"><img src="images/settings-gateway.png" width="680" alt="SkyDock Settings, LLM Gateway page: the gateway switch, base URL, key and port, and the first providers"></p>

## Set it up

1. Open **Settings → LLM Gateway** and switch on **Run the gateway**.
2. **Add Provider** and pick yours. Paste its API key when asked; SkyDock lists its models.
3. Copy the **Base URL** (`http://127.0.0.1:4141/v1`) and the **API key** into your app.

In Terminal:

```sh
skydock gateway on
skydock gateway add groq && skydock gateway key groq
skydock gateway route fast groq/llama-3.3-70b-versatile ollama/qwen2.5-coder
skydock gateway token          # the base URL and key
```

Then, for example:

```sh
curl http://127.0.0.1:4141/v1/chat/completions \
  -H "Authorization: Bearer $SKYDOCK_KEY" -H "Content-Type: application/json" \
  -d '{"model":"skydock/fast","messages":[{"role":"user","content":"Hello"}],"stream":true}'
```

The OpenAI SDKs work as they are: set the base URL and the API key.

## Providers

| Provider | Needs a key | Notes |
|---|---|---|
| OpenAI | Yes | Shares the key your GPT agent uses |
| Anthropic | Yes | Shares the key your Claude agent uses. SkyDock translates to Anthropic's own API |
| Google Gemini | Yes | Shares the key your Gemini agent uses. On Google's free tier, prompts may be used to improve Google's products |
| Groq, OpenRouter, Mistral, Cerebras, DeepSeek | Yes | |
| Ollama, LM Studio | No | Running on your Mac |
| Any OpenAI-compatible service | Usually | **Add Provider → Other**: https only, plain http only for your own Mac |

SkyDock keeps one key per provider, in your Keychain, and sends it only to that provider. It
doesn't pool accounts or rotate keys to get around a provider's limits.

Model names aren't built into SkyDock: **Refresh Models** asks the provider for its current
list, and the first model is the provider's default.

## Choosing a model

| Ask for | What happens |
|---|---|
| `skydock/<route>` | The route's models, in order (make routes in Settings or with `skydock gateway route`) |
| `skydock/auto` | Every provider's default model, in the order the providers are listed |
| `skydock/local` | Only providers on your Mac |
| `<provider>/<model>` | That model at that provider, such as `groq/llama-3.3-70b-versatile` or `openrouter/meta-llama/llama-3.3-70b-instruct` |
| `<model>` | Every provider that lists that model |

`GET /v1/models` lists all of these.

## When a provider can't answer

- **Busy (429), a server error, no answer in time, or unreachable**: the next model in the
  route answers. A 429 also pauses that provider for as long as it asked (`Retry-After` or its
  rate-limit headers).
- **At one of your limits, or missing its key**: skipped without being asked.
- **Anything else** (a bad request, a wrong key, an unknown model): the error comes back
  straight away, because another provider wouldn't do better.
- **Once text starts arriving**, the answer comes from that provider alone. If its stream
  breaks, the stream ends with an error rather than switching mid-sentence.

If every provider is at a limit, the gateway answers 429 with `Retry-After`.

Each answer says who gave it in the `X-SkyDock-Provider` and `X-SkyDock-Model` headers.

## Limits and budgets

For each provider (**Edit…** in Settings, or `skydock gateway limits`): requests a minute and a
day, tokens a minute and a day, and a budget a day and a month. Request and token limits count
the last minute and the last 24 hours; budgets follow your calendar day and month. Set them a
little under your plan's own limits.

Budgets need a price: give the default model's price per million tokens in **Edit…**, or
`skydock gateway price <provider> <model> <input> <output>`. When a provider doesn't report
token counts, SkyDock estimates them (about four characters a token) and marks them with `~`.

## Privacy and security

- **Only this Mac**: the gateway listens on 127.0.0.1 only, and every request needs its key.
  Requests from web pages that aren't on your Mac are refused (`Origin` and `Host` checks).
- **Only what you send**: requests go from your Mac straight to the provider you chose, with
  your key. SkyDock adds nothing and sends nothing anywhere else.
- **No conversations kept**: for each request SkyDock keeps when it ran, the model asked for,
  who answered, the status, token counts, cost, and which providers it tried, for 35 days. It
  never keeps what was said.
- **New Key…** makes a new gateway key; apps using the old one stop working.

## Reference

| Endpoint | |
|---|---|
| `POST /v1/chat/completions` | Streaming (`"stream": true`) or not, tools, images, `stream_options.include_usage` |
| `GET /v1/models` | Routes and every `provider/model` |

`skydock gateway help` lists the Terminal commands. Coming next: an Anthropic-compatible
`/v1/messages`, general chats in the Agents window through the gateway, and a usage dashboard.
