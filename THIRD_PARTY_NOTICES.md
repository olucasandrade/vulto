# Third-party notices

Vulto's own code is MIT. See [LICENSE](LICENSE).

## Ghostty

The terminal core is Ghostty's library, pinned as a submodule at
`third_party/ghostty` (tag v1.4.0, commit `83fb95624b0439ee660c2679b43b38c8b63769cd`).

Upstream: https://github.com/ghostty-org/ghostty

```
MIT License

Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Ghostty's `include/ghostty.h` says the C API is an internal embedder API aimed at Ghostty's own macOS app, not a stable public SDK. Vulto vendors a pinned commit anyway, and re-reads the header at that commit before calling a symbol. Mitchell Hashimoto has said GhosttyKit is not a supported package for third parties. Using it is a deliberate choice, with the pin as the compatibility boundary.

`libghostty-vt` (https://lib.ghostty.org/vt/) is a separate, documented library. Vulto does not link it for the window.

## JetBrains Mono

Vulto bundles the regular, semibold, and bold faces from JetBrains Mono 2.304, the version pinned by Ghostty. Copyright 2020 The JetBrains Mono Project Authors. The SIL Open Font License 1.1 is included as `Fonts/OFL.txt` in the app resources. [JetBrains Mono release](https://github.com/JetBrains/JetBrainsMono/releases/tag/v2.304)

## Fig completion specs

The bundled completion JSON is derived from the static command tree at Fig commit `aef52acff84c45edde61ae610cc2c964802b9a38`. [Upstream completion specs](https://github.com/withfig/autocomplete/tree/aef52acff84c45edde61ae610cc2c964802b9a38)

```
MIT License

Copyright (c) 2021 Hercules Labs Inc. (Fig)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## OpenCode

Vulto releases include the official OpenCode v1.19.6 executable. Its MIT license ships in the bundle as OpenCode-LICENSE.txt. [OpenCode source](https://github.com/anomalyco/opencode/tree/v1.19.6)

## Not included

- https://github.com/manaflow-ai/cmux is GPL-3.0. It is a reference for "a macOS app can host libghostty and read the Ghostty config." None of its source is in this repository. Do not copy it.
- https://github.com/nightly-labs/OpenBot is noncommercial. None of its source is in this repository. Do not copy it.
- Gemini CLI, Goose, Qwen Code, Cline, and Codex are external programs Vulto may spawn. Their licenses stay with those programs. Vulto does not vendor them.
