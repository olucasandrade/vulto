# Quick open

⌘P opens Quick Open. ⌘O opens a folder-only palette. Escape or the current shortcut closes it. Type a query, use the arrow keys to move, and press Enter to activate a result. The full palette supports `dirs:` and `actions:` filters.

The view is `PaletteView`. `PaletteIndex` builds a snapshot when it opens. `PaletteSearch` ranks it using `FuzzyMatcher` off the main thread.

## Sources

| Kind | What a row is | Enter |
| --- | --- | --- |
| `directory` | A folder from Spotlight, a typed path, or recent terminal history | Open in Finder. Option-Return inserts the quoted path. |
| `branch` | A git branch in the current repo | `git checkout <name>` at an empty zsh prompt. A dirty tree leaves Quick Open open and shows the Git status. |
| `command` | A saved snippet | Insert the snippet. |
| `action` | A Raio command | Run it. Actions include opening Settings, toggling the agent composer, opening a terminal tab, drafting an inline question, and drafting a commit subject from staged changes. |

An empty query puts actions first. New Tab, New Window, Split Right, Split Down, Ask AI, and Settings appear alongside the current workspace items. Folder mode shows folders.

## Fuzzy score

`FuzzyMatcher.score` in `Sources/RaioPalette/FuzzyMatcher.swift`.

The query must be a subsequence of the title, case-insensitive. Otherwise nil.

For each matched character:

- +1 for the match
- +8 if it continues a run of consecutive matches
- +6 if the character is at a boundary: start of the string, or the previous character is `/`, `-`, `_`, `.`, or a space, or this character is an uppercase letter after a lowercase letter
- +1 if the case matched exactly

Then subtract `gap / 8`, where `gap` is the number of unmatched characters inside the span from the first match to the last.

`rank` sorts by score descending, then by title. A shorter consecutive match beats a sparse one. The test `testConsecutiveBeatsSparse` locks that in.

## Folders

Quick Open searches folders by name with Spotlight. Type an absolute path, a home-relative path beginning with `~/`, or a relative path beginning with `./` to browse directly. A trailing slash lists child folders. Use ⌥→ to browse the selected folder. macOS filesystem permissions and Spotlight indexing determine which folders are accessible.

## Recent directories

Record the initial shell directory and subsequent directory changes when zsh reports a real prompt. A failed `cd` leaves the current directory unchanged. Store at most 50, newest first, in `~/Library/Application Support/Raio/recent-directories.json`. Do not store this in the Ghostty config.

## Keybindings

| Key | Action |
| --- | --- |
| ⌘P | Toggle |
| Escape | Close |
| Down / Up | Move |
| Return | Run |
| ⌘Return or Option-Return | Insert the selected folder path |

Raio consumes ⌘P before terminal input. Quick Open uses the shell prompt hook for terminal actions, including an empty-buffer check before running commands.

## Tests

`Tests/RaioPaletteTests/FuzzyTests.swift` covers a miss, an empty query, consecutive versus sparse, stable ranking, and kind filtering. Add a test if you change the weights.
