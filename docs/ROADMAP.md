# Roadmap

The app stays launchable after every milestone. Each file in [milestones/](milestones/) is a prompt for the next coding agent. Paste one. Do not paste the next until the acceptance list is true.

| | Goal | Depends on |
| --- | --- | --- |
| [M0](milestones/M0.md) | GhosttyKit built and linked. The window is a Ghostty surface using the user's config. | This scaffold |
| [M1](milestones/M1.md) | Hidden `opencode acp`. The composer chats with free models without an API key. | M0 |
| [M2](milestones/M2.md) | Keychain, HTTP presets, one model picker, fallback. | M1 |
| [M3](milestones/M3.md) | ⌘P over files, directories, branches, snippets, actions. | M0 |
| [M4](milestones/M4.md) | Prompt ghost text from history and Fig specs, then an optional model suggestion. | M0, and M2 if the model suggestion is included |
| [M5](milestones/M5.md) | Settings window, Homebrew cask, release landing-page notes. | M0 |
| [M6](milestones/M6.md) | Command blocks, redaction on every model call, AI commit message. | M1, M2, M4 |

M3 and M4 can follow M0 without M1. M1 is still the priority after M0, because the agent composer is the reason Vulto exists beside Ghostty.

## Already in the scaffold

- Package targets and tests for framing, ACP types, history ranking, fuzzy match, redaction, HTTP request building.
- Placeholder window, panel, inline ask, palette, shortcuts.
- `scripts/bootstrap.sh`, `scripts/build-ghosttykit.sh`, `scripts/dev.sh`.
- CI: `swift test` on Linux and macOS.

## Explicitly later than M6

Splits, tabs beyond a single new-tab action, themes that are not Ghostty's config, Windows, Linux app builds, sync, accounts.
