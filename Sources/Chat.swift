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
    @Published var context: ScreenContext?
    @Published var busy = false
    @Published var startedAt = Date()
    @Published var threadId: String?
    @Published var title = ""
    @Published var focusTick = 0
    @Published private(set) var config: Config

    var onHide: (() -> Void)?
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

    func newChat() {
        guard !busy else { return }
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
        stopReason = nil
        sendCount += 1
        let turn = sendCount
        let threadId = self.threadId, title = self.title, config = self.config
        DispatchQueue.global(qos: .userInitiated).async {
            let result = T3.chat(threadId: threadId, message: message, title: title, config: config) { process in
                DispatchQueue.main.async {
                    guard turn == self.sendCount else { return }
                    self.process = process
                    if self.stopReason != nil { process.terminate() }
                }
            }
            DispatchQueue.main.async { self.finish(result) }
        }
        let timeout = config.chatTimeoutSeconds ?? 45
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(timeout)) {
            if self.busy, turn == self.sendCount { self.stop(reason: "No answer after \(timeout) seconds.") }
        }
    }

    private var process: Process?
    private var stopReason: String?
    private var sendCount = 0

    /// Stops waiting. The thread keeps running in T3 Code, where the answer will land.
    func stop(reason: String = "Stopped waiting.") {
        guard busy else { return }
        stopReason = reason
        process?.terminate()
    }

    private func finish(_ result: Result<T3.ChatReply, T3.Failure>) {
        process = nil
        if let reason = stopReason {
            stopReason = nil
            let note = reason + " It's still running in T3 Code: open it there to see the answer."
            guard threadId == nil else {
                busy = false
                messages.append(ChatMessage(role: .notice, text: note))
                return
            }
            let since = startedAt, config = self.config
            DispatchQueue.global(qos: .userInitiated).async {
                let id = T3.newestThread(project: config.chatProject ?? config.project, since: since, config: config)
                DispatchQueue.main.async {
                    self.threadId = id
                    self.busy = false
                    self.messages.append(ChatMessage(role: .notice, text: note))
                }
            }
            return
        }
        busy = false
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
        focusTick += 1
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

    init(config: Config) {
        model = ChatModel(config: config)
        hosting = NSHostingController(rootView: ChatView(model: model))
        hosting.sizingOptions = []
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: ChatView.width, height: 120),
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
    }

    var isShown: Bool { panel.isVisible }

    func update(config: Config) { model.update(config: config) }

    func toggle() {
        if panel.isVisible, panel.isKeyWindow { hide(restoreFocus: true) } else { show() }
    }

    func show() {
        if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current {
            previousApp = front
            let pid = front.processIdentifier
            DispatchQueue.global(qos: .userInitiated).async {
                let ctx = Capture.frontmost(pid: pid)
                DispatchQueue.main.async { if !self.model.busy { self.model.context = ctx } }
            }
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        if top == nil || screenFrame != screen.visibleFrame {
            let v = screen.visibleFrame
            top = NSPoint(x: v.midX - ChatView.width / 2, y: v.maxY - v.height * 0.2)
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

    func windowDidResignKey(_ notification: Notification) { hide(restoreFocus: false) }

    func windowDidMove(_ notification: Notification) {
        top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    private func resize() {
        guard let top else { return }
        let size = hosting.sizeThatFits(in: CGSize(width: ChatView.width, height: 2000))
        let frame = NSRect(x: top.x, y: top.y - size.height, width: ChatView.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    // Test runs.
    func type(_ text: String) { model.draft = text }
    func submit() { model.send() }
}

// MARK: - Views

struct ChatView: View {
    static let width: CGFloat = 660
    @ObservedObject var model: ChatModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if model.expanded {
                header
                Divider().opacity(0.6)
                transcript
                Divider().opacity(0.6)
            }
            composer
        }
        .frame(width: Self.width)
        .frame(height: model.expanded ? 560 : nil)
        .background(VisualEffect())
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .onExitCommand { model.onHide?() }
        .onChange(of: model.focusTick) { focused = true }
        .background {
            Button("") { model.newChat() }.keyboardShortcut("n", modifiers: .command).hidden()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { model.newChat() } label: {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain).help("New chat (⌘N)").disabled(model.busy)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(model.shownChoice.label).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if let id = model.threadId {
                Button { model.onOpenThread?(id) } label: {
                    Image(systemName: "arrow.up.forward.app").font(.system(size: 15)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).help("Open this chat in T3 Code")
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
                    if model.busy { Thinking(startedAt: model.startedAt) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            .onChange(of: model.messages.count) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: model.busy) { proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let ctx = model.context {
                ContextChip(context: ctx) { model.context = nil }
            }
            TextField(model.expanded ? "Reply…" : "Ask anything", text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit { model.send() }
            HStack(spacing: 12) {
                Button { model.newChat() } label: { Image(systemName: "plus").font(.system(size: 15, weight: .medium)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("New chat (⌘N)").disabled(model.busy)
                Menu {
                    ForEach(model.choices, id: \.label) { choice in
                        Button { model.select(choice) } label: {
                            if choice == model.config.chatChoice { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                        }
                    }
                } label: {
                    Text(model.shownChoice.label).font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .fixedSize()
                .help("Model for new chats. Changing it starts a new chat.")
                Spacer()
                if model.busy {
                    Button { model.stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.primary.opacity(0.75)))
                    }
                    .buttonStyle(.plain)
                    .help("Stop waiting (the thread keeps running in T3 Code)")
                } else {
                    Button(action: model.send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(canSend ? Color.accentColor : Color.secondary.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("Send (Return)")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var canSend: Bool { !model.busy && !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

private struct ContextChip: View {
    let context: ScreenContext
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let icon = context.appIcon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
            Text(ChatModel.chipLabel(context)).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
            if context.selectedText != nil {
                Text("+ selection").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Don't send this app's context")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .frame(maxWidth: 520, alignment: .leading)
    }
}

private struct MessageRow: View {
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 90)
                VStack(alignment: .trailing, spacing: 4) {
                    if let label = message.contextLabel {
                        Text(label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Text(message.text)
                        .font(.system(size: 14))
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.08)))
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
                .font(.system(size: 13))
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
    }
}

/// Markdown answer: code fences as monospaced blocks, everything else as inline markdown.
private struct Answer: View {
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
                    Text(Self.inline(s)).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let s):
                    Text(s).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                }
            }
        }
    }

    private static func inline(_ s: String) -> AttributedString {
        let lines = s.components(separatedBy: "\n").map { line -> String in
            var l = line
            if let r = l.range(of: #"^\s*[-*] "#, options: .regularExpression) { l.replaceSubrange(r, with: "•  ") }
            if let r = l.range(of: #"^#{1,6} "#, options: .regularExpression) { l = "**" + l[r.upperBound...] + "**" }
            return l
        }
        let joined = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(joined)
    }
}

private struct Thinking: View {
    let startedAt: Date

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                Text("Thinking… \(String(format: "%.1f", context.date.timeIntervalSince(startedAt)))s")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
