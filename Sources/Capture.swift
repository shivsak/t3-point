import AppKit
import ApplicationServices

/// What was under the pointer when the shortcut was pressed.
struct ScreenContext {
    var appName: String = "Unknown app"
    var bundleID: String?
    var appIcon: NSImage?
    var pid: pid_t = 0
    var windowTitle: String?
    var url: String?
    var role: String?
    /// Text of the thing pointed at (a message, an event, a cell, a paragraph).
    var targetText: String = ""
    /// Its frame in global top-left screen coordinates (what AX and CGWindow use).
    var targetFrame: CGRect?
    var selectedText: String?
    var surroundingText: String?
    var windowID: CGWindowID?
    var screenshotPath: String?
    var notes: [String] = []
}

enum Capture {
    /// Roles that are whole regions of a window, never "the thing" being pointed at.
    private static let containerRoles: Set<String> = [
        "AXWindow", "AXApplication", "AXScrollArea", "AXWebArea", "AXList", "AXTable", "AXOutline",
        "AXSplitGroup", "AXTabGroup", "AXBrowser", "AXSheet", "AXDrawer", "AXLayoutArea", "AXSplitter",
    ]
    private static let containerSubroles: Set<String> = ["AXApplicationGroup", "AXTabPanel", "AXContentList", "AXLandmarkMain"]
    private static let editableRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"]

    /// `point` is in global top-left coordinates.
    static func capture(at point: CGPoint, wantScreenshot: Bool, excludingPID: pid_t) -> ScreenContext {
        var ctx = ScreenContext()

        // Find which app owns the window under the pointer first, so Electron and Chrome apps can be
        // asked to turn their accessibility tree on before we read it.
        let windowInfo = topWindow(at: point, excludingPID: excludingPID)
        if let info = windowInfo {
            ctx.pid = info.pid
            ctx.windowID = info.id
            ctx.windowTitle = info.title
        }
        if ctx.pid != 0 { enableAccessibilityTree(pid: ctx.pid) }

        var hit: AXUIElement?
        if AXIsProcessTrusted() {
            hit = hitTest(point, windowPID: windowInfo?.pid, excludingPID: excludingPID)
        } else {
            ctx.notes.append("T3 Point has no Accessibility permission, so it could not read the element under the pointer.")
        }

        if let hit {
            var pid: pid_t = 0
            AXUIElementGetPid(hit, &pid)
            if pid != 0 { ctx.pid = pid }
            readElement(hit, into: &ctx)
        }

        if let app = NSRunningApplication(processIdentifier: ctx.pid) {
            ctx.appName = app.localizedName ?? ctx.appName
            ctx.bundleID = app.bundleIdentifier
            ctx.appIcon = app.icon
        } else if let info = windowInfo {
            ctx.appName = info.owner
        }

        if ctx.pid != 0 {
            ctx.selectedText = selectedText(pid: ctx.pid)
        }

        if wantScreenshot, let id = ctx.windowID {
            if CGPreflightScreenCaptureAccess() {
                ctx.screenshotPath = Screenshots.capture(windowID: id, appName: ctx.appName)
            } else {
                ctx.notes.append("No screenshot: T3 Point has no Screen Recording permission.")
            }
        }
        return ctx
    }

    // MARK: - What is under a point

