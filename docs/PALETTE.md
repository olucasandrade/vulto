# Quick open

⌘P opens Quick Open. ⌘O opens the same palette in file mode. Escape or the current shortcut closes it. Type a query, use the arrow keys to move, and press Enter to activate a result. The full palette supports `files:`, `dirs:`, and `actions:` filters.

The view is `PaletteView`. `PaletteIndex` builds a snapshot when it opens. `PaletteSearch` ranks it using `FuzzyMatcher` off the main thread.

## Sources

| Kind | What a row is | Enter |
| --- | --- | --- |
| `file` | A file in the git repo of the current cwd | Insert the shell-quoted path relative to the current directory. Option-Return or ⌘Return opens the file. In file mode, Return opens the file in its default Mac app and Option-Return inserts the path. |
| `directory` | A recent directory | Run `cd` at an empty zsh prompt. |
| `branch` | A git branch in the current repo | `git checkout <name>` at an empty zsh prompt. A dirty tree leaves Quick Open open and shows the Git status. |
| `command` | A saved snippet | Insert the snippet. |
| `action` | A Raio command | Run it. Actions include opening Settings, toggling the agent composer, opening a terminal tab, drafting an inline question, and drafting a commit subject from staged changes. |

An empty query puts actions first. New Tab, New Window, Split Right, Split Down, Ask AI, and Settings appear alongside the current workspace items. File mode shows files and folders.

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

## Files

Name searches also query Spotlight. Type an absolute path, a home-relative path beginning with `~/`, or a relative path beginning with `./` to browse directly. A trailing slash lists the folder contents. Use ⌥→ to browse the selected folder. For macOS results, Return opens the item and ⌥Return inserts a quoted path. macOS filesystem permissions and Spotlight indexing determine which results are accessible.

Use `git ls-files -z --cached` at the repository root. The Git runner drains both output streams on a worker before reaping the child. When Git is unavailable, a filesystem walk skips repository metadata and applies the repository’s local ignore patterns.

Cap the walk at 20_000 paths. If the repo is larger, show the cap in the palette footer and keep typing responsive. Ranking runs on the paths that matched, not on the whole list, after the first few characters. For an empty query, show the first 50 by recency if you have it, otherwise the first 50 from `git ls-files`.

Budget: the list on screen updates in under 30 ms after a keystroke, same as autocomplete. The walk can be cached for the lifetime of the palette session.

## Recent directories

Record the initial shell directory and subsequent directory changes when zsh reports a real prompt. A failed `cd` leaves the current directory unchanged. Store at most 50, newest first, in `~/Library/Application Support/Raio/recent-directories.json`. Do not store this in the Ghostty config.

## Keybindings

| Key | Action |
| --- | --- |
| ⌘P | Toggle |
| Escape | Close |
| Down / Up | Move |
| Return | Run |
| ⌘Return or Option-Return | Open a file in its default app |

Raio consumes ⌘P before terminal input. Quick Open uses the shell prompt hook for terminal actions, including an empty-buffer check before running commands.

## Tests

`Tests/RaioPaletteTests/FuzzyTests.swift` covers a miss, an empty query, consecutive versus sparse, stable ranking, and kind filtering. Add a test if you change the weights.
