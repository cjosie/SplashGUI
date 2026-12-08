import SwiftUI
import AppKit

// The Engine tab: the engine binary, the SSD cache and the Neural Engine — everything about
// the installed engine and this Mac, nothing about the model or how requests are served.
// Tab flow: Engine → Model → Serve → (Start in the toolbar, always there).
struct EngineTab: View {
    @EnvironmentObject var model: AppModel
    @State private var clearStatus: String?

    var body: some View {
        SettingsPage {
            // Two columns (owner): the tall cache card left, engine + neural right — same
            // vertical height as one long stack.
            HStack(alignment: .top, spacing: 16) {
                cacheSection
                VStack(spacing: 20) {
                    engineSection
                    neuralSection
                }
            }
            Text("Restart the server to apply these changes (Apply & Restart in the toolbar).")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Engine

    // The engine source options live in the ⌘, Settings scene (owner, 2026-12-08) — this tab
    // keeps the launch behavior and the installed-engine readout.
    private var engineSection: some View {
        SettingsSection("Engine") {
            Toggle("Start server on app launch", isOn: $model.config.startOnLaunch)
                .help("Launch SplashGUI and it serves the saved model on the saved port, no click needed. A server already on the port is adopted instead of double-launched; engine updates (per the source setting in Settings, ⌘,) install first. Closing the window leaves the server running; quitting stops it.")
            HStack {
                Text("Installed engine")
                Spacer()
                Text(installedEngineText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: SSD cache

    private var cacheSection: some View {
        SettingsSection("SSD cache") {
            LabeledField("Cache size", autoAwareText($model.config.run.maxCacheDisk, model.autoCacheText, auto: model.config.run.auto), width: 120)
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
                    .disabled(model.phase == .ready || model.phase == .starting)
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

    private var neuralSection: some View {
        SettingsSection("Neural engine") {
            Toggle("Prefill on GPU only (Neural Engine off)", isOn: $model.config.run.disableANE)
                .help("Skip the Neural Engine for long dense prompts and prefill on the GPU alone (serve --disable-ane). By default a dense model's long prompts also use the ANE when that is faster; a MoE model ignores this. Restart to apply.")
            Toggle("Recalibrate Neural Engine at start", isOn: $model.config.run.recalibrateANE)
                .disabled(model.config.run.disableANE)
                .help("Calibrate the Neural Engine's share of long prompts again at this start instead of taking the one this Mac kept (serve --recalibrate-ane). Costs start time; use it when the kept calibration looks wrong. The engine refuses it with the Neural Engine off, so it does nothing while the toggle above is on. Restart to apply.")
        }
    }

    // The app-update card moved to the ⌘, Settings scene (owner, 2026-12-08).

    private var installedEngineText: String {
        let version = model.engineVersion ?? "not installed"
        return EngineInstaller.currentIsExternal ? "\(version) · Homebrew" : version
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
}
