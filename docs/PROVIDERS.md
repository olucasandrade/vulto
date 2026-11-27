# Providers

Two backends share one picker.

| Kind | When | Key |
| --- | --- | --- |
| ACP | Terminal composer and failure prompts. The child process is the client of record. | Not stored by Raio for OpenCode's free models. |
| HTTP | One-shot messages in the composer, with the same transport available to completion features. | macOS Keychain, service `sh.raio.app`. |

`ModelBadge` is `free`, `key`, or `plan`. The picker groups free and key-based models and lists other ACP models under their agent. ACP agents may use credentials configured outside Raio. Raio still does not have an account system.

## Design notes

The composer should feel like a local assistant that can use a free model immediately and a paid model when the user pastes a key. That split is the idea worth taking from OpenBot: providers are data, the chat UI is one, tools are approved in the UI, and a key never sits in a source file. The implementation here is `HTTPPresets` plus `AgentCatalog` plus `SecretStore`. OpenBot's repository is not a dependency and its source is not copied.

## HTTP presets

`HTTPProviderPreset.chatCompletionsURL` appends `/chat/completions` to the base URL. Bodies are OpenAI Chat Completions: `model`, `messages`, `stream: true`, optional `tools`. Auth header is `Authorization: Bearer <key>` unless a preset adds something else.

Streaming events `HTTPProvider.parseSSE` understands:

- `data: {"choices":[{"delta":{"content":"..."}}]}` yields `.delta`
- a `delta.tool_calls` entry yields `.toolCall`
- an optional `usage` object with prompt and completion tokens yields `.usage`
- `data: [DONE]` yields `.done`

## Model usage

Raio records each HTTP attempt and ACP prompt for the selected model on this Mac, including autocomplete and commit drafts. HTTP fallbacks count under the model actually called. Raio uses the selected model label for routing aliases and records an agent’s default separately when it exposes no model ID. Reported HTTP input and output token counts are included when the provider supplies both. ACP context-window snapshots describe session state and are excluded from token totals. Raio stores counts and model labels locally, and Settings can turn local tracking off.

### OpenRouter

- Base URL: `https://openrouter.ai/api/v1` (verified at https://openrouter.ai/docs/guides/features/compatibility).
- Keychain account: `provider.openrouter`.
- Extra headers, optional: `X-OpenRouter-Title: Raio`, `HTTP-Referer: https://raio.sh`.
- Model ids are `author/model`. A model whose id ends in `:free` gets badge `free`.
- The chat route returned HTTP 401 for a dummy key. An authenticated OpenRouter completion requires a user-provided key.
- Rate limit: HTTP 429. `ModelRegistry.fallback` hops once to the next id in `fallbackIDs`.

### Groq

- Base URL: `https://api.groq.com/openai/v1` (verified at https://console.groq.com/docs/openai).
- Keychain account: `provider.groq`.
- No free-forever tier to advertise. Badge `key`.
- 429 and 5xx use the same one-hop fallback.

### Gemini API

- Base URL `https://generativelanguage.googleapis.com/v1beta/openai`. The documented chat route returned HTTP 400 for the M2 dummy-key POST. [Google’s OpenAI compatibility docs](https://ai.google.dev/gemini-api/docs/openai)
- Keychain account: `provider.gemini`.
- Badge `key`.

### DeepSeek

- Base URL `https://api.deepseek.com`. Both the root and `/v1` chat routes returned HTTP 401 for the M2 dummy-key POST. [DeepSeek’s API docs](https://api-docs.deepseek.com/)
- Keychain account: `provider.deepseek`.
- Badge `key`.

### OpenCode paid

- Base URL: `https://opencode.ai/inference/openai/v1` (verified on https://opencode.ai/docs/zen).
- Chat URL the preset builds: `https://opencode.ai/inference/openai/v1/chat/completions`.
- Keychain account: `provider.opencode`.
- This is for a real OpenCode Go or Console key. It is not the free Zen path.
- The Zen page says free-tier chat models require the OpenCode client. Use paid models or Go from other clients. `HTTPProvider` must reject a model id that ends in `-free` or equals a known free id, even if a key is present.
- The picker offers Kimi K3, which the vendor lists on `/chat/completions`. Other paid models may use a different protocol. [OpenCode Console models](https://opencode.ai/docs/console/models/)

### Custom

- Enter an HTTPS base URL and model ID from Configure Custom Endpoint in the model picker. For a server on this Mac, HTTP is also supported on loopback. Settings store the URL and model ID.
- Keychain scopes the custom key to that base URL. Changing the base URL requires a key for the new endpoint.
- The same Bearer header and SSE parser handle custom endpoints.

## Model registry

`ModelDescriptor` identifies the model in the picker and stores a separate wire ID when provider entries need disambiguation. OpenCode supplies current free choices from the session's model config option. HTTP choices use the preset catalog and any configured custom endpoint. Codex appears disabled in the Plan section.

`ModelPreferenceStore` remembers the last selection per directory in `~/Library/Application Support/Raio/model-preferences.json`. It stores identifiers only.

HTTP streams SSE as it arrives. Raio retries once using the configured fallback after HTTP 429 or 5xx. HTTP 401 reports a rejected key. Missing keys are detected before the request and open the provider key prompt. The transport redacts messages and rejects redirects before another endpoint receives a request.

## Free models via OpenCode

Verified on the Zen page, 2026-11-26. Ids are `opencode/<id>`. The page changes. M1 should prefer the live `configOptions` list and only use this as the first-run default.

Free ids seen on that page:

- `big-pickle`
- `tidepool-alpha-free`
- `seaglass-alpha-free`
- `iceman-free`
- `deepseek-v4.1-flash-free`
- `beam-free`
- `flint-40b-free`
- `hy4-flash-free`
- `mimo-v2.6-flash-free`
- `nemotron-3.5-lightning-free`
- `nemotron-3.5-super-vl-free`

`opencode auth login` is for providers that ask for an account. It is not required for these models when the real binary makes the request.

## What not to do

- Do not send traffic to a free OpenCode model from `URLSession`.
- Do not copy `User-Agent` from the OpenCode binary.
- Do not log the Bearer token. `SecretRedactor` on a debug print of the request is still required, because the body can contain a secret the user typed.
- Do not store the key in `settings.json`, `UserDefaults`, or the Ghostty config.

## Plan percentages in Settings

Usage puts connected sources and their quota availability in one place. Codex uses app-server rate limits. The OpenCode Go usage endpoint is queried only when an OpenCode key is saved in Raio’s Keychain entry. OpenCode’s keyless free models do not provide plan percentages. Antigravity and Kimi show quota in their CLI’s `/usage` view. Cursor shows quota in its account settings. Raio displays a percentage only when a provider supplies one.
