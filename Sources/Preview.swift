import AppKit
import SwiftUI

/// `T3Point --render-chat out.png [style] [appearance] [fontSize] [opacity]`: draws the chat window with a sample
/// conversation over the desktop picture, offscreen, and exits. For checking themes without taking the screen.
enum ChatPreview {
    /// `T3Point --render-settings out.png`: the settings window's content, offscreen.
    static func renderSettings(to path: String) -> Int32 {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: SettingsView(model: SettingsModel(config: Config.load())))
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return 1 }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { return 1 }
        print("Wrote \(path) (\(Int(size.width))×\(Int(size.height)))")
        return 0
    }

    static func render(args: [String]) -> Int32 {
        guard let i = args.firstIndex(of: "--render-chat"), i + 1 < args.count else { return 2 }
        let out = URL(fileURLWithPath: args[i + 1])
        let rest = Array(args.dropFirst(i + 2))
        var config = Config.load()
        var theme = ChatTheme()
        if rest.count > 0 { theme.style = ChatTheme.Style(rawValue: rest[0]) }
        if rest.count > 1 { theme.appearance = ChatTheme.Appearance(rawValue: rest[1]) }
        if rest.count > 2 { theme.fontSize = Double(rest[2]) }
        if rest.count > 3 { theme.opacity = Double(rest[3]) }
        config.chatTheme = theme

        _ = NSApplication.shared
        Fonts.register()
        let model = ChatModel(config: config)
        var ctx = ScreenContext()
        ctx.appName = "Safari"
        ctx.windowTitle = "Heat pumps explained"
        ctx.appIcon = NSWorkspace.shared.icon(forFile: "/Applications/Safari.app")
        model.availableContext = ctx
        model.title = "How does a heat pump work?"
        model.messages = [
            ChatMessage(role: .user, text: "How does a heat pump work?", contextLabel: "Safari · Heat pumps explained"),
            ChatMessage(role: .assistant, text: """
                A heat pump **moves heat** instead of making it. It runs a refrigerant loop:

                - The outdoor coil absorbs heat, even from cold air.
                - A compressor squeezes the gas, which makes it hot.
                - The indoor coil releases that heat into your home.

                Run it backwards and it's an air conditioner. Efficiency is often quoted as `COP 3–4`.
                """),
            ChatMessage(role: .user, text: "Is it worth it in a cold climate?"),
        ]
        model.busy = true
        model.startedAt = Date().addingTimeInterval(-3)
        model.activity = "Searching the web"
        model.draft = ""

        let view = ChatView(model: model)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = theme.nsAppearance
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = theme.nsAppearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return 1 }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        // Composite over the desktop picture, where the see-through settings show.
        let margin: CGFloat = 40
        let canvas = NSSize(width: size.width + margin * 2, height: size.height + margin * 2)
        let image = NSImage(size: canvas)
        image.lockFocus()
        if let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen), let wall = NSImage(contentsOf: url) {
            wall.draw(in: NSRect(origin: .zero, size: canvas), from: .zero, operation: .copy, fraction: 1)
        } else {
            NSColor.systemTeal.setFill()
            NSRect(origin: .zero, size: canvas).fill()
        }
        // The frosted material can't render offscreen, so stand in for its blur with a soft wash.
        let wash = theme.nsAppearance?.name == .darkAqua ? NSColor(white: 0.12, alpha: 0.35) : NSColor(white: 0.97, alpha: 0.35)
        wash.setFill()
        NSBezierPath(roundedRect: NSRect(x: margin, y: margin, width: size.width, height: size.height), xRadius: 20, yRadius: 20).fill()
        NSBezierPath(roundedRect: NSRect(x: margin, y: margin, width: size.width, height: size.height), xRadius: 20, yRadius: 20).addClip()
        rep.draw(in: NSRect(x: margin, y: margin, width: size.width, height: size.height))
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: out) } catch { return 1 }
        print("Wrote \(out.path) (\(Int(size.width))×\(Int(size.height)))")
        return 0
    }
}
