import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var chatHotKey: HotKey?
    private var chatContextHotKey: HotKey?
    private var chat: ChatController?
    private var settings: SettingsController?
    private var session: PointSession?
    private var picker: Picker?
    private var config = Config.load()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "T3 Point")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        installEditMenu()
        Fonts.register()
        registerHotKey()
        Screenshots.prune()
        log("T3 Point started: Accessibility \(AXIsProcessTrusted() ? "on" : "OFF"), Screen Recording \(CGPreflightScreenCaptureAccess() ? "on" : "OFF")")
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        // Demos for screenshots (top-left coordinates). --demo X Y opens the input as if X,Y were clicked.
        let args = CommandLine.arguments
        let text = args.firstIndex(of: "--demo-text").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        func numbers(after flag: String, _ n: Int) -> [Double]? {
            guard let i = args.firstIndex(of: flag), i + n < args.count else { return nil }
            let v = args[(i + 1)...(i + n)].compactMap(Double.init)
            return v.count == n ? v : nil
        }
        if let v = numbers(after: "--demo", 2) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.addSelection(CGPoint(x: v[0], y: v[1]), .element(frame: nil, chosen: nil))
                if let text { self.session?.setText(text) }
            }
        }
        if let i = args.firstIndex(of: "--steps"), i + 1 < args.count {
            let steps = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.runSteps(steps) }
        }
    }

    /// ⌘V, ⌘C, ⌘X, ⌘A and undo in the question box. The menu bar never shows (menu-bar app), but its
    /// shortcuts still work, and Wispr Flow pastes its dictation with ⌘V.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    private var chatShortcut: String { config.chatHotkey ?? "control+space" }

    private func registerHotKey() {
        hotKey = nil
        chatHotKey = nil
        chatContextHotKey = nil
        hotKey = HotKey(spec: config.hotkey, id: 1) { [weak self] in self?.pointAtMouse() }
        if hotKey == nil { log("T3 Point: could not register shortcut \(config.hotkey)") }
        chatHotKey = HotKey(spec: chatShortcut, id: 2) { [weak self] in self?.toggleChat() }
        if chatHotKey == nil { log("T3 Point: could not register chat shortcut \(chatShortcut)") }
        let contextShortcut = config.chatContextHotkey ?? "control+option+space"
        chatContextHotKey = HotKey(spec: contextShortcut, id: 3) { [weak self] in self?.chatWithContext() }
        if chatContextHotKey == nil { log("T3 Point: could not register chat-with-context shortcut \(contextShortcut)") }
    }

    /// Opens the chat with the app you were in attached.
    @objc func chatWithContext() {
        if picker != nil { return }
        chatController().show(attachContext: true)
    }

    @objc func openSettings() {
        let chat = chatController()
        let s = settings ?? SettingsController(config: config)
        if settings == nil {
            s.model.onChange = { [weak self] config in
                self?.config = config
                self?.chat?.update(config: config)
            }
            s.onClose = { [weak self] in self?.chat?.pinned = false }
            settings = s
        }
        chat.pinned = true
        chat.show()
        s.show(config: Config.load())
    }

    /// The chat shortcut: show the chat window, or hide it if it is in front.
    @objc func toggleChat() {
        if picker != nil { return }
        chatController().toggle()
    }

    private func chatController() -> ChatController {
        if let chat { return chat }
        let c = ChatController(config: config)
        c.model.onSettings = { [weak self] in self?.openSettings() }
        chat = c
        return c
    }

    /// Settings are also changed by the chat window (its model menu), so read them fresh before changing them.
    private func changeConfig(_ change: (inout Config) -> Void) {
        config = Config.load()
        change(&config)
        config.save()
        chat?.update(config: config)
    }

    /// The shortcut: start pick mode, adding to the open (or recently closed) question if there is one.
    /// Pressing it again while picking backs out.
    @objc func pointAtMouse() {
        if let picking = picker { picking.cancel(); return }
        startPicking()
    }

    @discardableResult
    private func startPicking(interceptInput: Bool = true) -> Picker? {
        if let picker { return picker }
        let existing = session.flatMap { $0.isSubmitting ? nil : $0 }
        existing?.beginPicking()
        let p = Picker()
        p.title = existing == nil ? "T3 Code" : "Add to T3 Code"
        p.onPick = { [weak self] point, selection in
            self?.picker = nil
            self?.addSelection(point, selection)
        }
        p.onCancel = { [weak self] in
            self?.picker = nil
            self?.session?.endPicking()
        }
        if p.start(interceptInput: interceptInput) {
            picker = p
            return p
        }
        // No Accessibility permission, so clicks can't be caught: use what is under the pointer now.
        log("T3 Point: pick mode needs Accessibility; using the element under the pointer")
        addSelection(Coords.toTopLeft(NSEvent.mouseLocation), .element(frame: nil, chosen: nil))
        return nil
    }

    /// `point` is in top-left coordinates.
    private func addSelection(_ point: CGPoint, _ selection: Selection) {
        if let s = session, !s.isSubmitting {
            s.add(at: point, selection)
            return
        }
        let s = PointSession(config: config)
        s.onClose = { [weak self, weak s] in
            if let self, self.session === s { self.session = nil }
        }
        s.onAddRequest = { [weak self] in self?.startPicking() }
        s.passive = CommandLine.arguments.contains("--passive")
        session = s
        s.add(at: point, selection)
    }

    @objc private func discardDraft() { session?.close() }

    /// --steps "move:X,Y; up; click:X,Y; area:X1,Y1,X2,Y2; shot:…; type:text; hide; esc; focus; wait; snap:/path.png; quit"
    /// drives pick mode and the question box without the real mouse or keyboard, one step every 1.2 s.
    private func runSteps(_ spec: String) {
        let steps = spec.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func run(_ i: Int) {
            guard i < steps.count else { return }
            let parts = steps[i].split(separator: ":", maxSplits: 1).map(String.init)
            let arg = parts.count > 1 ? parts[1] : ""
            let n = arg.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            func pt(_ k: Int) -> CGPoint { CGPoint(x: n[k], y: n[k + 1]) }
            log("T3 Point step: \(steps[i])")
            switch parts[0] {
            case "move" where n.count == 2: startPicking(interceptInput: false)?.simulateMove(to: pt(0))
            case "up": picker?.simulateStep(+1)
            case "down": picker?.simulateStep(-1)
            case "click" where n.count == 2: startPicking(interceptInput: false)?.simulateClick(at: pt(0))
            case "area" where n.count == 4, "shot" where n.count == 4:
                let p = startPicking(interceptInput: false)
                p?.simulateDrag(from: pt(0), to: pt(2), mode: parts[0] == "area" ? .area : .screenshot)
                p?.simulateRelease(at: pt(2))
            case "esc":
                if let picker { picker.simulateCancel() } else { session?.hide(restoreFocus: true) }
            case "cmd" where arg.count == 1:
                if let window = NSApp.keyWindow, let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: arg, charactersIgnoringModifiers: arg,
                    isARepeat: false, keyCode: 0) {
                    NSApp.sendEvent(event)
                }
            case "type": session?.setText(arg)
            case "hide": session?.hide(restoreFocus: false)
            case "show": session?.show()
            case "focus": logFocus()
            case "wait": break
            case "chat": chatController().show()
            case "chattype": chatController().type(arg)
            case "chatsend": chatController().submit()
            case "chatnew": chatController().model.newChat()
            case "chatstop": chatController().model.stop()
            case "chatctx": chatWithContext()
            case "press":
                // A real key press through the event queue, e.g. press:esc or press:cmd+n.
                let parts = arg.lowercased().split(separator: "+").map(String.init)
                let codes: [String: CGKeyCode] = ["esc": 53, "n": 45, "k": 40, ",": 43, "a": 0]
                if let key = parts.last, let code = codes[key] {
                    let flags: CGEventFlags = parts.contains("cmd") ? .maskCommand : []
                    for down in [true, false] {
                        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                        e?.flags = flags
                        e?.postToPid(getpid())
                    }
                }
            case "chatkey":
                switch arg {
                case "esc": chatController().testKey("\u{1b}", keyCode: 53, command: false)
                case "cmd+n": chatController().testKey("n", keyCode: 45, command: true)
                case "cmd+k": chatController().testKey("k", keyCode: 40, command: true)
                case "a": chatController().testKey("a", keyCode: 0, command: false)
                default: break
                }
            case "chatstate":
                let c = chatController()
                log("T3 Chat state: shown \(c.isShown), messages \(c.model.messages.count), draft \"\(c.model.draft)\", context \(c.model.context?.appName ?? "none")")
            case "settings": openSettings()
            case "style": changeConfig { c in var t = c.theme; t.style = ChatTheme.Style(rawValue: arg); t.opacity = nil; c.chatTheme = t }
            case "appearance": changeConfig { c in var t = c.theme; t.appearance = ChatTheme.Appearance(rawValue: arg); c.chatTheme = t }
            case "fontsize": changeConfig { c in var t = c.theme; t.fontSize = Double(arg); c.chatTheme = t }
            case "opacity": changeConfig { c in var t = c.theme; t.opacity = Double(arg); c.chatTheme = t }
            case "chathide": chatController().hide(restoreFocus: true)
            case "message": log("T3 Point message:\n\(session?.messagePreview ?? "(no question open)")")
            case "snap": break  // a marker in the log: whoever runs the steps takes the screenshot
            case "quit": NSApp.terminate(nil)
            default: log("T3 Point: unknown step \(steps[i])")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { run(i + 1) }
        }
        run(0)
    }

    /// Logs what the system thinks is focused, as dictation tools see it.
    private func logFocus() {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
            log("T3 Point focus: box text \"\(editor.string)\", selected \(editor.selectedRange())")
        }
        DispatchQueue.global().async {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 1)
            var role = "none"
            if let focused = Capture.element(system, kAXFocusedUIElementAttribute) {
                var pid: pid_t = 0
                AXUIElementGetPid(focused, &pid)
                let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
                role = "\(Capture.string(focused, kAXRoleAttribute) ?? "?") in \(app)"
            }
            log("T3 Point focus: frontmost app \(front); focused element \(role)")
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        config = Config.load()
        let chatKey = HotKey.display(chatShortcut)
        let chatItem = NSMenuItem(title: "Chat  (\(chatKey))", action: #selector(toggleChat), keyEquivalent: "")
        chatItem.target = self
        menu.addItem(chatItem)
        if chatHotKey == nil {
            let warn = NSMenuItem(title: "⚠︎ \(chatKey) is taken by another app", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }
        let withApp = NSMenuItem(title: "Chat with this app  (\(HotKey.display(config.chatContextHotkey ?? "control+option+space")))", action: #selector(chatWithContext), keyEquivalent: "")
        withApp.target = self
        menu.addItem(withApp)
        let chatSettings = NSMenuItem(title: "Chat settings…  (\(config.chatChoice.label))", action: #selector(openSettings), keyEquivalent: "")
        chatSettings.target = self
        menu.addItem(chatSettings)
        menu.addItem(.separator())
        let shortcut = HotKey.display(config.hotkey)
        let ask = NSMenuItem(title: "Point and ask  (\(shortcut))", action: #selector(pointAtMouse), keyEquivalent: "")
        ask.target = self
        menu.addItem(ask)
        if hotKey == nil {
            let warn = NSMenuItem(title: "⚠︎ \(shortcut) is taken by another app", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }
        if let s = session, !s.isVisible {
            let discard = NSMenuItem(title: "Discard unsent question", action: #selector(discardDraft), keyEquivalent: "")
            discard.target = self
            menu.addItem(discard)
        }
        menu.addItem(.separator())

        let project = NSMenuItem(title: "New threads go to: \(projectName)", action: nil, keyEquivalent: "")
        project.isEnabled = false
        menu.addItem(project)
        let open = NSMenuItem(title: "Open thread after starting", action: #selector(toggleOpenThread), keyEquivalent: "")
        open.target = self
        open.state = config.openThread ? .on : .off
        menu.addItem(open)
        let shot = NSMenuItem(title: "Attach a screenshot of the window", action: #selector(toggleScreenshot), keyEquivalent: "")
        shot.target = self
        shot.state = config.screenshot ? .on : .off
        menu.addItem(shot)
        menu.addItem(.separator())

        let ax = AXIsProcessTrusted()
        let axItem = NSMenuItem(title: ax ? "Accessibility: allowed" : "Allow Accessibility…", action: ax ? nil : #selector(openAccessibility), keyEquivalent: "")
        axItem.target = self
        axItem.isEnabled = !ax
        menu.addItem(axItem)
        let screen = CGPreflightScreenCaptureAccess()
        let screenItem = NSMenuItem(title: screen ? "Screen Recording: allowed" : "Allow Screen Recording…", action: screen ? nil : #selector(requestScreen), keyEquivalent: "")
        screenItem.target = self
        screenItem.isEnabled = !screen
        menu.addItem(screenItem)
        let login = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())

        let edit = NSMenuItem(title: "Edit settings…", action: #selector(editConfig), keyEquivalent: "")
        edit.target = self
        menu.addItem(edit)
        let reload = NSMenuItem(title: "Reload settings", action: #selector(reloadConfig), keyEquivalent: "")
        reload.target = self
        menu.addItem(reload)
        menu.addItem(NSMenuItem(title: "Quit T3 Point", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private var projectName: String {
        let p = config.project
        if p.hasSuffix("/.t3/scratch") { return "No project" }
        return p.contains("/") ? (p as NSString).lastPathComponent : p
    }

    @objc private func toggleOpenThread() { changeConfig { $0.openThread.toggle() } }
    @objc private func toggleScreenshot() { changeConfig { $0.screenshot.toggle() } }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func requestScreen() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { log("T3 Point: login item: \(error)") }
    }

    @objc private func editConfig() {
        config = Config.load()
        config.save()
        NSWorkspace.shared.open(Config.path)
    }

    @objc private func reloadConfig() {
        config = Config.load()
        chat?.update(config: config)
        registerHotKey()
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--render-settings"), i + 1 < CommandLine.arguments.count {
    exit(ChatPreview.renderSettings(to: CommandLine.arguments[i + 1]))
}
if CommandLine.arguments.contains("--render-chat") {
    exit(ChatPreview.render(args: CommandLine.arguments))
}

// --capture [--at X Y | --area X1 Y1 X2 Y2] [--screenshot]: print what T3 Point would send, then exit.
if CommandLine.arguments.contains("--capture") {
    var mouse = Coords.toTopLeft(NSEvent.mouseLocation)
    let a = CommandLine.arguments
    if let i = a.firstIndex(of: "--at"), i + 2 < a.count, let x = Double(a[i + 1]), let y = Double(a[i + 2]) {
        mouse = CGPoint(x: x, y: y)
    }
    var ctx: ScreenContext
    if let i = a.firstIndex(of: "--area"), i + 4 < a.count {
        let v = a[(i + 1)...(i + 4)].compactMap(Double.init)
        ctx = Capture.captureArea(CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1]), excludingPID: 0)
    } else {
        ctx = Capture.capture(at: mouse, wantScreenshot: CommandLine.arguments.contains("--screenshot"), excludingPID: 0)
    }
    print(Message.build(prompt: "(your question)", context: ctx))
    if let f = ctx.targetFrame { print("\n[target frame] \(f)") }
    exit(0)
}

// One copy at a time, and the newest wins: macOS relaunches the app after a permission change, and only a
// fresh process sees the new permission. Test runs with --steps or --demo leave the real copy alone.
let testRun = CommandLine.arguments.contains { $0 == "--steps" || $0 == "--demo" }
/// A copy started with --steps or --demo, judged from its command line.
func isTestRun(pid: pid_t) -> Bool {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-o", "args=", "-p", String(pid)]
    let out = Pipe()
    ps.standardOutput = out
    guard (try? ps.run()) != nil else { return false }
    let args = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    return args.contains("--steps") || args.contains("--demo")
}

if !testRun {
    for other in NSRunningApplication.runningApplications(withBundleIdentifier: "dev.shiv.t3point")
    where other != .current && !isTestRun(pid: other.processIdentifier) {
        log("T3 Point: quitting the older copy (pid \(other.processIdentifier))")
        other.terminate()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
