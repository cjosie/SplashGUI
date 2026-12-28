import Foundation

// One proxied /v1 request, end to end, as written to the session log. Full fidelity is
// the point (the quant corpus wants whole prompts): requestJSON keeps the body verbatim,
// and the parsed fields beside it are conveniences for the tail view and future export.
// Unknown response shapes still record: parsed=false plus rawResponse verbatim.
nonisolated struct SessionRecord: Codable {
    nonisolated struct ToolCall: Codable, Equatable {
        var id: String?
        var name: String?
        var argumentsJSON: String?
    }
    nonisolated struct Usage: Codable, Equatable {
        var input: Int?
        var output: Int?
        var reasoning: Int?
        var cached: Int?
    }

    var tsStart: Date
    var tsEnd: Date?
    var durationMs: Int?
    var clientHint: String?          // User-Agent
    var clientLoopback: Bool?        // loopback peer = "this machine's own client"
    var path: String
    var model: String?
    var stream: Bool?
    var systemChars: Int?
    var toolNames: [String]?
    var requestJSON: String?         // full body, verbatim UTF-8 when decodable
    var responseText: String?
    var responseReasoning: String?
    var toolCalls: [ToolCall]?
    var finishReason: String?
    var usage: Usage?
    var status: Int?
    var parsed: Bool?                // false = unknown shape; rawResponse holds the body
    var requestTruncated: Bool?      // true = the request body hit the recording cap; requestJSON holds only a prefix
    var responseTruncated: Bool?     // true = text/reasoning hit the reassembler's cap; only a prefix is kept
    var rawResponse: String?
    var error: String?               // client-abort | upstream-error | malformed | nil
}

// JSONL session store: logs/sessions/YYYY-MM-DD.jsonl under the app data dir, written
// from the proxy queue, purged by day-file name, tailed by the Logging tab.
final class SessionLog: @unchecked Sendable {
    let dir: URL
    private let queue = DispatchQueue(label: "splashgui.sessionlog")
    // Written on the caller thread (the proxy queue, for encode failures) and on
    // `queue` (for disk failures), and read on main by the Logging tab -- three
    // threads touch one String?, so guard it the way SessionProxy guards policy.
    private let writeErrorLock = NSLock()
    private var _lastWriteError: String?
    var lastWriteError: String? {
        get { writeErrorLock.lock(); defer { writeErrorLock.unlock() }; return _lastWriteError }
        set { writeErrorLock.lock(); defer { writeErrorLock.unlock() }; _lastWriteError = newValue }
    }

    init(dir: URL? = nil) {
        self.dir = dir ?? AppPaths.dataDir.appendingPathComponent("logs/sessions", isDirectory: true)
    }

    nonisolated static func dayFileName(_ date: Date) -> String {
        JSONLStore.dayFileName(date)
    }

