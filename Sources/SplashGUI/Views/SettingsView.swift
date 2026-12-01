import SwiftUI
import AppKit

// The engine-wide / session settings, off the Run tab and into a standard macOS Settings scene
// (⌘, or the title-bar gear). Groups mirror the engine's own serve-flag families: Network &
// access · SSD cache (side by side) · Engine (full width below). Everything binds straight into
// model.config.* (a @Published didSet saves on change), so there is no separate apply step — the
// same restart-to-apply note the Run tab uses applies to these serve flags. "Serve on LAN" stays
// on the Run tab (a frequent toggle, beside vision/chat/offline); its allowed-hosts/origins/
// API-key partners are engine-wide config you set once, so they live here.
struct AppSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var clearStatus: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 20) {
                    networkSection
                    cacheSection
                }
                engineSection
                Text("Restart the server to apply these changes (Apply & Restart in the toolbar).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) }
        .frame(minWidth: 860, idealWidth: 900, minHeight: 520, idealHeight: 560)
    }

    // MARK: Network & access

    private var networkSection: some View {
        SettingsSection("Network & access") {
            StringListEditor(
                title: "Allowed host names",
                prompt: "e.g. host.docker.internal",
                values: $model.config.run.allowedHosts)
                .help("Extra HTTP Host names the server accepts (serve --allowed-host, repeatable). The engine's allow-list is its bind address plus loopback, so a client reaching it by any other name must be named here — e.g. host.docker.internal lets a Docker container on this Mac connect. The LAN address is added automatically when Serve on LAN (Run tab) is on; you do not need to list it. Restart to apply.")
            StringListEditor(
                title: "Allowed origins",
                prompt: "e.g. tauri://localhost",
                values: $model.config.run.allowedOrigins)
                .help("Origins whose pages may call the API from a browser or webview (serve --allowed-origin, repeatable), e.g. tauri://localhost. * allows any origin. Leave empty unless a web client is refused by the engine's origin check. Restart to apply.")
            HStack(spacing: 6) {
                Text("API key")
                    .fixedSize(horizontal: true, vertical: false)
                SecureField("none (no key required)", text: $model.config.run.apiKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 260)
                Spacer()
            }
            .help("Require this key as a bearer token or x-api-key on every route but the chat page, /health and /ready (serve --api-key). It is passed to the engine through its environment, never on its command line, so it does not show in the process list. Leave empty to require no key. Restart to apply.")
        }
    }

    // MARK: SSD cache

    private var cacheSection: some View {
        SettingsSection("SSD cache") {
            LabeledField("Cache size", autoAwareText($model.config.run.maxCacheDisk, model.autoCacheText), width: 120)
                .disabled(model.config.run.auto)
                .help("SSD cache for KV pages and GDN states, e.g. 16G; 0 turns it off. With Auto on, the engine sizes it: a quarter of the volume's free space, up to 32G. A 64K context costs 2.0 GiB of pages here plus a 152 MiB state. The cache does not raise the context limit. Free disk on this volume: \(MachineInfo.gb(MachineInfo.freeDisk)).")
            LabeledField("Daily write limit", $model.config.run.maxCacheDiskWrites, width: 120, prompt: "e.g. 100G")
                .help("The most the SSD cache writes in a day, e.g. 200G (serve --max-cache-disk-writes); once it is spent the cache keeps to memory until it refills. Blank leaves the engine default of no limit. Needs the cache on (size above 0). Restart to apply.")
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
                    .help("Deletes the persistent SSD cache — cached KV pages and GDN states, rebuilt on the next run. Stop the server first: the engine holds the cache open.")
                if let clearStatus {
                    Text(clearStatus)
                        .font(.caption2)
                        .foregroundStyle(clearStatus.hasPrefix("Could not") ? .red : .secondary)
                }
                Spacer()
            }
        }
    }

    // MARK: Engine (full width — its override fields are long, so it spans both columns)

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
            .help("Pinned: always run the engine version this SplashGUI was released and tested with; bumping it takes a new app build. A Homebrew-installed engine at or above that version is used instead of downloading a copy. Homebrew: use the engine `brew install splash` put on this Mac, whatever version it is — `brew upgrade splash` updates it and no copy is downloaded. Latest: before every start, check GitHub's newest Splash release and install it (checksum verified against the release's own .sha256); if GitHub can't be reached the installed engine stays. Homebrew is not consulted here. Custom: install the exact build named by the three fields below.")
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

    private var installedEngineText: String {
        let version = model.engineVersion ?? "not installed"
        return EngineInstaller.currentIsExternal ? "\(version) · Homebrew" : version
    }

    // While Auto is on the size field shows Auto's value and swallows edits (it is disabled —
    // this binding just keeps the typed value untouched underneath).
    private func autoAwareText(_ typed: Binding<String>, _ autoValue: String) -> Binding<String> {
        Binding(
            get: { model.config.run.auto ? autoValue : typed.wrappedValue },
            set: { if !model.config.run.auto { typed.wrappedValue = $0 } }
        )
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

// An editable list of strings (host names, origins): one row per entry with a remove control,
// plus Add. Empty rows are harmless — the launch path trims and drops them — so the editor does
// not fight the user mid-keystroke. The placeholder is prefixed with "e.g." so an added-but-empty
// row reads as a hint, not a stored value.
struct StringListEditor: View {
    let title: String
    let prompt: String
    @Binding var values: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout)
            if values.isEmpty {
                Text("none")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(values.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    TextField(prompt, text: $values[i])
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: 260)
                    Button {
                        values.remove(at: i)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this entry")
                }
            }
            Button("Add") { values.append("") }
                .help("Add an entry")
        }
    }
}
