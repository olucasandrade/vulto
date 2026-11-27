# Vulto agent guide

You are implementing Vulto, a personal macOS terminal. The owner is Lucas (GitHub `olucasandrade`). He will run the app on an M2 MacBook Air, 16 GB, macOS arm64. You do the coding. He does not want a second product designed out from under him.

If a milestone file conflicts with this file, this file wins on rules and the milestone wins on the task list. If either conflicts with a pinned upstream file, the upstream file wins and you update the docs in the same change.

## Vision

Vulto should feel like Ghostty and add only what Ghostty lacks:

1. An agent composer integrated into the terminal window. Free models and bring-your-own-key models. The agent is not a CLI the user has to look at. OpenBot is the product reference, not a code donor.
2. Autocomplete at the shell prompt.
3. A ⌘P quick-open palette.
4. Later: command blocks, secret redaction on everything that leaves the machine, an AI commit message.

The terminal surface is Ghostty's. Colors, fonts, cursor, padding, and keybindings come from the user's Ghostty config. Vulto does not invent a second theme format.

## Non-goals

- Accounts, login walls, cloud sync, teams, shared drives, telemetry, crash upload.
- Windows and Linux builds of the app. The Swift packages must keep building on Linux because CI runs there.
- A new renderer. Do not draw cells yourself.
- Calling OpenCode's free-model HTTP API, or sending an `opencode/...` User-Agent from Vulto. Free models are reached by running the real `opencode` binary. See Security.
- Copying [cmux](https://github.com/manaflow-ai/cmux) (GPL-3.0) or [OpenBot](https://github.com/nightly-labs/OpenBot) (noncommercial). Read them only to learn the shape of a feature. Implement from Ghostty's MIT sources, the ACP spec, and this repo.
- Heavy dependencies. Ask before adding one. Prefer Foundation, SwiftUI, AppKit, Security, Observation, and `os.Logger`.

## Architecture

```mermaid
flowchart LR
  subgraph app [Vulto.app macOS]
    UI[SwiftUI window]
    Surface[TerminalSurface]
  end
  subgraph packages [Swift packages Linux and macOS]
    Core[VultoCore]
    Agent[VultoAgent]
    Complete[VultoComplete]
    Palette[VultoPalette]
    Secrets[VultoSecrets]
  end
  UI --> Surface
  UI --> Agent
  UI --> Complete
  UI --> Palette
  Surface --> Kit[GhosttyKit.xcframework]
  Kit --> Config["User Ghostty config"]
  Agent --> ACP["opencode acp and other ACP agents"]
  Agent --> HTTP["OpenAI-compatible HTTPS"]
  Agent --> Secrets
  HTTP --> Keychain[macOS Keychain]
  Secrets --> Keychain
```

GhosttyKit exists only on the Mac, after `scripts/build-ghosttykit.sh`. The packages do not import it. The app talks to a `TerminalSurface` protocol. M0 provides the Ghostty implementation.

### Dependency rules

| Module | May import | Must not import |
| --- | --- | --- |
| `VultoCore` | Foundation | Anything else in this repo |
| `VultoSecrets` | `VultoCore` | Agent, Complete, Palette, AppKit |
| `VultoPalette` | `VultoCore` | Agent, Complete, Secrets |
| `VultoComplete` | `VultoCore` | Agent, Palette, Secrets |
| `VultoAgent` | `VultoCore`, `VultoSecrets` | Complete, Palette, AppKit |
| `App/` | All five libraries, AppKit, SwiftUI | Must not be part of `Package.swift` |

The app is the only place that wires a completion request to an HTTP model. `VultoComplete` returns local suggestions. It does not call a model.

Codex is not an ACP agent. `AgentCatalog` marks it `codexAppServer`. Do not point `ACPClient` at `codex app-server`.

## Coding

- Swift 6 language mode. `SWIFT_STRICT_CONCURRENCY` is `complete` on the app target.
- No force unwraps, no `try!`, no `as!`. `preconditionFailure` is reserved for a static string that cannot be invalid, such as a URL literal in `StaticURL`.
- Process pipes and JSON-RPC reads live in an actor (`ACPClient`, `ProcessTransport`). Do not read a `FileHandle` from a SwiftUI view.
- Log with `VultoLog` in the packages. It forwards to `os.Logger` (subsystem `sh.vulto.app`) when `OSLog` exists. In the app, use the same subsystem and a short category (`app`, `surface`, `agent`, `complete`, `palette`).
- Public structs need public initializers. Swift's synthesized memberwise init is internal.
- Keychain code stays inside `#if os(macOS) && canImport(Security)`. Linux CI compiles `InMemorySecretStore` only.
- `URLSession` and `URLRequest` need `import FoundationNetworking` on Linux. Do not store a session on a `Sendable` struct unless you have checked that it is `Sendable` on both platforms. The scaffold builds the `URLRequest` and parses SSE. M2 performs the network call.
- Comments explain a constraint a reader would otherwise violate. They do not narrate the next line.
- Format with SwiftFormat (`.swiftformat`). Lint with SwiftLint (`.swiftlint.yml`) when it is installed. CI does not run either. CI runs `swift test` on `ubuntu-24.04` (Swift 6.2.3 from swift.org) and `macos-latest`. Do not switch the Linux job to `ubuntu-latest`: that label is Ubuntu 26.04, `swift-actions/setup-swift` rejects it, and Swift 6.2.3 has no 26.04 toolchain.

## Build, run, test

XcodeGen, not Tuist. One `project.yml`, `brew install xcodegen`, no project cache and no extra manifest graph. The libraries are already a Swift package. Tuist would be a second build system for a single personal app. Do not commit `Vulto.xcodeproj`. It is gitignored. `scripts/dev.sh` regenerates it.

```sh
swift test                 # packages, Linux and macOS
bash scripts/bootstrap.sh  # Mac toolchain check
bash scripts/build-ghosttykit.sh
bash scripts/dev.sh        # Mac: xcodegen + xcodebuild + swift test
```

Pin:

| Thing | Value |
| --- | --- |
| Ghostty | tag `v1.4.0`, commit `83fb95624b0439ee660c2679b43b38c8b63769cd` |
| Zig | `0.17.0` exactly, until a `0.17.x` patch is shown to build this commit |
| Bundle id | `sh.vulto.app` |
| Product name | `Vulto` |
| Display name | `Vulto` |
| Deployment | macOS 14.0, arm64 first |
| OpenCode fallback zip | `v1.19.6` `opencode-darwin-arm64.zip`, sha256 `c0be3f34dde2fdcb31b25120f303c6ed5b69b828f16e5e0fbecff21a882adda1` |

Ghostty is a submodule at `third_party/ghostty`, not a binary in git. The xcframework is large, macOS-only, and reproducible from the pin, so it stays in `Vendor/` and is gitignored. A release tarball (`https://release.files.ghostty.org/1.4.0/ghostty-1.4.0.tar.gz`) is the fallback if a git checkout is missing a generated file. That tarball is not the GitHub "Source code" asset. Do not pin Ghostty 1.3.1: its `wuffs` hash does not match the tarball Zig fetches (ghostty-org/ghostty discussion 14160). v1.4.0 vendors `pkg/wuffs` as a path dependency.

## How to add a provider or an ACP agent

HTTP preset: add a value to `HTTPPresets.all` in `Sources/VultoAgent/HTTPProvider.swift` and a `KeychainAccount` constant. Base URL, auth header, and free-model note go in `docs/PROVIDERS.md` in the same commit. No key in source.

ACP agent: add an `ExternalAgent` to `AgentCatalog.builtins` only after `the-binary --help` on a Mac shows the flag. Gemini's current doc is `gemini --acp` (`docs/cli/acp-mode.md` in google-gemini/gemini-cli). Older builds used `--experimental-acp`. Qwen has been seen as both `qwen --acp` and `qwen --experimental-acp`. If `--help` disagrees with the catalog, the binary wins and you update the catalog.

Codex stays `codex app-server`. A different client. See `docs/ACP.md`.

## Security

- API keys live in the macOS Keychain, service `sh.raio.app` for compatibility across the rename, accounts in `KeychainAccount`. Nowhere else.
- `SecretRedactor` runs on text before it is sent to any model, written into a log, or shown in a UI that might be copied into a prompt. M6 makes this universal. Do not wait until M6 to redact a new network call.
- Literal secrets shorter than 8 characters are ignored so a test value like `short` cannot eat ordinary words.
- Never set `User-Agent` to an OpenCode string. Never call `https://opencode.ai/zen` or the free model ids on `https://opencode.ai/inference` from `HTTPProvider`. The paid OpenCode preset is only for a real Console or Go key stored in the Keychain.
- `opencode acp` sets `OPENCODE_CLIENT=acp` itself (`packages/opencode/src/cli/cmd/acp.ts`). Vulto does not set that variable to unlock anything.
- Spawn the agent with a hidden `Process`. Stdout is protocol. Stderr is logs. Do not attach the child to the terminal view.
- Permission requests default to a visible Approve / Deny. Do not auto-approve file writes or shell commands.
- Do not send environment dumps, `~/.zsh_history` wholesale, or `.env` files to a model. The AI completion pass receives the redacted prefix, directory, and up to four redacted completed commands from that directory. After a successful staging command, it may also receive up to twelve redacted staged paths as naming hints. Keep diffs, command output, and the secret store out of background requests.

## Git

- Small commits. Subject in the imperative, body says why.
- Do not commit `.xcodeproj`, `Vendor/GhosttyKit.xcframework`, `.build`, or secrets.
- One milestone per PR once implementation starts. This scaffold is the exception: it lands the empty structure and the docs together.
- Definition of done is below. A milestone is not done because the code compiles.

## Definition of done

- `swift test` passes.
- On a Mac, after M0, `scripts/dev.sh` produces an arm64 `Vulto.app` that opens.
- New behavior has a unit test, or a manual QA step in the milestone file when it is UI or Ghostty.
- Docs that describe the behavior were updated in the same change.
- No new dependency without a yes from Lucas.
- The previous milestone's window still launches.

## Working a milestone

1. Read this file and the milestone prompt.
2. Write a short plan that lists every file you will create or edit. Stop there if the list includes a new package, a new language, or a network service.
3. Implement only that milestone.
4. Run `swift test`. On a Mac, also run the milestone's manual QA.
5. Update the status table in `README.md` if the user-visible state changed.

Milestone prompts:

- [docs/milestones/M0.md](docs/milestones/M0.md) Ghostty surface
- [docs/milestones/M1.md](docs/milestones/M1.md) OpenCode and ACP agents
- [docs/milestones/M2.md](docs/milestones/M2.md) Keys, HTTP, model picker
- [docs/milestones/M3.md](docs/milestones/M3.md) ⌘P
- [docs/milestones/M4.md](docs/milestones/M4.md) Autocomplete
- [docs/milestones/M5.md](docs/milestones/M5.md) Settings, Homebrew, landing page
- [docs/milestones/M6.md](docs/milestones/M6.md) Blocks, redaction, commit message

## Where the facts came from

Checked against upstream on 2026-11-26. Re-check before you depend on a symbol.

- Ghostty `v1.4.0` `build.zig.zon`, `include/ghostty.h`, `src/build/Config.zig`, `src/build/GhosttyXCFramework.zig`, `src/os/resourcesdir.zig`, `macos/Sources/Ghostty/`.
- https://opencode.ai/docs/cli/acp/ and https://opencode.ai/docs/zen
- https://agentclientprotocol.com/protocol/v1/schema and the prompt-turn page
- https://learn.chatgpt.com/docs/app-server for Codex
- Gemini CLI `docs/cli/acp-mode.md`, Cline `docs/usage/acp.mdx`, Goose `goose acp`
- Groq and OpenRouter OpenAI-compatibility docs for those two base URLs

Anything still marked `TODO(verify)` in the docs is unverified. Do not invent the missing symbol. Open the file the note names.