    // One JSON object per line; Dates ride as ISO-8601 strings so jq/python read them.
    nonisolated static func encodeLine(_ record: SessionRecord) -> String? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(record) else { return nil }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    nonisolated static func decodeLine(_ line: String) -> SessionRecord? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(SessionRecord.self, from: Data(line.utf8))
    }

    func write(_ record: SessionRecord) {
        guard let line = Self.encodeLine(record) else {
            lastWriteError = "encode failed"
            return
        }
        queue.async {
            do {
                try JSONLStore(dir: self.dir).appendLine(line, ts: record.tsStart)
                self.lastWriteError = nil
            } catch {
                // Logging must never break forwarding; the failure is surfaced in the tab.
                self.lastWriteError = "\(error)"
            }
        }
    }

    // Purge day-files older than the cutoff. Files that don't parse as a date are left
    // alone -- never delete what we can't name.
    @discardableResult
    static func purge(dir: URL, retentionDays: Int, now: Date = Date()) -> [String] {
        JSONLStore.purge(dir: dir, retentionDays: retentionDays, now: now)
    }

    // Newest-first: the tail of today's file (falling back to the newest file present).
    static func tail(dir: URL, limit: Int, now: Date = Date()) -> [SessionRecord] {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(dayFileName(now))
        if !fm.fileExists(atPath: url.path) {
            guard let names = (try? fm.contentsOfDirectory(atPath: dir.path))?
                    .filter({ $0.hasSuffix(".jsonl") }).sorted(),
                  let last = names.last else { return [] }
            url = dir.appendingPathComponent(last)
        }
        // Bounded read: the day file is full-fidelity (whole prompts) and can grow large,
        // but the tab only ever shows the last `limit` records -- read just the final
        // 2 MiB. If the window starts mid-line, the first fragment is a partial JSON
        // document; the JSONLStore contract is whole lines, so drop it.
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        do {
            try fh.seekToEnd()
            let size = try fh.offset()
            let window: UInt64 = 2 * 1024 * 1024
            let start = size <= window ? 0 : size - window
            try fh.seek(toFileOffset: start)
            var data = fh.readDataToEndOfFile()
            // Drop the leading partial line BY BYTES before decoding: the window can also
            // split a multi-byte UTF-8 sequence, and String(data:.utf8) fails on the WHOLE
            // buffer for one bad head -- decode only from the first complete line.
            if start > 0, let nl = data.firstIndex(of: 0x0A) {
                data = data[data.index(after: nl)...]
            }
            guard let text = String(data: data, encoding: .utf8) else { return [] }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            return lines.suffix(limit).reversed().compactMap { decodeLine(String($0)) }
        } catch { return [] }
    }

    struct Stats { var sessionsToday = 0; var totalBytes = 0; var fileCount = 0 }

    // Every retained record in [from, to] (nil bound = unbounded), oldest first.
    static func records(dir: URL, from: Date? = nil, to: Date? = nil) -> [SessionRecord] {
        let lines = JSONLStore(dir: dir).lines(from: from, to: to)
        var out = lines.compactMap { decodeLine($0) }
        out.sort { $0.tsStart < $1.tsStart }
        return out.filter { r in
            if let f = from, r.tsStart < f { return false }
            if let t = to, r.tsStart > t { return false }
            return true
        }
    }

    // Records as JSONL -- the same line shape the day files use.
    static func jsonl(_ records: [SessionRecord]) -> String {
        records.compactMap { encodeLine($0) }.joined()
    }

    // Records as a human-readable Markdown transcript: one section per turn with the prompt,
    // reasoning and reply in fenced blocks. Plain text underneath, so it reads anywhere and
    // diffs cleanly; the JSONL export keeps machine fidelity.
    static func markdown(_ records: [SessionRecord]) -> String {
        let iso = ISO8601DateFormatter()
        let hm: DateFormatter = {
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
        }()
        var out = "# Splash session log\n"
        out += "\n\(records.count) request(s), exported \(iso.string(from: Date())).\n"
        for r in records {
            out += "\n## \(hm.string(from: r.tsStart)) · \(r.model ?? "?") · \(r.path)\n"
            var facts: [String] = []
            if let d = r.durationMs { facts.append("\(d) ms") }
            if let u = r.usage {
                facts.append("tokens \(u.input ?? 0)→\(u.output ?? 0)"
                             + (u.reasoning.map { " (\($0) reasoning)" } ?? "")
                             + (u.cached.map { ", \($0) cached" } ?? ""))
            }
            if let f = r.finishReason { facts.append("finish \(f)") }
            if let s = r.status { facts.append("HTTP \(s)") }
            if let e = r.error { facts.append("**error: \(e)**") }
            if r.requestTruncated == true { facts.append("request truncated at the recording cap") }
            if r.responseTruncated == true { facts.append("response truncated at the reassembler's cap") }
            if !facts.isEmpty { out += "\n" + facts.joined(separator: " · ") + "\n" }
            if let req = r.requestJSON, !req.isEmpty {
                out += "\n### Prompt\n\n```json\n" + req + "\n```\n"
            }
            if let reason = r.responseReasoning, !reason.isEmpty {
                out += "\n### Reasoning\n\n" + reason + "\n"
            }
            if let text = r.responseText, !text.isEmpty {
                out += "\n### Reply\n\n" + text + "\n"
            }
            if let calls = r.toolCalls, !calls.isEmpty {
                out += "\n### Tool calls\n\n"
                for c in calls {
                    out += "- \(c.name ?? "?")" + (c.argumentsJSON.map { "(\($0))" } ?? "") + "\n"
                }
            }
            if r.parsed == false, let raw = r.rawResponse, !raw.isEmpty {
                out += "\n### Raw response (unparsed shape)\n\n```\n" + raw + "\n```\n"
            }
        }
        return out
    }

    static func stats(dir: URL, now: Date = Date()) -> Stats {
        let (today, totalBytes, fileCount) = JSONLStore(dir: dir).stats(now: now)
        var s = Stats()
        s.sessionsToday = today
        s.totalBytes = totalBytes
        s.fileCount = fileCount
        return s
    }
}
