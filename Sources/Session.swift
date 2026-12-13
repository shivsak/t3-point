import AppKit

/// A panel that takes typing without making T3 Point the active app, like Spotlight.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

func overlayPanel(_ frame: NSRect) -> NSPanel {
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
/// Colors are resolved in `updateLayer` against the view's own appearance: a `.cgColor` taken at build
/// time uses whatever appearance happened to be current (the dark chat window, say), which left dark
/// fills behind dark text.
final class TintView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.88).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
        layer?.borderWidth = 0.5
        layer?.cornerRadius = superview?.layer?.cornerRadius ?? 0
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

private func addTint(to view: NSView) {
    view.layer?.borderWidth = 0
    view.addSubview(TintView(frame: view.bounds), positioned: .below, relativeTo: nil)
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

/// One question: the things picked for it, the box to type it in, and the thread it starts.
/// Closing the box (Esc or a click elsewhere) keeps the question and its picks for `keepDraftSeconds`,
/// and the next pick is added to them.
final class PointSession: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    final class Item {
        let selection: Selection
        let pointer: CGPoint
        var frame: CGRect?
        var context: ScreenContext?
        var outline: NSPanel?

        init(selection: Selection, pointer: CGPoint) {
            self.selection = selection
            self.pointer = pointer
            switch selection {
            case .element(let f, _): frame = f
            case .area(let r), .screenshot(let r): frame = r
            }
        }

        var isBox: Bool {
            if case .element = selection { return false }
            return true
        }
    }

    private let config: Config
    private var items: [Item] = []
    private let captured = DispatchGroup()
    private(set) var isVisible = false
    private(set) var isSubmitting = false
    private var picking = false
    private var hidingForScreenshot = false
    private var closed = false
    private var expiry: DispatchWorkItem?
    private var previousApp: NSRunningApplication?
    /// The latest pick point, top-left coordinates.
    private var pointer = CGPoint.zero
    /// Top-left corner of the question box (AppKit coordinates), so it stays put while picks come and go.
    private var anchor: NSPoint?

    var onClose: (() -> Void)?
    /// The + button: pick one more thing.
    var onAddRequest: (() -> Void)?
    /// Show without taking the keyboard (screenshots while someone is typing elsewhere).
    var passive = false

    private var panel: KeyPanel!
    private var pill: NSView!
    private let chipsView = NSView()
    private var chipsSize = NSSize.zero
    private var field: NSTextField!
    private var sendButton: NSButton!
    private var addButton: NSButton!
    private var spinner: NSProgressIndicator!
    private var status: NSTextField!

    private let minWidth: CGFloat = 400
    private let maxWidth: CGFloat = 640
    private let height: CGFloat = 52
    private let chipHeight: CGFloat = 28
    private let gap: CGFloat = 6

    init(config: Config) {
        self.config = config
        super.init()
        buildPanel()
    }

    /// Worth keeping when the box closes: something typed, or more than one pick.
    private var hasDraft: Bool {
        !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || items.count > 1
    }

    /// What would be sent right now, for test runs.
    var messagePreview: String {
        Message.build(prompt: field.stringValue, contexts: items.compactMap(\.context))
    }

    func setText(_ text: String) {
        field.stringValue = text
        textChanged()
    }

    // MARK: - Picks

    /// `point` is in top-left coordinates.
    func add(at point: CGPoint, _ selection: Selection) {
        guard !closed else { return }
        expiry?.cancel()
        picking = false
        let item = Item(selection: selection, pointer: point)
        items.append(item)
        pointer = point
        anchor = nil
        let config = self.config
        let ownPID = ProcessInfo.processInfo.processIdentifier
        captured.enter()

        guard item.isBox, let rect = item.frame else {
            DispatchQueue.global(qos: .userInitiated).async {
                let ctx = Capture.capture(selection, at: point, wantScreenshot: config.screenshot, excludingPID: ownPID)
                DispatchQueue.main.async { self.captureDone(item, ctx) }
            }
            show()
            return
        }

        // A box screenshot shows everything on screen, so take it before the question box and outlines come back.
        hidingForScreenshot = true
        hidePanels()
        let label = item.selection.isArea ? "area" : "screenshot"
        DispatchQueue.global(qos: .userInitiated).async {
            Thread.sleep(forTimeInterval: 0.12)
            var shot: String?
            if CGPreflightScreenCaptureAccess() { shot = Screenshots.capture(rect: rect, label: label) }
            DispatchQueue.main.async {
                self.hidingForScreenshot = false
                self.show()
            }
            var ctx = Capture.capture(selection, at: point, wantScreenshot: false, excludingPID: ownPID)
            ctx.screenshotPath = shot
            if shot == nil { ctx.notes.append("No screenshot of the area: T3 Point has no Screen Recording permission.") }
            DispatchQueue.main.async { self.captureDone(item, ctx) }
        }
    }

    private func captureDone(_ item: Item, _ ctx: ScreenContext) {
        item.context = ctx
        if item.frame == nil { item.frame = ctx.targetFrame }
        captured.leave()
        guard !closed, items.contains(where: { $0 === item }) else { return }
        rebuildChips()
        if isVisible {
            layout()
            showOutlines()
            panel.orderFront(nil)
        }
    }

    @objc private func removeItem(_ sender: NSButton) {
        guard sender.tag < items.count else { return }
        items[sender.tag].outline?.orderOut(nil)
        items.remove(at: sender.tag)
        rebuildChips()
        layout()
        showOutlines()
    }

    @objc private func addMore() { onAddRequest?() }

    /// Pick mode is running to add another thing: dim the picks so the live outline stands out.
    func beginPicking() {
        picking = true
        expiry?.cancel()
        for item in items { item.outline?.alphaValue = 0.4 }
    }

    /// Pick mode was cancelled: bring the question back as it was.
    func endPicking() {
        picking = false
        show()
    }

    // MARK: - Showing and hiding

    func show() {
        guard !closed else { return }
        expiry?.cancel()
        rebuildChips()
        layout()
        showOutlines()
        let appearing = !isVisible
        if appearing { panel.alphaValue = 0 }
        if passive {
            panel.orderFrontRegardless()
        } else {
            if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current { previousApp = front }
            // Dictation tools like Wispr Flow type into the focused field of the active app, so T3 Point must be active.
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        }
        isVisible = true
        if appearing {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    /// Esc or a click elsewhere. The question is kept for a while unless there is nothing worth keeping.
    func hide(restoreFocus: Bool) {
        guard !closed, isVisible else { return }
        isVisible = false
        hidePanels()
        if restoreFocus { previousApp?.activate() }
        guard hasDraft else { close(); return }
        let work = DispatchWorkItem { [weak self] in self?.close() }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(config.keepDraftSeconds ?? 60), execute: work)
    }

    private func hidePanels() {
        panel.orderOut(nil)
        for item in items { item.outline?.orderOut(nil) }
    }

    func close() {
        guard !closed else { return }
        closed = true
        expiry?.cancel()
        for item in items { item.outline?.orderOut(nil) }
        let panel = self.panel
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel?.animator().alphaValue = 0
        }, completionHandler: {
            panel?.orderOut(nil)
        })
        onClose?()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isSubmitting, !picking, !hidingForScreenshot else { return }
        hide(restoreFocus: false)
    }

    // MARK: - Layout

    private func screen(containing p: CGPoint) -> NSScreen {
        let appKit = NSPoint(x: p.x, y: Coords.primaryHeight - p.y)
        return NSScreen.screens.first { NSMouseInRect(appKit, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Just under the pointer, or under the picked thing when it is small, nudged left like a caption.
    private func defaultAnchor(width: CGFloat) -> NSPoint {
        var top = pointer.y + 22
        if let target = items.last?.frame, target.height < 120, target.maxY > pointer.y { top = target.maxY + 10 }
        var y = Coords.primaryHeight - top
        let visible = screen(containing: pointer).visibleFrame
        if y - height < visible.minY + 8 { y = Coords.primaryHeight - pointer.y + 22 + height }
        let x = min(max(pointer.x - 36, visible.minX + 8), visible.maxX - width - 8)
        return NSPoint(x: x, y: y)
    }

    /// The question box on top, the picks as chips under it.
    private func layout() {
        let textWidth = (field.stringValue as NSString).size(withAttributes: [.font: field.font!]).width
        let pillWidth = min(max(minWidth, textWidth + 50 + 100), maxWidth)
        let width = max(pillWidth, chipsSize.width)
        let chipsBlock = chipsSize.height > 0 ? chipsSize.height + gap : 0
        let total = height + chipsBlock
        let top = anchor ?? defaultAnchor(width: pillWidth)
        anchor = top
        let visible = screen(containing: pointer).visibleFrame
        var frame = NSRect(x: top.x, y: top.y - total, width: width, height: total)
        frame.origin.x = min(max(frame.minX, visible.minX + 8), visible.maxX - width - 8)
        frame.origin.y = min(max(frame.minY, visible.minY + 8), visible.maxY - total - 8)
        panel.setFrame(frame, display: true)
        pill.frame = NSRect(x: 0, y: chipsBlock, width: pillWidth, height: height)
        chipsView.frame = NSRect(x: 0, y: 0, width: width, height: chipsSize.height)
        panel.invalidateShadow()
    }

    private func showOutlines() {
        let numbered = items.count > 1
        for (i, item) in items.enumerated() {
            guard let f = item.frame else { item.outline?.orderOut(nil); continue }
            let rect = Coords.toAppKit(f).insetBy(dx: -3, dy: -3)
            let outline: NSPanel
            if let existing = item.outline {
                existing.setFrame(rect, display: true)
                outline = existing
            } else {
                if case .screenshot = item.selection { outline = makeHighlightPanel(rect, style: .dashed) }
                else { outline = makeHighlightPanel(rect) }
                item.outline = outline
            }
            (outline.contentView as? SelectionBoxView)?.badge = numbered ? "\(i + 1)" : nil
            outline.alphaValue = picking ? 0.4 : 1
            outline.orderFront(nil)
        }
    }

    // MARK: - Chips

    private func rebuildChips() {
        chipsView.subviews.forEach { $0.removeFromSuperview() }
        guard !items.isEmpty else { chipsSize = .zero; return }
        var rows: [[NSView]] = [[]]
        var x: CGFloat = 0
        var widest: CGFloat = 0
        for (i, item) in items.enumerated() {
            let chip = makeChip(item, index: i, numbered: items.count > 1)
            if x > 0, x + chip.frame.width > maxWidth {
                rows.append([])
                x = 0
            }
            chip.setFrameOrigin(NSPoint(x: x, y: 0))
            rows[rows.count - 1].append(chip)
            x += chip.frame.width + gap
            widest = max(widest, x - gap)
        }
        let h = CGFloat(rows.count) * chipHeight + CGFloat(rows.count - 1) * gap
        for (r, row) in rows.enumerated() {
            for chip in row {
                chip.setFrameOrigin(NSPoint(x: chip.frame.minX, y: h - CGFloat(r + 1) * chipHeight - CGFloat(r) * gap))
                chipsView.addSubview(chip)
            }
        }
        chipsSize = NSSize(width: widest, height: h)
    }

    private func makeChip(_ item: Item, index: Int, numbered: Bool) -> NSView {
        let ctx = item.context
        var icon: NSImage?
        var title: String
        var detail: String
        switch item.selection {
        case .element:
            icon = ctx?.appIcon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            title = ctx?.appName ?? "Reading…"
            detail = ctx.map { $0.targetText.isEmpty ? ($0.windowTitle ?? "") : $0.targetText } ?? ""
        case .area(let r):
            icon = NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: nil)
            title = "Area"
            detail = ctx.map { $0.targetText.isEmpty ? $0.appName : $0.targetText } ?? "\(Int(r.width)) × \(Int(r.height))"
        case .screenshot(let r):
            icon = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
            title = "Screenshot"
            detail = "\(Int(r.width)) × \(Int(r.height))"
        }
        detail = detail.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if detail.count > 28 { detail = String(detail.prefix(26)).trimmingCharacters(in: .whitespaces) + "…" }

        let text = NSMutableAttributedString()
        if numbered {
            text.append(NSAttributedString(string: "\(index + 1)  ", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: accent]))
        }
        text.append(NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor]))
        if !detail.isEmpty {
            text.append(NSAttributedString(string: "  " + detail, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        let pad: CGFloat = 9
        let iconSize: CGFloat = 16
        let close: CGFloat = 16
        let labelWidth = ceil(text.size().width) + 8
        let width = pad + iconSize + 6 + labelWidth + 4 + close + 6

        let chip = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: chipHeight))
        chip.material = .popover
        chip.state = .active
        chip.wantsLayer = true
        chip.layer?.cornerRadius = 8
        chip.layer?.masksToBounds = true
        addTint(to: chip)

        let iconView = NSImageView(frame: NSRect(x: pad, y: (chipHeight - iconSize) / 2, width: iconSize, height: iconSize))
        iconView.image = icon
        iconView.contentTintColor = .secondaryLabelColor
        chip.addSubview(iconView)
        let label = NSTextField(labelWithAttributedString: text)
        label.frame = NSRect(x: pad + iconSize + 6, y: (chipHeight - 16) / 2, width: labelWidth, height: 16)
        label.lineBreakMode = .byTruncatingTail
        chip.addSubview(label)
        let remove = NSButton(frame: NSRect(x: width - close - 6, y: (chipHeight - close) / 2, width: close, height: close))
        remove.isBordered = false
        remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        remove.contentTintColor = .tertiaryLabelColor
        remove.toolTip = "Remove this pick"
        remove.tag = index
        remove.target = self
        remove.action = #selector(removeItem(_:))
        chip.addSubview(remove)
        return chip
    }

    // MARK: - The question box

    private func buildPanel() {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: minWidth, height: height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self
        // Same light/dark as the chat (Chat settings → Appearance); System follows macOS.
        panel.appearance = config.theme.nsAppearance
        let container = NSView(frame: NSRect(x: 0, y: 0, width: minWidth, height: height))
        panel.contentView = container
        container.addSubview(chipsView)

        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: minWidth, height: height))
        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = height / 2
        root.layer?.masksToBounds = true
        addTint(to: root)
        container.addSubview(root)
        pill = root
        let width = minWidth

        let logo = LogoView(frame: NSRect(x: 12, y: (height - 28) / 2, width: 28, height: 28))
        root.addSubview(logo)

        let field = NSTextField(frame: NSRect(x: 50, y: (height - 24) / 2, width: width - 50 - 90, height: 24))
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

        let add = NSButton(frame: NSRect(x: width - 80, y: (height - 30) / 2, width: 30, height: 30))
        add.isBordered = false
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Pick something else")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        add.contentTintColor = .secondaryLabelColor
        add.toolTip = "Pick something else to send too (⌃Space)"
        add.target = self
        add.action = #selector(addMore)
        add.autoresizingMask = [.minXMargin]
        root.addSubview(add)
        self.addButton = add

        let send = NSButton(frame: NSRect(x: width - 42, y: (height - 30) / 2, width: 30, height: 30))
        send.isBordered = false
        send.wantsLayer = true
        send.layer?.backgroundColor = accent.cgColor
        send.layer?.cornerRadius = 15
        send.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "Send")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .bold))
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

        self.panel = panel
    }

    // MARK: - Typing

    func controlTextDidChange(_ obj: Notification) { textChanged() }

    private func textChanged() {
        sendButton.alphaValue = field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1
        layout()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            submit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(restoreFocus: true)
            return true
        default:
            return false
        }
    }

    // MARK: - Sending

    @objc func submit() {
        let prompt = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        field.isEditable = false
        sendButton.isHidden = true
        addButton.isHidden = true
        spinner.startAnimation(nil)
        let config = self.config
        captured.notify(queue: .global(qos: .userInitiated)) { [self] in
            let contexts = DispatchQueue.main.sync { self.items.compactMap(\.context) }
            let message = Message.build(prompt: prompt, contexts: contexts)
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
                else { self.previousApp?.activate() }
                self.close()
            }
        case .failure(let failure):
            isSubmitting = false
            showStatus(failure.description, color: .systemRed)
            log("T3 Point: could not start thread: \(failure.description)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                guard !self.closed else { return }
                self.status.isHidden = true
                self.field.isHidden = false
                self.field.isEditable = true
                self.sendButton.isHidden = false
                self.addButton.isHidden = false
                self.panel.makeFirstResponder(self.field)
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
}

private extension Selection {
    var isArea: Bool {
        if case .area = self { return true }
        return false
    }
}
