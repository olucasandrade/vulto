# Autocomplete

A single dimmed suggestion appears inline after the shell cursor. Click the dimmed suggestion or accept it with Right Arrow, Control+F, or Tab. Acceptance inserts text at the shell prompt for review. Escape dismisses the current suggestion.

## When it is allowed to appear

Vulto shows a suggestion between OSC 133 `B` (input area) and `C` (command start), when zsh reports the caret at the end of the input buffer. Marks are in [GHOSTTY_EMBEDDING.md](GHOSTTY_EMBEDDING.md). Outside that range the user is in program UI (vim, a pager, a TUI) and the suggestion clears.

Ghostty’s shell integration still emits its normal marks. Vulto’s independent hook records prompt transitions over a private pipe and reads the current buffer from the Zsh Line Editor. The buffer stays in memory.

The pinned `include/ghostty.h` exposes `GHOSTTY_ACTION_COMMAND_FINISHED`, which `src/Surface.zig` emits with exit status and duration after OSC 133 command completion. The action callback provides no prompt-start mark, command-start mark, or raw PTY output. Vulto’s zsh hook mirrors `B` and `C` through `precmd` and `preexec`. The `line-init` widget supplies the first buffer as soon as ZLE is ready. The `line-pre-redraw` widget reports later buffer and cursor changes. Vulto sends the suffix through a second private pipe. Zsh draws it in its display buffer with the terminal’s dim palette color. Vulto checks the prompt number, current buffer, and cursor position before rendering or accepting a suggestion. On an empty line Vulto keeps its hint visible if a shell plugin updates the display buffer. A shell plugin already showing a typed suggestion keeps ownership of that typed line. Vulto registers its ZLE widgets on the first prompt so shell startup scripts can install their own widgets first. For atomic delivery, Vulto only shows suggestions whose prefix and suffix fit in one pipe message.

## Sources, in order

1. Shell history. Local. Budget under 30 ms from keystroke to suggestion on the M2.
2. Fig-derived command specs, once the first token is a command name. Same budget, shared with history. Specs refine the suggestion. They do not wait on a network.
3. A unique close match from zsh command names, bundled command syntax, or local command history. Corrections include executable names, nested subcommands, and long flags. For example, `git cnmoit` becomes `git commit`. The inline arrow previews the full replacement. Accepting replaces the input for review. After a failed typo the corrected command can appear at the next empty prompt.
4. An optional model suggestion, after 300 ms of idle input, when a typed prefix has no local match.

At an empty prompt, Vulto shows a clear workflow action immediately when one is known. Examples include `git diff --cached` after staging, `git push` after committing, and tests after a successful Swift or Cargo build. Otherwise it shows a historical follow-up or a local inspection command. The model starts as soon as the empty prompt is ready and can refine the same inline suggestion.

After a failed command, Vulto checks the captured error locally for recognized recovery steps. If npm is missing from the shell, it can suggest activating Node with nvm or adding an installed Homebrew Node to PATH. If npm cannot find the package manifest, it suggests looking for the project. Automatic model requests still exclude command output.

Show a typed history or command-spec match immediately. Before displaying a model result for a typed prefix, recheck those local sources. The result must preserve the typed prefix. All sources use the same prompt and label. Right Arrow, Control+F, or Tab inserts the suggestion for review.

## History ranking

Implemented by `HistoryRanker` in `Sources/VultoComplete/History.swift`.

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

The importer reads command names, literal subcommands, and literal options at Fig commit `aef52acff84c45edde61ae610cc2c964802b9a38`. It generates JSON for `git`, `cd`, `ls`, `brew`, and `swift`. Regenerate with `bash scripts/import-fig-specs.sh`. `CompletionSpec` in `Sources/VultoComplete/CompletionSpec.swift` is that shape. Do not bundle the TypeScript compiler. Do not execute spec generators on the keystroke path. A generator that needs a live `git` or `kubectl` call can be a later, explicit refresh, off the 30 ms path.

JavaScriptCore plus the compiled `build/*.js` is the alternative if a spec cannot be expressed as the JSON tree. It is heavier and it runs untrusted code in-process. Prefer JSON. Ask Lucas before adding JavaScriptCore.

`CommandLineTokens.tokenize` keeps quoted and escaped arguments together, including an incomplete quoted argument.

Match the first token to `CompletionSpec.name`. Later tokens walk `subcommands`. Tokens that start with `-` match `options`. The suggestion is the first unused option or subcommand that has the current token as a prefix. History still wins when it has a hit, because a command the user actually runs is a better suggestion than the first flag in the spec.

## Model suggestion

- **Suggest with AI using recent commands** defaults on. Settings preserves an explicit opt-out. An unmatched typed prefix waits for 300 ms of idle input. An empty prompt starts immediately.
- One request at a time. Cancel the previous when the prefix changes.
- Model: the selected or remembered HTTP model with a Keychain key, otherwise a configured HTTP model with a key. Use the provider priority from AI Connections when set. Skip the request when no model is available.
- Prompt contents: the prefix, directory, and up to four redacted completed commands with exit status from that terminal’s current directory. A fresh session can send the redacted directory with an empty prefix and command list. After a successful `git add` or `git stage`, Vulto may also send up to twelve redacted staged path names. The staged diff, history files, command output, and environment stay local. Git commit suggestions quote the resulting subject before insertion.
- The HTTP request has a 2-second timeout. With no configured HTTP model, Vulto can use an advertised free OpenCode model on an empty prompt, including the first one. It prefers Jev, then Big Pickle. The separate tools-denied OpenCode session has an 8-second limit. A change of input cancels the request.
- Never complete a token that `SecretRedactor` would have removed. If the prefix itself redacts to a different string, skip the model call.

## Performance

| Stage | Budget |
| --- | --- |
| History lookup plus spec walk | < 30 ms |
| Model debounce | 300 ms for an unmatched typed prefix |
| Model round trip | best effort, discard if the prefix moved |

The cache checks modification time, size, and file identity. It parses at most 4 MiB per changed file and indexes recent entries by their first two characters. On the M2, `os.Logger` recorded 2.6 ms and 8.5 ms for local lookups in the app smoke test.

## Tests already in the repo

`Tests/VultoCompleteTests/CompleteTests.swift` covers zsh, bash, and fish parsing, cwd-aware ranking, prefix ranking, and a spec walk. Extend those tests when you change the formula. Update this file in the same commit if the numbers change.


## Interaction reference

Warp’s Next Command model starts a prediction after a block completes and looks up historical command sequences. Its UI puts the prediction inline and lets the user insert it before executing it. Vulto ranks follow-ups locally, uses its existing redacted command context for optional model requests, and draws the result through zsh. [Warp client source](https://github.com/warpdotdev/warp/blob/1c7fda1191bdfcd727c76b39a2c783a46d080d61/app/src/ai/predict/next_command_model.rs) · [Next Command documentation](https://docs.warp.dev/agents/local-agents/active-ai/#next-command)
