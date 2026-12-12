import AppKit
import Combine
import SwiftUI

/// T3 Chat: a floating quick-answer window. Each conversation is a T3 Code thread, so answers come from
/// your own harness (Codex, Claude Code…) with its MCP servers, skills and memory.
struct ChatMessage: Identifiable {
    enum Role { case user, assistant, notice }
    let id = UUID()
    let role: Role
    var text: String
    /// The app chip that went with a question.
    var contextLabel: String?
}

final class ChatModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var draft = ""
    /// The app attached to the next question (shown as a chip).
    @Published var context: ScreenContext?
    /// The app you were in when the window opened, for the attach button.
    @Published var availableContext: ScreenContext?
    /// When streamed text last arrived, to show progress again during quiet spells.
    @Published private(set) var lastTextAt = Date()
    @Published var busy = false
    @Published var startedAt = Date()
    @Published var threadId: String?
    @Published var title = ""
    @Published var focusTick = 0
    @Published private(set) var config: Config

    var onHide: (() -> Void)?
    var onSettings: (() -> Void)?
    var onOpenThread: ((String) -> Void)?

    init(config: Config) { self.config = config }

    var expanded: Bool { !messages.isEmpty }
    var choices: [ChatChoice] { config.chatChoices ?? Config.defaultChatChoices }
    /// The model this conversation uses: the one it started with, or the current choice for a new chat.
    @Published private(set) var conversationChoice: ChatChoice?
    var shownChoice: ChatChoice { conversationChoice ?? config.chatChoice }

    func update(config: Config) { self.config = config }

    func select(_ choice: ChatChoice) {
        config.chat = choice
        config.save()
        if threadId != nil { newChat() }  // a thread keeps its model, so a new model means a new chat
    }

    func toggleContext() {
        context = context == nil ? availableContext : nil
    }

    /// Starts over. An answer still streaming keeps running in T3 Code; the chat just stops following it.
    func newChat() {
        if busy {
            sendCount += 1
            process?.terminate()
            endTurn()
        }
        messages = []
        threadId = nil
        title = ""
        conversationChoice = nil
        focusTick += 1
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        var message = text
        if let ctx = context { message += "\n\n" + Message.chatContext(ctx) }
        if threadId == nil { message += "\n\n" + (config.chatInstructions ?? Config.defaultChatInstructions) }
        messages.append(ChatMessage(role: .user, text: text, contextLabel: context.map(Self.chipLabel)))
        if title.isEmpty { title = String(text.split(separator: "\n").first ?? Substring(text)).prefix(80).description }
        if conversationChoice == nil { conversationChoice = config.chatChoice }
        draft = ""
        context = nil
        busy = true
        startedAt = Date()
        lastTextAt = startedAt
        lastProgress = Date()
        resetReveal()
        activity = nil
        stopReason = nil
        sendCount += 1
        let turn = sendCount
        let threadId = self.threadId, title = self.title, config = self.config
        DispatchQueue.global(qos: .userInitiated).async {
            guard let watcher = RunWatcher() else {
                // T3's database isn't readable as expected: wait for the whole reply instead.
                let result = T3.chat(threadId: threadId, message: message, title: title, config: config) { process in
                    DispatchQueue.main.async { if turn == self.sendCount { self.process = process } }
                }
                DispatchQueue.main.async { if turn == self.sendCount { self.finish(result) } }
                return
            }
            switch T3.post(threadId: threadId, message: message, title: title, config: config) {
            case .failure(let failure):
                DispatchQueue.main.async { if turn == self.sendCount { self.finish(.failure(failure)) } }
            case .success(let posted):
                DispatchQueue.main.async { if turn == self.sendCount { self.threadId = posted.threadId } }
                self.follow(posted.runId, with: watcher, turn: turn)
            }
        }
        // The fallback path can't see progress, so it gets a plain deadline.
        let timeout = config.chatTimeoutSeconds ?? 45
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(timeout)) {
            if self.busy, turn == self.sendCount, self.process != nil { self.stop(reason: "No answer after \(timeout) seconds.") }
        }
    }

    /// The reply so far, as shown: it trails what T3 has sent (`received`) and catches up smoothly.
    @Published var shownText = ""
    @Published var activity: String?
    private var received = ""
    private var revealTimer: Timer?
    /// Runs once the shown text has caught up with a finished reply.
    private var whenRevealed: (() -> Void)?
    private var lastProgress = Date()
    private var process: Process?
    private var stopReason: String?
    private var sendCount = 0

    /// Polls the run ~8 times a second, publishing the reply as it grows, until it ends, the user stops it,
    /// or nothing changes for `chatTimeoutSeconds`.
    private func follow(_ runId: String, with watcher: RunWatcher, turn: Int) {
        let timeout = TimeInterval(config.chatTimeoutSeconds ?? 45)
        let sent = DispatchQueue.main.sync { self.startedAt }
        var firstText: Date?
        var last: RunWatcher.Snapshot?
        while true {
            let stopped: String? = DispatchQueue.main.sync {
                guard turn == self.sendCount else { return "" }
                if self.stopReason == nil, Date().timeIntervalSince(self.lastProgress) > timeout {
                    self.stopReason = "Nothing new for \(Int(timeout)) seconds."
                }
                return self.stopReason
            }
            if let stopped {
                DispatchQueue.main.async { if turn == self.sendCount, !stopped.isEmpty { self.finishStopped(stopped) } }
                return
            }
            let snap = watcher.snapshot(runId: runId)
            if firstText == nil, !snap.text.isEmpty {
                firstText = Date()
                log(String(format: "T3 Chat: first words after %.1fs", firstText!.timeIntervalSince(sent)))
            }
            if snap.isDone {
                log(String(format: "T3 Chat: %@ after %.1fs, %d characters", snap.status ?? "?", Date().timeIntervalSince(sent), snap.text.count))
            }
            if snap != last {
                last = snap
                DispatchQueue.main.async {
                    guard turn == self.sendCount else { return }
                    self.receive(snap.text)
                    self.activity = snap.activity
                    self.lastProgress = Date()
                }
            }
            if snap.isDone {
                DispatchQueue.main.async { if turn == self.sendCount { self.finish(snap) } }
                return
            }
            Thread.sleep(forTimeInterval: 0.12)
        }
    }

    /// Stops waiting. The thread keeps running in T3 Code, where the rest of the answer will land.
    func stop(reason: String = "Stopped waiting.") {
        guard busy else { return }
        if let done = whenRevealed {
            // The reply is complete and still being revealed: show the rest now.
            shownText = received
            whenRevealed = nil
            done()
            return
        }
        stopReason = reason
        process?.terminate()
    }

    // MARK: Smooth reveal

    /// T3 sends a streaming reply in chunks about a second apart. Each chunk is revealed over about that
    /// long, so text flows instead of jumping a paragraph at a time.
    private func receive(_ text: String) {
        if text != received { lastTextAt = Date() }
        received = text
        if !received.hasPrefix(shownText) { shownText = String(received.commonPrefix(with: shownText)) }
        guard revealTimer == nil, shownText.count < received.count || whenRevealed != nil else { return }
        revealTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.revealTick() }
    }

    private func revealTick() {
        let shown = shownText.count, total = received.count
        if shown < total {
            // ~0.8 s to catch up while streaming, ~0.25 s once the reply is complete.
            let frames: Double = whenRevealed == nil ? 24 : 8
            shownText = String(received.prefix(shown + max(1, Int((Double(total - shown) / frames).rounded(.up)))))
            return
        }
        revealTimer?.invalidate()
        revealTimer = nil
        if let done = whenRevealed {
            whenRevealed = nil
            done()
        }
    }

    private func resetReveal() {
        revealTimer?.invalidate()
        revealTimer = nil
        whenRevealed = nil
        received = ""
        shownText = ""
    }

    private func endTurn() {
        busy = false
        resetReveal()
        activity = nil
        process = nil
        stopReason = nil
        focusTick += 1
    }

    private func finishStopped(_ reason: String) {
        if !received.isEmpty { messages.append(ChatMessage(role: .assistant, text: received)) }
        messages.append(ChatMessage(role: .notice, text: reason + " It's still running in T3 Code: open it there to see the rest."))
        endTurn()
    }

    private func finish(_ snap: RunWatcher.Snapshot) {
        whenRevealed = { [weak self] in self?.commit(snap) }
        activity = nil
        receive(snap.text)
    }

    private func commit(_ snap: RunWatcher.Snapshot) {
        if !snap.text.isEmpty { messages.append(ChatMessage(role: .assistant, text: snap.text)) }
        switch snap.status {
        case "failed":
            messages.append(ChatMessage(role: .notice, text: snap.error ?? "The run failed."))
        case "cancelled", "interrupted", "rolled_back":
            messages.append(ChatMessage(role: .notice, text: "The run was stopped in T3 Code."))
        default:
            if snap.waitingForAnswer {
                messages.append(ChatMessage(role: .notice, text: "The agent is waiting for an answer or an approval. Open the thread in T3 Code to give it."))
            } else if snap.text.isEmpty {
                messages.append(ChatMessage(role: .notice, text: "No reply text."))
            }
        }
        endTurn()
    }

    /// The fallback path: `t3 --wait` returned the whole reply.
    private func finish(_ result: Result<T3.ChatReply, T3.Failure>) {
        if let reason = stopReason {
            finishStopped(reason)
            return
        }
        switch result {
        case .success(let reply):
            threadId = reply.threadId
            let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
            messages.append(ChatMessage(role: .assistant, text: text.isEmpty ? "(No reply text.)" : text))
            if reply.waitingForAnswer {
                messages.append(ChatMessage(role: .notice, text: "The agent is waiting for an answer or an approval. Open the thread in T3 Code to give it."))
            }
        case .failure(let failure):
            log("T3 Chat: \(failure.description)")
            messages.append(ChatMessage(role: .notice, text: failure.description))
        }
        endTurn()
    }

    static func chipLabel(_ ctx: ScreenContext) -> String {
        var label = ctx.appName
        if let w = ctx.windowTitle, !w.isEmpty { label += " · " + w }
        return label
    }
}

