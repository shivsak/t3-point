import AppKit

struct Config: Codable, Equatable {
    /// T3 project: a path inside it, or its id. Default: T3's "No project" scratch folder.
    var project: String
    var hotkey: String
    /// Open the new thread in the T3 Code app after starting it.
    var openThread: Bool
    /// Attach a screenshot of the window under the pointer.
    var screenshot: Bool
    var t3Path: String
    /// Optional model choice, as `t3 thread start` takes it.
    var provider: String?
    var model: String?
    var effort: String?
    /// How long an unsent question and its picks are kept after the box closes. Default 60.
    var keepDraftSeconds: Int?

    // T3 Chat: the quick-answer window.
    var chatHotkey: String?
    /// Where chat threads go. Default: same as `project`.
    var chatProject: String?
    /// The model new chats use. Default: the first of `chatChoices`.
    var chat: ChatChoice?
    /// The chat window's model menu.
    var chatChoices: [ChatChoice]?
    /// Added to a chat's first message, to keep answers quick.
    var chatInstructions: String?
    /// Stop waiting for a chat answer after this long. Default 45.
    var chatTimeoutSeconds: Int?
    var chatTheme: ChatTheme?
    /// Attach the app you were in to every chat question. Default off: the composer's button or
    /// `chatContextHotkey` attaches it when you want it.
    var chatAttachContext: Bool?
    /// Opens the chat with the current app attached. Default control+option+space.
    var chatContextHotkey: String?

    var theme: ChatTheme { chatTheme ?? ChatTheme() }

    var chatChoice: ChatChoice { chat ?? (chatChoices ?? Config.defaultChatChoices)[0] }

    static let defaultChatChoices: [ChatChoice] = [
        ChatChoice(label: "GPT-6.2 Sol · low", provider: "codex", model: "gpt-6.2-sol", options: ["reasoningEffort": "low"]),
        ChatChoice(label: "GPT-6.2 Sol · medium", provider: "codex", model: "gpt-6.2-sol", options: ["reasoningEffort": "medium"]),
        ChatChoice(label: "Claude Sonnet 5.5 · low", provider: "claudeAgent", model: "claude-sonnet-5-5", options: ["effort": "low"]),
        ChatChoice(label: "Claude Opus 5.5 · medium", provider: "claudeAgent", model: "claude-opus-5-5", options: ["effort": "medium"]),
    ]
    static let defaultChatInstructions = "(Asked from T3 Chat, a quick-answer window. Answer directly and briefly unless I ask for detail. Use tools only when the question needs them.)"

    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/t3-point/config.json")

    static var defaults: Config {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return Config(project: "\(home)/.t3/scratch", hotkey: "control+shift+space", openThread: true, screenshot: true,
                      t3Path: "\(home)/.t3/bin/t3", provider: nil, model: nil, effort: nil, keepDraftSeconds: nil,
                      chatHotkey: "control+space", chatProject: nil, chat: nil, chatChoices: nil, chatInstructions: nil, chatTimeoutSeconds: nil,
                      chatTheme: nil, chatAttachContext: nil, chatContextHotkey: nil)
    }

    static func load() -> Config {
        if let data = try? Data(contentsOf: path), let config = try? JSONDecoder().decode(Config.self, from: data) {
            return config
        }
        let config = defaults
        config.save()
        return config
    }

    func save() {
        try? FileManager.default.createDirectory(at: Config.path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(self) { try? data.write(to: Config.path, options: .atomic) }
    }
}

/// A model for T3 Chat, as `t3 thread start` takes it. `options` are model options such as
/// `reasoningEffort` (Codex) or `effort` (Claude).
struct ChatChoice: Codable, Equatable {
    var label: String
    var provider: String
    var model: String
    var options: [String: String]?
}

enum Message {
    /// What the chat sends about the app that was in front when the window opened.
    static func chatContext(_ ctx: ScreenContext) -> String {
        var lines = ["<context source=\"T3 Chat\">", "I was in this app when I asked. Use it only if it helps."]
        lines.append("App: \(ctx.appName)")
        if let w = ctx.windowTitle { lines.append("Window: \(w)") }
        if let u = ctx.url { lines.append("URL: \(u)") }
        if let s = ctx.selectedText {
            lines.append("Selected text:")
            lines.append(quote(s))
        }
        lines.append("</context>")
        return lines.joined(separator: "\n")
    }

