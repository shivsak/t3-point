import AppKit
import CoreText
import SwiftUI

/// How the chat window looks. Every field is optional in the settings file; the getters give defaults.
struct ChatTheme: Codable, Equatable {
    enum Style: String, CaseIterable, Codable { case native, shivbot }
    enum Appearance: String, CaseIterable, Codable { case system, light, dark }

    var style: Style?
    var appearance: Appearance?
    /// Body text size in points. Other text scales with it.
    var fontSize: Double?
    /// 0.2 (see-through) … 0.5 (frosted glass) … 1 (solid).
    var opacity: Double?
    var width: Double?

    var resolvedStyle: Style { style ?? .native }
    var resolvedAppearance: Appearance { appearance ?? .system }
    var resolvedFontSize: Double { fontSize ?? 14 }
    var resolvedOpacity: Double { opacity ?? (resolvedStyle == .shivbot ? 0.95 : 0.5) }
    var resolvedWidth: Double { width ?? 660 }

    static let fontSizes: ClosedRange<Double> = 12...20
    static let opacities: ClosedRange<Double> = 0.2...1
    static let widths: ClosedRange<Double> = 520...900

    var nsAppearance: NSAppearance? {
        switch resolvedAppearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Colours and type for one style in one colour scheme.
struct Palette {
    let style: ChatTheme.Style
    let dark: Bool
    let base: Double

    /// Solid ground under the text, blended with the frosted material by the opacity setting.
    var ground: Color {
        switch style {
        case .native: return Color(nsColor: .windowBackgroundColor)
        case .shivbot: return dark ? Color(hex: 0x121211) : Color(hex: 0xF8F8F6)
        }
    }
    var ink: Color { style == .shivbot ? (dark ? Color(hex: 0xF2F1EE) : Color(hex: 0x0A0A0A)) : .primary }
    var soft: Color { style == .shivbot ? (dark ? Color(hex: 0x8B8F95) : Color(hex: 0x7D8187)) : .secondary }
    var line: Color { style == .shivbot ? (dark ? Color(hex: 0x2C2C2A) : Color(hex: 0xE9E9E7)) : Color.primary.opacity(0.12) }
    /// The composer and chips: a raised panel in Shivbot, a faint fill in Native.
    var panel: Color { style == .shivbot ? (dark ? Color(hex: 0x1A1A19) : .white) : Color.primary.opacity(0.06) }
    var card: Color { style == .shivbot ? (dark ? Color(hex: 0x232321) : Color(hex: 0xF2F1EE)) : Color.primary.opacity(0.07) }
    var codeFill: Color { style == .shivbot ? card : Color.primary.opacity(0.06) }
    var userBubble: Color { style == .shivbot ? ink : Color.primary.opacity(0.08) }
    var userText: Color { style == .shivbot ? (dark ? Color(hex: 0x0A0A0A) : .white) : .primary }
    /// The send button: black pill in Shivbot (no colour in the chrome), the system accent in Native.
    var action: Color { style == .shivbot ? ink : .accentColor }
    var actionGlyph: Color { style == .shivbot ? (dark ? Color(hex: 0x0A0A0A) : .white) : .white }
    var cornerRadius: CGFloat { style == .shivbot ? 20 : 22 }

    func font(_ size: Double, medium: Bool = false) -> Font {
        let points = CGFloat(size)
        guard style == .shivbot, Fonts.interAvailable else { return .system(size: points, weight: medium ? .semibold : .regular) }
        return .custom(medium ? "Inter-Medium" : "Inter-Regular", fixedSize: points)
    }
    var body: Font { font(base) }
    var bodyMedium: Font { font(base, medium: true) }
    var input: Font { font(base + 2) }
    var small: Font { font(base - 2) }
    var smallMedium: Font { font(base - 2, medium: true) }
    var tiny: Font { font(base - 3) }
    var code: Font { .system(size: CGFloat(base - 1.5), design: .monospaced) }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Inter ships inside the app (Resources/Fonts, SIL Open Font License) for the Shivbot style.
enum Fonts {
    private(set) static var interAvailable = false

    static func register() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        interAvailable = NSFont(name: "Inter-Regular", size: 12) != nil && NSFont(name: "Inter-Medium", size: 12) != nil
    }
}

/// The chat's background: frosted material and a solid ground, mixed by the opacity setting.
struct ChatBackground: View {
    let palette: Palette
    let opacity: Double

    var body: some View {
        ZStack {
            VisualEffect().opacity(min(1, opacity * 2))
            palette.ground.opacity(max(0, (opacity - 0.5) * 2))
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// The Shivbot flair mark: a violet block with a two-leaf teal sprout (the "Mint cube" planter), drawn in a
/// 64-unit box. Colour lives only here, never in the chrome.
struct Planter: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 64
            var leaves = Path()
            leaves.move(to: CGPoint(x: 32 * s, y: 32 * s))
            leaves.addQuadCurve(to: CGPoint(x: 4 * s, y: 6 * s), control: CGPoint(x: 5 * s, y: 32 * s))
            leaves.addQuadCurve(to: CGPoint(x: 32 * s, y: 32 * s), control: CGPoint(x: 31 * s, y: 6 * s))
            leaves.addQuadCurve(to: CGPoint(x: 60 * s, y: 1 * s), control: CGPoint(x: 32 * s, y: 2 * s))
            leaves.addQuadCurve(to: CGPoint(x: 32 * s, y: 32 * s), control: CGPoint(x: 60 * s, y: 30 * s))
            context.fill(leaves, with: .color(Color(hex: 0x54B9A6)))
            let block = Path(roundedRect: CGRect(x: 13 * s, y: 29 * s, width: 38 * s, height: 32 * s), cornerRadius: 4 * s)
            context.fill(block, with: .color(Color(hex: 0x885CF5)))
        }
    }
}
