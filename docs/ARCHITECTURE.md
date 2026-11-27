# Architecture

Vulto is a macOS app plus five Swift packages. The app is the only target that can see AppKit, SwiftUI, and GhosttyKit. The packages are what `swift test` runs on Linux.

```mermaid
flowchart TB
  Window[MainWindowView]
  Surface[TerminalSurface]
  Panel[AgentPanelView]
  Ask[InlineAskView]
  Quick[PaletteView]
  Window --> Surface
  Window --> Panel
  Window --> Ask
  Window --> Quick
  Surface --> Ghostty[GhosttySurface]
  Ghostty --> CAPI["ghostty.h"]
  Panel --> Session[AgentSession]
  Session --> Client[ACPClient]
  Client --> Transport[ProcessTransport]
  Transport --> OpenCode["opencode acp"]
  Panel --> Registry[ModelRegistry]
  Registry --> HTTP[HTTPProvider]
  HTTP --> Secrets[SecretStore]
  Quick --> Fuzzy[FuzzyMatcher]
  Surface --> History[HistoryRanker]
  History --> Redactor[SecretRedactor]
```

## Modules

### VultoCore

Paths, settings, logging, and where the OpenCode binary lives.

- `Vulto.bundleIdentifier` is `sh.vulto.app`. `Vulto.version` is the scaffold version.
- `VultoSettings` is the JSON file at `~/Library/Application Support/Vulto/settings.json`. `SettingsStore.load` returns defaults when the file is missing.
- `VultoPaths.ghosttyConfigCandidates(home:xdgConfigHome:)` lists the four files Ghostty documents, XDG first, then `~/Library/Application Support/com.mitchellh.ghostty/`. The current name is `config.ghostty`. `config` is the pre-1.2.3 name. The list is for the UI. The library loads config itself through `ghostty_config_load_default_files`. Do not parse the file in Swift to theme the terminal.
- `VultoPaths.applicationSupport(home:)` and `agentsDirectory(home:)` use `~/Library/Application Support/Vulto/` for new installations. If that folder is absent and the original `~/Library/Application Support/Raio/` folder exists, Vulto keeps using the original data.
- `OpenCodeLocator.locate(pathHit:home:fileExists:)` checks a PATH hit, then `~/.opencode/bin/opencode`, then `Application Support/Vulto/agents/opencode-<version>/opencode`.
- `PinnedBinary` holds the fallback zip URL and sha256.
- `VultoLog.debug/info/error` is the package logger.

### VultoSecrets

- `SecretStore` with `save`, `load`, `delete`.
- `InMemorySecretStore` for tests and for the Linux build.
- `KeychainSecretStore` only when `os(macOS)` and `Security` import. The stable service `sh.raio.app` preserves existing keys across the rename. Accessible after first unlock. `load` returns nil for a missing item.
- `KeychainAccount` names: `provider.openrouter`, `provider.groq`, `provider.gemini`, `provider.deepseek`, `provider.opencode`, `provider.custom`, plus `provider.custom.<id>`.
- `SecretRedactor.redact(_:)` replaces assignment-style secrets, PEM blocks, and a few well-known token shapes with `[REDACTED]`. Extra literals must be at least 8 characters.

### VultoAgent

JSON-RPC, ACP, the process transport, the HTTP request builder, and the model list.

- `JSONValue` is a small JSON tree. Integers stay integers so request ids do not become `1.0`.
- `JSONRPCMessage` is one JSON-RPC object. `jsonrpc` is optional because Codex app-server omits it. `isRequest`, `isResponse`, and `isNotification` follow the spec: a response has an id and no method.
- `NewlineFramer` is newline-delimited JSON, not LSP `Content-Length` framing. ACP and OpenCode both use newlines. A chunk may contain a partial line. The framer keeps the tail.
- `JSONRPCTransport` is `send` plus `receiveNext`. `MemoryTransport` is the test double. `ProcessTransport` is the child process. Stderr is drained separately and redacted before logging.
- `ACPClient` is an actor. It assigns numeric ids, writes requests, and demuxes responses. It delivers updates, permissions, turn completion, and disconnection in a single ordered event stream. The composer owns user decisions. The actor bounds client-side file reads and writes to the session directory.
- `HTTPProvider.makeRequest` builds a POST to `<base>/chat/completions` with `Authorization: Bearer` from the Keychain. It throws `missingKey` rather than sending an empty header. `parseSSE` reads OpenAI-style `data:` lines. The macOS transport streams SSE with URLSession.
- `ModelRegistry` remembers the last model id per project directory and walks `fallbackIDs` after HTTP 429 or any status >= 500.
- Custom ACP executables and their startup priority are saved in Vulto Settings. The native Codex app-server uses its own protocol.
- `ModelUsageStore` keeps request totals and reported HTTP token totals in local Application Support.

### VultoComplete

- `HistoryParser` reads zsh extended history (`: <unix>:0;<command>`), bash history with `#<unix>` timestamps, and fish's YAML-like history (`- cmd:`, `when:`, `paths:`).
- `HistoryRanker.rank` groups by command string. See [AUTOCOMPLETE.md](AUTOCOMPLETE.md) for the formula. It is the formula in `History.swift`.
- `CompletionSpec` is the JSON shape M4 generates from Fig specs. `CompletionSpecStore` loads one spec by command name. `CommandLineTokens.suggestions` is a whitespace split. It does not understand quotes yet. M4 replaces the splitter before relying on it.

### VultoPalette

- `FuzzyMatcher.score` is a subsequence score. Nil means the query is not a subsequence. Empty query scores 0.
- `PaletteItem` is a file, directory, branch, command, or Vulto action.
- `PaletteSearch` ranks by title. `PaletteIndex` supplies repository paths, branches, recent directories, and snippets.

