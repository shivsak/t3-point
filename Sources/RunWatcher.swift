import Foundation
import SQLite3

/// Follows a T3 run as it happens by reading T3 Code's own state database, read-only. The `t3` CLI only
/// returns finished replies; the server updates a run's items in this database while the reply streams.
/// `init` checks the tables it needs and fails if T3 changed them, so callers can fall back to `t3 --wait`.
final class RunWatcher {
    struct Snapshot: Equatable {
        /// Run status: queued, preparing, starting, running, waiting, completed, failed, cancelled, interrupted, rolled_back.
        var status: String?
        /// Every assistant message of the run so far, in order.
        var text = ""
        /// What the agent is doing right now, when it isn't writing ("Searching the web").
        var activity: String?
        /// The latest error item's text.
        var error: String?
        /// The agent asked for an answer or an approval.
        var waitingForAnswer = false

        var isDone: Bool {
            guard let status else { return false }
            return ["completed", "failed", "cancelled", "interrupted", "rolled_back"].contains(status) || waitingForAnswer
        }
    }

    static let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata/statev2.sqlite").path
    private var db: OpaquePointer?

    init?() {
        guard sqlite3_open_v2(Self.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 250)
        let probes = ["SELECT status FROM orchestration_v2_projection_runs WHERE run_id = '' LIMIT 0",
                      "SELECT type, status, json_extract(payload_json, '$.text'), json_extract(payload_json, '$.title') FROM orchestration_v2_projection_turn_items WHERE run_id = '' ORDER BY ordinal LIMIT 0"]
        for sql in probes {
            var stmt: OpaquePointer?
            let ok = sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK
            sqlite3_finalize(stmt)
            if !ok {
                log("T3 Chat: T3's state database has changed (\(String(cString: sqlite3_errmsg(db)))); answers won't stream")
                sqlite3_close(db)
                return nil
            }
        }
    }

    deinit { sqlite3_close(db) }

    func snapshot(runId: String) -> Snapshot {
        var snap = Snapshot()
        query("SELECT status FROM orchestration_v2_projection_runs WHERE run_id = ?", runId) { row in
            snap.status = row.text(0)
        }
        var messages: [String] = []
        query("""
            SELECT type, status, json_extract(payload_json, '$.text'), json_extract(payload_json, '$.title')
            FROM orchestration_v2_projection_turn_items WHERE run_id = ? ORDER BY ordinal
            """, runId) { row in
            let type = row.text(0) ?? "", status = row.text(1) ?? ""
            let text = row.text(2)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let live = status == "running" || status == "pending" || status == "waiting"
            switch type {
            case "assistant_message":
                if !text.isEmpty { messages.append(text) }
                if live { snap.activity = nil }
            case "error":
                if !text.isEmpty { snap.error = text }
                snap.activity = live && !text.isEmpty ? "Retrying: \(text)" : snap.activity
            case "approval_request", "user_input_request", "secret_request":
                if live { snap.waitingForAnswer = true }
            case "user_message", "checkpoint", "thread_created", "system_notice", "notification":
                break
            default:
                if live { snap.activity = Self.label(type: type, title: row.text(3)) }
            }
        }
        snap.text = messages.joined(separator: "\n\n")
        return snap
    }

    private static func label(type: String, title: String?) -> String {
        switch type {
        case "web_search": return "Searching the web"
        case "command_execution": return "Running a command"
        case "file_search": return "Searching files"
        case "file_change": return "Editing files"
        case "reasoning": return "Thinking"
        case "subagent": return "Working with a subagent"
        default:
            if let title, !title.isEmpty { return "Using \(title)" }
            return "Using a tool"
        }
    }

    private struct Row {
        let stmt: OpaquePointer?
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: c)
        }
    }

    private func query(_ sql: String, _ arg: String, _ each: (Row) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, arg, -1, transient)
        while sqlite3_step(stmt) == SQLITE_ROW { each(Row(stmt: stmt)) }
    }
}
