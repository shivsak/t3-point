import AppKit

struct Config: Codable {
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

    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/t3-point/config.json")

    static var defaults: Config {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return Config(project: "\(home)/.t3/scratch", hotkey: "control+space", openThread: true, screenshot: true,
                      t3Path: "\(home)/.t3/bin/t3", provider: nil, model: nil, effort: nil)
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

enum Message {
    static func build(prompt: String, context ctx: ScreenContext) -> String {
        var lines: [String] = [prompt, "", "<screen_context source=\"T3 Point\">"]
        lines.append("I pointed at something on my screen and asked the question above. Here is what was under my pointer.")
        lines.append("")
        lines.append("App: \(ctx.appName)" + (ctx.bundleID.map { " (\($0))" } ?? ""))
        if let w = ctx.windowTitle { lines.append("Window: \(w)") }
        if let u = ctx.url { lines.append("URL: \(u)") }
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
        for note in ctx.notes { lines.append("Note: \(note)") }
        lines.append("</screen_context>")
        return lines.joined(separator: "\n")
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
        let first = run(message: message, title: title, config: config)
        if case .failure(.notRunning) = first {
            // T3 Code isn't open: open it, give its server a moment, and try once more.
            DispatchQueue.main.sync { openApp() }
            for _ in 0..<12 {
                Thread.sleep(forTimeInterval: 1.5)
                let retry = run(message: message, title: title, config: config)
                if case .failure(.notRunning) = retry { continue }
                return retry
            }
        }
        return first
    }

    private static func run(message: String, title: String, config: Config) -> Result<Started, Failure> {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: config.t3Path)
        var args = ["thread", "start", config.project, "-", "--title", title, "--generate-title", "--json"]
        if let provider = config.provider, let model = config.model {
            args += ["--provider", provider, "--model", model]
            if let effort = config.effort { args += ["--option", "effort=\(effort)"] }
        }
        task.arguments = args
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = stderr
        do { try task.run() } catch {
            return .failure(.failed("Could not run \(config.t3Path): \(error.localizedDescription)"))
        }
        stdin.fileHandleForWriting.write(Data(message.utf8))
        try? stdin.fileHandleForWriting.close()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()

        if task.terminationStatus == 0,
           let json = try? JSONSerialization.jsonObject(with: out) as? [String: Any],
           let threadId = json["threadId"] as? String {
            return .success(Started(threadId: threadId, link: link(threadId: threadId)))
        }
        let detail = (err.isEmpty ? String(decoding: out, as: UTF8.self) : err)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = detail.lowercased()
        if lower.contains("connect") || lower.contains("not running") || lower.contains("econnrefused") || lower.contains("no server") {
            return .failure(.notRunning(detail))
        }
        return .failure(.failed(detail.isEmpty ? "t3 exited with status \(task.terminationStatus)" : String(detail.suffix(300))))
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
