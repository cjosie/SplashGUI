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
            engineSection
            cacheSection
            neuralSection
            appUpdateSection
            Text("Restart the server to apply these changes (Apply & Restart in the toolbar).")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.appUpdateStep) { _, newValue in
            if case .installedRestart = newValue { promptRestart() }
        }
    }

    // MARK: Engine

    private var engineSection: some View {
        SettingsSection("Engine") {
            Toggle("Start server on app launch", isOn: $model.config.startOnLaunch)
                .help("Launch SplashGUI and it serves the saved model on the saved port, no click needed. A server already on the port is adopted instead of double-launched; engine updates (per the source setting below) install first. Closing the window leaves the server running; quitting stops it.")
            HStack(spacing: 6) {
                Text("Engine source")
                    .fixedSize(horizontal: true, vertical: false)
                Picker("Engine source", selection: $model.config.engineMode) {
                    Text("This build's pin (\(EngineInstaller.defaultPin.version))").tag(EngineMode.pinned)
                    Text(model.homebrewEngineVersion.map { "Homebrew install (\($0))" }
                         ?? "Homebrew install (not found)").tag(EngineMode.homebrew)
                    Text("Always latest release").tag(EngineMode.latest)
                    Text("Custom pin").tag(EngineMode.custom)
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            .help("Pinned: always run the engine version this SplashGUI was released and tested with; bumping it takes a new app build. A Homebrew-installed engine at or above that version is used instead of downloading a copy. Homebrew: use the engine `brew install splash` put on this Mac, whatever version it is. `brew upgrade splash` updates it and no copy is downloaded. Latest: before every start, check GitHub's newest Splash release and install it (checksum verified against the release's own .sha256); if GitHub can't be reached the installed engine stays. Homebrew is not consulted here. Custom: install the exact build named by the three fields below.")
            switch model.config.engineMode {
            case .pinned:
                Toggle("Check for engine update on start", isOn: $model.config.checkEngineUpdate)
                    .help("On: each start installs the engine this SplashGUI build pins if a different one is installed. Off: only download if no engine is installed yet.")
            case .homebrew:
                Text("Uses the engine Homebrew installed at /opt/homebrew/opt/splash, whatever version it is; `brew upgrade splash` updates it. No download. If Homebrew's copy is missing, the pinned engine is used.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .latest:
                Text("Checks GitHub on every start; a newer release downloads before the server launches. Unreachable GitHub keeps the installed engine. Homebrew installs are not consulted.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .custom:
                // No disclosure wrapper: the picker already hides these unless Custom is
                // picked, so a second fold on top is just one more click.
                VStack(alignment: .leading, spacing: 10) {
                    LabeledField("Engine version", $model.config.engineVersionOverride, width: 150)
                    LabeledField("Engine URL", $model.config.engineURLOverride, width: 360)
                    LabeledField("SHA-256", $model.config.engineSHA256Override, width: 360)
                    Text("All three are required; they override the published pin entirely.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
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

    // MARK: App update

    private var appUpdateSection: some View {
        SettingsSection("SplashGUI") {
            HStack {
                Text("This build")
                Spacer()
                Text(AppUpdater.currentVersion ?? "?")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("Check for updates") { Task { await model.appUpdater.check() } }
                    .disabled(isUpdateBusy)
                    .help("Asks GitHub for the newest SplashGUI release. A quiet check also runs once at launch; this never installs anything by itself.")
                updateStatusView
                Spacer()
            }
        }
    }

    private var isUpdateBusy: Bool {
        switch model.appUpdateStep {
        case .checking, .downloading, .verifying, .staging, .installing: return true
        default: return false
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch model.appUpdateStep {
        case .idle:
            EmptyView()
        case .checking:
            Text("Checking…").font(.caption).foregroundStyle(.secondary)
        case .downloading:
            ProgressView(value: model.appUpdateProgress)
                .frame(width: 90)
            Text("Downloading \(Int(model.appUpdateProgress * 100))%")
                .font(.caption).foregroundStyle(.secondary)
        case .verifying:
            Text("Verifying checksum…").font(.caption).foregroundStyle(.secondary)
        case .staging:
            Text("Preparing update…").font(.caption).foregroundStyle(.secondary)
        case .installing:
            Text("Installing…").font(.caption).foregroundStyle(.secondary)
        case .upToDate:
            Text("You're up to date.").font(.caption).foregroundStyle(.secondary)
        case .updateAvailable(let info):
            Text("SplashGUI \(info.version) is available.").font(.caption)
            Button("Install & prepare restart") { installUpdate(info) }
                .help("Downloads the release DMG, verifies its SHA-256 against GitHub's digest, and swaps this app in place. Nothing runs until you restart.")
        case .installedRestart:
            Text("Update installed — restart to run it.").font(.caption)
            Button("Restart now") { restartApp() }
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red)
        }
    }

    private func installUpdate(_ info: AppUpdateInfo) {
        Task {
            do { try await model.appUpdater.install(info) }
            catch {
                model.appUpdateStep = .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
            }
        }
    }

    private func promptRestart() {
        let alert = NSAlert()
        alert.messageText = "Restart SplashGUI to finish the update?"
        alert.informativeText = "The new version is installed. Restarting stops the server and reloads the model — in-flight requests are lost. Choose Later to restart the app yourself."
        alert.addButton(withTitle: "Restart now")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { restartApp() }
    }

    private func restartApp() {
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        NSApp.terminate(nil)
    }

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
