# T3 Point

**Point at anything on your Mac, ask, and a new [T3 Code](https://t3.codes) thread starts with what you pointed at.**

Press **⌃Space**, hover, and the thing under your pointer gets a blue outline. Click it, type a question, press Return. T3 Point starts a new T3 Code thread with your question plus what was on screen (the app, window, URL, the message or paragraph you picked, nearby text and a screenshot of the window), then opens that thread.

Website: [shivsak.github.io/t3-point](https://shivsak.github.io/t3-point/) · Download: [latest release](https://github.com/shivsak/t3-point/releases/latest)

```
⌃Space ──► hover outlines things ──► click ──► question box ──► Return ──► new T3 Code thread, opened
```

## Install

You need macOS 14 or later and [T3 Code](https://t3.codes) with its `t3` command line tool (at `~/.t3/bin/t3`).

1. Download **T3-Point.zip** from the [latest release](https://github.com/shivsak/t3-point/releases/latest), unzip it and move **T3 Point.app** to Applications.
2. Open it. The app isn't notarized, so macOS blocks the first open: go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Allow **Accessibility** (to read what's under the pointer and catch the pick click) and **Screen Recording** (for the window screenshot). The menu bar icon shows what's missing.
4. Optional, keep it always on: `./install-login-item.sh` from a clone of this repo.

## Use it

| Key | What it does |
|---|---|
| **⌃Space** | Start pick mode. Press again to back out. |
| **Click** | Pick the outlined thing. The app underneath never gets the click. |
| **Return** | Start the thread. |
| **Esc** or right-click | Cancel. |

Threads go to T3's **No project** space unless you set a project. Screenshots are kept in `~/.t3point/captures/` for 7 days.

## Settings

`~/.config/t3-point/config.json` (menu → Edit settings, then Reload settings):

| Key | Default | What it does |
|---|---|---|
| `hotkey` | `control+space` | e.g. `ctrl+option+space`, `cmd+shift+k` |
| `project` | `~/.t3/scratch` (No project) | Any path inside a T3 project, or a project id |
| `openThread` | `true` | Jump to the thread in T3 after starting it |
| `screenshot` | `true` | Attach a screenshot of the window |
| `provider` / `model` / `effort` | unset | e.g. `claudeAgent`, `claude-sonnet-5-5`, `high` |

## Build from source

- `./build.sh` builds for Apple silicon and installs `~/Applications/T3 Point.app`.
- `./release.sh` builds a universal app and zips it to `dist/T3-Point.zip` without installing.

No Xcode project: plain `swiftc` over `Sources/*.swift`. Ad hoc signed builds lose the Accessibility and Screen Recording permissions on every rebuild. To keep them, make a self-signed code-signing certificate named **T3 Point Local Signing** in your login keychain and `build.sh` will use it.

The website lives in `docs/` and is served by GitHub Pages.

---

# Agent version

- Native Swift, LSUIElement menu-bar app, macOS 14+. `build.sh` targets arm64; `release.sh` makes a universal binary with `lipo` and signs ad hoc.
- `HotKey.swift`: Carbon `RegisterEventHotKey` (no Accessibility needed). Default `control+space`; macOS's own ⌃Space input-source shortcut (symbolic hotkeys 60/61) must be off.
- `Picker.swift`: pick mode. A `.cgSessionEventTap` default tap (needs Accessibility) watches mouse moves, swallows the left mouse down/drag/up, cancels on Esc (keycode 53) or right-click, and is removed after the pick. Hover runs `Capture.hoverFrame` on a serial queue, coalescing to the latest point (~30 ms each). A blue "T3 Code" tag follows the pointer. Without Accessibility the tap can't be made, so the shortcut falls back to the element under the pointer at press time.
- `Capture.swift`: `CGWindowListCopyWindowInfo` finds the top layer-0 window under the point (skips own pid), sets `AXManualAccessibility` on that app (Electron), then `Capture.hitTest`: `AXUIElementCopyElementAtPosition` on the system-wide element, and if that lands on T3 Point's own panels, on the app under the point instead. `pickTarget` walks parents: the target is the largest ancestor that is not a container role/subrole (`AXList`, `AXWebArea`, `AXApplicationGroup`, `AXContentList`…), ≤45% of window height and ≤40% of window area; it stops at editable roles. Text is a depth-first AXValue/AXTitle/AXDescription walk, deduped and capped. Surrounding text is up to 6 levels above while < 3000 chars. URL from `AXWebArea.AXURL` or the window's `AXDocument`. Screenshot via `/usr/sbin/screencapture -x -o -l <windowID>` when `CGPreflightScreenCaptureAccess()`.
- `T3.swift`: `~/.t3/bin/t3 thread start <project> - --title <first line> --generate-title --json` (message on stdin) returns `{threadId, projectId, runId}`. Link: `t3code://threads/<~/.t3/userdata/environment-id>/<threadId>` (format from T3's `packages/shared/src/promptLinks.ts` `promptLinkAppPath`). If the CLI can't connect, it opens T3 Code and retries for ~18 s.
- `Message.build`: prompt, then a `<screen_context source="T3 Point">` block (App, Window, URL, Pointed at, Selected text, Around it, Screenshot path, Notes).
- Test flags: `T3Point --capture [--at X Y] [--screenshot]` prints the message for a point (top-left coords) and exits. `--demo X Y [--demo-text "…"] [--passive]` opens the question box as if X,Y were picked. `--pick-demo X1 Y1 X2 Y2` runs pick mode without the event tap: hover at X1,Y1, then pick X2,Y2. `--passive` doesn't take the keyboard.
- Login item: `dev.shiv.t3point.plist` is a LaunchAgent template (`__APP__`, `__HOME__`) that `install-login-item.sh` fills in and bootstraps. `KeepAlive.SuccessfulExit=false`: restart after a crash, stay off after Quit. `build.sh` restarts it with `launchctl kickstart -k` when it is loaded.
- Signing: with a "T3 Point Local Signing" identity in the login keychain, the designated requirement pins `identifier "dev.shiv.t3point"` plus the certificate leaf, so TCC grants survive rebuilds. To make one: a self-signed cert with `extendedKeyUsage = codeSigning`, then `security import <p12> -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign`.
- Website: `docs/index.html`, one static file plus `docs/icon.png`; GitHub Pages serves `main:/docs`. The download button points at `releases/latest/download/T3-Point.zip`, so every release must upload an asset with exactly that name.
