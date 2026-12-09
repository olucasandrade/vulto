# Vulto agent guide

Vulto is a non-commercial macOS terminal maintained by Lucas Andrade. Use Ghostty for terminal rendering and configuration. Vulto adds an agent composer, shell autocomplete, Quick Open, and Quick Terminal. Keep changes focused on the requested behavior. When a pinned upstream source disagrees with this guide, verify the source and update the guide in the same change.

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

GhosttyKit exists only on the Mac, after `scripts/build-ghosttykit.sh`. The packages do not import it. The app talks to a `TerminalSurface` protocol.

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
- `URLSession` and `URLRequest` need `import FoundationNetworking` on Linux. Do not store a session on a `Sendable` struct unless you have checked that it is `Sendable` on both platforms.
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
| Deployment | macOS 14.0, arm64 development host, arm64 and x86_64 release DMGs |
| OpenCode Intel fallback zip | `v1.19.6` `opencode-darwin-x64-baseline.zip`, sha256 `5f08d3f7d7555fdef8025f57aef89c5bc2448460827d4e225f815a308ce6976b` |
| OpenCode Apple silicon fallback zip | `v1.19.6` `opencode-darwin-arm64.zip`, sha256 `c0be3f34dde2fdcb31b25120f303c6ed5b69b828f16e5e0fbecff21a882adda1` |

Ghostty is a submodule at `third_party/ghostty`, not a binary in git. The xcframework is large, macOS-only, and reproducible from the pin, so it stays in `Vendor/` and is gitignored. A release tarball (`https://release.files.ghostty.org/1.4.0/ghostty-1.4.0.tar.gz`) is the fallback if a git checkout is missing a generated file. That tarball is not the GitHub "Source code" asset. Do not pin Ghostty 1.3.1: its `wuffs` hash does not match the tarball Zig fetches (ghostty-org/ghostty discussion 14160). v1.4.0 vendors `pkg/wuffs` as a path dependency.

## Keyboard shortcuts

Every user-facing action must always have a default keyboard shortcut, including actions offered by icon buttons and context menus. Register commands in `VultoShortcut` with a title, scope, and nonempty default binding so they appear in Settings → Shortcuts. Use the same action for keyboard dispatch, menus, and Quick Open. Display the current binding from `ShortcutSettings` so remapping updates every hint.

For repeated controls such as rows, theme choices, and shortcut editors, provide keyboard selection or focus and a key to activate each available action. Use standard macOS focus traversal and activation where the system provides them. Check that the keyboard path works in the same context as the pointer action. Verify overlapping scopes and exercise each new shortcut from the keyboard.

## Sessions and layouts

Keep Ghostty surfaces and agent sessions attached to their pane when toggling the sidebar or switching sessions. Use each pane’s working directory for branch metadata and worktree creation. Pass branch names as Git arguments and preserve the original checkout. Saved layouts describe tabs, split geometry, directories, names, and chat visibility. Restore all saved sessions together in a new window with fresh shells. Show either the session sidebar or the horizontal tab strip in a regular window. Keep commands, terminal output, and conversations out of layout storage.

Quick Terminal hides on clicks outside it, except clicks on macOS popups. Focus changes alone leave it visible. Hiding with a click, the toggle shortcut, or the header button retains its tabs and shells.

## Releases

- Build on Apple silicon. For release changes, run `bash scripts/build-ghosttykit.sh --universal`, then `bash scripts/package-release.sh v0.0.1 /tmp/vulto-release` with an empty output directory. The packager reads the universal framework from `Vendor/release/`. Local development uses the native framework under `Vendor/`.
- Package each app in a DMG with an Applications shortcut and the checksummed OpenCode binary for that architecture. Public releases require Developer ID signing, notarization, and stapling before checksums. Local rehearsals can use ad-hoc signing. Keep the names `vulto-<version>-arm64.dmg` and `vulto-<version>-x86_64.dmg` consistent across the packager, cask, and website. Verify `SHA256SUMS`, mount both images, and run a shell command in each app. Use Intel hardware or Rosetta for the Intel smoke test and record which you used.
- A `vMAJOR.MINOR.PATCH` tag triggers the Release workflow. It publishes the DMGs, checksums, and notes on GitHub, then updates the latest stable cask on `main` from the published checksums. A suffix such as `-beta.1` marks a prerelease. See the [release workflow](.github/workflows/release.yml).
- Generate the website’s history from published GitHub release records. Show only uploaded assets, keep drafts out of the history, and use a stable release with both architectures in the same format for homepage downloads. Run `npm ci` and `npm run test:releases` in `website/` when changing this behavior. See the [Pages workflow](.github/workflows/pages.yml) and [release guide](docs/RELEASES.md).
- The public site at `https://vulto.sh` is served by Vercel from `website/`. The Vercel project builds from the repository root, so the root `vercel.json` delegates to `website/` and must stay in sync with `website/vercel.json`. Its build runs `npm run fetch:releases` to write `website/releases.json` (gitignored) because Vercel builds have no `VULTO_RELEASES_JSON`. Keep the env var winning over the fallback file so CI renders stay deterministic.

