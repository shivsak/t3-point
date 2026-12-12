# Human version

**T3 Point** is a Grok Bot–style "point and ask" for T3 Code. Press **⌃Space** anywhere on your Mac. A small "T3 Code" tag follows your pointer and outlines whatever you hover over (a Slack message, a calendar event, a Notion paragraph, a web page card). **Click** to pick it; the app underneath never gets that click. A question box opens under it. Type and press **Return**. T3 Point **starts a new T3 Code thread** with your question plus what was on screen, then opens that thread in T3 Code.

## How it works

```
⌃Space ──► pick mode: hover outlines things ──► click ──► read what was picked ──► question box ──► Return
                                                          app, window, URL, text,                  │
                                                          screenshot of the window                 ▼
                                                                     t3 thread start ──► opens t3code://threads/…
```

- **Esc**, a right-click, or ⌃Space again backs out of pick mode. In the question box, Esc or clicking elsewhere closes it.
- Threads go to T3's **No project** scratch space by default.
- Screenshots are saved in `~/.t3point/captures/` and deleted after 7 days.

## Setup

1. `./build.sh` builds and installs `~/Applications/T3 Point.app`. Open it. It lives in the menu bar (pointer-with-rays icon).
2. Allow **Accessibility** (to read what's under the pointer) and **Screen Recording** (for the window screenshot). The menu shows what's missing.
3. To change the shortcut: menu → Edit settings → `"hotkey"`, then Reload settings.

Rebuilds keep the permissions: the app is signed with a local certificate (see Signing below), so macOS knows it is the same app.

## Always on

`dev.shiv.t3point.plist` is a LaunchAgent (copy in `~/Library/LaunchAgents/`). It starts T3 Point at login and restarts it after a crash. **Quit** from the menu keeps it off until the next login. The menu's "Open at login" switch is a separate mechanism, so leave it off. To turn always-on off: `launchctl bootout gui/$(id -u)/dev.shiv.t3point` and delete the plist.

## Icon

Option 5 of 10 ("Ink tile glow"), made with GPT Image 2.6 on fal in the style of `founder-goose/taste/aside`. The artwork is `Resources/AppIcon-artwork.png`; `Resources/AppIcon.icns` is that artwork on Apple's 824 px rounded square inside a 1024 canvas. The other nine options are in `icon-options/` (not in git).

## Settings

`~/.config/t3-point/config.json`:

| Key | Default | What it does |
|---|---|---|
| `hotkey` | `control+space` | e.g. `ctrl+option+space`, `cmd+shift+k` |
| `project` | `~/.t3/scratch` (No project) | Any path inside a T3 project, or a project id |
| `openThread` | `true` | Jump to the thread in T3 after starting it |
| `screenshot` | `true` | Attach a screenshot of the window |
| `provider` / `model` / `effort` | unset | e.g. `claudeAgent`, `claude-sonnet-5-5`, `high` |

---

# Agent version

- Native Swift, no Xcode project: `swiftc` over `Sources/*.swift` in `build.sh`; ad-hoc `codesign --identifier dev.shiv.t3point`; LSUIElement menu-bar app. macOS 14+.
- `HotKey.swift`: Carbon `RegisterEventHotKey` (no Accessibility needed). Default `control+space`; macOS's own ⌃Space input-source shortcuts (symbolic hotkeys 60/61) are off on this Mac.
- `Picker.swift`: pick mode. A `.cgSessionEventTap` default tap (needs Accessibility) watches mouse moves, swallows the left mouse down/drag/up, cancels on Esc (keycode 53) or right-click, and is removed after the pick. Hover runs `Capture.hoverFrame` on a serial queue, coalescing to the latest point (~30 ms each). A blue "T3 Code" tag follows the pointer. Without Accessibility the tap can't be made, so the shortcut falls back to the element under the pointer at press time.
- `Capture.swift`: `CGWindowListCopyWindowInfo` finds the top layer-0 window under the point (skips own pid) → sets `AXManualAccessibility` on that app (Electron) → `Capture.hitTest`: `AXUIElementCopyElementAtPosition` on the system-wide element, and if that lands on T3 Point's own panels, on the app under the point instead → `pickTarget` walks parents. Target = largest ancestor that is not a container role/subrole (`AXList`, `AXWebArea`, `AXApplicationGroup`, `AXContentList`…), ≤45% of window height and ≤40% of window area; stops at editable roles. Text = depth-first AXValue/AXTitle/AXDescription, deduped, capped. Surrounding = up to 6 levels above while < 3000 chars. URL from `AXWebArea.AXURL` or window `AXDocument`. Screenshot via `/usr/sbin/screencapture -x -o -l <windowID>` when `CGPreflightScreenCaptureAccess()`.
- `T3.swift`: `~/.t3/bin/t3 thread start <project> - --title <first line> --generate-title --json` (message on stdin) → `{threadId, projectId, runId}`. Link: `t3code://threads/<~/.t3/userdata/environment-id>/<threadId>` (format from `packages/shared/src/promptLinks.ts` `promptLinkAppPath`). If the CLI can't connect, opens T3 Code and retries for ~18 s.
- `Message.build`: prompt, then a `<screen_context source="T3 Point">` block (App, Window, URL, Pointed at, Selected text, Around it, Screenshot path, Notes).
- Test flags: `T3Point --capture [--at X Y] [--screenshot]` prints the message for a point (top-left coords) and exits. `--demo X Y [--demo-text "…"] [--passive]` opens the question box as if X,Y were picked. `--pick-demo X1 Y1 X2 Y2` runs pick mode without the event tap: hover at X1,Y1, then pick X2,Y2. `--passive` doesn't take the keyboard.

## Signing

`build.sh` signs with the "T3 Point Local Signing" certificate in the login keychain (self-signed, made 12 Dec 2026, valid 10 years; the certificate's public half is at `~/.t3point/signing/cert.pem`, the private key lives only in the keychain). The designated requirement is `identifier "dev.shiv.t3point" and certificate leaf = H"954e5d38…"`, so TCC grants survive rebuilds. To recreate it: make a self-signed cert with `extendedKeyUsage = codeSigning`, then `security import <p12> -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign`. Without it, `build.sh` falls back to ad hoc. After a rebuild it restarts the LaunchAgent with `launchctl kickstart -k`.

## Tested 12 Dec 2026

- Capture over Aside, Slack, Notion, Notion Calendar: Slack picks the whole message (author, time, text, unfurl); Notion picks one paragraph; the Slack composer picks just the text box.
- End to end: `T3.startThread` created a thread in No project in under 1 s; Claude got the prompt and context and replied "OK Slack".
- UI: pill, app chip and blue highlight render (screenshots taken with `--demo --passive`).
- Pick mode (12 Dec, later): `--pick-demo` showed the hover outline and tag following the pointer, no outline over a gap, and the picked block outlined with the question box under it. The event tap can be created from a trusted process.
- Not tested: a real ⌃Space press and a real click being swallowed (needs the rebuilt app's Accessibility grant), the `t3code://threads/…` link actually opening the thread in the app, the "T3 not running" retry, and "Open at login".
