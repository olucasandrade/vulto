#!/usr/bin/env python3
"""Verify that a Vulto autocomplete redraw does not interrupt zsh history search."""
import os
from pathlib import Path
import pty
import re
import selectors
import shutil
import signal
import sys
import tempfile
import time


def check_history(integration: Path) -> None:
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory)
        bootstrap = home / "bootstrap"
        bootstrap.mkdir()
        shutil.copyfile(integration, bootstrap / ".zshenv")
        (home / ".zshrc").write_text(
            """PS1='history-test> '
HISTFILE=/dev/null
bindkey -e
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
bindkey '^[[A' up-line-or-beginning-search
bindkey '^[[B' down-line-or-beginning-search
"""
        )
        prompt_pipe = home / "prompt"
        suggestions_pipe = home / "suggestions"
        os.mkfifo(prompt_pipe, 0o600)
        os.mkfifo(suggestions_pipe, 0o600)
        flags = os.O_RDWR | os.O_NONBLOCK | os.O_CLOEXEC
        prompt = os.open(prompt_pipe, flags)
        suggestions = os.open(suggestions_pipe, flags)
        process, terminal = pty.fork()
        if process == 0:
            os.execvpe("zsh", ["zsh", "-i"], {
                "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                "HOME": str(home),
                "ZDOTDIR": str(bootstrap),
                "VULTO_ZDOTDIR_WAS_SET": "1",
                "VULTO_ORIGINAL_ZDOTDIR": str(home),
                "VULTO_PROMPT_FIFO": str(prompt_pipe),
                "VULTO_SUGGESTION_FIFO": str(suggestions_pipe),
                "TERM": "xterm-256color",
            })

        frames = bytearray()

        def wait_for(pattern: bytes, description: str) -> re.Match:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                match = re.search(pattern, bytes(frames))
                if match:
                    del frames[:match.end()]
                    return match
                for source, _ in events.select(max(0, deadline - time.monotonic())):
                    chunk = os.read(source.fd, 65536)
                    if source.fd == prompt:
                        frames.extend(chunk)
            raise AssertionError(f"Expected {description}. Recent frames: {bytes(frames[-300:])!r}")

        def enter(text: bytes) -> bytes:
            os.write(terminal, text + b"\r")
            return wait_for(rb"133;B\x07(\d+)\t[^\0]*\0", "next prompt")[1]

        def edit_buffer(keys: bytes, expected: bytes) -> bytes:
            os.write(terminal, keys)
            pattern = rb"input:buffer:(\d+):\d+:\d+\t" + re.escape(expected) + rb"\t[^\0]*\0"
            return wait_for(pattern, expected.decode())[1]

        try:
            with selectors.DefaultSelector() as events:
                events.register(terminal, selectors.EVENT_READ)
                events.register(prompt, selectors.EVENT_READ)
                wait_for(rb"133;B\x07\d+\t[^\0]*\0", "initial prompt")
                enter(b"echo history-alpha")
                number = enter(b"echo history-beta")
                edit_buffer(b"echo history", b"echo history")
                edit = edit_buffer(b"\x1b[A", b"echo history-beta")
                prefix = b"\t".join((number, edit, b"1"))
                os.write(suggestions, prefix + b"\tshow\techo history-beta\t ghost\n")
                wait_for(re.escape(b"shown:" + prefix + b"\t ghost\0"), "autocomplete redraw")
                edit_buffer(b"\x1b[A", b"echo history-alpha")
                edit_buffer(b"\x1b[B", b"echo history-beta")
        finally:
            os.kill(process, signal.SIGKILL)
            os.waitpid(process, 0)
            for descriptor in (terminal, prompt, suggestions):
                os.close(descriptor)


if __name__ == "__main__":
    default = Path(__file__).resolve().parent.parent / "Resources" / "vulto-zshenv"
    check_history(Path(sys.argv[1]) if len(sys.argv) > 1 else default)
    print("Repeated Up and Down preserve zsh history search across an autocomplete redraw.")