### App

- `VultoApp` plus `AppDelegate`. Each window has a `WindowSession` with its own terminal reference, agent session, and composer and palette state.
- The app routes ⌘↩ from the terminal to the composer, ⌃↩ from an empty prompt to a failure draft, and ⌘P to Quick Open.
- `TerminalSurface` is implemented by the AppKit view that owns the `ghostty_surface_t`. The placeholder is available in the opt-in build.

## Data flow: a prompt through ACP to OpenCode

1. When startup reaches OpenCode in the configured agent order, the app calls `OpenCodeLocator`. If it returns nil, the installer downloads the pinned zip, checks the sha256, unzips into the agents directory, and locates again. It does not fall through to HTTP.
2. `ProcessTransport` starts `opencode acp` in the terminal directory with private protocol pipes.
3. `ACPClient.initialize(clientName: "Vulto", clientVersion:)`. Capabilities advertise `fs.readTextFile` and `fs.writeTextFile`. `terminal` stays false until a milestone implements `terminal/create`.
4. `newSession(cwd:)` with an absolute path. OpenCode rejects a relative cwd. The result's `configOptions` entry `model` is the catalog.
5. `setModel(sessionID:model:)` with `opencode/big-pickle` or whichever free id the user picked. This is `session/set_config_option`, not a CLI flag. `opencode acp` has no `--model` flag.
6. `prompt(sessionID:text:)`. The text has already been through `SecretRedactor`. Context the user attached (cwd, last command output, selection) is extra `text` blocks, or a `resource` block when the bytes are already in memory. Do not attach files the user did not name.
7. While the prompt request is outstanding, the event stream yields chunks, thoughts, tool calls, plans, and permission requests. The UI submits a one-time approval or denies the permission.
8. The prompt method returns when OpenCode sends the response, including `stopReason`. Updates can arrive late (OpenCode issue 17505). The actor closes the turn when it reads the response, allowing the composer to render previously queued chunks in order and dropping later chunks with no active turn.
9. `cancel(sessionID:)` sends `session/cancel` with no id. Also answer any pending permission with `permissionCancelled()`.

## Data flow: a key-based HTTP completion

HTTP handles one-shot chat, contextual autocomplete, and commit drafts when an HTTP model is selected. ACP prompts go through the local agent process.

1. `ModelRegistry` resolves the model. An `http` model names a preset id.
2. `SecretRedactor` runs on the messages.
3. `HTTPProvider.makeRequest` loads the Keychain account and builds the POST. Missing key is an error the UI shows as "add a key", not a crash.
4. The transport parses SSE as response lines arrive. Status 429 or 5xx calls `ModelRegistry.fallback(after:status:)`. One hop, then surface the error. Do not loop.
5. The free OpenCode models are not in this path.

## Data flow: autocomplete

1. Shell integration (OSC 133) tells the surface whether the cursor is in the prompt and what the prompt line is. Until that signal exists, do not draw ghost text. M4 documents the hook.
2. `HistoryRanker` over zsh, then bash, then fish. Budget: the local list is ready in under 30 ms on the M2.
3. If the first token is a known command, `CommandLineTokens.suggestions` offers subcommands and flags from the JSON spec.
4. Optional AI suggestion: 300 ms after the last keystroke, one short HTTP call to a cheap model, redacted prefix only. Accept with Right Arrow or Tab. Dismiss with Escape or another keystroke.

## Data flow: ⌘P

1. ⌘P sets `WindowSession.paletteVisible`.
2. The query goes to `PaletteSearch`.
3. Enter on a file inserts a path or opens it (M3 decides and writes it down). Enter on a directory sends `cd` to the surface. Enter on a branch checks it out. Enter on an action runs the action.
4. File listing respects `.gitignore`. Ranking stays on the main actor only for the rows on screen. The walk of the repo happens off the main actor.

## Concurrency

`ACPClient` and `ProcessTransport` are actors. Views subscribe to `AsyncStream`s and hop to `MainActor` before touching `WindowSession`. Do not call `ghostty_*` off the main thread. Ghostty's own `wakeup` callback schedules `ghostty_app_tick` with `DispatchQueue.main.async`. Match that.

## Error handling

- JSON that is not a line of JSON-RPC fails the framer and the client surfaces "the agent spoke garbage", then stops the child. Do not retry forever.
- ACP error objects become `ACPDecodeError.agentError`. Code `-32601` on `session/set_config_option` means that OpenCode build is too old. Tell the user to upgrade. Do not write `opencode.json` to switch models.
- A dead child is `ProcessTransportError.processExited`. The panel offers Restart. It does not respawn in a loop.


## Command blocks and commit drafting

The zsh hook reports command start and exit status over the local prompt pipe. The terminal host reads rendered text through `ghostty_surface_read_text` and records a short, redacted output snapshot. The failure action can attach the last failed block. Terminal selections and agent replies can also be attached from the themed dialog. Ghostty continues to render the terminal cell grid.

`RedactingPrompt.make` prepares app-owned ACP text blocks and HTTP messages immediately before serialization. It replaces known Keychain and sensitive environment values. Block capture also learns literal values from explicit shell exports. The Git staged-diff query excludes dotenv and shell history files.

Draft Commit Message is available from Quick Open. It reads the staged diff, redacts before truncating, and asks the selected model for a one-line subject. The confirmation inserts a shell-quoted command at an empty prompt in the same directory. The user runs it with Return.

OpenCode runs its own tools and model calls inside the external process. Permissions cover those actions. Vulto redacts the prompts, attachments, workspace file responses, and process logs that it handles.
