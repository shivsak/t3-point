import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var session: PointSession?
    private var picker: Picker?
    private var config = Config.load()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "T3 Point")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        registerHotKey()
        Screenshots.prune()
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
                self.openSession(at: CGPoint(x: v[0], y: v[1]), target: nil, prefill: text)
            }
        }
        if let v = numbers(after: "--pick-demo", 4) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.pickDemo(CGPoint(x: v[0], y: v[1]), CGPoint(x: v[2], y: v[3]), text: text)
            }
        }
    }

    private func registerHotKey() {
        hotKey = nil
        hotKey = HotKey(spec: config.hotkey) { [weak self] in self?.pointAtMouse() }
        if hotKey == nil { NSLog("T3 Point: could not register shortcut \(config.hotkey)") }
    }

    /// The shortcut: start pick mode. Pressing it again (or Esc) backs out.
    @objc func pointAtMouse() {
        if let open = session { open.close(); return }
        if let picking = picker { picking.cancel(); return }
        let p = Picker()
        p.onPick = { [weak self] point, frame in
            self?.picker = nil
            self?.openSession(at: point, target: frame)
        }
        p.onCancel = { [weak self] in self?.picker = nil }
        if p.start() {
            picker = p
        } else {
            // No Accessibility permission, so clicks can't be caught: use what is under the pointer now.
            NSLog("T3 Point: pick mode needs Accessibility; using the element under the pointer")
            openSession(at: Coords.toTopLeft(NSEvent.mouseLocation), target: nil)
        }
    }

    /// `point` is in top-left coordinates.
    private func openSession(at point: CGPoint, target: CGRect?, prefill: String? = nil) {
        session?.close()
        let s = PointSession(config: config, pointer: NSPoint(x: point.x, y: Coords.primaryHeight - point.y))
        s.onClose = { [weak self, weak s] in
            if let self, self.session === s { self.session = nil }
        }
        s.prefill = prefill
        s.passive = CommandLine.arguments.contains("--passive")
        s.initialTarget = target
        session = s
        s.start()
    }

    /// --pick-demo X1 Y1 X2 Y2: pick mode without touching the real mouse; hover at X1,Y1, then click at X2,Y2.
    private func pickDemo(_ a: CGPoint, _ b: CGPoint, text: String?) {
        let p = Picker()
        picker = p
        p.onPick = { [weak self] point, frame in
            self?.picker = nil
            self?.openSession(at: point, target: frame, prefill: text)
        }
        _ = p.start(interceptInput: false)
        p.simulateMove(to: a)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            p.simulateMove(to: b)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { p.simulatePick(at: b) }
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let shortcut = HotKey.display(config.hotkey)
        let ask = NSMenuItem(title: "Point and ask  (\(shortcut))", action: #selector(pointAtMouse), keyEquivalent: "")
        ask.target = self
        menu.addItem(ask)
        if hotKey == nil {
            let warn = NSMenuItem(title: "⚠︎ \(shortcut) is taken by another app", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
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

    @objc private func toggleOpenThread() { config.openThread.toggle(); config.save() }
    @objc private func toggleScreenshot() { config.screenshot.toggle(); config.save() }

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
        } catch { NSLog("T3 Point: login item: \(error)") }
    }

    @objc private func editConfig() {
        config.save()
        NSWorkspace.shared.open(Config.path)
    }

    @objc private func reloadConfig() {
        config = Config.load()
        registerHotKey()
    }
}

// --capture: print what T3 Point would send for the element under the pointer, then exit.
if CommandLine.arguments.contains("--capture") {
    var mouse = Coords.toTopLeft(NSEvent.mouseLocation)
    let a = CommandLine.arguments
    if let i = a.firstIndex(of: "--at"), i + 2 < a.count, let x = Double(a[i + 1]), let y = Double(a[i + 2]) {
        mouse = CGPoint(x: x, y: y)
    }
    let ctx = Capture.capture(at: mouse, wantScreenshot: CommandLine.arguments.contains("--screenshot"), excludingPID: 0)
    print(Message.build(prompt: "(your question)", context: ctx))
    if let f = ctx.targetFrame { print("\n[target frame] \(f)") }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
