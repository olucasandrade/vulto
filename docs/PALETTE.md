# Quick open

⌘P opens the palette. Escape or ⌘P again closes it. The text field is focused while it is open. Arrow keys move the selection. Enter runs the highlighted row.

The view is `PaletteView`. The score is `PaletteSearch`, which calls `FuzzyMatcher`. The scaffold ships two actions (`Toggle agent panel`, `New tab`) so the shortcut has something to filter. M3 replaces that list with real sources. It does not replace the matcher.

## Sources

| Kind | What a row is | Enter |
| --- | --- | --- |
| `file` | A file in the git repo of the current cwd | Insert the path at the prompt, or open it if the user held Option. M3 picks one default and writes it here. Default recommendation: insert the relative path. |
| `directory` | A recent directory | Send `cd` and a newline to the surface, only when the cursor is at a prompt. |
| `branch` | A git branch in the current repo | `git checkout <name>` at the prompt. Do not check out if the working tree is dirty. Show the error from git. |
| `command` | A saved snippet | Insert the snippet. |
| `action` | A Raio command | Run it. The first two are the panel toggle and a new tab. |

Empty query lists recent directories, then recent files, then actions. `FuzzyMatcher.score` returns 0 for an empty query, so `PaletteSearch` keeps that input order.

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

Walk the repo from the git root. Skip anything a `.gitignore` in that repo would skip, plus `.git`. Use `git ls-files` when the directory is a repo. It already respects gitignore and it is fast. Fall back to a filesystem walk only when `git` is missing, and then honor `.gitignore` yourself.

Cap the walk at 20_000 paths. If the repo is larger, show the cap in the palette footer and keep typing responsive. Ranking runs on the paths that matched, not on the whole list, after the first few characters. For an empty query, show the first 50 by recency if you have it, otherwise the first 50 from `git ls-files`.

Budget: the list on screen updates in under 30 ms after a keystroke, same as autocomplete. The walk can be cached for the lifetime of the palette session.

## Recent directories

Append a directory when a command starts with `cd` and the OSC 133 `D` mark says it succeeded, and when the user opens a folder. Store at most 50, newest first, in `~/Library/Application Support/Raio/recent-directories.json`. Do not store this in the Ghostty config.

## Keybindings

| Key | Action |
| --- | --- |
| ⌘P | Toggle |
| Escape | Close |
| Down / Up | Move |
| Return | Run |
| ⌘Return | The alternate run, once M3 defines one (open file instead of insert) |

⌘P must be consumed by the window, not typed into the terminal. `RaioApp` already installs it as a `CommandMenu` item with `keyboardShortcut("p", modifiers: .command)`. After M0, confirm a focused Ghostty surface does not also receive the `p`.

## Tests

`Tests/RaioPaletteTests/FuzzyTests.swift` covers a miss, an empty query, consecutive versus sparse, stable ranking, and kind filtering. Add a test if you change the weights.
