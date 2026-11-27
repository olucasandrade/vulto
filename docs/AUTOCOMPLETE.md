# Autocomplete

A single suggestion appears in the row below the terminal. Accept it with Tab, Right Arrow, or a click. Acceptance inserts text at the shell prompt for review. Escape dismisses the current suggestion.

## When it is allowed to appear

Raio shows a suggestion between OSC 133 `B` (input area) and `C` (command start), when zsh reports the caret at the end of the input buffer. Marks are in [GHOSTTY_EMBEDDING.md](GHOSTTY_EMBEDDING.md). Outside that range the user is in program UI (vim, a pager, a TUI) and the suggestion clears.

Ghostty’s shell integration still emits its normal marks. Raio’s independent hook records prompt transitions over a private pipe and reads the current buffer from the Zsh Line Editor. The buffer stays in memory.

The pinned `include/ghostty.h` exposes `GHOSTTY_ACTION_COMMAND_FINISHED`, which `src/Surface.zig` emits with exit status and duration after OSC 133 command completion. The action callback provides no prompt-start mark, command-start mark, or raw PTY output. Raio’s zsh hook mirrors `B` and `C` through `precmd` and `preexec`. The `line-pre-redraw` widget supplies the buffer and cursor check. The suggestion row uses the current Ghostty font and colors. Its layout sits outside the terminal cells so a shell plugin’s inline text stays readable.

## Sources, in order

1. Shell history. Local. Budget under 30 ms from keystroke to suggestion on the M2.
2. Fig-derived command specs, once the first token is a command name. Same budget, shared with history. Specs refine the suggestion. They do not wait on a network.
3. An optional model suggestion, after 300 ms of idle input, when a typed prefix has no local match.

At an empty prompt, pick a local next command when AI is off or the model has no result. In a Git repository this is normally `git status`, or `git push` following a successful `git commit`. Elsewhere it starts with `ls`. With AI autocomplete enabled and a configured HTTP model, wait for its result before filling the same row.

Show the best local match immediately. Before displaying a model result, recheck history and command specs for the current input. The result must preserve the typed prefix. All sources use the same row and label. Tab or Right Arrow inserts the suggestion for review.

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

Load order: `~/.zsh_history`, then `~/.bash_history`, then `~/.local/share/fish/fish_history`. zsh extended history is the format Ghostty's default shell uses. The parser accepts `: <unix>:0;<command>`, preserves shell escapes, and decodes Zsh Meta bytes when the file is invalid UTF-8. The history file on the development Mac was ASCII.

Fish lines are `- cmd:`, `when:`, and `paths:`. Bash lines are a `#<unix>` comment followed by the command.

Do not send the history file to a model. The ranker is local.

## Fig specs

https://github.com/withfig/autocomplete is MIT. Specs are TypeScript in `src/*.ts`, compiled to JavaScript in `build/` by `pnpm build`. A spec has `name`, `description`, `subcommands`, `options`, and `args`. Generators are functions. They are not data.

The importer reads command names, literal subcommands, and literal options at Fig commit `aef52acff84c45edde61ae610cc2c964802b9a38`. It generates JSON for `git`, `cd`, `ls`, `brew`, and `swift`. Regenerate with `bash scripts/import-fig-specs.sh`. `CompletionSpec` in `Sources/RaioComplete/CompletionSpec.swift` is that shape. Do not bundle the TypeScript compiler. Do not execute spec generators on the keystroke path. A generator that needs a live `git` or `kubectl` call can be a later, explicit refresh, off the 30 ms path.

JavaScriptCore plus the compiled `build/*.js` is the alternative if a spec cannot be expressed as the JSON tree. It is heavier and it runs untrusted code in-process. Prefer JSON. Ask Lucas before adding JavaScriptCore.

`CommandLineTokens.tokenize` keeps quoted and escaped arguments together, including an incomplete quoted argument.

Match the first token to `CompletionSpec.name`. Later tokens walk `subcommands`. Tokens that start with `-` match `options`. The suggestion is the first unused option or subcommand that has the current token as a prefix. History still wins when it has a hit, because a command the user actually runs is a better suggestion than the first flag in the spec.

## Model suggestion

- The model pass defaults off. Turn on **Suggest with AI using recent commands** in Raio Settings. It waits for 300 ms of idle input.
- One request at a time. Cancel the previous when the prefix changes.
- Model: the selected or remembered HTTP model with a Keychain key, otherwise a configured HTTP model with a key. Use the provider priority from AI Connections when set. Skip the request when no model is available.
- Prompt contents: the prefix, directory, and up to four redacted completed commands with exit status from that terminal’s current directory. A fresh session can send the redacted directory with an empty prefix and command list. The history files, command output, and environment stay local.
- Timeout 2 s. Drop the request on a change of input.
- Never complete a token that `SecretRedactor` would have removed. If the prefix itself redacts to a different string, skip the model call.

## Performance

| Stage | Budget |
| --- | --- |
| History lookup plus spec walk | < 30 ms |
| Model debounce | 300 ms of idle |
| Model round trip | best effort, discard if the prefix moved |

The cache checks modification time, size, and file identity. It parses at most 4 MiB per changed file and indexes recent entries by their first two characters. On the M2, `os.Logger` recorded 2.6 ms and 8.5 ms for local lookups in the app smoke test.

## Tests already in the repo

`Tests/RaioCompleteTests/CompleteTests.swift` covers zsh, bash, and fish parsing, cwd-aware ranking, prefix ranking, and a spec walk. Extend those tests when you change the formula. Update this file in the same commit if the numbers change.
