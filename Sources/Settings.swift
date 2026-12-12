import AppKit
import SwiftUI

/// The chat settings window. Every change is saved to the settings file at once and shown live in the chat.
final class SettingsModel: ObservableObject {
    @Published var config: Config {
        didSet {
            guard config != oldValue else { return }
            config.save()
            onChange?(config)
        }
    }
    var onChange: ((Config) -> Void)?

    init(config: Config) { self.config = config }

    // Bindings with defaults filled in, so the controls always have a value.
    var theme: ChatTheme {
        get { config.theme }
        set { config.chatTheme = newValue }
    }
    var style: ChatTheme.Style {
        get { theme.resolvedStyle }
        set {
            var t = theme
            t.style = newValue
            t.opacity = nil  // each style has its own natural opacity
            theme = t
        }
    }
    var appearance: ChatTheme.Appearance {
        get { theme.resolvedAppearance }
        set { theme.appearance = newValue }
    }
    var fontSize: Double {
        get { theme.resolvedFontSize }
        set { theme.fontSize = newValue.rounded() }
    }
    var opacity: Double {
        get { theme.resolvedOpacity }
        set { theme.opacity = (newValue * 100).rounded() / 100 }
    }
    var width: Double {
        get { theme.resolvedWidth }
        set { theme.width = (newValue / 10).rounded() * 10 }
    }
    var attachContext: Bool {
        get { config.chatAttachContext ?? false }
        set { config.chatAttachContext = newValue }
    }
    var choiceLabel: String {
        get { config.chatChoice.label }
        set { config.chat = (config.chatChoices ?? Config.defaultChatChoices).first { $0.label == newValue } }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            look
            chat
            shortcuts
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var look: some View {
            Section("Look") {
                SwiftUI.Picker("Style", selection: $model.style) {
                    Text("Native").tag(ChatTheme.Style.native)
                    Text("Shivbot").tag(ChatTheme.Style.shivbot)
                }
                .pickerStyle(.segmented)
                SwiftUI.Picker("Appearance", selection: $model.appearance) {
                    Text("System").tag(ChatTheme.Appearance.system)
                    Text("Light").tag(ChatTheme.Appearance.light)
                    Text("Dark").tag(ChatTheme.Appearance.dark)
                }
                .pickerStyle(.segmented)
                LabeledContent("Text size") {
                    HStack {
                        Slider(value: $model.fontSize, in: ChatTheme.fontSizes, step: 1)
                        Text("\(Int(model.fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                LabeledContent("Background") {
                    HStack {
                        Text("See-through").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $model.opacity, in: ChatTheme.opacities)
                        Text("Solid").font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Width") {
                    HStack {
                        Slider(value: $model.width, in: ChatTheme.widths)
                        Text("\(Int(model.width))").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Button("Reset look") { model.config.chatTheme = nil }
            }
    }

    private var chat: some View {
            Section("Chat") {
                SwiftUI.Picker("Model for new chats", selection: $model.choiceLabel) {
                    ForEach(model.config.chatChoices ?? Config.defaultChatChoices, id: \.label) { Text($0.label).tag($0.label) }
                }
                Toggle("Always attach the app I'm in", isOn: $model.attachContext)
                Text("Off: attach it when you want it with the attach button or ⌘K in the chat, or open the chat with \(HotKey.display(model.config.chatContextHotkey ?? "control+option+space")).")
                    .font(.caption).foregroundStyle(.secondary)
            }
    }

    private var shortcuts: some View {
            Section("Shortcuts") {
                LabeledContent("Chat", value: HotKey.display(model.config.chatHotkey ?? "control+space"))
                LabeledContent("Chat with the current app", value: HotKey.display(model.config.chatContextHotkey ?? "control+option+space"))
                LabeledContent("Point", value: HotKey.display(model.config.hotkey))
                Button("Edit the settings file…") { NSWorkspace.shared.open(Config.path) }
            }
    }
}

final class SettingsController: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private let window: NSWindow
    var onClose: (() -> Void)?

    init(config: Config) {
        model = SettingsModel(config: config)
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        window = NSWindow(contentViewController: hosting)
        super.init()
        window.title = "T3 Chat Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    func show(config: Config) {
        model.config = config
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}
