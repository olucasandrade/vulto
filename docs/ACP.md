# Agent Client Protocol in Raio

ACP is JSON-RPC 2.0, one JSON object per line, on the agent's stdin and stdout. It is not LSP framing. There is no `Content-Length` header. `NewlineFramer` in `Sources/RaioAgent/JSONRPC.swift` is the parser. A `\r\n` line ending is accepted. A chunk may split a line.

Spec: https://agentclientprotocol.com/protocol/v1/schema
Turn shape: https://agentclientprotocol.com/protocol/v1/prompt-turn

`JSONRPCMessage` treats `jsonrpc` as optional so a Codex line still decodes. ACP lines include `"jsonrpc":"2.0"`. Send it on every ACP request.

## Lifecycle

```mermaid
sequenceDiagram
  participant R as Raio ACPClient
  participant O as opencode acp
  R->>O: initialize
  O-->>R: initialize result
  R->>O: session/new
  O-->>R: sessionId + configOptions
  R->>O: session/set_config_option model
  O-->>R: selected model
  R->>O: session/prompt
  O-->>R: session/update chunks
  O-->>R: session/request_permission
  R->>O: permission result
  O-->>R: session/prompt result stopReason
```

One prompt at a time per session. A second `session/prompt` before the first returns is a protocol error. Queue it in the panel.

The client is the request side for `initialize`, `session/new`, `session/prompt`, `session/set_config_option`, `session/cancel`. The agent is the request side for `fs/read_text_file`, `fs/write_text_file`, and `session/request_permission`. Notifications (`session/update`, `session/cancel`) have no `id`.

## initialize

