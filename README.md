<p align="center">
  <img src="website/public/vulto-icon.png" width="112" height="112" alt="Vulto app icon">
</p>

<h1 align="center">Vulto</h1>

<p align="center">A macOS terminal built on Ghostty, with AI chat, shell autocomplete, and project search in the terminal window.</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-242424" alt="Requires macOS 14 or later">
  <img src="https://img.shields.io/badge/Mac-Apple%20silicon%20%7C%20Intel-444444" alt="Apple silicon and Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-39734d" alt="MIT license"></a>
</p>

Vulto is an independent, non-commercial project. It reads your Ghostty configuration for fonts, colors, cursor, and keybindings. You can use the terminal without an account, zero lock-in. AI Chat connects to the agent or model provider you choose, and you can use it freely with OpenCode free models.

![Vulto running a shell on macOS](website/public/screenshots/terminal.webp)

[Read the user guide on the Vulto website](https://olucasandrade.github.io/vulto/docs.html) for installation, workflows, and keyboard shortcuts.

[See what Vulto adds to Ghostty](https://vulto.sh/docs.html#ghostty) or [choose the download for your Mac](https://vulto.sh/releases.html).

## In the terminal

- **AI Chat** opens beside your shell with ⌘A. The bundled OpenCode provides free models without a sign-in or API key, subject to OpenCode’s usage limits. You can also use an installed agent or bring a provider key stored in the macOS Keychain. **Open in a New Window** (⌥⌘N) moves the current chat into a dedicated window tied to its original terminal pane. Press Esc or use the chat’s minimize button to hide it. **Ask AI** brings it back.
- **Autocomplete** suggests commands as you type. Press Tab or → to accept a suggestion and edit it before running it.
- **Command activity** shows any foreground shell command that runs for at least two seconds. The status icon stays still while the command runs. Press ⌥⌘J to open the activity view.
- **Terminal editing** uses ⌘C to copy selected text and ⌘V to paste. Paste skips confirmation by default. Set `clipboard-paste-protection = true` in your Ghostty configuration to restore it. ⌘-click on an HTTP or HTTPS link to open it in your default browser.
- **Quick Open** (⌘P) finds project files and folders, searches command history, runs package scripts, and opens local server links. It closes with its terminal pane or when Quick Terminal hides. Send a failed command to AI Chat with ⇧⌘A.
- **Clipboard History** lives in Quick Open and opens directly with ⇧⌘V. Search recent text, images, and file copies. Press Return to paste text into the terminal or restore other items to the clipboard. Use **Copy**, **Delete**, or **Clear History** from the results. History stays in memory while Vulto runs.
- **Updates** appear in the toolbar when a newer stable release is available. Click **Update** to download the DMG for your build, then replace **Vulto.app** in Applications. You can also use **Check for Updates** in the Vulto menu or Quick Open.
- **Quick Terminal** drops down over your current app. Control + backtick brings it back when its panel is hidden. Click outside it, press the shortcut again, or click the minus button to hide it and keep its shells running. Focus changes and clicks on macOS popups leave it open. Use ⌘T to add a tab, ⇧⌘[ and ⇧⌘] to switch tabs, and ⌥⌘− and ⌥⌘= to resize the panel.

### Search agent conversations

Press **⇧⌘F** or choose **Search Agent Conversations** in Quick Open. Search by title, agent, or folder. Click a result or use the arrow keys and Return. Vulto opens supported saved conversations in the agent’s terminal interface in the original directory. If that conversation is already running in a Vulto terminal, Vulto focuses it.

| Agent | Saved conversation support |
| --- | --- |
| Codex | Verified native resume from search. |
| OpenCode | Verified native launch from search using Vulto’s local OpenCode database. |
| Antigravity | Verified native launch from search with the saved conversation ID. |
| Kimi Code | Verified native launch from search with the saved conversation ID. Use a version that supports `kimi acp`. |
| Cursor Agent | Native resume is available for sessions the agent exposes through ACP. A fresh discovery process did not return the test conversation. |
| Qwen Code | Native resume is available for sessions the agent exposes through ACP. Saved resume still needs verification with a signed-in account and a saved chat. |
| Gemini CLI | Open Vulto chats are searchable. Gemini CLI 0.71.1 did not expose saved conversation listing through ACP. |
| Claude Code | Open Vulto chats are searchable with the built-in chat connection. Saved history requires an ACP adapter that can list and load sessions. |

Other ACP agents can open saved conversations in AI Chat when they support both listing and loading sessions. Chats without saved history, including direct HTTP model chats, are searchable while they’re open. An agent may ask you to sign in or trust the workspace in its own interface. The native launch checks used Codex 0.172.0, OpenCode 2.4.2, Antigravity 1.5.21, and Kimi Code 2.8.1 on macOS.

## Work on parallel tasks

Turn on **Vulto → Session Sidebar** to replace the horizontal tab strip with a list of this window’s sessions and split panes. Each row shows the session name, its Git branch or directory, and whether a command or agent is running or needs approval. Click a row to return to its live shell or chat. Right-click a row and choose **New Session** to open another shell in that directory, or **Rename Session** to change its label. With the sidebar hidden, press **⌘P → Switch Session** and search by name.

- **Create a worktree.** In a regular terminal window, open **⌘P → New Worktree** from a Git checkout and enter a new branch name. Vulto creates a sibling directory at the current commit and opens it in a tab. For example, branch `fix/parser` in `editor` opens in `editor-fix-parser`. Uncommitted edits stay in the original checkout. Closing the tab leaves the branch and worktree on disk.
- **Save a layout.** Arrange your sessions and split panes, then choose **⌘P → Save Layout** and give it a name. **Open Layout** opens a separate window with those directories, pane names, split sizes, and open chat panels. Restored panes start fresh shells. Running processes, command lines, and chat transcripts belong to the original sessions.

### Workspace shortcuts

| Action | Default |
| --- | --- |
| New session | ⌘T |
| Switch session | ⌃⌘J |
| Previous / next session | ⇧⌘[ / ⇧⌘] |
| Rename session | ⌃⌘R |
| Toggle session sidebar | ⌃⌘B |
| New worktree | ⌃⌘W |
| Save / open layout | ⌃⌘S / ⌃⌘O |

Change these bindings in **Settings → Shortcuts**. Quick Open shows your current bindings beside each action.

## Install

Vulto runs on **macOS 14 (Sonoma) or later**.

### Download for Mac

Download the DMG for your Mac from the [latest GitHub release](https://github.com/olucasandrade/vulto/releases/latest).

| In Apple menu → About This Mac | Choose the DMG ending in |
| --- | --- |
| **Chip** shows an Apple M-series chip | `-arm64.dmg` |
| **Processor** shows Intel | `-x86_64.dmg` |

Open the DMG, drag **Vulto.app** onto **Applications**, and eject the disk image. Launch Vulto from Applications. Ad-hoc signed releases such as v0.0.2 may trigger a macOS warning on first launch. Each release includes SHA-256 checksums for both downloads.

If you trust the official download and have moved Vulto to **Applications**, you can remove its quarantine attribute by running this in Terminal, then open Vulto again.

```sh
xattr -dr com.apple.quarantine /Applications/Vulto.app
```

See the [macOS download disclaimer](https://vulto.sh/docs.html#macos-download-disclaimer) for the **Open Anyway** option.

### Install with Homebrew

Homebrew selects the build for your Mac automatically.

```sh
brew tap olucasandrade/vulto https://github.com/olucasandrade/vulto.git
brew install --cask olucasandrade/vulto/vulto
```

## Build from source

Use an Apple silicon Mac with Xcode, XcodeGen, and Zig **0.17.0**. The bootstrap script checks the toolchain and prints setup instructions for missing tools.

```sh
git clone --recurse-submodules https://github.com/olucasandrade/vulto.git
cd vulto
bash scripts/bootstrap.sh
bash scripts/build-ghosttykit.sh
bash scripts/dev.sh
open Vulto.xcodeproj
```

Choose the **Vulto** scheme and press **⌘R** to launch. To test the Swift packages on macOS or Linux, run `swift test`.

## Contributing

For a bug report, include your macOS version, chip, and the steps that reproduce the problem. For a feature request, describe what you were trying to do in the terminal. [Open an issue](https://github.com/olucasandrade/vulto/issues)

## License and credits

Vulto is distributed under the [MIT License](LICENSE). [Ghostty](https://github.com/ghostty-org/ghostty) renders the terminal. Vulto also includes JetBrains Mono and completion data derived from Fig. Attribution and license details are in the [third-party notices](THIRD_PARTY_NOTICES.md).
