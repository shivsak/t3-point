import AppKit

/// A panel that takes typing without making T3 Point the active app, like Spotlight.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private func overlayPanel(_ frame: NSRect) -> NSPanel {
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .popUpMenu
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    return panel
}

/// A solid-enough fill over the blur, so the pill reads on dark or busy backgrounds.
private func addTint(to view: NSView) {
    let tint = NSView(frame: view.bounds)
    tint.wantsLayer = true
    tint.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.88).cgColor
    tint.autoresizingMask = [.width, .height]
    view.addSubview(tint, positioned: .below, relativeTo: nil)
}

let accent = NSColor(srgbRed: 0.12, green: 0.53, blue: 0.96, alpha: 1)

/// The round T3 mark on the left of the input.
final class LogoView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        accent.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let text = NSAttributedString(string: "T3", attributes: [
            .font: NSFont.systemFont(ofSize: bounds.height * 0.4, weight: .heavy),
            .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2 + 0.5))
    }
}

/// One press of the shortcut: highlight what's under the pointer, ask, start a T3 thread.
final class PointSession: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let config: Config
    private let pointer: CGPoint  // top-left coordinates
    private var context: ScreenContext?
    private let captured = DispatchGroup()
    private var submitting = false
    private var closed = false
    var onClose: (() -> Void)?
    /// Text to type in for demos and screenshots.
    var prefill: String?
    /// Show without taking the keyboard (screenshots while someone is typing elsewhere).
    var passive = false

    private var highlight: NSPanel?
    private var chip: NSPanel?
    private var input: KeyPanel!
    private var field: NSTextField!
    private var sendButton: NSButton!
    private var spinner: NSProgressIndicator!
    private var status: NSTextField!

    private let minWidth: CGFloat = 380
    private let maxWidth: CGFloat = 640
    private let height: CGFloat = 52

    init(config: Config, pointer appKitPoint: NSPoint) {
        self.config = config
        self.pointer = Coords.toTopLeft(appKitPoint)
        super.init()
    }

    func start() {
        // Read the screen first, off the main thread, while the input is already up.
        captured.enter()
        let pointer = self.pointer
        let config = self.config
        let ownPID = ProcessInfo.processInfo.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async {
            let ctx = Capture.capture(at: pointer, wantScreenshot: config.screenshot, excludingPID: ownPID)
            DispatchQueue.main.async {
                self.context = ctx
                self.captured.leave()
                if !self.closed { self.showContext(ctx) }
            }
        }
        showInput(below: nil)
        if let prefill {
            field.stringValue = prefill
            textChanged()
        }
    }

    // MARK: - UI

    private func screen(containing p: CGPoint) -> NSScreen {
        let appKit = NSPoint(x: p.x, y: Coords.primaryHeight - p.y)
        return NSScreen.screens.first { NSMouseInRect(appKit, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func inputOrigin(width: CGFloat, below target: CGRect?) -> NSPoint {
        // Just under the pointer (or under the thing pointed at, when it is small), nudged left like a caption.
        var top = pointer.y + 22
        if let target, target.height < 120, target.maxY > pointer.y { top = target.maxY + 10 }
        var origin = NSPoint(x: pointer.x - 36, y: Coords.primaryHeight - top - height)
        let visible = screen(containing: pointer).visibleFrame
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - width - 8)
        if origin.y < visible.minY + 8 {
            // No room below: go above the pointer.
            origin.y = Coords.primaryHeight - pointer.y + 22
        }
        origin.y = min(origin.y, visible.maxY - height - 8)
        return origin
    }

    private func showInput(below target: CGRect?) {
        let width = minWidth
        let frame = NSRect(origin: inputOrigin(width: width, below: target), size: NSSize(width: width, height: height))
        let panel = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self

        let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = height / 2
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 0.5
        root.layer?.borderColor = NSColor.separatorColor.cgColor
        root.autoresizingMask = [.width, .height]
        addTint(to: root)
        panel.contentView = root

        let logo = LogoView(frame: NSRect(x: 12, y: (height - 28) / 2, width: 28, height: 28))
        root.addSubview(logo)

        let field = NSTextField(frame: NSRect(x: 50, y: (height - 24) / 2, width: width - 50 - 52, height: 24))
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17)
        field.placeholderString = "Ask T3 Code"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.delegate = self
        field.autoresizingMask = [.width]
        root.addSubview(field)
        self.field = field

        let status = NSTextField(labelWithString: "")
        status.frame = field.frame
        status.font = .systemFont(ofSize: 15, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.isHidden = true
        status.autoresizingMask = [.width]
        root.addSubview(status)
        self.status = status

        let send = NSButton(frame: NSRect(x: width - 42, y: (height - 30) / 2, width: 30, height: 30))
        send.isBordered = false
        send.wantsLayer = true
        send.layer?.backgroundColor = accent.cgColor
        send.layer?.cornerRadius = 15
        let arrow = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "Send")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .bold))
        send.image = arrow
        send.contentTintColor = .white
        send.target = self
        send.action = #selector(submit)
        send.autoresizingMask = [.minXMargin]
        send.alphaValue = 0.45
        root.addSubview(send)
        self.sendButton = send

        let spinner = NSProgressIndicator(frame: NSRect(x: width - 39, y: (height - 22) / 2, width: 22, height: 22))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.autoresizingMask = [.minXMargin]
        root.addSubview(spinner)
        self.spinner = spinner

        input = panel
        panel.alphaValue = 0
        if passive { panel.orderFrontRegardless() } else {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private func showContext(_ ctx: ScreenContext) {
        if let target = ctx.targetFrame {
            let rect = Coords.toAppKit(target).insetBy(dx: -3, dy: -3)
            let panel = overlayPanel(rect)
            let view = NSView(frame: NSRect(origin: .zero, size: rect.size))
            view.wantsLayer = true
            view.layer?.borderWidth = 2
            view.layer?.borderColor = accent.cgColor
            view.layer?.backgroundColor = accent.withAlphaComponent(0.12).cgColor
            view.layer?.cornerRadius = 6
            panel.contentView = view
            panel.orderFront(nil)
            highlight = panel
            // Sit the input under the highlighted thing, as long as that stays near the pointer.
            let origin = inputOrigin(width: input.frame.width, below: target)
            input.setFrameOrigin(origin)
        }
        showChip(ctx)
        input.orderFront(nil)
    }

    private func showChip(_ ctx: ScreenContext) {
        let snippet = (ctx.targetText.isEmpty ? (ctx.windowTitle ?? "") : ctx.targetText)
            .replacingOccurrences(of: "\n", with: " ")
        let short = snippet.count > 34 ? String(snippet.prefix(32)).trimmingCharacters(in: .whitespaces) + "…" : snippet

        let name = NSAttributedString(string: ctx.appName, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
        let detail = NSAttributedString(string: short, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
        let iconSize: CGFloat = 18
        let pad: CGFloat = 10
        let width = pad + iconSize + 6 + ceil(name.size().width) + (short.isEmpty ? 0 : 6 + ceil(detail.size().width)) + pad + 2
        let chipHeight: CGFloat = 30

        // Above the highlighted thing, else above the input.
        var origin: NSPoint
        if let target = ctx.targetFrame {
            let r = Coords.toAppKit(target)
            origin = NSPoint(x: r.minX - 3, y: r.maxY + 6)
        } else {
            origin = NSPoint(x: input.frame.minX + 6, y: input.frame.maxY + 6)
        }
        let visible = screen(containing: pointer).visibleFrame
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - width - 4)
        origin.y = min(origin.y, visible.maxY - chipHeight - 4)

        let panel = overlayPanel(NSRect(origin: origin, size: NSSize(width: width, height: chipHeight)))
        panel.hasShadow = true
        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: chipHeight))
        root.material = .popover
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = 9
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 0.5
        root.layer?.borderColor = NSColor.separatorColor.cgColor
        addTint(to: root)
        panel.contentView = root

        let icon = NSImageView(frame: NSRect(x: pad, y: (chipHeight - iconSize) / 2, width: iconSize, height: iconSize))
        icon.image = ctx.appIcon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        root.addSubview(icon)
        let label = NSTextField(labelWithAttributedString: {
            let s = NSMutableAttributedString(attributedString: name)
            if !short.isEmpty {
                s.append(NSAttributedString(string: "  "))
                s.append(detail)
            }
            return s
        }())
        label.frame = NSRect(x: pad + iconSize + 6, y: (chipHeight - 18) / 2, width: width - pad - iconSize - 6 - pad + 4, height: 18)
        label.lineBreakMode = .byTruncatingTail
        root.addSubview(label)

        panel.orderFront(nil)
        chip = panel
    }

    // MARK: - Typing

    func controlTextDidChange(_ obj: Notification) { textChanged() }

    private func textChanged() {
        let text = field.stringValue
        sendButton.alphaValue = text.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1
        let textWidth = (text as NSString).size(withAttributes: [.font: field.font!]).width
        let width = min(max(minWidth, textWidth + 50 + 64), maxWidth)
        if abs(width - input.frame.width) > 1 {
            var frame = input.frame
            frame.size.width = width
            let visible = screen(containing: pointer).visibleFrame
            if frame.maxX > visible.maxX - 8 { frame.origin.x = visible.maxX - 8 - width }
            input.setFrame(frame, display: true)
            input.invalidateShadow()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            submit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if !submitting { close() }
    }

    // MARK: - Sending

    @objc func submit() {
        let prompt = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !submitting else { return }
        submitting = true
        field.isEditable = false
        sendButton.isHidden = true
        spinner.startAnimation(nil)
        let config = self.config
        captured.notify(queue: .global(qos: .userInitiated)) { [self] in
            let ctx = DispatchQueue.main.sync { self.context } ?? ScreenContext()
            let message = Message.build(prompt: prompt, context: ctx)
            let title = String(prompt.split(separator: "\n").first ?? Substring(prompt)).prefix(80)
            let result = T3.startThread(message: message, title: String(title), config: config)
            DispatchQueue.main.async { self.finish(result) }
        }
    }

    private func finish(_ result: Result<T3.Started, T3.Failure>) {
        spinner.stopAnimation(nil)
        switch result {
        case .success(let started):
            showStatus("✓  Started in T3 Code", color: .secondaryLabelColor)
            DispatchQueue.main.asyncAfter(deadline: .now() + (config.openThread ? 0.35 : 1.0)) {
                if self.config.openThread, let link = started.link { NSWorkspace.shared.open(link) }
                self.close()
            }
        case .failure(let failure):
            submitting = false
            showStatus(failure.description, color: .systemRed)
            NSLog("T3 Point: could not start thread: \(failure.description)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                guard !self.closed else { return }
                self.status.isHidden = true
                self.field.isHidden = false
                self.field.isEditable = true
                self.sendButton.isHidden = false
                self.input.makeFirstResponder(self.field)
            }
        }
    }

    private func showStatus(_ text: String, color: NSColor) {
        status.stringValue = text
        status.textColor = color
        status.toolTip = text
        status.isHidden = false
        field.isHidden = true
    }

    func close() {
        guard !closed else { return }
        closed = true
        for panel in [highlight, chip].compactMap({ $0 }) { panel.orderOut(nil) }
        let input = self.input
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            input?.animator().alphaValue = 0
        }, completionHandler: {
            input?.orderOut(nil)
        })
        onClose?()
    }
}
