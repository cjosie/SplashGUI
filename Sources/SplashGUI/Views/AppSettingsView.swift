import SwiftUI
import AppKit

// The ⌘, Settings scene (resurrected 2026-12-08, owner): settings that were cluttering the main
// window's tabs. The Updates card pairs the app-update row with the engine source options;
// Monitoring holds the macmon/taskbar toggles; then stock-Splash import. Everything binds
// straight into model.config.* —
// AppModel's config didSet owns the side effects (install/stop for macmon, show/hide for the
// widget), so these toggles ride the same consent path the old cards used.
struct AppSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var importStatus: String?

    var body: some View {
        SettingsPage(spacing: 16) {
            updatesSection
            monitoringSection
            importSection
        }
        // A fixed, narrower column (owner): the long hardware line wraps instead of stretching
        // the window, and the engine-source blurbs are meant to wrap anyway.
        .frame(width: 560)
        .background(WindowLevelSetter())
        .onChange(of: model.appUpdateStep) { _, newValue in
            if case .installedRestart = newValue { promptRestart() }
        }
    }

    // MARK: Updates — app update row over the engine source (one card, owner)

    private var updatesSection: some View {
        SettingsSection("Updates") {
            HStack(spacing: 10) {
                Text("SplashGUI")
                Text("v\(AppUpdater.currentVersion ?? "?")")
                Button("Check for updates") {
                    Task {
                        await model.appUpdater.check()
                        presentUpdateCheckResult(model.appUpdater.step, model: model)
                    }
                }
                    .disabled(isUpdateBusy)
                    .help("Asks GitHub for the newest SplashGUI release. A quiet check also runs once at launch; this never installs anything by itself.")
                updateStatusView
                Spacer()
            }
            engineSourceControls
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
        // No inline text: a manual check pops its own result (presentUpdateCheckResult), and the
        // launch-time silent check's "nothing new" needs no persistent display. The states below
        // stay — an update found silently surfaces ONLY here (the silent check never pops).
        case .upToDate:
            EmptyView()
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
        // Terminate FIRST: willTerminate's config flush must land before the new instance
        // loads config.json — opening first let the new process read the pre-flush file.
        // terminate(nil) only starts termination; the queued launch still runs as this
        // process exits.
        NSApp.terminate(nil)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    @ViewBuilder
    private var engineSourceControls: some View {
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
        .help("Pinned: always run the engine version this SplashGUI was released and tested with; bumping it takes a new app build. The managed copy is always pulled and used — a Homebrew install never stands in for it, so patch-vs-patch testing gets the exact bytes. Homebrew: use the engine `brew install splash` put on this Mac, whatever version it is. `brew upgrade splash` updates it and no copy is downloaded. Latest: before every start, check GitHub's newest Splash release and install it (checksum verified against the release's own .sha256); if GitHub can't be reached the installed engine stays. Homebrew is not consulted here. Custom: install the exact build named by the three fields below.")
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
            VStack(alignment: .leading, spacing: 10) {
                // Placeholders name the exact release asset each field wants (owner UAT,
                // session 10: a releases-page link and the .dmg's sha were fed in). The URL
                // hint mirrors the asset list so the right row gets right-clicked → Copy
                // link address; the sha hint points at the .tar.gz sidecar, not the .dmg.
                LabeledField("Engine version", $model.config.engineVersionOverride, width: 150, prompt: "e.g. 1.8.0")
                // URL + SHA fill the row to the card's right edge (owner) — same padding as the
                // labels get on the left.
                LabeledField("Engine URL", $model.config.engineURLOverride, prompt: "splash-…-arm64-macos26.tar.gz download link")
                LabeledField("SHA-256", $model.config.engineSHA256Override, prompt: "from the .tar.gz asset's .sha256 file")
                Text("All three are required; they override the published pin entirely.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Monitoring

    private var monitoringSection: some View {
        SettingsSection("Monitoring") {
            // The label spells out what enabling does and links macmon's repo (owner) so folks
            // can see exactly what they're about to install before flipping it on.
            Toggle(isOn: $model.config.hardwareStatsEnabled) {
                Text("Hardware stats: downloads and installs [macmon](https://github.com/vladkens/macmon), or uses the homebrew install (`brew install macmon`) if present")
            }
            .help("Package power, core clocks, GPU, temperatures and fans, read sudoless through macmon, the open-source Apple Silicon monitor (MIT licensed). Enabling installs macmon if nothing is found and runs it as a child process of this app only while enabled; disabling stops it. The live readout stays on the Status tab.")
            Toggle("Taskbar widget", isOn: $model.config.taskbarEnabled)
                .help("A live menu-bar readout of the engine and hardware. Display-only — it never launches macmon or the engine. Keep a few stats in the bar title and the rest live in the drop-down; you choose which with the \"Show in the bar\" checkboxes in the widget's menu.")
        }
    }

    // MARK: Stock Splash import (moved from the Model tab — a one-time thing, owner)

    private var importSection: some View {
        SettingsSection("Stock Splash import") {
            if model.stockSplashAvailable {
                HStack(spacing: 8) {
                    Button("Import settings from Splash…") { confirmStockImport() }
                        .help("Brings the model, serve settings and local models you set in the stock Splash app into this app. Splash's own API key lives in the macOS Keychain and is never read here.")
                    Text("from the stock Splash app")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let importStatus {
                        Text(importStatus)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            } else {
                Text("No stock Splash settings found on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // Preview the stock-Splash import, confirm it in an alert that lists every change, then
    // apply. The preview runs the same pure merge the apply uses, so what is listed is exactly
    // what lands.
    private func confirmStockImport() {
        guard let result = model.previewStockImport() else { return }
        let alert = NSAlert()
        alert.messageText = "Import settings from Splash?"
        var body = result.changes.isEmpty ? "Nothing importable was found." : result.changes.joined(separator: "\n")
        if !result.skipped.isEmpty {
            body += "\n\nNot imported:\n" + result.skipped.joined(separator: "\n")
        }
        body += "\n\nSettings you never changed in Splash keep this app's own defaults. A running server keeps its current arguments until restarted."
        alert.informativeText = body
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let applied = model.importStockSplash() {
            importStatus = "imported \(applied.changes.count) setting\(applied.changes.count == 1 ? "" : "s")"
        }
    }
}

// Manual-check feedback (owner, 2026-12-08): pop the result like other apps do — "Up to Date!"
// with an OK, or "Update Available [version]" with Install / Skip. Takes the step VALUE, not the
// model's mirror: appUpdateStep is a Combine copy delivered async, so reading it right after
// check() returns still sees the old value (that silently ate the first version of this popup).
// appUpdater.step is canonical and fresh the moment check() returns. The launch-time silent
// check never pops (silent by design); only the two manual buttons route through here.
@MainActor
func presentUpdateCheckResult(_ step: AppUpdater.Step, model: AppModel) {
    switch step {
    case .upToDate:
        let alert = NSAlert()
        alert.messageText = "Up to Date!"
        alert.informativeText = "SplashGUI \(AppUpdater.currentVersion ?? "?") is the newest release."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    case .updateAvailable(let info):
        let alert = NSAlert()
        alert.messageText = "Update Available \(info.version)"
        alert.informativeText = "SplashGUI \(info.version) is available. Install it now? Nothing runs until you restart."
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Skip")
        if alert.runModal() == .alertFirstButtonReturn {
            Task {
                do { try await model.appUpdater.install(info) }
                catch {
                    model.appUpdateStep = .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
                }
            }
        }
    case .failed(let message):
        // A manual check that dies silently looks broken; the inline red text stays too.
        let alert = NSAlert()
        alert.messageText = "Update check failed"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    default:
        break
    }
}

// Keep the ⌘, pane above the main window while it is open (owner UAT, session 10): tabbing
// back and forth kept sliding it behind the window its values were being pasted into. The
// level dies with the window; reopening re-applies it.
private struct WindowLevelSetter: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { Self.float(view.window) }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { Self.float(nsView.window) }
    }
    private static func float(_ window: NSWindow?) { window?.level = .floating }
}