# Vulto

A personal, non-commercial macOS terminal. Ghostty's look and rendering, plus the few Warp-style pieces Ghostty does not have: a built-in agent composer, prompt autocomplete, and a ⌘P quick-open palette.

Vulto renders its terminal with Ghostty and loads your Ghostty configuration. The remaining features are tracked in the [milestone prompts](docs/milestones/).

The app uses the Sly icon. The [icon exports](Resources/VultoIcons/) include all five Vulto designs as individual 1024 × 1024 PNGs.

## Status

| Piece | State |
| --- | --- |
| `VultoCore`, `VultoAgent`, `VultoComplete`, `VultoPalette`, `VultoSecrets` | Compile. `swift test` covers JSON-RPC framing, ACP message shapes, history ranking, fuzzy match, redaction, and the HTTP request builder. |
| `Vulto.app` | arm64 macOS app with a Ghostty terminal. ⌘A opens the agent composer from the terminal. ⇧⌘A drafts a question about the latest failed command. Right-click for tabs, windows, and splits. Drag split dividers or the upper edge of AI Chat to resize. |
| GhosttyKit | `scripts/build-ghosttykit.sh` builds the static library and resources on arm64 from the pinned submodule. |
| Agent | Streams OpenCode, detected Codex and Claude Code CLIs, and installed ACP agents. Local agents use their existing CLI sign-in. Free OpenCode models need no API key. AI Chat uses a tinted terminal surface with labeled prompts, selectable Markdown replies, and active work. Chat includes recent redacted terminal context, suggests commands with an insert button, and supports approved tool actions through local agents. |
| Model picker | Searchable Ghostty-themed dropdown for models advertised by local agents and HTTP presets with a saved key. Vulto remembers the selection per directory. |
| Quick Open | ⌘P searches actions and folders. ⌘O lists folders in the current directory and searches nested folders as you type. Browse with Right and Left, and press Return to open the selection in the active terminal. |
| Autocomplete | One inline suggestion can appear at an empty prompt. Typed history takes priority. Close typos can be corrected directly in the prompt using commands known to zsh, bundled command syntax, and local history. Recognized failures can suggest a recovery step using the captured error locally. At an empty prompt, a contextual next action can take priority over a historical follow-up. Shell history and bundled specs complete typed commands. AI suggestions default on and can refine the first prompt using a configured HTTP model or an advertised free OpenCode model. Staged path names can inform a commit suggestion. |
| Quick Terminal | Control + backtick slides a borderless terminal in or out at a configurable screen edge. |
| Settings | ⌘S opens Ghostty-themed Settings for general preferences, appearance, and AI connections. Escape closes the window. |
| Model usage | Local tracking defaults to on and can be disabled in Settings → General. |
| Homebrew | The cask is defined. It needs the first published arm64 archive and checksum. |
| Command blocks and AI commit drafts | Select terminal text or an agent reply and choose Attach to Agent. Failed-command prompts can attach captured output. Draft a subject from staged changes and confirm before inserting the commit command. |

## Mac quickstart

Lucas's machine: M2 MacBook Air, 16 GB, macOS arm64. The app targets macOS 14 or newer, arm64 first.

```sh
git clone --recurse-submodules https://github.com/olucasandrade/vulto.git
cd vulto
# If the submodule directory is empty:
git submodule update --init --depth 1 third_party/ghostty

bash scripts/bootstrap.sh
bash scripts/build-ghosttykit.sh
bash scripts/dev.sh
open Vulto.xcodeproj
```

`bootstrap.sh` prints the exact install command for anything missing (Xcode, Zig **0.17.0**, XcodeGen, optional SwiftFormat / SwiftLint / OpenCode). Ghostty v1.4.0 does not build with Zig 0.15.2. The table on https://ghostty.org/docs/install/build still says tip wants 0.15.2; `third_party/ghostty/build.zig.zon` at the pin says `minimum_zig_version = "0.17.0"`. Trust the pin.

Zig 0.17.0 for Apple silicon:

```sh
curl -fL -o /tmp/zig.tar.xz https://ziglang.org/download/0.17.0/zig-aarch64-macos-0.17.0.tar.xz
mkdir -p "$HOME/Developer/zig-0.17.0"
tar -xJf /tmp/zig.tar.xz -C "$HOME/Developer/zig-0.17.0" --strip-components=1
export PATH="$HOME/Developer/zig-0.17.0:$PATH"
zig version   # 0.17.0
```

XcodeGen: `brew install xcodegen`. There is no committed `.xcodeproj`. `scripts/dev.sh` runs `xcodegen generate` and then `xcodebuild`.

Packages only, from Linux or from a Mac, without the app:

```sh
swift test
```

Run `VULTO_SKIP_GHOSTTY=1 bash scripts/dev.sh` to build the placeholder window without GhosttyKit on a Mac.

## Docs

| Doc | What it decides |
| --- | --- |
| [AGENTS.md](AGENTS.md) | Rules for the next coding agent. Read this first. |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Modules, types, and the four data flows. |
| [docs/GHOSTTY_EMBEDDING.md](docs/GHOSTTY_EMBEDDING.md) | How to build and host libghostty. |
| [docs/ACP.md](docs/ACP.md) | Agent Client Protocol messages and `opencode acp`. |
| [docs/PROVIDERS.md](docs/PROVIDERS.md) | Key-based HTTP presets and the model registry. |
| [docs/AUTOCOMPLETE.md](docs/AUTOCOMPLETE.md) | History, Fig specs, ghost text. |
| [docs/PALETTE.md](docs/PALETTE.md) | ⌘P. |
| [docs/LANDING_PAGE.md](docs/LANDING_PAGE.md) | Release landing-page handoff. |
| [docs/ROADMAP.md](docs/ROADMAP.md) | M0–M6. |
| [docs/milestones/](docs/milestones/) | One paste-ready prompt per milestone. |

## What Vulto is not

No accounts, no cloud sync, no Warp Drive, no teams, no telemetry. No Windows or Linux build of the app. It should start fast and stay a thin window around Ghostty's renderer.

## Credits

- [Ghostty](https://ghostty.org) by Mitchell Hashimoto and contributors, MIT. The renderer and the config format.
- Warp, for the product ideas Vulto is borrowing: an agent beside the terminal, completions at the prompt, a quick-open palette. Warp's code is not in this repo.
- [OpenBot](https://openbot.run) for the shape of a local agent with free models and bring-your-own-key providers. Its source is not in this repo. See [docs/PROVIDERS.md](docs/PROVIDERS.md).
- [Agent Client Protocol](https://agentclientprotocol.com).
- [OpenCode](https://opencode.ai), the first agent, spawned as `opencode acp`.
- [Fig completion specs](https://github.com/withfig/autocomplete), MIT, consumed later as data.
