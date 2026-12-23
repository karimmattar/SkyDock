# Models and the LLM Gateway

One address on your Mac, in front of your own AI provider accounts. Point any app, script or
tool that speaks the OpenAI, Anthropic or Gemini API at it (Claude Code, Codex and Gemini CLI
included) and it can use every provider you added: when one is busy, at a limit you set, or
down, the request goes to the next one.

**Why you'll love it**
- One base URL and one key for every provider, instead of a key in every app.
- Named models such as `skydock/fast` or `skydock/smart` that try several providers in order.
- Limits and budgets per provider, so a script can't run up a bill or burn a free tier.
- Works with local models (Ollama, LM Studio) too, and `skydock/local` keeps a request on your Mac.

In SkyDock this is **Settings → AI → Models**: your providers, their keys and default models,
routes and limits. SkyDock's own [chats with a model](agent-hub.md#start-a-chat) (no folder) and
Quick Ask use them directly. The gateway is the same models shared with other apps, through an
address that's off until you switch on **Share with apps on this Mac** under **Let other apps
use these models**. Models run in SkyDock's agent service, so turn on the
[Agent Hub](agent-hub.md) (**Run agents from SkyDock**) first.

<p align="center"><img src="images/settings-gateway.png" width="680" alt="SkyDock Settings, AI page, Models: providers and routes"></p>

## Set it up

1. Open **Settings → AI → Models**, click **Add Provider** and pick yours. Paste its API key
   when asked; SkyDock lists its models. To pick the model it uses by default, choose **Choose
   Default Model…** from the provider's **⋯** menu and search the list.
2. Under **Let other apps use these models**, switch on **Share with apps on this Mac**.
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

## Claude Code, Codex, Gemini CLI and other apps

The gateway also speaks Anthropic's Messages API (`POST /v1/messages`), so Claude Code, the
Anthropic SDKs and other Anthropic apps can use it. For Claude Code, the base URL has no `/v1`:

```sh
export ANTHROPIC_BASE_URL=http://127.0.0.1:4141
export ANTHROPIC_AUTH_TOKEN=$SKYDOCK_KEY        # your gateway key
claude
```

Claude Code then asks for its own model names, such as `claude-sonnet-4-6`, which go to every
provider that lists that model (your Anthropic provider, after **Refresh Models**). To use a
route or another provider instead, name it, and name one for Claude Code's background tasks
(session titles and the like) too:

```sh
export ANTHROPIC_MODEL=skydock/smart
export ANTHROPIC_DEFAULT_HAIKU_MODEL=skydock/fast
```

What reaches each provider:

- **Claude models** get the request exactly as it came, with its `anthropic-*` headers, so
  thinking, prompt caching, PDFs and Claude's own tools work. Claude's errors come back word for
  word, so Claude Code can recover from them on its own.
- **Other providers** get the request as Chat Completions: text, images and your tools. SkyDock
  turns the answer, streamed or not, back into Anthropic's format. Thinking and Claude's own
  tools (such as web search) are left out, and PDFs need a Claude model.

`POST /v1/messages/count_tokens` answers with a rough count (about four characters a token).

The gateway also speaks OpenAI's Responses API (`POST /v1/responses`), which Codex uses. OpenAI
gets those requests exactly as they came; other providers get them as Chat Completions
(reasoning and OpenAI's own tools, such as web search, are left out), and their answers come
back as Responses. Tools Codex declares inside the request (`additional_tools`, grouped in
namespaces) reach the model too, and calls come back under their own name and namespace.
SkyDock keeps no answers, so send the whole conversation each time (Codex does) rather than
`previous_response_id`. In Codex's `config.toml`:

```toml
model_provider = "skydock"
model = "skydock/smart"

[model_providers.skydock]
name = "SkyDock gateway"
base_url = "http://127.0.0.1:4141/v1"
env_key = "SKYDOCK_KEY"           # the environment variable holding your gateway key
wire_api = "responses"
```

The gateway also speaks Google's Gemini API (`POST /v1beta/models/<model>:generateContent`,
`:streamGenerateContent` and `:countTokens`), which Gemini CLI and Antigravity CLI use. Every
provider gets these requests in its own format; tool calls, images and JSON answers carry over.
Point a Gemini client at the gateway with two variables:

```sh
export GOOGLE_GEMINI_BASE_URL="http://127.0.0.1:4141"
export GEMINI_API_KEY="<your gateway key>"
```

These clients call several models of their own, which your providers may not list. To send
all of them to one of yours, name it in the address: `http://127.0.0.1:4141/model/skydock%2Fsmart`
(the model with `/` written `%2F`). Antigravity also needs `"modelProvider": "gemini"` in its
settings.

Gemini 3 models want each tool call's thought signature back on the next turn. Gemini clients
send it themselves; for Codex the gateway keeps it in the call's id. A call that arrives
without one gets Google's stand-in (`skip_thought_signature_validator`), which Google accepts
but says can make answers a little worse.

