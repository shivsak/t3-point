import AppKit

/// What the user picked in pick mode.
enum Selection {
    /// One thing on screen. `frame` is the outline shown; `chosen` is set when ↑/↓ picked a level by hand.
    case element(frame: CGRect?, chosen: AXUIElement?)
    /// ⇧ + drag: everything inside a box (its text and a screenshot of it).
    case area(CGRect)
    /// ⌃ + drag: only the pixels inside a box.
    case screenshot(CGRect)
}

/// Pick mode, between pressing the shortcut and clicking: a "T3 Code" tag follows the pointer,
/// whatever is under it gets outlined, and the click that picks it never reaches the app.
///
///   ↑ / ↓        bigger / smaller: the parent (a whole table, list, window) or back to the child
///   ⇧ + drag     an area: the text inside the box plus a screenshot of it
///   ⌃ + drag     a screenshot of the box only
///   Return       pick what is outlined;  Esc or right-click: cancel
final class Picker {
    /// The point (top-left coordinates) and what was picked.
    var onPick: ((CGPoint, Selection) -> Void)?
    var onCancel: (() -> Void)?
    /// Text on the tag that follows the pointer.
    var title = "T3 Code"

    enum DragMode { case area, screenshot }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var tag: NSPanel?
    private var tagLabel: NSTextField?
    private var hint: NSPanel?
    private var highlight: NSPanel?
    private var box: NSPanel?
    private var active = false
    private var lastPoint = CGPoint.zero

    // Click and drag.
    private var pressedAt: CGPoint?
    private var pressFlags: CGEventFlags = []
    private var dragMode: DragMode?
    private var dragRect: CGRect?
    /// A modifier held right now, shown on the tag before the drag starts.
    private var heldMode: DragMode?
    /// ⌃ and ⇧ still down from the shortcut itself; each is ignored until it is let go.
    private var heldFromShortcut: CGEventFlags = []

    // The nested things under the pointer, smallest first, and which one is outlined.
    private var levels: [Capture.Level] = []
    private var windowFrame: CGRect?
    private var index: Int?
    /// ↑/↓ was used: keep that level while the pointer stays inside it.
    private var locked = false

