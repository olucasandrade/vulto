# Vendor

Build output only. Do not commit the binaries.

`scripts/build-ghosttykit.sh` writes:

- `GhosttyKit.xcframework` — static libghostty plus `ghostty.h`, built from the `third_party/ghostty` submodule.
- `ghostty-share/` — terminfo and shell-integration resources, when the Zig install step emits `zig-out/share`.

Both directories are gitignored. The pin (Ghostty v1.4.0, Zig 0.17.0) lives in the script and in `AGENTS.md`.

Release builds use `scripts/build-ghosttykit.sh --universal` to produce both Mac architectures and their resources under `Vendor/release/`. Native development builds use the paths above.