// MARK: - Window

final class ChatController: NSObject, NSWindowDelegate {
    let model: ChatModel
    private let panel: KeyPanel
    private let hosting: NSHostingController<ChatView>
    private var previousApp: NSRunningApplication?
    /// Top-left corner (AppKit coordinates), so the window grows downward from where it opened.
    private var top: NSPoint?
    private var screenFrame: NSRect?
    private var watch: AnyCancellable?
    private var keyMonitor: Any?

    init(config: Config) {
        model = ChatModel(config: config)
        hosting = NSHostingController(rootView: ChatView(model: model))
        hosting.sizingOptions = []
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: config.theme.resolvedWidth, height: 120),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.contentViewController = hosting
        model.onHide = { [weak self] in self?.hide(restoreFocus: true) }
        model.onOpenThread = { [weak self] id in
            self?.hide(restoreFocus: false)
            if let link = T3.link(threadId: id) { NSWorkspace.shared.open(link) }
        }
        watch = model.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.resize() } }
        panel.appearance = config.theme.nsAppearance
        // The text field's editor swallows Esc and SwiftUI shortcuts don't always reach a borderless panel,
        // so the window's keys are handled here, before the field sees them.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.handleKey(event)
        }
    }

    /// Esc hides the window; ⌘N new chat, ⌘K attach the app, ⌘, settings. Returns nil for keys it handled.
    func handleKey(_ event: NSEvent) -> NSEvent? {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53, mods.isEmpty {
            hide(restoreFocus: true)
            return nil
        }
        guard mods == .command else { return event }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "n": model.newChat()
        case "k": model.toggleContext()
        case ",": model.onSettings?()
        default: return event
        }
        return nil
    }

    // Test runs: the key handler with a made-up key press, independent of which app has focus.
    func testKey(_ chars: String, keyCode: UInt16, command: Bool) {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
                                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: chars,
                                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode) {
            log("T3 Chat key \(command ? "⌘" : "")\(chars == "\u{1b}" ? "esc" : chars): \(handleKey(e) == nil ? "handled" : "passed on")")
        }
    }

    private var width: CGFloat { CGFloat(model.config.theme.resolvedWidth) }

    var isShown: Bool { panel.isVisible }

    func update(config: Config) {
        let oldWidth = width
        model.update(config: config)
        panel.appearance = config.theme.nsAppearance
        if let t = top, width != oldWidth { top = NSPoint(x: t.x + (oldWidth - width) / 2, y: t.y) }
        resize()
    }

    func toggle() {
        if panel.isVisible, panel.isKeyWindow { hide(restoreFocus: true) } else { show() }
    }

    /// `attachContext`: attach the app you were in (the context shortcut), on top of the always-attach setting.
    func show(attachContext: Bool = false) {
        if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current {
            previousApp = front
            let pid = front.processIdentifier
            let attach = attachContext || (model.config.chatAttachContext ?? false)
            model.availableContext = nil
            model.context = nil
            DispatchQueue.global(qos: .userInitiated).async {
                let ctx = Capture.frontmost(pid: pid)
                DispatchQueue.main.async {
                    self.model.availableContext = ctx
                    if attach { self.model.context = ctx }
                }
            }
        } else if attachContext, model.context == nil {
            model.context = model.availableContext
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        if top == nil || screenFrame != screen.visibleFrame {
            let v = screen.visibleFrame
            top = NSPoint(x: v.midX - width / 2, y: v.maxY - v.height * 0.2)
            screenFrame = v
        }
        resize()
        // Dictation tools like Wispr Flow type into the focused field of the active app, so T3 Point must be active.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        model.focusTick += 1
    }

    func hide(restoreFocus: Bool) {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        if restoreFocus { previousApp?.activate() }
    }

    /// Kept on screen while the settings window is open, so changes show live.
    var pinned = false

    func windowDidResignKey(_ notification: Notification) {
        if !pinned { hide(restoreFocus: false) }
    }

    func windowDidMove(_ notification: Notification) {
        top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    private func resize() {
        guard let top else { return }
        let size = hosting.sizeThatFits(in: CGSize(width: width, height: 2000))
        let frame = NSRect(x: top.x, y: top.y - size.height, width: width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    // Test runs.
    func type(_ text: String) { model.draft = text }
    func submit() { model.send() }
}

// MARK: - Views

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(style: .native, dark: false, base: 14)
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

struct ChatView: View {
    @ObservedObject var model: ChatModel
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var theme: ChatTheme { model.config.theme }
    private var p: Palette { Palette(style: theme.resolvedStyle, dark: scheme == .dark, base: theme.resolvedFontSize) }

    var body: some View {
        VStack(spacing: 0) {
            if model.expanded {
                header
                Rectangle().fill(p.line).frame(height: 1)
                transcript
                if p.style == .native { Rectangle().fill(p.line).frame(height: 1) }
            }
            composer
        }
        .foregroundStyle(p.ink)
        .frame(width: CGFloat(theme.resolvedWidth))
        .frame(height: model.expanded ? CGFloat(460 + theme.resolvedFontSize * 7) : nil)
        .background(ChatBackground(palette: p, opacity: theme.resolvedOpacity))
        .clipShape(RoundedRectangle(cornerRadius: p.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: p.cornerRadius, style: .continuous).strokeBorder(p.line, lineWidth: p.style == .shivbot ? 1 : 0.5))
        .environment(\.palette, p)
        .onChange(of: model.focusTick) { focused = true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { model.newChat() } label: {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain).foregroundStyle(p.soft).help("New chat (⌘N)")
            if p.style == .shivbot { Planter().frame(width: 18, height: 18) }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title).font(p.bodyMedium).lineLimit(1)
                Text(model.shownChoice.label).font(p.tiny).foregroundStyle(p.soft)
            }
            Spacer()
            if let id = model.threadId {
                Button { model.onOpenThread?(id) } label: {
                    Image(systemName: "arrow.up.forward.app").font(.system(size: 15)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).foregroundStyle(p.soft).help("Open this chat in T3 Code")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(model.messages) { MessageRow(message: $0) }
                    if model.busy {
                        if !model.shownText.isEmpty { Answer(text: model.shownText) }
                        // Between tool calls nothing new streams in, so show what's happening after a short quiet spell.
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            if model.shownText.isEmpty || model.activity != nil || context.date.timeIntervalSince(model.lastTextAt) > 2 {
                                Thinking(startedAt: model.startedAt, label: model.activity ?? (model.shownText.isEmpty ? "Thinking" : "Working"))
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .onChange(of: model.messages.count) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: model.busy) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.shownText) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.activity) { proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    @ViewBuilder private var composer: some View {
        let content = VStack(alignment: .leading, spacing: 10) {
            if let ctx = model.context {
                ContextChip(context: ctx) { model.context = nil }
            }
            TextField(model.expanded ? "Reply…" : "Ask anything", text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(p.input)
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit { model.send() }
            toolbar
        }
        if p.style == .shivbot {
            content
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.panel))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(p.line, lineWidth: 1))
                .padding(10)
        } else {
            content
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            RoundButton(systemImage: "plus", help: "New chat (⌘N)") { model.newChat() }
            ContextButton(model: model)
            Menu {
                ForEach(model.choices, id: \.label) { choice in
                    Button { model.select(choice) } label: {
                        if choice == model.config.chatChoice { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                    }
                }
                Divider()
                Button("Chat settings…") { model.onSettings?() }
            } label: {
                Text(model.shownChoice.label).font(p.smallMedium)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .help("Model for new chats. Changing it starts a new chat.")
            Spacer()
            if model.busy {
                ActionButton(systemImage: "stop.fill", enabled: true, help: "Stop waiting (the thread keeps running in T3 Code)") { model.stop() }
            } else {
                ActionButton(systemImage: "arrow.up", enabled: canSend, help: "Send (Return)", action: model.send)
            }
        }
    }

    private var canSend: Bool { !model.busy && !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// A quiet round button: a filled circle in Shivbot, a bare glyph in Native.
private struct RoundButton: View {
    @Environment(\.palette) private var p
    let systemImage: String
    let help: String
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(Circle().fill(p.style == .shivbot || on ? (on ? p.ink.opacity(0.12) : p.card) : .clear))
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? p.ink : p.soft)
        .help(help)
    }
}

/// Attaches the app you were in (window title, URL, selected text) to the next question.
private struct ContextButton: View {
    @Environment(\.palette) private var p
    @ObservedObject var model: ChatModel

    var body: some View {
        let app = model.availableContext?.appName
        RoundButton(systemImage: "viewfinder",
                    help: app.map { model.context == nil ? "Attach \($0) (⌘K)" : "Don't attach \($0) (⌘K)" } ?? "No app to attach",
                    on: model.context != nil) { model.toggleContext() }
            .disabled(model.availableContext == nil)
            .opacity(model.availableContext == nil ? 0.4 : 1)
    }
}

private struct ActionButton: View {
    @Environment(\.palette) private var p
    let systemImage: String
    let enabled: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: systemImage == "stop.fill" ? 10 : 13, weight: .bold))
                .foregroundStyle(p.actionGlyph)
                .frame(width: 28, height: 28)
                .background(Circle().fill(enabled ? p.action : p.soft.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

private struct ContextChip: View {
    @Environment(\.palette) private var p
    let context: ScreenContext
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let icon = context.appIcon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
            Text(ChatModel.chipLabel(context)).font(p.smallMedium).lineLimit(1).truncationMode(.middle)
            if context.selectedText != nil {
                Text("+ selection").font(p.small).foregroundStyle(p.soft)
            }
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(p.soft).help("Don't send this app's context (⌘K)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(p.style == .shivbot ? p.panel : p.card))
        .overlay(Capsule().strokeBorder(p.style == .shivbot ? p.line : .clear, lineWidth: 1))
        .frame(maxWidth: 520, alignment: .leading)
    }
}

private struct MessageRow: View {
    @Environment(\.palette) private var p
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 90)
                VStack(alignment: .trailing, spacing: 4) {
                    if let label = message.contextLabel {
                        Text(label).font(p.tiny).foregroundStyle(p.soft).lineLimit(1).truncationMode(.middle)
                    }
                    Text(message.text)
                        .font(p.body)
                        .foregroundStyle(p.userText)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.userBubble))
                }
            }
        case .assistant:
            Answer(text: message.text)
                .contextMenu {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.text, forType: .string)
                    }
                }
        case .notice:
            Label(message.text, systemImage: "exclamationmark.circle")
                .font(p.small)
                .foregroundStyle(p.style == .shivbot ? Color(hex: 0xEA4045) : .orange)
                .textSelection(.enabled)
        }
    }
}

