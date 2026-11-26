# Embedding Ghostty

The window's terminal is Ghostty's renderer, linked as `GhosttyKit.xcframework`. Raio does not reimplement cell drawing.

## Why not libghostty-vt

https://lib.ghostty.org/vt/ is the documented C library. It parses a stream and can hand you render state so you draw the cells. It does not include Ghostty's Metal renderer, the macOS window, the PTY integration the app uses, or the config loader the app uses. A Raio built on it would look like a different terminal. The header in `third_party/ghostty/include/ghostty.h` says external embedders should use libghostty-vt. That warning is real: the C API below is the one Ghostty's own macOS app uses, and Mitchell Hashimoto has said GhosttyKit is not a supported third-party package (ghostty-org/ghostty#8998 and discussion #9075). Raio uses it anyway, pinned, because visual parity is the product. When the pin moves, re-read the header. Do not assume a symbol survived.

cmux (https://github.com/manaflow-ai/cmux, GPL-3.0) shows that a third-party AppKit app can host this library and read the user's config. Do not open its source and do not copy it. The steps below come from Ghostty's MIT files.

## Pin

| | |
| --- | --- |
| Tag | `v1.4.0` |
| Commit | `83fb95624b0439ee660c2679b43b38c8b63769cd` |
| Submodule | `third_party/ghostty` |
| Zig | `0.17.0` (`minimum_zig_version` in `build.zig.zon` at that commit) |
| Output | `Vendor/GhosttyKit.xcframework` (gitignored) |
| Resources | `Vendor/ghostty-share` (gitignored) |

Do not use Zig 0.15.2. The install table at https://ghostty.org/docs/install/build is behind the pin and still mentions 0.15.2. Do not pin Ghostty 1.3.1. A clean source build of 1.3.1 fails a `wuffs` checksum (discussion 14160). v1.4.0 vendors that dependency under `pkg/`.

## Build

On an arm64 Mac, from the repo root:

```sh
git submodule update --init --depth 1 third_party/ghostty
cd third_party/ghostty
git rev-parse HEAD
# must print 83fb95624b0439ee660c2679b43b38c8b63769cd

export PATH="$HOME/Developer/zig-0.17.0:$PATH"
zig version   # 0.17.0

sudo xcode-select -s /Applications/Xcode.app
# Xcode 26 only, if the Metal toolchain is missing:
# xcodebuild -downloadComponent MetalToolchain

zig build \
  -Doptimize=ReleaseFast \
  -Demit-xcframework=true \
  -Demit-macos-app=false \
  -Dxcframework-target=native
```

`scripts/build-ghosttykit.sh` runs those flags and copies the product into `Vendor/`.

Why each flag, from `src/build/Config.zig` at the pin:

- `-Demit-xcframework=true` builds the framework.
- `-Demit-macos-app=false` is required. The default of `emit_macos_app` is `!emit_lib_vt and emit_xcframework`, so asking for the xcframework otherwise also builds Ghostty.app.
- `-Dxcframework-target=native` builds the host slice only. `universal` also builds iOS. Raio is a Mac app. Stay on `native` so an arm64 Mac produces an arm64 framework.
- `-Doptimize=ReleaseFast` matches a daily driver. Debug builds of the framework are for a Ghostty bug, not for Raio's first run.

`src/build/GhosttyXCFramework.zig` sets the product name to `GhosttyKit` and the output to `macos/GhosttyKit.xcframework` under the source tree. The script also looks in `zig-out/macos/` and `zig-out/` because that path is an implementation detail.

gettext: `brew install gettext` if the build asks for it. A Rosetta `zig` binary silently targets x86_64. `file $(which zig)` must say arm64. `xcode-select -p` must be `.../Xcode.app/Contents/Developer`, not Command Line Tools.

`TODO(verify)` on the Mac: a git checkout of the tag builds GhosttyKit without fetching `https://release.files.ghostty.org/1.4.0/ghostty-1.4.0.tar.gz`. Ghostty's docs say a git tree can lack preprocessed files. If the git build fails for that reason, unpack the release tarball (not GitHub's generated source zip) over the submodule and re-run. Record which path worked in this file.

## Resources

`src/build/GhosttyResources.zig` installs:

- `share/terminfo`
- `share/ghostty/shell-integration`

`src/os/resourcesdir.zig` looks, in a release build, at `GHOSTTY_RESOURCES_DIR` first. On macOS it also walks up from the executable for `Contents/Resources/ghostty/terminfo/78/xterm-ghostty`.

