# T3 Point

**Point at anything on your Mac, ask, and a new [T3 Code](https://t3.codes) thread starts with what you pointed at.**

Two shortcuts, both backed by your own T3 Code harnesses (Codex, Claude Code…), so every answer has your MCP servers, skills and memory:

- **⌃Space · Chat.** A floating ChatGPT-style window for quick questions. Answers come back in a few seconds, and each conversation is a T3 Code thread you can open later.
- **⌃⇧Space · Point.** Hover, and the thing under your pointer gets a blue outline. Click it, type a question, press Return. T3 Point starts a new T3 Code thread with your question plus what was on screen (the app, window, URL, the message or paragraph you picked, nearby text and a screenshot of the window), then opens that thread.

Website: [shivsak.github.io/t3-point](https://shivsak.github.io/t3-point/) · Download: [latest release](https://github.com/shivsak/t3-point/releases/latest)

```
⌃Space  ──► chat window ──► Return ──► answer in a few seconds (a T3 Code thread underneath)
⌃⇧Space ──► hover outlines things ──► click ──► question box ──► Return ──► new T3 Code thread, opened
```

## Install

You need macOS 14 or later and [T3 Code](https://t3.codes) with its `t3` command line tool (at `~/.t3/bin/t3`).

1. Download **T3-Point.zip** from the [latest release](https://github.com/shivsak/t3-point/releases/latest), unzip it and move **T3 Point.app** to Applications.
2. Open it. The app isn't notarized, so macOS blocks the first open: go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Allow **Accessibility** (to read what's under the pointer and catch the pick click) and **Screen Recording** (for the window screenshot). The menu bar icon shows what's missing.
4. Optional, keep it always on: `./install-login-item.sh` from a clone of this repo.

## Chat (⌃Space)

| Key | What it does |
|---|---|
| **⌃Space** | Open the chat window, or hide it when it's in front. Clicking elsewhere hides it too; the conversation stays. |
| **⌃⌥Space** | Open the chat with the app you were in attached. |
| **⌘K** or the attach button | Attach the app you were in to the next question, or take it off. |
| **⌘,** or the model menu → Chat settings… | Look and chat settings, applied live. |
| **Return** | Send. Option-Return for a new line. |
| **Esc** | Hide the chat. The conversation stays for next time. |
| **⌘N** or **+** | New chat, even while an answer is streaming (it keeps running in T3 Code). |
| Model menu | Pick the model for new chats. Changing it starts a new chat, because a thread keeps its model. |
| **↗** (top right) | Open the conversation in T3 Code. |
| **■** while waiting | Stop waiting. The thread keeps running in T3 Code. |

The app you were in isn't sent unless you ask: press ⌘K or the attach button (or open the chat with ⌃⌥Space, or turn on **Always attach the app I'm in**). It shows as a chip with **+ selection** if text was selected, goes with your next question, and **×** drops it.

**Look:** Chat settings has a **Native** style (frosted macOS glass) and a **Shivbot** style (warm off-white or near-black, Inter, black pill bubbles, a planter mark), each in System, Light or Dark, plus text size, background (see-through to solid) and width. The first message of a chat also asks the agent to answer briefly. Each chat is a thread in T3's **No project** space (or `chatProject`), with a generated title.

**Speed:** answers stream in. T3 Code sends a reply in chunks about a second apart (its own app gets the same chunks), and the chat reveals each chunk smoothly over that second. While the agent uses a tool, the window says so ("Searching the web… 3s"). With GPT-6.2 Sol at low effort, short answers finish in 1.5 to 5 seconds; a new chat can take a few seconds longer while the harness starts its MCP servers. If nothing new arrives for 45 seconds, the chat stops waiting and links the thread instead.

## Point (⌃⇧Space)

**While picking**

| Key | What it picks |
|---|---|
| **Hover, then click** | The outlined thing (a message, a cell, a paragraph). The app underneath never gets the click. |
| **↑ / ↓** | Bigger / smaller: the parent (a whole table, list, section, window) or back down. Return or a click picks it. |
| **⇧ + drag** | An area: the text visible inside the box, plus a screenshot of just that box. |
| **⌃ + drag** | A screenshot of the box only. |
| **Esc**, right-click or ⌃⇧Space | Back out. |

**In the question box**

| Key | What it does |
|---|---|
| **Return** | Start the thread with your question and every pick. |
| **⌃⇧Space** or **+** | Pick one more thing. Each pick shows as a numbered chip; **×** removes it. |
| **Esc** or a click elsewhere | Close the box. Your question and picks are kept for 60 seconds: press ⌃⇧Space and they come back with your next pick (or press Esc in pick mode to get them back as they were). |

The question box is a normal text field, so dictation tools like Wispr Flow can type into it, and ⌘V, ⌘C, ⌘A and ⌘Z work.

Threads go to T3's **No project** space unless you set a project. Screenshots are kept in `~/.t3point/captures/` for 7 days.

## Settings

`~/.config/t3-point/config.json` (menu → Edit settings, then Reload settings):

| Key | Default | What it does |
|---|---|---|
| `hotkey` | `control+shift+space` | e.g. `ctrl+option+space`, `cmd+shift+k` |
| `project` | `~/.t3/scratch` (No project) | Any path inside a T3 project, or a project id |
| `openThread` | `true` | Jump to the thread in T3 after starting it |
| `screenshot` | `true` | Attach a screenshot of the window |
| `provider` / `model` / `effort` | unset | e.g. `claudeAgent`, `claude-sonnet-5-5`, `high` |
| `keepDraftSeconds` | `60` | How long a closed, unsent question and its picks are kept |
| `chatHotkey` | `control+space` | The chat shortcut (`hotkey` is Point's, default `control+shift+space`) |
| `chat` | GPT-6.2 Sol · low | The model for new chats: `{"label", "provider", "model", "options"}`, e.g. `{"label": "Sonnet · low", "provider": "claudeAgent", "model": "claude-sonnet-5-5", "options": {"effort": "low"}}`. Codex takes `reasoningEffort`, Claude `effort`. |
| `chatChoices` | GPT-6.2 Sol low/medium, Claude Sonnet 5.5 low, Claude Opus 5.5 medium | The chat window's model menu, same shape as `chat` |
| `chatProject` | same as `project` | Where chat threads go |
| `chatInstructions` | "Answer directly and briefly…" | Added to a chat's first message |
| `chatTimeoutSeconds` | `45` | Stop waiting when nothing new arrives for this long |
| `chatTheme` | Native, System, 14 pt | `{"style": "native"/"shivbot", "appearance": "system"/"light"/"dark", "fontSize": 12–20, "opacity": 0.2–1, "width": 520–900}`; easier from Chat settings |
| `chatAttachContext` | `false` | Attach the app you were in to every question |
| `chatContextHotkey` | `control+option+space` | Opens the chat with the current app attached |

## Build from source

- `./build.sh` builds for Apple silicon and installs `~/Applications/T3 Point.app`.
- `./release.sh` builds a universal app and zips it to `dist/T3-Point.zip` without installing.

No Xcode project: plain `swiftc` over `Sources/*.swift`. Ad hoc signed builds lose the Accessibility and Screen Recording permissions on every rebuild. To keep them, make a self-signed code-signing certificate named **T3 Point Local Signing** in your login keychain and `build.sh` will use it.

The website lives in `docs/` and is served by GitHub Pages.

---

# Agent version

- Native Swift, LSUIElement menu-bar app, macOS 14+. `build.sh` targets arm64; `release.sh` makes a universal binary with `lipo` and signs ad hoc.
- `HotKey.swift`: Carbon `RegisterEventHotKey` (no Accessibility needed), one handler dispatching by id: 1 = Point (`hotkey`, default `control+shift+space`), 2 = Chat (`chatHotkey`, default `control+space`). macOS's own ⌃Space input-source shortcut (symbolic hotkeys 60/61) must be off. Pick mode ignores ⌃ and ⇧ still held from the shortcut until each is released.
- `Picker.swift`: pick mode. A `.cgSessionEventTap` default tap (needs Accessibility) watches mouse moves, flags and keys, swallows the left mouse down/drag/up, and is removed after the pick. Hover runs `Capture.hoverLevels` on a serial queue, coalescing to the latest point: the AX parent chain under the point as levels (smallest first, equal window-clipped frames merged, labelled by `AXRoleDescription`) plus `auto`, the level `pickTarget` would choose. ↑/↓ (keycodes 126/125) move through the levels and lock the choice while the pointer stays inside it; Return (36/76) picks the outlined level. A drag over 4 pt with ⇧ or ⌃ held (at press or during the drag) draws a box: ⇧ = `Selection.area`, ⌃ = `Selection.screenshot` (dashed). Esc (53), right-click or the shortcut cancel. Without Accessibility the tap can't be made, so the shortcut falls back to the element under the pointer at press time.
- `Chat.swift`: T3 Chat. `ChatController` owns a borderless `KeyPanel` (level `.floating`, movable by background) hosting SwiftUI `ChatView` through `NSHostingController` (`sizingOptions = []`; the controller sizes the panel from `sizeThatFits` on every model change, keeping the top edge fixed, 660 wide, 560 tall once a conversation exists). It activates the app on show (Wispr Flow) and hides on resign-key or Esc (window keys Esc, ⌘N, ⌘K and ⌘, are handled in a local key monitor, `ChatController.handleKey`, because the text field's editor swallows Esc); the conversation persists until ⌘N or a model change. `ChatModel.send` posts without waiting (`T3.post`): first message `t3 thread start <chatProject|project> - --title <first line> --generate-title --provider --model --option k=v… --json`, then `t3 thread send <id> - --json`; both return `threadId` and `runId` at once. `RunWatcher` then reads T3's state database read-only (`~/.t3/userdata/statev2.sqlite`, tables `orchestration_v2_projection_runs` for status and `orchestration_v2_projection_turn_items` for the run's items) every 120 ms: assistant messages joined, the live non-message item as an activity label, `error` items (a running one shows as "Retrying: …"), approval or input requests as waiting. T3's server flushes streaming text to those rows, and to its `orchestration.subscribeThread` websocket events, about once a second, so the websocket would give nothing finer. The model reveals each chunk over ~0.8 s (30 fps, ~0.25 s once complete) and commits the message when caught up. If `RunWatcher` can't open the database or the tables changed, the chat falls back to `t3 … --wait --json` (exit 1 = failed, 2 = waiting for an answer). The first message carries `chatInstructions`; any message sent with the context chip carries a `<context source="T3 Chat">` block (app, focused window title, `AXDocument`, selected text; `Capture.frontmost`). Stop, or `chatTimeoutSeconds` with no new progress, ends the wait (the server-side run continues); the thread id is known from the post, so ↗ always works. The log records first-words and finish times per answer.
- `Theme.swift` / `Settings.swift`: `ChatTheme` (all fields optional, `resolved*` getters give defaults) → `Palette` (colours and fonts per style and colour scheme), passed to views through `EnvironmentValues.palette`. Appearance is applied as `NSAppearance` on the panel, so the material follows it. Background = frosted `NSVisualEffectView` at `min(1, 2·opacity)` plus the style's ground colour at `max(0, 2·opacity − 1)`. Shivbot uses bundled Inter (`Resources/Fonts`, OFL; registered per process with `CTFontManagerRegisterFontsForURL`); the two weights are separate families, so markdown bold runs get `Inter-Medium` explicitly. `SettingsController` hosts a SwiftUI `Form`; every change saves the file and calls `ChatController.update(config:)`. While it is open the chat is `pinned` (shown, not hidden on resign-key) so changes preview live. The progress row shows while busy when no text has streamed yet, a tool is running, or no new text arrived for 2 s (between tool calls). `T3Point --render-chat out.png [style] [appearance] [fontSize] [opacity]` and `--render-settings out.png` draw them offscreen with sample content.
- `Session.swift`: `PointSession` is one question with any number of picks (`Item`s), shown as numbered chips under the input (× removes) and numbered outlines. It activates T3 Point (`NSApp.activate(ignoringOtherApps:)`) while the box shows, so the system's focused element is its `AXTextField`; dictation tools (Wispr Flow) need that, and `installEditMenu` in `main.swift` supplies ⌘V/⌘C/⌘X/⌘A/⌘Z, which a menu-bar app otherwise lacks. Esc returns focus to the previous app. Esc or resign-key hides the box; if there is text or more than one pick it is kept `keepDraftSeconds` (default 60), else closed. The shortcut or + while a session exists runs pick mode in "Add to T3 Code" mode; a pick is appended, a cancel re-shows the session. For box picks the session hides its windows, waits 120 ms and runs `screencapture -R` before showing again. Submit waits on a `DispatchGroup` for every capture.
- `main.swift`: a launch quits older running copies (newest wins, so a relaunch after a permission change takes over); `--steps`/`--demo` test runs are exempt.
- `Capture.swift`: `CGWindowListCopyWindowInfo` finds the top layer-0 window under the point (skips own pid), sets `AXManualAccessibility` on that app (Electron), then `Capture.hitTest`: `AXUIElementCopyElementAtPosition` on the system-wide element, and if that lands on T3 Point's own panels, on the app under the point instead. `pickTarget` walks parents: the target is the largest ancestor that is not a container role/subrole (`AXList`, `AXWebArea`, `AXApplicationGroup`, `AXContentList`…), ≤45% of window height and ≤40% of window area; it stops at editable roles. Text is a depth-first AXValue/AXTitle/AXDescription walk, deduped and capped. Surrounding text is up to 6 levels above while < 3000 chars. URL from `AXWebArea.AXURL` or the window's `AXDocument`. Screenshot via `/usr/sbin/screencapture -x -o -l <windowID>` when `CGPreflightScreenCaptureAccess()`.
- `T3.swift`: `~/.t3/bin/t3 thread start <project> - --title <first line> --generate-title --json` (message on stdin) returns `{threadId, projectId, runId}`. Link: `t3code://threads/<~/.t3/userdata/environment-id>/<threadId>` (format from T3's `packages/shared/src/promptLinks.ts` `promptLinkAppPath`). If the CLI can't connect, it opens T3 Code and retries for ~18 s.
- Area text (`Capture.captureArea`): hit-tests a grid across the box (~8 pt rows, ~30 pt columns, ≤600 points), keeps unique hit elements with text, sorts them top-to-bottom then left-to-right. Not a tree walk: Chromium reports scrolled-off content clamped to the viewport edge, so a frame-intersection walk sweeps in the whole page. A level picked with ↑/↓ is read whole (`subtreeText`, 8000 chars) instead of the automatic target + "around it".
- `Message.build(prompt:contexts:)`: prompt, then one `<screen_context source="T3 Point">` block. One pick: App, Window, URL, Pointed at, Selected text, Around it, Screenshot path, Notes. Several: numbered `## n.` sections. Area picks give the text inside the box and the box screenshot; screenshot picks give only the image path.
- Test flags: `T3Point --capture [--at X Y | --area X1 Y1 X2 Y2] [--screenshot]` prints the message and exits. `--demo X Y [--demo-text "…"]` opens the question box as if X,Y were picked. `--steps "move:X,Y; up; down; click:X,Y; area:X1,Y1,X2,Y2; shot:X1,Y1,X2,Y2; type:text; cmd:a; esc; hide; show; focus; message; wait; snap:/path.png; quit"` drives pick mode and the box without the real mouse or keyboard, a step every 1.2 s; `chat`, `chatctx`, `chattype:text`, `chatsend`, `chatstop`, `chatnew`, `chathide`, `settings`, `style:x`, `appearance:x`, `fontsize:n`, `opacity:n` drive the chat window (the last four change the real settings file); `focus` logs the system's focused element, `message` logs what would be sent, `snap` only logs a marker for an outside script to screenshot (the app may lack Screen Recording). `--passive` doesn't take the keyboard. Launch test runs with `open -n -a "T3 Point.app" --stdout log --stderr log --args …` so they run with the app's own permissions.
- Login item: `dev.shiv.t3point.plist` is a LaunchAgent template (`__APP__`, `__HOME__`) that `install-login-item.sh` fills in and bootstraps. `KeepAlive.SuccessfulExit=false`: restart after a crash, stay off after Quit. `build.sh` restarts it with `launchctl kickstart -k` when it is loaded.
- Signing: with a "T3 Point Local Signing" identity in the login keychain, the designated requirement pins `identifier "dev.shiv.t3point"` plus the certificate leaf, so TCC grants survive rebuilds. To make one: a self-signed cert with `extendedKeyUsage = codeSigning`, then `security import <p12> -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign`.
- Website: `docs/index.html`, one static file plus `docs/icon.png`; GitHub Pages serves `main:/docs`. The download button points at `releases/latest/download/T3-Point.zip`, so every release must upload an asset with exactly that name.