    /// The element under `point`, skipping T3 Point's own outline and tag windows.
    static func hitTest(_ point: CGPoint, windowPID: pid_t?, excludingPID: pid_t) -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.6)
        var element: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success,
           let element {
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            if pid != excludingPID { return element }
        }
        // Our own panel was on top: ask the app whose window is under the point instead.
        guard let windowPID else { return nil }
        let app = AXUIElementCreateApplication(windowPID)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var inApp: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &inApp) == .success else { return nil }
        return inApp
    }

    /// Frame of the thing under the pointer, for the live outline in pick mode. Cheap: no text is read.
    static func hoverFrame(at point: CGPoint, excludingPID: pid_t) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let info = topWindow(at: point, excludingPID: excludingPID)
        if let pid = info?.pid { enableAccessibilityTree(pid: pid) }
        guard let hit = hitTest(point, windowPID: info?.pid, excludingPID: excludingPID),
              let target = pickTarget(from: hit).target else { return nil }
        return frame(target)
    }

    struct Pick { let chain: [AXUIElement]; let window: AXUIElement?; let windowFrame: CGRect?; let target: AXUIElement? }

    /// Walks up from the element under the pointer. The target is the largest ancestor that is still
    /// "one thing" — a message, a calendar event, a cell, a paragraph — not a whole list, page or window.
    static func pickTarget(from hit: AXUIElement) -> Pick {
        var chain: [AXUIElement] = [hit]
        var current = hit
        for _ in 0..<20 {
            guard let parent = element(current, kAXParentAttribute) else { break }
            chain.append(parent)
            let role = string(parent, kAXRoleAttribute) ?? ""
            if role == "AXWindow" || role == "AXApplication" { break }
            current = parent
        }
        var window: AXUIElement? = element(hit, kAXWindowAttribute)
        if window == nil { window = chain.first { string($0, kAXRoleAttribute) == "AXWindow" } }
        let windowFrame = window.flatMap { frame($0) }

        let windowArea = windowFrame.map { $0.width * $0.height } ?? 0
        let windowHeight = windowFrame?.height ?? 0
        var picked: AXUIElement?
        for el in chain {
            let role = string(el, kAXRoleAttribute) ?? ""
            let subrole = string(el, kAXSubroleAttribute) ?? ""
            if containerRoles.contains(role) || containerSubroles.contains(subrole) { break }
            guard let f = frame(el), f.width > 0, f.height > 0 else { continue }
            if windowHeight > 0, f.height > windowHeight * 0.45 { break }
            if windowArea > 0, f.width * f.height > windowArea * 0.4 { break }
            picked = el
            // A text box is the thing itself; its toolbar and frame are not.
            if editableRoles.contains(role) { break }
        }
        return Pick(chain: chain, window: window, windowFrame: windowFrame, target: picked)
    }

    // MARK: - Element reading

    static func readElement(_ hit: AXUIElement, into ctx: inout ScreenContext) {
        let pick = pickTarget(from: hit)
        let chain = pick.chain
        let window = pick.window
        if let window, let title = string(window, kAXTitleAttribute), !title.isEmpty { ctx.windowTitle = title }

        // URL: a web area's URL, else the window's document.
        for el in chain where string(el, kAXRoleAttribute) == "AXWebArea" {
            if let url = urlString(el, "AXURL") { ctx.url = url; break }
        }
        if ctx.url == nil, let window {
            ctx.url = urlString(window, "AXDocument") ?? string(window, "AXDocument")
        }

        guard let target = pick.target else {
            // Pointing at a gap or a whole region: no single thing to name, so send the region's text.
            let text = subtreeText(hit, maxNodes: 600, maxChars: 3000)
            if !text.isEmpty { ctx.surroundingText = text }
            return
        }

        ctx.role = string(target, kAXRoleAttribute)
        ctx.targetText = subtreeText(target, maxNodes: 250, maxChars: 800)
        if ctx.targetText.isEmpty { ctx.targetText = subtreeText(hit, maxNodes: 50, maxChars: 800) }
        ctx.targetFrame = frame(target)

        // Around it: a couple of levels up, as long as it stays readable.
        if let idx = chain.firstIndex(where: { CFEqual($0, target) }) {
            var best: String?
            for up in 1...6 where idx + up < chain.count {
                let el = chain[idx + up]
                let role = string(el, kAXRoleAttribute) ?? ""
                if role == "AXWindow" || role == "AXApplication" { break }
                let text = subtreeText(el, maxNodes: 600, maxChars: 3000)
                if text.count >= 3000 { break }
                best = text
            }
            if let best, best != ctx.targetText, best.count > ctx.targetText.count + 20 {
                ctx.surroundingText = best
            }
        }
    }

    private static func selectedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        guard let focused = element(app, kAXFocusedUIElementAttribute),
              let text = string(focused, kAXSelectedTextAttribute) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(4000))
    }

    /// Electron apps (Slack, Notion, VS Code) only build their accessibility tree when asked.
    private static var enabledPIDs = Set<pid_t>()
    private static let enabledLock = NSLock()
    private static func enableAccessibilityTree(pid: pid_t) {
        enabledLock.lock()
        let fresh = enabledPIDs.insert(pid).inserted
        enabledLock.unlock()
        guard fresh else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Reads text in reading order, depth first, skipping repeats.
    static func subtreeText(_ root: AXUIElement, maxNodes: Int, maxChars: Int) -> String {
        var parts: [String] = []
        var seen = Set<String>()
        var total = 0
        var stack: [AXUIElement] = [root]
        var visited = 0
        let names = [kAXRoleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute]
        while let el = stack.popLast(), visited < maxNodes, total < maxChars {
            visited += 1
            let a = attributes(el, names)
            let role = a[kAXRoleAttribute] as? String ?? ""
            var candidates: [String] = []
            if let v = a[kAXValueAttribute] as? String { candidates.append(v) }
            if let t = a[kAXTitleAttribute] as? String { candidates.append(t) }
            if role != "AXImage" || candidates.isEmpty, let d = a[kAXDescriptionAttribute] as? String {
                candidates.append(d)
            }
            for c in candidates {
                let s = c.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !s.isEmpty, s.count < 4000, !seen.contains(s) else { continue }
                seen.insert(s)
                parts.append(s)
                total += s.count + 1
            }
            if let children = a[kAXChildrenAttribute] as? [AXUIElement] {
                stack.append(contentsOf: children.prefix(200).reversed())
            }
        }
        let joined = parts.joined(separator: " ")
        return joined.count > maxChars ? String(joined.prefix(maxChars)) + "…" : joined
    }

    // MARK: - Window under the pointer

    struct WindowInfo { let id: CGWindowID; let pid: pid_t; let owner: String; let title: String?; let bounds: CGRect }

    static func topWindow(at point: CGPoint, excludingPID: pid_t) -> WindowInfo? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.contains(point),
                  let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            let title = (info[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return WindowInfo(id: id, pid: pid, owner: info[kCGWindowOwnerName as String] as? String ?? "", title: title, bounds: bounds)
        }
        return nil
    }

    // MARK: - AX helpers

    static func attributes(_ el: AXUIElement, _ names: [String]) -> [String: AnyObject] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let array = values as? [AnyObject] else { return [:] }
        var out: [String: AnyObject] = [:]
        for (i, name) in names.enumerated() where i < array.count {
            let value = array[i]
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { continue }
            out[name] = value
        }
        return out
    }

    static func raw(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ el: AXUIElement, _ attr: String) -> String? { raw(el, attr) as? String }

    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = raw(el, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func urlString(_ el: AXUIElement, _ attr: String) -> String? {
        guard let v = raw(el, attr) else { return nil }
        if let url = v as? URL { return url.absoluteString }
        if let s = v as? String, !s.isEmpty { return s }
        return nil
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = raw(el, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = raw(el, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
}

enum Screenshots {
    static let directory: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3point/captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func capture(windowID: CGWindowID, appName: String) -> String? {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        let safeApp = appName.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let path = directory.appendingPathComponent("\(stamp)-\(safeApp).png").path
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", String(windowID), path]
        do { try task.run() } catch { return nil }
        task.waitUntilExit()
        return task.terminationStatus == 0 && FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// Keeps a week of screenshots.
    static func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        for file in files {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if date < cutoff { try? fm.removeItem(at: file) }
        }
    }
}

/// Converts between AX/CGWindow coordinates (top-left of the main screen) and AppKit's (bottom-left).
enum Coords {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    static func toAppKit(_ r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    static func toTopLeft(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }
}