M0 copies both trees into the app:

```
Raio.app/Contents/Resources/ghostty/terminfo/...
Raio.app/Contents/Resources/ghostty/shell-integration/...
```

And sets `GHOSTTY_RESOURCES_DIR` to that `ghostty` directory before `ghostty_app_new`. Without terminfo, programs see the wrong `TERM`. Without shell integration, OSC 133 never arrives and M4 cannot see the prompt.

`TODO(verify)` the exact layout inside `zig-out/share` after a real build. The script copies `zig-out/share` to `Vendor/ghostty-share` when it exists. Confirm `terminfo/78/xterm-ghostty` and `ghostty/shell-integration` are in there before writing the copy phase in the Xcode build.

Shell integration auto-loads when the resources dir is set:

- zsh, via a temporary `ZDOTDIR`
- bash, via `ENV` (macOS `/bin/bash` is old and may need a manual `source`)
- fish, elvish, nushell via `XDG_DATA_DIRS`

Manual zsh line, from `src/shell-integration/README.md`:

```sh
source "$GHOSTTY_RESOURCES_DIR"/shell-integration/zsh/ghostty-integration
```

OSC 133 letters in `src/shell-integration/zsh/ghostty-integration`:

| Mark | Meaning |
| --- | --- |
| A | Prompt start. Property `cl` carries the line. |
| B | Start of the input area. |
| C | Command start. The line is the command. |
| D | Command finished. Optional status. |
| P | Progress / extra marks. Do not treat P as a prompt boundary. |

## Linking

The scaffold's `project.yml` does not link GhosttyKit, so the package tests and a generate-and-build of the placeholder app do not need the framework. M0 adds the link. Suggested shape:

```yaml
settings:
  base:
    FRAMEWORK_SEARCH_PATHS: $(SRCROOT)/Vendor
    OTHER_LDFLAGS: $(inherited) -framework GhosttyKit
```

Also add a build phase that copies `Vendor/GhosttyKit.xcframework` into the app if Xcode does not embed it automatically, and a phase that copies terminfo and shell-integration into `Contents/Resources/ghostty`.

`import GhosttyKit` works when the module map is inside the xcframework. `TODO(verify)` the module name by listing `Vendor/GhosttyKit.xcframework` after the build. Ghostty's Swift app imports the module that the xcframework exports. Match that import. If the module is a clang module named `ghostty`, use that name. Do not invent a Swift overlay.

## Creating a surface

Types and functions below are in `include/ghostty.h` at the pin. Confirmed present: `ghostty_config_new`, `ghostty_config_load_file`, `ghostty_config_load_default_files`, `ghostty_config_load_recursive_files`, `ghostty_config_finalize`, `ghostty_app_new`, `ghostty_app_tick`, `ghostty_app_free`, `ghostty_surface_config_new`, `ghostty_surface_new`, `ghostty_surface_set_size`, `ghostty_surface_set_content_scale`, `ghostty_surface_set_focus`, `ghostty_surface_key`, `ghostty_surface_text`, the mouse calls, `ghostty_surface_draw`, `ghostty_surface_free`.

There is no per-frame Metal entry point on the surface in that header, other than inspector helpers (`ghostty_inspector_metal_*`). Ghostty's Swift app never calls `ghostty_surface_draw`. The renderer thread draws into the `NSView` you pass. Do not write a Metal render loop. If the view stays black after the steps below, then read `src/renderer/Thread.zig` and search the C wrapper for `ghostty_surface_draw` before adding a draw call. That investigation is `TODO(verify)`, not a guess to ship.

Sequence, matching `macos/Sources/Ghostty/Ghostty.App.swift`, `Ghostty.Config.swift`, and `Surface View/SurfaceView.swift` plus `SurfaceView_AppKit.swift`:

