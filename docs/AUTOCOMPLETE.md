# Autocomplete

Ghost text after the cursor, on the prompt line only. Accept with Right Arrow or Tab. Dismiss with Escape, Backspace, or any edit that no longer matches the suggestion.

This is not a completion menu. A menu can come later. The first version is one suggestion.

## When it is allowed to appear

Only between OSC 133 `B` (input area) and `C` (command start), or after `A` when `B` has not been seen yet and the cursor is on the prompt line. Marks are in [GHOSTTY_EMBEDDING.md](GHOSTTY_EMBEDDING.md). Outside that range the user is in program UI (vim, a pager, a TUI) and ghost text is a bug.

Ghostty's shell integration emits the marks when `GHOSTTY_RESOURCES_DIR` is set and the shell startup files load the integration. M0 has to get that far or M4 has nothing to hook.

How to read the marks: libghostty consumes OSC sequences inside the surface. `TODO(verify)` in `include/ghostty.h` and the Swift `action` callback whether prompt marks are delivered to the embedder as an action. Search the pin for `133` and `prompt` in `macos/Sources/Ghostty/` and `include/ghostty.h`. If the embedder never sees them, parse the same bytes from a Ghostty callback that reports PTY output, or from the shell-integration file's documented escape, and record the function you used in this doc. Do not scrape the screen with OCR.

## Sources, in order

1. Shell history. Local. Budget under 30 ms from keystroke to ghost text on the M2.
2. Fig-derived command specs, once the first token is a command name. Same budget, shared with history. Specs refine the suggestion. They do not wait on a network.
3. An optional model suggestion. Debounced 300 ms after the last keystroke. If it arrives late and the prefix changed, drop it.

Show the best local candidate immediately. Replace it with the model candidate only when the model string still has the typed prefix and the user has not typed since the request started.

## History ranking

Implemented by `HistoryRanker` in `Sources/RaioComplete/History.swift`.

Group identical command strings. For each group:

```
score = 1.0 * ln(1 + count)
      + 1.2 * exp(-ageHours / (24 * 14))
      + (cwd matches the newest entry in the group ? 2.0 : 0)
      + (prefix is empty ? 0 : 3.0 * prefixCount / commandCount)
```

`ageHours` is the age of the newest entry in the group. A missing timestamp uses `24 * 30` hours, so an undated line ranks as about a month old rather than as brand new.

A non-empty prefix filters to commands that start with that prefix. Ranking is descending score. Ties keep the later command in the file, which is the more recent one for zsh and bash.

Load order: `~/.zsh_history`, then `~/.bash_history`, then `~/.local/share/fish/fish_history`. zsh extended history is the format Ghostty's default shell uses. The parser accepts `: <unix>:0;<command>`. It does not unmetafy zsh's `\ ` escapes. `TODO(verify)` a real `~/.zsh_history` on Lucas's machine. If lines are metafied, decode them before ranking and add a fixture.

Fish lines are `- cmd:`, `when:`, and `paths:`. Bash lines are a `#<unix>` comment followed by the command.

Do not send the history file to a model. The ranker is local.

## Fig specs

https://github.com/withfig/autocomplete is MIT. Specs are TypeScript in `src/*.ts`, compiled to JavaScript in `build/` by `pnpm build`. A spec has `name`, `description`, `subcommands`, `options`, and `args`. Generators are functions. They are not data.

M4 converts the static tree (name, subcommands, options, argument names) to JSON at build time and loads it with `JSONCompletionSpecStore`. `CompletionSpec` in `Sources/RaioComplete/CompletionSpec.swift` is that shape. Do not bundle the TypeScript compiler. Do not execute spec generators on the keystroke path. A generator that needs a live `git` or `kubectl` call can be a later, explicit refresh, off the 30 ms path.

JavaScriptCore plus the compiled `build/*.js` is the alternative if a spec cannot be expressed as the JSON tree. It is heavier and it runs untrusted code in-process. Prefer JSON. Ask Lucas before adding JavaScriptCore.

`CommandLineTokens.tokenize` splits on whitespace. Quotes are `TODO(verify)` / M4: a prefix of `git commit -m "hello` must stay one argument. Replace the splitter and add tests before wiring specs to the ghost text.

Match the first token to `CompletionSpec.name`. Later tokens walk `subcommands`. Tokens that start with `-` match `options`. The suggestion is the first unused option or subcommand that has the current token as a prefix. History still wins when it has a hit, because a command the user actually runs is a better suggestion than the first flag in the spec.

## Model suggestion

- Debounce 300 ms.
- One request at a time. Cancel the previous when the prefix changes.
- Model: the cheapest `free` or `key` model the registry has that is not the side-panel agent, unless the user set one. Default to an HTTP preset when a key exists, otherwise skip. Do not spawn `opencode acp` per keystroke.
- Prompt contents: the redacted command prefix, the cwd, and nothing else. No env, no history file, no `.env`.
- Timeout 2 s. On failure, keep the local ghost text.
- Never complete a token that `SecretRedactor` would have removed. If the prefix itself redacts to a different string, skip the model call.

## Performance

| Stage | Budget |
| --- | --- |
| History lookup plus spec walk | < 30 ms |
| Model debounce | 300 ms of idle |
| Model round trip | best effort, discard if the prefix moved |

Cache the parsed history in memory and reload when the file's modification date changes. Do not reread a 50 MB history on every key. If the first load exceeds 30 ms, index the prefix map once and make the keystroke path a dictionary lookup. Measure on the M2 before adding a database.

## Tests already in the repo

`Tests/RaioCompleteTests/CompleteTests.swift` covers zsh, bash, and fish parsing, cwd-aware ranking, prefix ranking, and a spec walk. Extend those tests when you change the formula. Update this file in the same commit if the numbers change.
