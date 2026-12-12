import AppKit

/// Pick mode, between pressing the shortcut and clicking: a "T3 Code" tag follows the pointer,
/// whatever is under it gets outlined, and the click that picks it never reaches the app.
final class Picker {
    /// The picked point (top-left coordinates) and the outlined frame at that moment.
    var onPick: ((CGPoint, CGRect?) -> Void)?
    var onCancel: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var tag: NSPanel?
    private var highlight: NSPanel?
    private var active = false
    private var pressedAt: CGPoint?
    private var currentFrame: CGRect?

    private let queue = DispatchQueue(label: "t3point.hover", qos: .userInteractive)
    private var pendingPoint: CGPoint?
    private var hoverBusy = false
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// `interceptInput: false` is for demos: nothing is captured from the real mouse or keyboard.
    func start(interceptInput: Bool = true) -> Bool {
        if interceptInput {
            let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                        .rightMouseDown, .rightMouseUp, .keyDown]
            let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: mask, callback: pickerTapCallback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
            self.tap = tap
            source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        active = true
        let mouse = Coords.toTopLeft(NSEvent.mouseLocation)
        if interceptInput { moved(to: mouse) }
        return true
    }

    func cancel() {
        guard active else { return }
        stop()
        onCancel?()
    }

    /// For demos: act as if the pointer moved here, or clicked here.
    func simulateMove(to p: CGPoint) { moved(to: p) }
    func simulatePick(at p: CGPoint) { pressedAt = p; finishPick() }

    // MARK: - Events

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .mouseMoved, .leftMouseDragged:
            moved(to: event.location)
            return pressedAt == nil ? Unmanaged.passUnretained(event) : nil
        case .leftMouseDown:
            pressedAt = event.location
            return nil  // the app never sees this click
        case .leftMouseUp:
            if pressedAt != nil { DispatchQueue.main.async { self.finishPick() } }
            return nil
        case .rightMouseDown:
            return nil
        case .rightMouseUp:
            DispatchQueue.main.async { self.cancel() }
            return nil
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 {  // Esc
                DispatchQueue.main.async { self.cancel() }
                return nil
            }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func finishPick() {
        guard active, let point = pressedAt else { return }
        let frame = currentFrame
        stop()
        onPick?(point, frame)
    }

    private func stop() {
        active = false
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        tag?.orderOut(nil)
        highlight?.orderOut(nil)
    }

    // MARK: - Hover

    private func moved(to p: CGPoint) {
        guard active else { return }
        moveTag(to: p)
        pendingPoint = p
        guard !hoverBusy else { return }
        hoverBusy = true
        queue.async { self.hoverLoop() }
    }

    /// Reads the element under the latest pointer position; skips positions it falls behind on.
    private func hoverLoop() {
        while true {
            let point: CGPoint? = DispatchQueue.main.sync {
                let p = self.pendingPoint
                self.pendingPoint = nil
                if p == nil { self.hoverBusy = false }
                return p
            }
            guard let point else { return }
            let frame = Capture.hoverFrame(at: point, excludingPID: ownPID)
            DispatchQueue.main.async {
                guard self.active else { return }
                self.currentFrame = frame
                self.showHighlight(frame)
            }
        }
    }

    private func showHighlight(_ frame: CGRect?) {
        guard let frame else {
            highlight?.orderOut(nil)
            return
        }
        let rect = Coords.toAppKit(frame).insetBy(dx: -3, dy: -3)
        if let highlight {
            highlight.setFrame(rect, display: true)
            highlight.orderFront(nil)
        } else {
            highlight = makeHighlightPanel(rect)
            highlight?.orderFront(nil)
        }
    }

    private func moveTag(to p: CGPoint) {
        let size = NSSize(width: 74, height: 22)
        let origin = NSPoint(x: p.x + 14, y: Coords.primaryHeight - p.y - 18 - size.height)
        if tag == nil {
            let panel = overlayPanel(NSRect(origin: origin, size: size))
            let label = NSTextField(labelWithString: "T3 Code")
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.frame = NSRect(x: 0, y: 3, width: size.width, height: 16)
            let view = NSView(frame: NSRect(origin: .zero, size: size))
            view.wantsLayer = true
            view.layer?.backgroundColor = accent.cgColor
            view.layer?.cornerRadius = size.height / 2
            view.addSubview(label)
            panel.contentView = view
            panel.hasShadow = true
            tag = panel
        }
        tag?.setFrameOrigin(origin)
        tag?.orderFront(nil)
    }
}

private func pickerTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<Picker>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}

/// The blue outline around the thing being pointed at.
func makeHighlightPanel(_ rect: NSRect) -> NSPanel {
    let panel = overlayPanel(rect)
    let view = NSView(frame: NSRect(origin: .zero, size: rect.size))
    view.wantsLayer = true
    view.layer?.borderWidth = 2
    view.layer?.borderColor = accent.cgColor
    view.layer?.backgroundColor = accent.withAlphaComponent(0.12).cgColor
    view.layer?.cornerRadius = 6
    view.autoresizingMask = [.width, .height]
    panel.contentView = view
    return panel
}