    private let queue = DispatchQueue(label: "t3point.hover", qos: .userInteractive)
    private var pendingPoint: CGPoint?
    private var hoverBusy = false
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// `interceptInput: false` is for demos: nothing is captured from the real mouse or keyboard.
    func start(interceptInput: Bool = true) -> Bool {
        if interceptInput {
            let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                        .rightMouseDown, .rightMouseUp, .keyDown, .flagsChanged]
            let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: mask, callback: pickerTapCallback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
            self.tap = tap
            source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            let mods = NSEvent.modifierFlags
            heldFromShortcut = CGEventFlags(rawValue: (mods.contains(.control) ? CGEventFlags.maskControl.rawValue : 0)
                                                     | (mods.contains(.shift) ? CGEventFlags.maskShift.rawValue : 0))
        }
        active = true
        if interceptInput { moved(to: Coords.toTopLeft(NSEvent.mouseLocation)) }
        return true
    }

    func cancel() {
        guard active else { return }
        stop()
        onCancel?()
    }

    // MARK: - Demos (no real input)

    func simulateMove(to p: CGPoint) { moved(to: p) }
    func simulateStep(_ delta: Int) { step(delta) }
    func simulateClick(at p: CGPoint) { lastPoint = p; pressedAt = p; released(at: p) }
    func simulateCancel() { cancel() }
    func simulateDrag(from a: CGPoint, to b: CGPoint, mode: DragMode) {
        pressedAt = a
        pressFlags = mode == .area ? .maskShift : .maskControl
        moveTag(to: a)
        dragged(to: b, flags: pressFlags)
    }
    func simulateRelease(at p: CGPoint) { released(at: p) }

    // MARK: - Events

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        case .mouseMoved:
            moved(to: event.location)
            return pass
        case .leftMouseDragged:
            dragged(to: event.location, flags: event.flags)
            return pressedAt == nil ? pass : nil
        case .leftMouseDown:
            pressedAt = event.location
            pressFlags = event.flags
            return nil  // the app never sees this click
        case .leftMouseUp:
            let p = event.location
            if pressedAt != nil { DispatchQueue.main.async { self.released(at: p) } }
            return nil
        case .rightMouseDown:
            return nil
        case .rightMouseUp:
            DispatchQueue.main.async { self.cancel() }
            return nil
        case .flagsChanged:
            let flags = event.flags
            DispatchQueue.main.async { self.modifiersChanged(flags) }
            return pass
        case .keyDown:
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 53:  // Esc
                DispatchQueue.main.async { self.cancel() }
                return nil
            case 126:  // ↑
                DispatchQueue.main.async { self.step(+1) }
                return nil
            case 125:  // ↓
                DispatchQueue.main.async { self.step(-1) }
                return nil
            case 36, 76:  // Return, Enter
                DispatchQueue.main.async { self.pickOutlined(at: self.lastPoint) }
                return nil
            default:
                return pass
            }
        default:
            return pass
        }
    }

    private func modifiersChanged(_ flags: CGEventFlags) {
        guard active else { return }
        heldFromShortcut = heldFromShortcut.intersection(flags)
        let mods = flags.subtracting(heldFromShortcut)
        heldMode = mods.contains(.maskControl) ? .screenshot : mods.contains(.maskShift) ? .area : nil
        updateTag()
    }

    private func dragged(to p: CGPoint, flags: CGEventFlags) {
        guard active else { return }
        lastPoint = p
        moveTag(to: p)
        guard let start = pressedAt else { moved(to: p); return }
        if dragMode == nil {
            let mods = flags.union(pressFlags).subtracting(heldFromShortcut)
            let mode: DragMode? = mods.contains(.maskControl) ? .screenshot : mods.contains(.maskShift) ? .area : nil
            guard let mode, hypot(p.x - start.x, p.y - start.y) > 4 else { return }
            dragMode = mode
            highlight?.orderOut(nil)
        }
        let rect = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        dragRect = rect
        showBox(rect)
        updateTag()
    }

    private func released(at p: CGPoint) {
        guard active, let start = pressedAt else { return }
        pressedAt = nil
        if let mode = dragMode, let rect = dragRect, rect.width >= 8, rect.height >= 8 {
            stop()
            // Let the outline and tag leave the screen before the box is photographed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self.onPick?(p, mode == .area ? .area(rect) : .screenshot(rect))
            }
            return
        }
        dragMode = nil
        dragRect = nil
        box?.orderOut(nil)
        pickOutlined(at: start)
    }

    private func pickOutlined(at point: CGPoint) {
        guard active else { return }
        var selection = Selection.element(frame: nil, chosen: nil)
        if let i = index, i < levels.count {
            let level = levels[i]
            selection = .element(frame: displayFrame(level), chosen: locked ? level.element : nil)
        }
        stop()
        onPick?(point, selection)
    }

    private func stop() {
        active = false
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        for panel in [tag, hint, highlight, box].compactMap({ $0 }) { panel.orderOut(nil) }
    }

    // MARK: - Bigger / smaller

    private func step(_ delta: Int) {
        guard active, dragMode == nil, !levels.isEmpty else { return }
        let current = index ?? (delta > 0 ? -1 : 1)
        let next = min(max(current + delta, 0), levels.count - 1)
        index = next
        locked = true
        showHighlight(displayFrame(levels[next]))
        updateTag()
    }

    /// Clipped to the window, so a long table that scrolls off screen is outlined where it can be seen.
    private func displayFrame(_ level: Capture.Level) -> CGRect {
        guard let windowFrame, windowFrame.intersects(level.frame) else { return level.frame }
        return level.frame.intersection(windowFrame)
    }

    // MARK: - Hover

    private func moved(to p: CGPoint) {
        guard active else { return }
        lastPoint = p
        moveTag(to: p)
        if dragMode != nil { return }
        if locked, let i = index, i < levels.count, levels[i].frame.contains(p) { return }
        if locked {
            locked = false
            updateTag()
        }
        pendingPoint = p
        guard !hoverBusy else { return }
        hoverBusy = true
        queue.async { self.hoverLoop() }
    }

    /// Reads what is under the latest pointer position; skips positions it falls behind on.
    private func hoverLoop() {
        while true {
            let point: CGPoint? = DispatchQueue.main.sync {
                let p = self.pendingPoint
                self.pendingPoint = nil
                if p == nil { self.hoverBusy = false }
                return p
            }
            guard let point else { return }
            let found = Capture.hoverLevels(at: point, excludingPID: ownPID)
            DispatchQueue.main.async {
                guard self.active, !self.locked, self.dragMode == nil else { return }
                self.levels = found?.levels ?? []
                self.windowFrame = found?.windowFrame
                self.index = found?.auto
                if let i = self.index { self.showHighlight(self.displayFrame(self.levels[i])) } else { self.highlight?.orderOut(nil) }
                self.updateTag()
            }
        }
    }

    // MARK: - Drawing

    private func showHighlight(_ frame: CGRect) {
        let rect = Coords.toAppKit(frame).insetBy(dx: -3, dy: -3)
        if let highlight {
            highlight.setFrame(rect, display: true)
        } else {
            highlight = makeHighlightPanel(rect)
        }
        highlight?.orderFront(nil)
    }

    private func showBox(_ rect: CGRect) {
        let frame = Coords.toAppKit(rect)
        let style: BoxStyle = dragMode == .screenshot ? .dashed : .solid
        if let box, (box.contentView as? SelectionBoxView)?.style == style {
            box.setFrame(frame, display: true)
        } else {
            box?.orderOut(nil)
            box = makeHighlightPanel(frame, style: style)
        }
        box?.orderFront(nil)
    }

    private var tagText: String {
        if let mode = dragMode ?? heldMode {
            var text = mode == .area ? "Area" : "Screenshot"
            if dragMode != nil, let r = dragRect { text += "  \(Int(r.width)) × \(Int(r.height))" }
            return text
        }
        if locked, let i = index, i < levels.count { return "\(title) · \(levels[i].label)" }
        return title
    }

    private func updateTag() {
        guard let tag, let tagLabel else { return }
        let text = tagText
        guard tagLabel.stringValue != text else { return }
        tagLabel.stringValue = text
        let width = ceil((text as NSString).size(withAttributes: [.font: tagLabel.font!]).width) + 22
        var frame = tag.frame
        frame.size.width = width
        tag.setFrame(frame, display: true)
        tagLabel.frame = NSRect(x: 0, y: 3, width: width, height: 16)
    }

    private func moveTag(to p: CGPoint) {
        let height: CGFloat = 22
        let origin = NSPoint(x: p.x + 14, y: Coords.primaryHeight - p.y - 18 - height)
        if tag == nil {
            let panel = overlayPanel(NSRect(origin: origin, size: NSSize(width: 74, height: height)))
            let label = NSTextField(labelWithString: "")  // updateTag below sets the text and the width
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.frame = NSRect(x: 0, y: 3, width: 74, height: 16)
            label.autoresizingMask = [.width]
            let view = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
            view.wantsLayer = true
            view.layer?.backgroundColor = accent.cgColor
            view.layer?.cornerRadius = height / 2
            view.autoresizingMask = [.width, .height]
            view.addSubview(label)
            panel.contentView = view
            panel.hasShadow = true
            tag = panel
            tagLabel = label
            showHint()
            updateTag()
        }
        tag?.setFrameOrigin(origin)
        tag?.orderFront(nil)
        hint?.setFrameOrigin(NSPoint(x: origin.x, y: origin.y - (hint?.frame.height ?? 0) - 4))
    }

    /// A one-line reminder of the keys, under the tag for the first few seconds.
    private func showHint() {
        let text = "↑ ↓  bigger / smaller     ⇧ drag  area     ⌃ drag  screenshot"
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let size = NSSize(width: ceil((text as NSString).size(withAttributes: [.font: font]).width) + 20, height: 20)
        let panel = overlayPanel(NSRect(origin: .zero, size: size))
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.82).cgColor
        view.layer?.cornerRadius = 6
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = NSColor(white: 1, alpha: 0.9)
        label.frame = NSRect(x: 10, y: 3, width: size.width - 20, height: 14)
        view.addSubview(label)
        panel.contentView = view
        hint = panel
        panel.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let panel = self?.hint else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; panel.animator().alphaValue = 0 },
                                                completionHandler: { panel.orderOut(nil) })
        }
    }
}