    static func build(prompt: String, context ctx: ScreenContext) -> String { build(prompt: prompt, contexts: [ctx]) }

    static func build(prompt: String, contexts: [ScreenContext]) -> String {
        guard !contexts.isEmpty else { return prompt }
        var lines: [String] = [prompt, "", "<screen_context source=\"T3 Point\">"]
        if contexts.count == 1 {
            lines.append("I picked something on my screen and asked the question above. Here is what I picked.")
            lines.append("")
            lines += section(contexts[0])
        } else {
            lines.append("I picked \(contexts.count) things on my screen and asked the question above. Here they are, in the order I picked them.")
            for (i, ctx) in contexts.enumerated() {
                lines.append("")
                lines.append("## \(i + 1). \(heading(ctx))")
                lines += section(ctx)
            }
        }
        lines.append("</screen_context>")
        return lines.joined(separator: "\n")
    }

    private static func heading(_ ctx: ScreenContext) -> String {
        switch ctx.kind {
        case .element: return ctx.appName
        case .area: return "An area I boxed in \(ctx.appName)"
        case .screenshot: return "A screenshot I boxed"
        }
    }

    private static func section(_ ctx: ScreenContext) -> [String] {
        var lines: [String] = []
        lines.append("App: \(ctx.appName)" + (ctx.bundleID.map { " (\($0))" } ?? ""))
        if let w = ctx.windowTitle { lines.append("Window: \(w)") }
        if let u = ctx.url { lines.append("URL: \(u)") }
        switch ctx.kind {
        case .element:
            if !ctx.targetText.isEmpty {
                let role = ctx.role.map { " (\($0))" } ?? ""
                lines.append("Pointed at\(role):")
                lines.append(quote(ctx.targetText))
            }
            if let s = ctx.selectedText, s != ctx.targetText {
                lines.append("Selected text:")
                lines.append(quote(s))
            }
            if let around = ctx.surroundingText {
                lines.append("Around it:")
                lines.append(quote(around))
            }
            if let shot = ctx.screenshotPath {
                lines.append("Screenshot of that window (open it if the text above is not enough): \(shot)")
            }
        case .area:
            if !ctx.targetText.isEmpty {
                lines.append("Text inside the area I boxed:")
                lines.append(quote(ctx.targetText))
            }
            if let shot = ctx.screenshotPath { lines.append("Screenshot of exactly that area: \(shot)") }
        case .screenshot:
            if let shot = ctx.screenshotPath {
                lines.append("Screenshot of the area I boxed (open it; this pick is the picture itself): \(shot)")
            }
        }
        for note in ctx.notes { lines.append("Note: \(note)") }
        return lines
    }

    private static func quote(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
    }
}

enum T3 {
    struct Started { let threadId: String; let link: URL? }

    enum Failure: Error, CustomStringConvertible {
        case notRunning(String)
        case failed(String)
        var description: String {
            switch self {
            case .notRunning(let s), .failed(let s): return s
            }
        }
    }

    static func startThread(message: String, title: String, config: Config) -> Result<Started, Failure> {
        var args = ["thread", "start", config.project, "-", "--title", title, "--generate-title", "--json"]
        if let provider = config.provider, let model = config.model {
            args += ["--provider", provider, "--model", model]
            if let effort = config.effort { args += ["--option", "effort=\(effort)"] }
        }
        return withRetry(args, input: message, config: config).flatMap { status, json in
            guard status == 0, let threadId = json["threadId"] as? String else { return .failure(.failed("t3 gave no thread id")) }
            return .success(Started(threadId: threadId, link: link(threadId: threadId)))
        }
    }

    struct ChatReply { let threadId: String; let text: String; let waitingForAnswer: Bool }
    struct Posted { let threadId: String; let runId: String }

    /// Starts a chat thread (no `threadId`) or continues one without waiting: returns as soon as T3 has the
    /// message, with the run to follow (see `RunWatcher`).
    static func post(threadId: String?, message: String, title: String, config: Config) -> Result<Posted, Failure> {
        withRetry(chatArgs(threadId: threadId, title: title, config: config, wait: false), input: message, config: config).flatMap { status, json in
            guard status == 0, let id = (json["threadId"] as? String) ?? threadId, let runId = json["runId"] as? String else {
                let error = (json["error"] as? String) ?? ((json["error"] as? [String: Any])?["message"] as? String)
                return .failure(.failed(error ?? "t3 gave no run id"))
            }
            return .success(Posted(threadId: id, runId: runId))
        }
    }