/// Markdown answer: code fences as monospaced blocks, everything else as inline markdown.
private struct Answer: View {
    @Environment(\.palette) private var p
    let text: String

    private enum Block: Hashable { case prose(String), code(String) }

    private var blocks: [Block] {
        var out: [Block] = []
        var prose: [String] = []
        var code: [String]?
        func flushProse() {
            let s = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !s.isEmpty { out.append(.prose(s)) }
            prose = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flushProse(); code = [] }
            } else if code != nil {
                code!.append(line)
            } else {
                prose.append(line)
            }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flushProse()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let s):
                    Text(inline(s)).font(p.body).lineSpacing(p.base * 0.25).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let s):
                    Text(s).font(p.code).textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.codeFill))
                }
            }
        }
    }

    private func inline(_ s: String) -> AttributedString {
        let lines = s.components(separatedBy: "\n").map { line -> String in
            var l = line
            if let r = l.range(of: #"^\s*[-*] "#, options: .regularExpression) { l.replaceSubrange(r, with: "•  ") }
            if let r = l.range(of: #"^#{1,6} "#, options: .regularExpression) { l = "**" + l[r.upperBound...] + "**" }
            return l
        }
        let joined = lines.joined(separator: "\n")
        guard var text = try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(joined)
        }
        // Inter's two weights are separate families, so bold can't be synthesised: use the medium face.
        for run in text.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            text[run.range].font = p.bodyMedium
        }
        return text
    }
}

private struct Thinking: View {
    @Environment(\.palette) private var p
    let startedAt: Date
    let label: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                Text("\(label)… \(Int(context.date.timeIntervalSince(startedAt)))s")
                    .font(p.small)
                    .foregroundStyle(p.soft)
                    .monospacedDigit()
            }
        }
    }
}