## How to add a provider or an ACP agent

HTTP preset: add a value to `HTTPPresets.all` in `Sources/VultoAgent/HTTPProvider.swift` and a `KeychainAccount` constant. Document the base URL, authentication header, and free-model availability alongside the preset. No key in source.

ACP agent: add an `ExternalAgent` to `AgentCatalog.builtins` only after `the-binary --help` on a Mac shows the flag. Gemini's current doc is `gemini --acp` (`docs/cli/acp-mode.md` in google-gemini/gemini-cli). Older builds used `--experimental-acp`. Qwen has been seen as both `qwen --acp` and `qwen --experimental-acp`. Kimi Code 2.8.1 exposes ACP as `kimi acp`. Check `kimi acp --help` before changing the catalog. Antigravity 1.5.21 accepts `--disable-telemetry` on `agy acp`. Its interactive resume command is `agy --sandbox --conversation=<id>`. If `--help` disagrees with the catalog, the binary wins and you update the catalog.

Codex stays `codex app-server`. A different client.

## Security

- API keys live in the macOS Keychain, service `sh.raio.app` for compatibility across the rename, accounts in `KeychainAccount`. Nowhere else.
- `SecretRedactor` runs on text before it is sent to any model, written into a log, or shown in a UI that might be copied into a prompt. Redact every new network call.
- Literal secrets shorter than 8 characters are ignored so a test value like `short` cannot eat ordinary words.
- Never set `User-Agent` to an OpenCode string. Never call `https://opencode.ai/zen` or the free model ids on `https://opencode.ai/inference` from `HTTPProvider`. The paid OpenCode preset is only for a real Console or Go key stored in the Keychain.
- `opencode acp` sets `OPENCODE_CLIENT=acp` itself (`packages/opencode/src/cli/cmd/acp.ts`). Vulto does not set that variable to unlock anything.
- Spawn the agent with a hidden `Process`. Stdout is protocol. Stderr is logs. Do not attach the child to the terminal view.
- Permission requests default to a visible Approve / Deny. AI Chat can auto-approve requests, including file writes and shell commands, while the user has explicitly enabled YOLO for the connected agent. Use the request's one-time approval option and keep provider denylists and workspace restrictions in effect. Background requests cannot use YOLO.
- Do not send environment dumps, `~/.zsh_history` wholesale, or `.env` files to a model. The AI completion pass receives the redacted prefix, directory, and up to four redacted completed commands from that directory. After a successful staging command, it may also receive up to twelve redacted staged paths as naming hints. Keep diffs, command output, and the secret store out of background requests.

## Git

- Small commits. Subject in the imperative, body says why.
- Do not commit `.xcodeproj`, `Vendor/GhosttyKit.xcframework`, `.build`, or secrets.

## Verification

- Run `swift test` for package changes. On an Apple silicon Mac, run `bash scripts/dev.sh` for app changes and launch the resulting app.
- Cover new behavior with a unit test or exercise it in the running app when it depends on AppKit or Ghostty. Include the manual steps and results in the change description.
- Update the README for changes to installation, compatibility, or user-visible behavior. Follow the release checks above for packaging changes.

## Where the facts came from

Checked against upstream on 2026-11-26. Re-check before you depend on a symbol.

- Ghostty `v1.4.0` `build.zig.zon`, `include/ghostty.h`, `src/build/Config.zig`, `src/build/GhosttyXCFramework.zig`, `src/os/resourcesdir.zig`, `macos/Sources/Ghostty/`.
- https://opencode.ai/docs/cli/acp/ and https://opencode.ai/docs/zen
- https://agentclientprotocol.com/protocol/v1/schema and the prompt-turn page
- https://learn.chatgpt.com/docs/app-server for Codex
- Gemini CLI `docs/cli/acp-mode.md`, Cline `docs/usage/acp.mdx`, Goose `goose acp`
- Groq and OpenRouter OpenAI-compatibility docs for those two base URLs

Anything still marked `TODO(verify)` in the docs is unverified. Do not invent the missing symbol. Open the file the note names.