    private static func chatArgs(threadId: String?, title: String, config: Config, wait: Bool) -> [String] {
        var args: [String]
        if let threadId {
            args = ["thread", "send", threadId, "-"]
        } else {
            let choice = config.chatChoice
            args = ["thread", "start", config.chatProject ?? config.project, "-", "--title", title, "--generate-title",
                    "--provider", choice.provider, "--model", choice.model]
            for (key, value) in (choice.options ?? [:]).sorted(by: { $0.key < $1.key }) { args += ["--option", "\(key)=\(value)"] }
        }
        return args + (wait ? ["--wait", "--json"] : ["--json"])
    }

    /// Starts a chat thread (no `threadId`) or continues one, and waits for the reply. `launched` gets the
    /// waiting `t3` process, so the caller can stop waiting; the thread itself keeps running in T3.
    static func chat(threadId: String?, message: String, title: String, config: Config,
                     launched: @escaping (Process) -> Void = { _ in }) -> Result<ChatReply, Failure> {
        let args = chatArgs(threadId: threadId, title: title, config: config, wait: true)
        return withRetry(args, input: message, config: config, launched: launched).flatMap { status, json in
            guard let id = (json["threadId"] as? String) ?? threadId else { return .failure(.failed("t3 gave no thread id")) }
            let reply = (json["reply"] as? String) ?? ""
            // --wait exits 1 when the run failed and 2 when the agent waits for an answer.
            if status == 1 {
                let error = (json["error"] as? String) ?? ((json["error"] as? [String: Any])?["message"] as? String)
                return .failure(.failed(error ?? (reply.isEmpty ? "The run failed." : reply)))
            }
            return .success(ChatReply(threadId: id, text: reply, waitingForAnswer: status == 2))
        }
    }

    /// Runs `t3` and parses its JSON. When T3 Code isn't open, opens it and retries for ~18 s.
    private static func withRetry(_ args: [String], input: String, config: Config,
                                  launched: @escaping (Process) -> Void = { _ in }) -> Result<(Int32, [String: Any]), Failure> {
        let first = run(args, input: input, config: config, launched: launched)
        guard case .failure(.notRunning) = first else { return first }
        DispatchQueue.main.sync { openApp() }
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval: 1.5)
            let retry = run(args, input: input, config: config, launched: launched)
            if case .failure(.notRunning) = retry { continue }
            return retry
        }
        return first
    }

    private static func exec(_ args: [String], input: String, config: Config,
                             launched: (Process) -> Void = { _ in }) -> (Int32, Data, String)? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: config.t3Path)
        task.arguments = args
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = stderr
        do { try task.run() } catch { return nil }
        launched(task)
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        return (task.terminationStatus, out, err)
    }

    private static func run(_ args: [String], input: String, config: Config,
                            launched: (Process) -> Void = { _ in }) -> Result<(Int32, [String: Any]), Failure> {
        guard let (status, out, err) = exec(args, input: input, config: config, launched: launched) else {
            return .failure(.failed("Could not run \(config.t3Path)"))
        }
        if let json = try? JSONSerialization.jsonObject(with: out) as? [String: Any], json["threadId"] != nil || (status != 0 && json["error"] != nil) {
            return .success((status, json))
        }
        let detail = (err.isEmpty ? String(decoding: out, as: UTF8.self) : err)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = detail.lowercased()
        if lower.contains("connect") || lower.contains("not running") || lower.contains("econnrefused") || lower.contains("no server") {
            return .failure(.notRunning(detail))
        }
        return .failure(.failed(detail.isEmpty ? "t3 exited with status \(status)" : String(detail.suffix(300))))
    }

    static func link(threadId: String) -> URL? {
        let envFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata/environment-id")
        guard let env = try? String(contentsOf: envFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !env.isEmpty else { return nil }
        return URL(string: "t3code://threads/\(env)/\(threadId)")
    }

    static func openApp() {
        let candidates = ["/Applications/T3 Code (Nightly).app", "/Applications/T3 Code.app"]
        if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
        }
    }
}

/// NSLog without format-string parsing, so a % in page text or an error cannot garble or crash it.
func log(_ message: String) { NSLog("%@", message) }