Raio to the agent:

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientInfo":{"name":"Raio","version":"0.0.1"},"clientCapabilities":{"fs":{"readTextFile":true,"writeTextFile":true},"terminal":false}}}
```

`protocolVersion` is the integer 1. OpenCode's ACP doc says it speaks protocol version 1.

Agent to Raio:

```json
{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentInfo":{"name":"opencode","version":"1.19.6"},"agentCapabilities":{"loadSession":false,"promptCapabilities":{"image":false,"audio":false,"embeddedContext":true}}}}
```

`agentCapabilities` is optional in our decoder. Do not crash if a field is missing. `ACPClient.initialize` returns `ACPInitializeResult`.

If the agent asks for a version we do not speak, stop and show the number. Do not guess a second version.

## session/new

```json
{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/Users/lucas/src/raio","mcpServers":[]}}
```

`cwd` must be absolute. OpenCode returns an error for a relative path.

OpenCode 2.3.0 and current ACP return `configOptions`, not a `models` field. GitHub issue anomalyco/opencode#64042: the old `models` field is gone. `ACPNewSessionResult` decodes `sessionId` and `configOptions`.

```json
{"jsonrpc":"2.0","id":2,"result":{"sessionId":"sess_abc","configOptions":[{"id":"model","name":"Model","type":"select","currentValue":"opencode/big-pickle","options":[{"value":"opencode/big-pickle","name":"Big Pickle"},{"value":"opencode/deepseek-v4.1-flash-free","name":"DeepSeek V4.1 Flash Free"}]},{"id":"effort","name":"Effort","type":"select","currentValue":"medium","options":[]}]}}
```

A new session uses the directory's default model. The picker reads `configOptions` where `id == "model"`.

## session/set_config_option

This is how Raio selects a model. There is no `--model` on `opencode acp`.

```json
{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"sess_abc","configId":"model","value":"opencode/deepseek-v4.1-flash-free"}}
```

Response is the updated option:

```json
{"jsonrpc":"2.0","id":3,"result":{"id":"model","name":"Model","type":"select","currentValue":"opencode/deepseek-v4.1-flash-free","options":[]}}
```

Error `-32601` means that binary does not implement the method. Tell the user the OpenCode build is too old. Do not try to write `opencode.json` to force a model.

## session/prompt

```json
{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_abc","prompt":[{"type":"text","text":"Explain the last command."}]}}
```

Attached context is more blocks in `prompt`, in this order: the user's words, then each attachment they checked (cwd as text, last command output as text, selection as text). Redact first.

```json
{"type":"text","text":"Working directory: /Users/lucas/src/raio"}
```

A file the user explicitly attached, when you already have the bytes:

```json
{"type":"resource","resource":{"uri":"file:///Users/lucas/src/raio/Package.swift","text":"// contents","mimeType":"text/plain"}}
```

Do not put a secret-bearing file in a resource block. Run `SecretRedactor` on `text`.

The response ends the turn:

```json
{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}
```

`stopReason` values you must handle:

| Value | UI |
| --- | --- |
| `end_turn` | Idle. |
| `cancelled` | Show that the turn was cancelled. |
| `max_tokens` | Say the reply hit the limit. Offer to continue. |
| `max_turn_requests` | Say the agent stopped because of its own tool limit. |
| `refusal` | Show the refusal. Do not retry automatically. |

## session/update

Notification. No `id`. No response.

```json
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess_abc","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"The last command "}}}}
```

`ACPSessionUpdate` decodes these `sessionUpdate` tags:

| Tag | Meaning |
| --- | --- |
| `user_message_chunk` | Echo of the user. You may ignore it if you already showed the prompt. |
| `agent_message_chunk` | Append `content.text` to the assistant bubble. |
| `agent_thought_chunk` | Append to a collapsed "thinking" section. |
| `tool_call` | Insert a card. Fields used: `toolCallId`, `title`, `status`, `kind`, `rawInput`. |
| `tool_call_update` | Patch the card with the same `toolCallId`. `status` moves `pending` to `in_progress` to `completed` or `failed`. |
| `plan` | Replace the plan list. Each entry has `content`, `priority`, `status`. |

Tool call example:

```json
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess_abc","update":{"sessionUpdate":"tool_call","toolCallId":"call_1","title":"Read Package.swift","kind":"read","status":"pending","rawInput":{"path":"Package.swift"}}}}
```

Plan example:

```json
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess_abc","update":{"sessionUpdate":"plan","entries":[{"content":"Read the manifest","priority":"high","status":"pending"}]}}}
```

OpenCode adds `_meta` on some updates. `ACPSessionNotification` keeps `meta` as `JSONValue`. Known keys, do not invent behavior for them:

- `opencode/child-session`
- `opencode/retry`
- `opencode/compaction`
- `usage_update`

Show them as a small status line if present. Do not fail decoding when they are absent.

OpenCode can emit a `session/update` after the `session/prompt` response (anomalyco/opencode#17505). Drop updates for a `sessionId` whose prompt already completed, unless a new prompt is in flight.

## session/request_permission

The agent is blocked until you respond. This is a request, so it has an `id`.

```json
{"jsonrpc":"2.0","id":9,"method":"session/request_permission","params":{"sessionId":"sess_abc","toolCall":{"toolCallId":"call_1","title":"Write Package.swift","kind":"edit","status":"pending"},"options":[{"optionId":"once","name":"Allow once","kind":"allow_once"},{"optionId":"always","name":"Always allow","kind":"allow_always"},{"optionId":"reject","name":"Reject","kind":"reject_once"}]}}
```

OpenCode's option ids are `once`, `always`, and `reject`. The ACP `kind` values are `allow_once`, `allow_always`, and `reject_once`. Match on `optionId` first. The scaffold's `respond(to:optionID:)` sends:

```json
{"jsonrpc":"2.0","id":9,"result":{"outcome":{"outcome":"selected","optionId":"once"}}}
```

Deny, and any cancel while a permission is open, sends:

```json
{"jsonrpc":"2.0","id":9,"result":{"outcome":{"outcome":"cancelled"}}}
```

The spec requires that a client which cancels a turn also cancels outstanding permission requests. `ACPClient.permissionCancelled` builds that result. Do not leave the agent blocked.

Default UI is two buttons: Approve (`once`) and Deny (`cancelled`). A third control, "Always for this session", sends `always`. Never pick `always` without a click.

## fs/read_text_file and fs/write_text_file

Only advertised because `initialize` set the flags. If you set them false, the agent must not call them.

Read request from the agent:

```json
{"jsonrpc":"2.0","id":10,"method":"fs/read_text_file","params":{"sessionId":"sess_abc","path":"/Users/lucas/src/raio/Package.swift","line":1,"limit":200}}
```

Response:

```json
{"jsonrpc":"2.0","id":10,"result":{"content":"// swift-tools-version: 6.0\n"}}
```

Write:

```json
{"jsonrpc":"2.0","id":11,"method":"fs/write_text_file","params":{"sessionId":"sess_abc","path":"/Users/lucas/src/raio/note.txt","content":"hello"}}
```

```json
{"jsonrpc":"2.0","id":11,"result":{}}
```

M1 may answer read for files inside the session cwd and refuse write until the permission card exists. A write outside the cwd is an error, not a silent success:

```json
{"jsonrpc":"2.0","id":11,"error":{"code":-32603,"message":"path is outside the session directory"}}
```

`ACPClient` does not implement these handlers yet. `readTextFileResponse` only builds the result object. M1 attaches them to the read loop.

## Cancellation

User hits Stop:

```json
{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess_abc"}}
```

No `id`. The in-flight `session/prompt` returns with `stopReason: "cancelled"`. Also cancel pending permissions.

`$cancelRequest` / `$/cancel_request` is the generic JSON-RPC cancel of one request id. OpenCode treats both that and `session/cancel` as end-of-turn. Prefer `session/cancel` so the whole session turn stops, not one stray request.

## Errors

```json
{"jsonrpc":"2.0","id":4,"error":{"code":-32602,"message":"cwd must be absolute"}}
```

| Code | Name | What Raio does |
| --- | --- | --- |
| -32700 | Parse error | Stop the child. Show the raw line in the log, not in the panel. |
| -32600 | Invalid request | Same. |
| -32601 | Method not found | See the model-option note above. |
| -32602 | Invalid params | Show `message`. |
| -32603 | Internal error | Show `message`. Offer Restart. |

## opencode acp

Checked against https://opencode.ai/docs/cli/acp/ on 2026-11-26.

- Command: `opencode acp`. No network port. The process is private to the parent. It exits when stdin closes. `ProcessTransport.stop` closes stdin and terminates.
- stdout is ACP only. Logs go to stderr. `opencode --print-logs acp` turns those logs on. Raio keeps them off unless the user enables a debug toggle. `ProcessTransport` already reads stderr so a noisy child cannot fill the pipe.
- The binary sets `process.env.OPENCODE_CLIENT = "acp"` in `packages/opencode/src/cli/cmd/acp.ts`. That is not a switch Raio sets, and it is not what unlocks free models. Free models work because the process is the real `opencode` binary. Do not call the HTTP API and do not spoof `User-Agent` or `x-opencode-client`. Issues anomalyco/opencode#42500 and #49756: a client header is not enough.
- Auth method id `opencode-login` exists for providers that need `opencode auth login`. Free Zen models through this binary do not need a Raio-held key. If the agent sends an auth request, show its URL. Do not scrape tokens.
- Model ids look like `opencode/big-pickle`. The catalog is the `model` config option on the session, refreshed from https://opencode.ai/docs/zen when the list changes. The scaffold's fallback pair is `opencode/big-pickle` then `opencode/deepseek-v4.1-flash-free`.
- Pin for the fallback download: GitHub release `v1.19.6`, asset `opencode-darwin-arm64.zip`, sha256 `c0be3f34dde2fdcb31b25120f303c6ed5b69b828f16e5e0fbecff21a882adda1`, size 64493115. `TODO(verify)`: `opencode --version` on the Mac may print a different number than the git tag. Trust the binary you spawn. Re-pin the zip only when you also update `PinnedBinary` and the test that checks the digest length.

Locate, in order: `which opencode`, `~/.opencode/bin/opencode`, `~/Library/Application Support/Raio/agents/opencode-v1.19.6/opencode`.

## Other ACP agents

| Program | Invocation | Note |
| --- | --- | --- |
| Gemini CLI | `gemini --acp` | Documented in `docs/cli/acp-mode.md`. Older builds used `--experimental-acp`. `TODO(verify)` with `gemini --help` on the Mac. |
| Goose | `goose acp` | https://block.github.io/goose/docs/guides/acp-mode |
| Qwen Code | `qwen --acp` | `TODO(verify)`. acpx uses `--acp`. Another doc uses `--experimental-acp`. |
| Cline | `cline --acp` | https://docs.cline.bot/usage/acp. `npx cline --acp` is the same binary. |

Add one to `AgentCatalog` only after `--help` matches. They all go through `ACPClient`. They do not get OpenCode's free models.

## Codex app-server

Not ACP. Docs: https://learn.chatgpt.com/docs/app-server and `codex-rs/app-server` in the Codex repo.

- Spawn `codex app-server`.
- Lines are JSON-RPC shaped but omit `"jsonrpc":"2.0"`. `JSONRPCMessage` already decodes that.
- Order: `initialize` request, then an `initialized` notification, and only then anything else.
- `thread/start`, then `turn/start`. Notifications: `turn/started`, `item/*`, `turn/completed`.
- A separate backend, `AgentProtocolKind.codexAppServer`. Do not reuse `ACPClient` without a translation layer. An optional npm adapter `@agentclientprotocol/codex-acp` exists. Raio does not use it. The native protocol is the one to implement, later, behind the protocol enum.

Example of a Codex line, so the decoder stays honest:

```json
{"id":1,"method":"initialize","params":{}}
```

`TODO(verify)` the exact `initialize` params against the current app-server schema before M2 or whenever Codex is actually wired. The catalog entry is a placeholder until then.