private func pickerTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<Picker>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}

enum BoxStyle { case solid, dashed }

/// A blue outline: solid for a thing or an area, dashed for a screenshot.
final class SelectionBoxView: NSView {
    let style: BoxStyle
    private let shape = CAShapeLayer()
    private var badgeLayer: CATextLayer?

    /// A number in the top-left corner, when several things are picked.
    var badge: String? {
        didSet {
            guard badge != oldValue else { return }
            badgeLayer?.removeFromSuperlayer()
            badgeLayer = nil
            guard let badge else { return }
            let b = CATextLayer()
            b.string = badge
            b.font = NSFont.systemFont(ofSize: 11, weight: .bold)
            b.fontSize = 11
            b.alignmentMode = .center
            b.foregroundColor = NSColor.white.cgColor
            b.backgroundColor = accent.cgColor
            b.cornerRadius = 9
            b.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            layer?.addSublayer(b)
            badgeLayer = b
            redraw()
        }
    }

    init(frame: NSRect, style: BoxStyle) {
        self.style = style
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(shape)
        shape.fillColor = accent.withAlphaComponent(style == .solid ? 0.12 : 0.05).cgColor
        shape.strokeColor = accent.cgColor
        shape.lineWidth = 2
        if style == .dashed { shape.lineDashPattern = [7, 4] }
        autoresizingMask = [.width, .height]
        redraw()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        redraw()
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 6, cornerHeight: 6, transform: nil)
        badgeLayer?.frame = CGRect(x: 4, y: bounds.height - 22, width: 18, height: 18)
        CATransaction.commit()
    }
}

func makeHighlightPanel(_ rect: NSRect, style: BoxStyle = .solid) -> NSPanel {
    let panel = overlayPanel(rect)
    panel.contentView = SelectionBoxView(frame: NSRect(origin: .zero, size: rect.size), style: style)
    return panel
}