1. Build a `ghostty_runtime_config_t`. Set `userdata` to your app object. Set `wakeup` to a function that does `DispatchQueue.main.async { ghostty_app_tick(app) }`. Set `action` so close and new-tab requests reach Swift. Set clipboard read, confirm, and write if you want paste to work on day one. Leave `supports_selection_clipboard` false on macOS. Ghostty's Swift uses force unwraps (`NSScreen.main!`). Raio does not. Use the window's `backingScaleFactor`, and `2.0` if the window has no screen yet.
2. `ghostty_config_new`. Then `ghostty_config_load_default_files` so the user's files load in Ghostty's order. Then `ghostty_config_load_recursive_files` if you want `config-file` includes. Then `ghostty_config_finalize`. Optional later: `ghostty_config_load_file` for a Raio-specific override. Do not hard-code `~/.config/ghostty/config`.
3. `ghostty_app_new(runtime, config)`.
4. Create an `NSView` that is the surface. On `layout` and on first attach, fill a `ghostty_surface_config_t` from `ghostty_surface_config_new`:
   - `platform_tag` = `GHOSTTY_PLATFORM_MACOS`
   - `platform.macos.nsview` = `Unmanaged.passUnretained(view).toOpaque()`
   - `scale_factor` = window backing scale
   - `font_size` = 0 to mean "use config", unless you have a reason
   - `working_directory` = the project path, or nil for the home directory
   - `command` = nil to use the user's shell
5. `ghostty_surface_new(app, &config)`. Store the pointer on the view. This is what `SurfaceView_AppKit.swift` does.
6. Forward, from the view, on the main thread:
   - bounds changes → `ghostty_surface_set_size(surface, widthPx, heightPx)`. Ghostty's `SurfaceView_AppKit.swift` passes the framebuffer size from `convertToBacking`, not the point size. `ghostty_surface_size` then returns `columns`, `rows`, `width_px`, `height_px`, and cell size. Do not pass points in one argument and pixels in the other. The C signature is two `uint32_t`s and the comments in the header do not name them. The Swift call site is the evidence.
   - screen change → `ghostty_surface_set_content_scale(surface, xScale, yScale)` with the two backing scales, as in the same file around the `backingPropertiesChanged` path.
   - `viewDidMoveToWindow` / resign → `ghostty_surface_set_focus`
   - `keyDown` / flags → `ghostty_surface_key`
   - marked text and insertText → `ghostty_surface_text`
   - mouse down, drag, up, scroll → the mouse functions in the header
7. On close, `ghostty_surface_free`, then later `ghostty_app_free`.

The user's config files, from https://ghostty.org/docs/config, loaded by the library in this order. Later files override.

1. `$XDG_CONFIG_HOME/ghostty/config.ghostty` or `~/.config/ghostty/config.ghostty`
2. `$XDG_CONFIG_HOME/ghostty/config` or `~/.config/ghostty/config` (legacy)
3. `~/Library/Application Support/com.mitchellh.ghostty/config.ghostty`
4. `~/Library/Application Support/com.mitchellh.ghostty/config` (legacy)

macOS files win over XDG because they load later. `RaioPaths.ghosttyConfigCandidates` documents the same order for the settings screen. It does not replace `ghostty_config_load_default_files`.

## Input and focus

The surface view must be first responder to receive keys. ⌘L, ⌘K, and ⌘P are Raio commands in the SwiftUI `CommandMenu`. They must not also be inserted into the terminal. If Ghostty's config binds one of those chords, Raio's command wins for the three shortcuts. Document that in the settings screen at M5 rather than silently changing Ghostty behavior for every other chord.

## Pitfalls

- Shipping the app without `GHOSTTY_RESOURCES_DIR` and then wondering why `ssh` warns about terminfo.
- Calling `ghostty_*` from a background queue. Wakeup must bounce to main.
- Building a universal xcframework out of habit and waiting through an iOS slice.
- Linking the framework in the scaffold before it exists, which breaks `scripts/dev.sh` on a clean Mac. Add the link in M0, after the script has run.
- Copying a large chunk of `macos/Sources/Ghostty/` into Raio. Read it, cite it, write a smaller view that calls the same C functions. Ghostty's MIT notice stays in `THIRD_PARTY_NOTICES.md`.
- Treating libghostty-vt's render state as a shortcut to "the same pixels". It is a different pipeline.
- A black view after `ghostty_surface_new`. Check resources, scale, and that the `NSView` pointer was the real view. Then, and only then, look at `ghostty_surface_draw`.

## Files to read at the pin

- `include/ghostty.h`
- `src/build/Config.zig`
- `src/build/GhosttyXCFramework.zig`
- `src/build/GhosttyResources.zig`
- `src/os/resourcesdir.zig`
- `macos/Sources/Ghostty/Ghostty.App.swift`
- `macos/Sources/Ghostty/Ghostty.Config.swift`
- `macos/Sources/Ghostty/Surface View/SurfaceView.swift`
- `macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift`
- `src/shell-integration/README.md`
- `src/shell-integration/zsh/ghostty-integration`
