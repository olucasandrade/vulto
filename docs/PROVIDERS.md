# Providers

Two backends share one picker.

| Kind | When | Key |
| --- | --- | --- |
| ACP | Side panel, inline ask. The child process is the client of record. | Not stored by Raio for OpenCode's free models. |
| HTTP | One-shot calls: ghost-text suggestion, natural language to a command. | macOS Keychain, service `sh.raio.app`. |

`ModelBadge` is `free`, `key`, or `plan`. The picker shows those words. `plan` means the user pays the vendor outside Raio (OpenCode Go, a Gemini CLI login, Codex). Raio still does not have an account system.

## Design notes

The panel should feel like a local assistant that can use a free model immediately and a paid model when the user pastes a key. That split is the idea worth taking from OpenBot: providers are data, the chat UI is one, tools are approved in the UI, and a key never sits in a source file. The implementation here is `HTTPPresets` plus `AgentCatalog` plus `SecretStore`. OpenBot's repository is not a dependency and its source is not copied.

## HTTP presets

`HTTPProviderPreset.chatCompletionsURL` strips one trailing slash and appends `/chat/completions`. Bodies are OpenAI Chat Completions: `model`, `messages`, `stream: true`, optional `tools`. Auth header is `Authorization: Bearer <key>` unless a preset adds something else.

Streaming events `HTTPProvider.parseSSE` understands:

- `data: {"choices":[{"delta":{"content":"..."}}]}` yields `.delta`
- a `delta.tool_calls` entry yields `.toolCall`
- `data: [DONE]` yields `.done`

### OpenRouter

- Base URL: `https://openrouter.ai/api/v1` (verified at https://openrouter.ai/docs/guides/features/compatibility).
- Keychain account: `provider.openrouter`.
- Extra headers, optional: `X-OpenRouter-Title: Raio`, `HTTP-Referer: https://raio.sh`.
- Model ids are `author/model`. A model whose id ends in `:free` gets badge `free`.
- Rate limit: HTTP 429. `ModelRegistry.fallback` hops once to the next id in `fallbackIDs`.

### Groq

- Base URL: `https://api.groq.com/openai/v1` (verified at https://console.groq.com/docs/openai).
- Keychain account: `provider.groq`.
- No free-forever tier to advertise. Badge `key`.
- 429 and 5xx use the same one-hop fallback.

### Gemini API

- Base URL in the scaffold: `https://generativelanguage.googleapis.com/v1beta/openai`.
- `TODO(verify)` with one curl against https://ai.google.dev/gemini-api/docs/openai before M2 ships the preset. The path must be `/chat/completions` on that OpenAI-compatible base, not `generateContent`.
- Keychain account: `provider.gemini`.
- Badge `key`.

### DeepSeek

- Base URL in the scaffold: `https://api.deepseek.com`.
- `TODO(verify)` against https://api-docs.deepseek.com/. DeepSeek documents both the root and `https://api.deepseek.com/v1`. If the root 404s, change `HTTPPresets.deepSeek` to the `/v1` form and update the test.
- Keychain account: `provider.deepseek`.
- Badge `key`.

### OpenCode paid

- Base URL: `https://opencode.ai/inference/openai/v1` (verified on https://opencode.ai/docs/zen).
- Chat URL the preset builds: `https://opencode.ai/inference/openai/v1/chat/completions`.
- Keychain account: `provider.opencode`.
- This is for a real OpenCode Go or Console key. It is not the free Zen path.
- The Zen page says free-tier chat models require the OpenCode client. Use paid models or Go from other clients. `HTTPProvider` must reject a model id that ends in `-free` or equals a known free id, even if a key is present.
- Some models are native to `/responses` or `/messages`. The Zen docs say Console translates text models across those APIs. `TODO(verify)` a paid text model on `/chat/completions` before exposing it in the picker. If translation fails, that model is not an HTTP preset. It can still be used through `opencode acp`.

### Custom

- Base URL typed by the user, stored in settings, not in the Keychain.
- Keychain account: `provider.custom` or `provider.custom.<id>` when there is more than one.
- Same Bearer header and SSE parser. No extra headers unless the user adds them in M5.

## Model registry

`ModelDescriptor` fields: `id`, `displayName`, `backend` (`acp`, `http`, `codexAppServer`), `badge`, `presetID`, `agentID`, `fallbackIDs`.

`ModelPreferenceStore` remembers the last id per project directory. `MemoryModelPreferenceStore` is the test double. M2 writes `~/Library/Application Support/Raio/model-preferences.json`.

`scaffoldDefaults` is a stand-in until M1 reads `configOptions`:

- `opencode/big-pickle` falls back to `opencode/deepseek-v4.1-flash-free`
- the reverse

Replace that list with the session's `configOptions` as soon as `opencode acp` is running. Do not keep a stale hardcoded catalog as the source of truth.

`fallback(after:status:)` returns nil unless the status is 429 or >= 500. A 401 means the key is wrong. Do not fall back. Show "key rejected".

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
