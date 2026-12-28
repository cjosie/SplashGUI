import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Session logging controls and the live tail. Logging is opt-in and full-fidelity: whole
// prompts, replies, reasoning and tool calls as JSONL, with day-file retention as the only
// cap. The proxy fronts the public port, so client configs never change.
struct LoggingTab: View {
    @EnvironmentObject var model: AppModel
    @State private var stats = SessionLog.Stats()
    @State private var perfStats = PerformanceLog.Stats()
    @State private var tail: [TailEntry] = []
    // Export range: off = everything retained (the old behavior); on = [from, to], minute
    // granularity so a single session or an afternoon chunk is isolatable.
    @State private var limitRange = false
    // Export write failures were swallowed by `try?` in exportLog; surfaced like the other
    // session-9 failure lines.
    @State private var exportError: String?
    @State private var rangeFrom = Date().addingTimeInterval(-86_400)
    @State private var rangeTo = Date()

    var body: some View {
        SettingsPage {
            // One box (owner, session 13): the four logging cards merge into "Logging" --
            // session logging + performance left, storage + export right. Recent sessions
            // keeps its own box below: that list grows without bound and shouldn't be
            // cramped inside the settings box.
            SettingsSection("Logging") {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Log /v1 sessions through the app proxy", isOn: $model.config.loggingEnabled)
                        if model.phase != .stopped && model.launchedLoggingEnabled != model.config.loggingEnabled {
                            Label("Applies on the next Start (the proxy binds when the serve launches).",
                                  systemImage: "arrow.triangle.2.circlepath")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Text(statusLine)
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        Divider()
                        Toggle("Also record LAN clients", isOn: $model.config.loggingLanClients)
                            .disabled(!model.config.run.lanAccess)
                            .help("Takes effect immediately while the proxy is running. Off keeps LAN clients working through the proxy but unrecorded.")
                        if model.config.run.lanAccess && model.config.loggingEnabled {
                            Label(model.config.loggingLanClients
                                  ? "LAN clients are recorded: machines on your network have their turns logged too."
                                  : "LAN clients keep working through the proxy but are NOT recorded; loopback clients are.",
                                  systemImage: model.config.loggingLanClients ? "exclamationmark.triangle" : "lock.shield")
                                .font(.callout)
                                .foregroundStyle(model.config.loggingLanClients ? .orange : .secondary)
                        }

                        Divider()
                        // Clickables on one line (owner, session 13): toggle + open + refresh,
                        // matching the Storage row below.
                        HStack(spacing: 12) {
                            Toggle("Log performance samples", isOn: $model.config.performanceLoggingEnabled)
                            Button("Open folder") { NSWorkspace.shared.open(model.performanceLog.dir) }
                            Button("Refresh") { load() }
                        }
                        .help("Writes the same /status numbers the Status tab shows (TTFT, prefill/decode tok/s, draft acceptance, cache hit, scheduler and memory) to a JSONL day file at \(model.performanceLog.dir.path) while the server is prefilling or generating; idle periods are gaps. It rides the existing status poll, so it adds no engine requests. Retention follows the Storage setting. While the hardware module runs, each sample also carries macmon's power, utilization, temperatures and GPU clock.")
                        HStack(spacing: 6) {
                            Text("Sample every")
                                .fixedSize(horizontal: true, vertical: false)
                            Picker("Sample every", selection: $model.config.performanceLogInterval) {
                                Text("1 second").tag(1)
                                Text("5 seconds").tag(5)
                                Text("10 seconds").tag(10)
                            }
                            .labelsHidden()
                            .fixedSize()
                            .disabled(!model.config.performanceLoggingEnabled)
                            Spacer()
                        }
                        Text("\(String(perfStats.samplesToday)) samples today · \(MachineInfo.bytesText(perfStats.totalBytes)) in \(String(perfStats.fileCount)) file(s)")
                            .font(.callout)
                        if let err = model.performanceLog.lastWriteError {
                            Label("Performance log write problem: \(err)", systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 12) {
                        // Clickables on one line (owner, session 13): picker + open + refresh;
                        // the storage note moved into this row's tooltip.
                        HStack(spacing: 12) {
                            Picker("Keep logs for", selection: $model.config.loggingRetentionDays) {
                                Text("7 days").tag(7)
                                Text("30 days").tag(30)
                                Text("90 days").tag(90)
                                Text("1 year").tag(365)
                            }
                            .fixedSize()
                            Button("Open log folder") { NSWorkspace.shared.open(model.sessionLog.dir) }
                            Button("Refresh") { load() }
                        }
                        .help("Full prompts, replies, reasoning and tool calls are recorded as JSONL: one object per request at \(model.sessionLog.dir.path). Day-file retention is the only cap. Clients keep pointing at http://127.0.0.1:\(model.config.run.port)/v1; while logging is on, the app fronts the engine.")
                        Text("\(String(stats.sessionsToday)) sessions today · \(MachineInfo.bytesText(stats.totalBytes)) in \(String(stats.fileCount)) file(s)")
                            .font(.callout)
                        if let err = model.sessionLog.lastWriteError {
                            Label("Log write problem: \(err)", systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }
                        Divider()
                        HStack(spacing: 10) {
                            Toggle("Limit to range", isOn: $limitRange)
                                .toggleStyle(.checkbox)
                                .fixedSize()
                            DatePicker("From", selection: $rangeFrom)
                                .labelsHidden()
                                .disabled(!limitRange)
                            Text("–")
                            DatePicker("To", selection: $rangeTo)
                                .labelsHidden()
                                .disabled(!limitRange)
                        }
                        .font(.callout)
                        // Two fixed rows (owner, session 13): JSON together, Markdown/CSV
                        // together -- four buttons on one line wrapped mid-label. The export
                        // note moved into this block's tooltip.
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                Button("Sessions: JSON") { exportLog("sessions", "jsonl") }
                                Button("Performance: JSON") { exportLog("performance", "jsonl") }
                            }
                            HStack(spacing: 12) {
                                Button("Sessions: Markdown") { exportLog("sessions", "md") }
                                Button("Performance: CSV") { exportLog("performance", "csv") }
                            }
                        }
                        .help(limitRange
                              ? "Exports cover \(Self.stamp(rangeFrom)) – \(Self.stamp(rangeTo))."
                              : "Exports cover every retained day; the retention setting is the only cap. JSON exports keep the log files' line shape, so jq and python read them unchanged; Markdown renders the turns for reading and sharing.")
                        if let exportError {
                            Label(exportError, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            SettingsSection("Recent sessions") {
                if tail.isEmpty {
                    Text("Nothing logged yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                // Keyed by a per-record identity built in load() (timestamp + path, plus an
                // occurrence index when two records share it -- a retried request in the same
                // second): offset keys re-bound a row's @State (the expanded flag) to the
                // wrong record when the tail reloaded.
                ForEach(tail) { entry in
                    SessionRow(record: entry.record)
                }
            }
        }
        .onAppear { load() }
    }

    private var statusLine: String {
        if let internalPort = model.frontedEnginePort {
            return "Running: proxy :\(model.config.run.port) → engine :\(internalPort)"
        }
        if model.phase == .ready, model.launchedLoggingEnabled {
            return "Serving directly (logging could not front the port; see the log on the Engine tab)."
        }
        return model.config.loggingEnabled
            ? "Armed: the next Start runs the serve behind the proxy."
            : "Off: the serve runs directly on port \(model.config.run.port)."
    }

    private func load() {
        let log = model.sessionLog
        let perf = model.performanceLog
        Task.detached(priority: .utility) {
            let s = SessionLog.stats(dir: log.dir)
            let t = Self.keyedTail(SessionLog.tail(dir: log.dir, limit: 20))
            let ps = PerformanceLog.stats(dir: perf.dir)
            await MainActor.run {
                stats = s
                tail = t
                perfStats = ps
            }
        }
    }

    // Unique row identity for the tail list: the base key (arrival time + request path) plus
    // an occurrence index when two records share it (a retried request in the same second).
    // Deliberately NOT offset keys -- those re-bound a row's @State to the wrong record when
    // the tail reloaded.
    nonisolated fileprivate static func keyedTail(_ records: [SessionRecord]) -> [TailEntry] {
        var seen: [String: Int] = [:]
        return records.map { r in
            let base = "\(r.tsStart.timeIntervalSince1970)|\(r.path)"
            let n = seen[base, default: 0]
            seen[base] = n + 1
            return TailEntry(record: r, id: n == 0 ? base : "\(base)#\(n)")
        }
    }

    private func exportLog(_ which: String, _ format: String) {
        exportError = nil
        let from = limitRange ? rangeFrom : nil
        let to = limitRange ? rangeTo : nil
        let ext = format == "md" ? "md" : format
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "splash-\(which)-\(Self.dayStamp()).\(ext)"
        panel.allowedContentTypes = format == "csv" ? [.commaSeparatedText]
            : format == "md" ? [.plainText] : [.json, .plainText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            // Directories captured on main (the panel callback) so the detached read touches
            // no @MainActor state; reading day files can be megabytes.
            let sessDir = model.sessionLog.dir
            let perfDir = model.performanceLog.dir
            Task.detached(priority: .utility) {
                let text: String
                switch (which, format) {
                case ("sessions", "jsonl"):
                    text = SessionLog.jsonl(SessionLog.records(dir: sessDir, from: from, to: to))
                case ("sessions", "md"):
                    text = SessionLog.markdown(SessionLog.records(dir: sessDir, from: from, to: to))
                case ("performance", "csv"):
                    text = PerformanceLog.csv(PerformanceLog.samples(dir: perfDir, from: from, to: to))
                default:
                    text = PerformanceLog.jsonl(PerformanceLog.samples(dir: perfDir, from: from, to: to))
                }
                do {
                    try text.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    await MainActor.run {
                        exportError = "Could not write the export: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    private static func dayStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}

// One collapsed line per record; expanded shows the full JSON of the turn.
private struct SessionRow: View {
    let record: SessionRecord
    @State private var open = false

    // Built once and shared by every row: a DateFormatter constructed per row per body
    // evaluation cost a formatter build on every 1 s republish, up to 20 rows at once.
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            // The pretty JSON exists only for the EXPANDED row. The tab republishes every
            // 1 s, so encoding the whole record in the collapsed path would re-run up to
            // 20 full JSONEncoder passes per tick; collapsed rows never need it.
            if open {
                Text(prettyJSON)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            HStack(spacing: 10) {
                Text(time).font(.caption.monospaced())
                Text(record.model ?? "?").font(.caption).lineLimit(1)
                Spacer()
                if let e = record.error {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
                if let u = record.usage {
                    Text("\(String(u.input ?? 0))→\(String(u.output ?? 0))t").font(.caption).foregroundStyle(.secondary)
                }
                Text(record.finishReason ?? (record.status.map { "\($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var time: String {
        Self.timeFormatter.string(from: record.tsStart)
    }

    private var prettyJSON: String {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let d = try? e.encode(record) else { return "(encode failed)" }
        let s = String(decoding: d, as: UTF8.self)
        // A 128K-context prompt is a wall of text; the row shows the head, the file has all.
        return s.count > 20_000 ? s.prefix(20_000) + "\n… truncated view (the log file keeps the full record)" : s
    }
}

// One tail entry: the record plus its unique ForEach identity (see keyedTail).
private nonisolated struct TailEntry: Identifiable {
    let record: SessionRecord
    let id: String
}
