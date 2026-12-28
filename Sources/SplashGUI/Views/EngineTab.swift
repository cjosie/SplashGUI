import SwiftUI
import AppKit

// The Engine tab: the engine binary, the SSD cache, the Neural Engine, request timing and the
// engine's own log -- everything about the installed engine and this Mac, nothing about the
// model. Timing moved here from Serve (owner, session 10): serve-start lifecycle flags.
// Tab flow: Engine → Model → Serve → (Start in the toolbar, always there).
struct EngineTab: View {
    @EnvironmentObject var model: AppModel
    @State private var clearStatus: String?

    var body: some View {
        SettingsPage {
            // One block, no card chrome (owner, session 10 -- same treatment as the Model tab):
            // left = engine launch + Neural Engine + request timing; right = the SSD cache.
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    engineGroup
                    neuralGroup
                    timingGroup
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                cacheColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // The engine's output rides this tab (owner, session 9) -- moved off the Model tab,
        // where it sat under model fields it had nothing to do with.
        .safeAreaInset(edge: .bottom) {
            logPane
        }
    }

    // MARK: Engine

    // The engine source options live in the ⌘, Settings scene (owner, 2026-12-08) -- this tab
    // keeps the launch behavior and the installed-engine readout.
    private var engineGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Installed engine")
                    .fixedSize(horizontal: true, vertical: false)
                // Chip-style box for a read-only value (owner, session 10 -- design.md Surfaces):
                // "a variable, not an input"; no dot, no tint, just the house fill + stroke.
                Text(installedEngineText)
                    .font(.system(.body, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
            }
            .help("The engine installed right now. A source change in Settings (⌘,) installs at the next server start, so the version here follows the selection after a start cycle; the type label is already live.")
            Toggle("Start server on app launch", isOn: $model.config.startOnLaunch)
                .help("Launch SplashGUI and it serves the saved model on the saved port, no click needed. A server already on the port is adopted instead of double-launched; engine updates (per the source setting in Settings, ⌘,) install first. Closing the window leaves the server running; quitting stops it.")
        }
    }

    // MARK: SSD cache