To run SkyDock's own agent chats this way (Claude Code, Codex, Gemini CLI or Antigravity), set
**Settings → AI → Agents → Chats sign in with** to **SkyDock's models**
([more](agent-hub.md#subscription-or-api-key)).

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
list, and the first model is the provider's default. OpenRouter lists its newest model first,
so for OpenRouter SkyDock starts with its Auto router (`openrouter/auto`) instead, and for
Google with its current Flash (`gemini-flash-latest`). To change the
default, choose **Choose Default Model…** from the provider's **⋯** menu and search for the
model (on OpenRouter, `free` finds the models that need no credits). OpenRouter's `:batch`
models aren't listed: its chat API doesn't take them. Neither are Google's models that can't
chat (speech, embeddings, images, video and music).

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

- **Busy (429), out of credits (402), no such model (404, for example one the provider
  retired), a server error, no answer in time, or unreachable**: the next model in the route
  answers. A 429 also pauses that provider for as long as it asked
  (`Retry-After` or its rate-limit headers). On OpenRouter and Google, which limit models one
  by one, only the model that got the 429 pauses, so a route such as
  `skydock gateway route auto google/gemini-flash-latest google/gemini-3.5-flash-lite` still
  reaches Flash Lite when Flash is busy. A route named `auto` takes the place of **Auto**.
- **At one of your limits, or missing its key**: skipped without being asked.
- **Anything else** (a bad request or a wrong key): the error comes back straight away,
  because another provider wouldn't do better.
- **Once text starts arriving**, the answer comes from that provider alone. If its stream
  breaks, the stream ends with an error rather than switching mid-sentence.

If every provider is at a limit, the gateway answers 429 with `Retry-After`.

SkyDock's own chats and Quick Ask ask for answers of up to 8,192 tokens. Some providers
(OpenRouter among them) set aside the cost of the longest possible answer before answering,
so this limit keeps a short question from needing more credits than you have.

Each answer says who gave it in the `X-SkyDock-Provider` and `X-SkyDock-Model` headers.

## Limits and budgets

For each provider (**Edit…** in Settings, or `skydock gateway limits`): requests a minute and a
day, tokens a minute and a day, and a budget a day and a month. Request and token limits count
the last minute and the last 24 hours; budgets follow your calendar day and month. Set them a
little under your plan's own limits.

Budgets need a price: give the default model's price per million tokens in **Edit…**, or
`skydock gateway price <provider> <model> <input> <output>`. When a provider doesn't report
token counts, SkyDock estimates them (about four characters a token) and marks them with `~`.

## Usage

**Settings → AI → Models → Usage** shows what went through the gateway in the last 24 hours, 7
days or 30 days: requests (and how many failed), tokens in and out, cost, and speed (time to
the first token and tokens a second). A bar for each hour or day shows when, and each provider
gets a line, with its models when you hover it. It counts everything: apps using the address,
SkyDock's chats with a model, Quick Ask, and agents signed in with **SkyDock's models**.

<p align="center"><img src="images/gateway-usage.png" width="560" alt="The Usage section: the period picker, tiles for requests, tokens, cost and speed, a bar a day for the last week, and a line for each provider"></p>

With the menu bar icon on, the last 24 hours' cost (or the number of requests, when no model
has a price) shows next to it, and its menu has the full line; switch that off under **Usage**.
From Terminal: `skydock gateway usage 7d`.

Costs only count models with a price (see [Limits and budgets](#limits-and-budgets)). The
report comes from the same 35-day log as everything else here, so it never sees a message.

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
| `POST /v1/chat/completions` | OpenAI format. Streaming (`"stream": true`) or not, tools, images, `stream_options.include_usage` |
| `POST /v1/messages` | Anthropic format. Streaming or not, tools, images; everything else for Claude models |
| `POST /v1/messages/count_tokens` | A rough count of a Messages request |
| `POST /v1/responses` | OpenAI's Responses format. Streaming or not, tools (function and custom), images; everything else for OpenAI models |
| `POST /v1beta/models/<model>:generateContent` | Google's Gemini format; `:streamGenerateContent?alt=sse` streams. Tools, images, JSON answers |
| `POST /v1beta/models/<model>:countTokens` | A rough count of a Gemini request |
| `GET /v1/models` | Routes and every `provider/model` |

Any endpoint can start with `/model/<model>` (the model with `/` written `%2F`, such as
`/model/skydock%2Fsmart/v1/responses`): every request through it goes to that model, whatever
model the request names. That's how SkyDock points Codex, Gemini CLI and Antigravity, which ask
for models of their own, at the model you picked.

The key goes in `Authorization: Bearer …`, `x-api-key` or `x-goog-api-key`. `skydock gateway help` lists the
Terminal commands.