    private var cacheColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledField("SSD cache size", autoAwareText($model.config.run.maxCacheDisk, model.autoCacheText, auto: model.config.run.auto), width: 120)
                .disabled(model.config.run.auto)
                .help("SSD cache for KV pages and GDN states, e.g. 16G; 0 turns it off. With Auto on, the engine sizes it: a quarter of the volume's free space, up to 32G. A 64K context costs 2.0 GiB of pages here plus a 152 MiB state. The cache does not raise the context limit. Free disk on this volume: \(MachineInfo.gb(MachineInfo.freeDisk)).")
            LabeledField("Daily write limit", $model.config.run.maxCacheDiskWrites, width: 120, prompt: "e.g. 100G")
                .help("The most the SSD cache writes in a day, e.g. 200G (serve --max-cache-disk-writes); once it is spent the cache keeps to memory until it refills. Blank leaves the engine default of no limit. Needs the cache on (size above 0). Restart to apply.")
            LabeledField("Cache history spacing", $model.config.run.cacheHistorySpacing, width: 120, prompt: "e.g. 8K")
                .help("How far apart the SSD cache writes the points of a conversation's earlier turns once it goes on (serve --cache-history-spacing): a turn regenerated or edited there recomputes from the nearest one, so a smaller spacing recomputes less and writes more. A token count with an optional K or M suffix, from 4K up to 1M. Blank leaves the engine default (8K). Needs the cache on (size above 0). Restart to apply.")
            Toggle("Keep SSD cache across restarts", isOn: $model.config.run.persistentCache)
                .help("Write the SSD tier to disk instead of a temporary directory, so a project you come back to restores its prefix rather than prefilling it again. Needs a cache size above 0.")
            // Cache folder + a picker, so a path never has to be typed. The field fills the row's
            // remaining width; the engine refuses a custom dir without persistence, so the whole
            // row follows the toggle above.
            HStack(spacing: 6) {
                Text("Cache folder")
                    .fixedSize(horizontal: true, vertical: false)
                TextField("engine default", text: $model.config.run.cacheDir)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: .infinity)
                Button("Choose…") { chooseCacheDir() }
            }
            .disabled(!model.config.run.persistentCache)
            .help("Where the persistent cache keeps its files (serve --cache-dir). Blank uses the engine default at ~/Library/Caches/Splash/prefix-cache. Needs Keep SSD cache across restarts on. Restart to apply.")
            HStack(spacing: 12) {
                Button("Clear SSD cache…") { confirmClearCache() }
                    .disabled(model.phase == .ready || model.phase == .starting || model.phase == .stopping)
                    .help("Deletes the persistent SSD cache: cached KV pages and GDN states, rebuilt on the next run. Stop the server first: the engine holds the cache open.")
                if let clearStatus {
                    Text(clearStatus)
                        .font(.caption2)
                        .foregroundStyle(clearStatus.hasPrefix("Could not") ? .red : .secondary)
                }
                Spacer()
            }
        }
    }

    // MARK: Neural engine

    private var neuralGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Prefill on GPU only (Neural Engine off)", isOn: $model.config.run.disableANE)
                .help("Skip the Neural Engine for long dense prompts and prefill on the GPU alone (serve --disable-ane). By default a dense model's long prompts also use the ANE when that is faster; a MoE model ignores this. Restart to apply.")
            Toggle("Recalibrate Neural Engine at start", isOn: $model.config.run.recalibrateANE)
                .disabled(model.config.run.disableANE)
                .help("Calibrate the Neural Engine's share of long prompts again at this start instead of taking the one this Mac kept (serve --recalibrate-ane). Costs start time; use it when the kept calibration looks wrong. The engine refuses it with the Neural Engine off, so it does nothing while the toggle above is on. Restart to apply.")
        }
    }

    // Request-lifecycle timing (moved from Serve's "Timing" card, owner session 10) -- all three
    // are serve-start flags.
    private var timingGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledField("Idle release", $model.config.run.idleRelease, width: 120)
                .help("How long the engine keeps its memory wired without a request: a duration such as 30m or 2h, or off. The engine's own default is 10m, after which the next request pays a weight restore and a slower first prefill. off keeps the weights resident until POST /v1/memory/release.")
            LabeledField("Request timeout", $model.config.run.requestTimeout, width: 120, prompt: "e.g. 30m")
                .help("Time before a queued or in-flight request expires with 504 (serve --request-timeout): seconds, or with an s, m or h suffix, e.g. 30m. Blank means no timeout (the engine default). Restart to apply.")
            LabeledField("Stop grace", $model.config.run.shutdownTimeout, width: 120, prompt: "e.g. 10s")
                .help("On a stop, the time requests already running get to finish while new ones get 503 (serve --shutdown-timeout): seconds or s, at most 15; 0 or off ends them at once. Blank leaves the engine default (5s). Restart to apply.")
        }
    }

    // The app-update card moved to the ⌘, Settings scene (owner, 2026-12-08).

    // Type before the version, named as the ⌘, Settings source picker does (owner, session 10).
    // currentIsExternal is the ground truth for Homebrew; for a managed install the selected mode
    // is the best signal -- after a mode switch without restart it labels the intent beside the
    // still-installed version. Homebrew mode with no payload falls back to the pinned engine.
    private var installedEngineText: String {
        guard let version = model.engineVersion else { return "not installed" }
        if EngineInstaller.currentIsExternal { return "Homebrew \(version)" }
        switch model.config.engineMode {
        case .pinned:   return "Pinned \(version)"
        case .latest:   return "Latest \(version)"
        case .custom:   return "Custom \(version)"
        case .homebrew: return "Pinned \(version)"
        }
    }

    private func chooseCacheDir() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where the persistent SSD cache keeps its files."
        let current = model.config.run.cacheDir
        if !current.isEmpty, FileManager.default.fileExists(atPath: current) {
            panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            model.config.run.cacheDir = url.path
        }
    }

    private func confirmClearCache() {
        let size = SSDCache.usage().total
        let alert = NSAlert()
        alert.messageText = "Clear the SSD cache?"
        alert.informativeText = size > 0
            ? "This deletes \(MachineInfo.gb(size)) of cached KV pages and GDN states. The next run re-prefills from scratch."
            : "The persistent cache is already empty."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try SSDCache.clear()
            clearStatus = "SSD cache cleared (\(MachineInfo.gb(size)))"
        } catch {
            clearStatus = "Could not clear the SSD cache: \(error.localizedDescription)"
        }
    }

    // MARK: Log

    // The engine's own output -- launch notes, download/load progress, errors, the "- exited"
    // marker -- with auto-scroll to the tail and a copy button. It lives here rather than on
    // the Model tab because it is the ENGINE talking, and the footer's failure reason points
    // here ("see the log on the Engine tab"). Moved 2026-12-11 (session 9, owner): the tab
    // was reading empty while this pane sat on the model fields.
    @ViewBuilder
    private var logPane: some View {
        VStack(spacing: 0) {
            Divider()
            ZStack(alignment: .topTrailing) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(model.logTail.isEmpty
                             ? "no log output yet"
                             : model.logTail.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(model.logTail.isEmpty ? .tertiary : .secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .id("logEnd")
                    }
                    .frame(height: 170)
                    .onChange(of: model.logTail.count) {
                        proxy.scrollTo("logEnd", anchor: .bottom)
                    }
                }
                if !model.logTail.isEmpty {
                    Button {
                        let text = model.logTail.joined(separator: "\n")
                        copyToClipboard(text)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy the log to the clipboard")
                    .help("Copy the log to the clipboard")
                    .padding(6)
                }
            }
        }
        .background(.bar)
    }
}
