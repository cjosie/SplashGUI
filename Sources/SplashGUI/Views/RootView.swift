import SwiftUI

@main
struct SplashGUIApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        if CommandLine.arguments.contains("--install-engine") {
            let args = CommandLine.arguments
            var port = RunConfig.defaultPort
            if let i = args.firstIndex(of: "--port"), i + 1 < args.count, let p = Int(args[i + 1]) {
                port = p
            }
            exit(EngineInstaller.runCLI(port: port))
        }
        if CommandLine.arguments.contains("--auto-profile") {
            exit(runAutoProfileProbe())
        }
        if CommandLine.arguments.contains("--macmon-probe") {
            let args = CommandLine.arguments
            var samples = 3
            if let i = args.firstIndex(of: "--samples"), i + 1 < args.count, let n = Int(args[i + 1]) {
                samples = n
            }
            exit(runMacmonProbe(samples: samples))
        }
        if CommandLine.arguments.contains("--check-model") {
            setbuf(stdout, nil)
            let cfg = ConfigStore.shared.load()
            if let mismatch = MachineInfo.modelHashMismatch(cfg.run.modelID) {
                print(mismatch)
                exit(1)
            }
            print("\(cfg.run.modelID): hash check passed")
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup("SplashGUI") {
            RootView()
                .environmentObject(model)
        }
        .defaultSize(width: 1240, height: 720)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            // The standard spot for an update check (owner): right under About in the app
            // menu. The same check also lives in the ⌘, Settings scene.
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task {
                        await model.appUpdater.check()
                        presentUpdateCheckResult(model.appUpdater.step, model: model)
                    }
                }
                    .disabled(model.isUpdateBusy)
            }
        }

        // The ⌘, Settings scene (resurrected 2026-12-08): engine source + Status settings moved
        // off the tabs to keep the main window clean. macOS wires the menu item and ⌘, itself.
        Settings {
            AppSettingsView()
                .environmentObject(model)
        }
    }
}

struct RootView: View {
    // The setup flow reads top-down: choose and update the engine, pick and tune the model,
    // shape how it serves -- then Start, which is always in the title bar.
    enum Section: String, CaseIterable, Identifiable {
        case engine = "Engine"
        case model = "Model"
        case serve = "Serve"
        case logging = "Logging"
        case status = "Status"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .engine: return "cpu"
            case .model: return "cube"
            case .serve: return "server.rack"
            case .status: return "gauge"
            case .logging: return "doc.text.magnifyingglass"
            }
        }
    }

    @EnvironmentObject var model: AppModel
    @State private var section: Section = .model
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    // Full-screen misbehaves with the top safe area ignored (the title-bar strip vanishes --
    // owner's long-standing bug): respect the inset there, ignore it in windowed mode where
    // the strip sits flush under the traffic lights.
    @State private var isFullScreen = false

    var body: some View {
        // The full-screen top band (a slim system toolbar row above the strip) is macOS
        // reserving toolbar space that hiddenTitleBar doesn't suppress there -- removing the
        // sidebar toggle didn't collapse it; owner accepted the quirk (known-issues.md).
        rootStack
            .ignoresSafeArea(.container, edges: isFullScreen ? [] : [.top])
        .background(FullScreenTracker(isFullScreen: $isFullScreen))
        .frame(minWidth: 1040, minHeight: 620)
    }

    private var rootStack: some View {
        VStack(spacing: 0) {
            titleBar
            NavigationSplitView(columnVisibility: $columnVisibility) {
                List(selection: $section) {
                    ForEach(Section.allCases) { s in
                        Label(s.rawValue, systemImage: s.icon).tag(s)
                    }
                }
                .listStyle(.sidebar)
                // Pinned tight to the longest label ("Logging"): a single ideal width still
                // let the column drift a few points when switching tabs. min/ideal/max hold it
                // exactly.
                .navigationSplitViewColumnWidth(min: 140, ideal: 140, max: 140)
            } detail: {
                VStack(spacing: 0) {
                    configErrorBanner
                    Group {
                        switch section {
                        case .engine: EngineTab()
                        case .model: ModelTab()
                        case .serve: ServeTab()
                        case .status: StatusTab()
                        case .logging: LoggingTab()
                        }
                    }
                    .safeAreaInset(edge: .bottom) { phaseFooter }
                }
            }
        }
    }

    // A `.toolbar` sizes its items to content, so the context slot's `maxWidth: .infinity`
    // never stretched: the row collapsed, the chips clipped and the endpoint wrapped over the
    // field. This bar owns the title-bar strip instead, with the traffic-light gutter reserved
    // on the left and the rest of the width given to the controls. `WindowDragArea` keeps the
    // strip draggable like a real title bar.
    private var titleBar: some View {
        HStack(spacing: 0) {
            // Traffic lights + the sidebar toggle live in the strip over the 140pt sidebar;
            // the server controls belong to the detail column, as they did under .toolbar.
            Color.clear
                .frame(width: 152)
            ServerToolbarControls()
                .frame(maxWidth: .infinity)
        }
        .padding(.trailing, 16)
        .frame(height: 54)
        .background(.bar)
        // The one-pixel seam between the title-bar strip and the page (owner: match the look),
        // starting at the sidebar's edge -- it frames the main window, not the sidebar column.
        // A fixed-height rectangle with leading padding: an HStack wrapper would take the
        // strip's full height and center the line INTO the controls (owner caught it crossing
        // the context bar).
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
                .padding(.leading, 140)
        }
        .background(WindowDragArea())
    }

    private var phaseFooter: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(phaseColor)
                .frame(width: 9, height: 9)
            Text(enginePrefix + phaseLabel)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .help("Splash engine " + (model.engineVersion ?? "not installed") + ", "
              + (EngineInstaller.currentIsExternal
                 ? "adopted from the Homebrew install"
                 : "downloaded and managed by the app")
              + ", at " + EngineInstaller.currentLink.path + ".")
    }

    // A corrupt config (quarantined at load) or a save that keeps failing is surfaced here:
    // both are published on AppModel but nothing read them, so the quarantine message -- and
    // any save failure -- was invisible. The load error wins when both are set: a hand-edit
    // just moved aside is the session's most important config news.
    @ViewBuilder
    private var configErrorBanner: some View {
        if let err = model.configLoadError ?? model.configSaveError {
            Label(err, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.red.opacity(0.9))
        }
    }

    // The engine's identity lives on this bar, not in a status card: the version reads at a
    // glance, which install is in use answers on hover.
    private var enginePrefix: String {
        model.engineVersion.map { "Engine \($0) " } ?? ""
    }

    private var phaseColor: Color {
        switch model.phase {
        case .ready: return .green
        case .starting: return .orange
        case .stopping: return .orange
        case .exited, .failed: return .red
        case .stopped: return .secondary
        }
    }

    private var phaseLabel: String {
        switch model.phase {
        case .stopped:
            // A start failure stays on the footer until the next Start.
            if let err = model.lastError { return "Stopped: \(err)" }
            return "Stopped"
        case .starting: return "Starting…"
        case .ready:
            // Prefer the configured served name (short, stable); fall back to what the engine
            // reports, then the config's model ID.
            let m = model.config.run.servedModelName.isEmpty
                ? (model.effectiveModel ?? model.effectiveModelID)
                : model.config.run.servedModelName
            // The port the server is actually on, not the (possibly edited) toolbar field.
            if let launched = model.launchedRunConfig {
                // A LAN bind still answers loopback; show the LAN address because that's the
                // one worth reading here, falling back to loopback while none is leased.
                let host = MachineInfo.effectiveHost(lanEnabled: launched.lanAccess)
                return "Ready · \(m) on " + host + ":" + String(launched.port)
                    + (model.frontedEnginePort != nil ? " · logging" : "")
            }
            return "Ready · \(m)"
        case .stopping: return "Stopping…"
        case .exited(let why): return "Exited: \(why)"
        // A failed start stays on the footer until the next Start (owner, session 9):
        // "Failed" + the reason, in red -- not the plain "Stopped" a user stop reads as.
        case .failed(let why): return "Failed: \(why)"
        }
    }
}

// Watches the window's full-screen state so the root can conditionally ignore the top safe
// area (see RootView.isFullScreen).
private struct FullScreenTracker: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> NSView {
        let v = TrackingView()
        v.onFullScreenChange = { isFullScreen = $0 }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class TrackingView: NSView {
        var onFullScreenChange: ((Bool) -> Void)?
        // Observer tokens for the current window: removed whenever the view leaves its
        // window (or moves to a new one), so repeated window churn doesn't leak blocks --
        // each viewDidMoveToWindow used to add two more observers that were never removed.
        private var tokens: [NSObjectProtocol] = []
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let nc = NotificationCenter.default
            tokens.forEach(nc.removeObserver)
            tokens.removeAll()
            guard let window else { return }
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                let token = nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.onFullScreenChange?(window.styleMask.contains(.fullScreen))
                }
                tokens.append(token)
            }
            onFullScreenChange?(window.styleMask.contains(.fullScreen))
        }
    }
}

// Draggable backing for the custom title bar. Buttons and fields sit above it and keep their
// own clicks; empty parts of the strip move the window, like the system title bar did.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

// Headless readout of what Start would do for the configured model: the catalog pin, the
// auto-config, and the exact launch arguments. Mirrors AppModel.currentAutoProfile +
// RunConfig.effective + SplashServer.buildArguments so all of it is verifiable without the GUI.
func runAutoProfileProbe() -> Int32 {
    setbuf(stdout, nil)
    let cfg = ConfigStore.shared.load()
    let id = cfg.run.modelID
    let entry = CatalogModel.catalog.first { $0.id == id }
    let weights = entry?.weightsBytes ?? MachineInfo.cachedModelSize(id)
    let profile = MachineInfo.autoProfile(modelID: id, languageOnly: cfg.run.languageOnly, weightsBytes: weights)
    let eff = cfg.run.effective(using: profile)
    print("model: \(id)  languageOnly: \(cfg.run.languageOnly)")
    if let e = entry {
        print("catalog: revision \(e.revision ?? "unpinned")  sha256 \(e.sha256.map { String($0.prefix(16)) + "…" } ?? "none")")
        if let url = e.downloadURL { print("pull URL: \(url)") }
        if let target = e.targetFile,
           let installed = MachineInfo.installedDigest(for: id, key: "target/\(target)") {
            print("installed target digest: \(installed.prefix(16))…  matches catalog: \(installed == e.sha256)")
        } else if e.sha256 != nil {
            print("installed target digest: none (not installed; the pull will be checked after)")
        }
    } else {
        print("catalog: no entry (custom ID: unpinned, no hash check)")
    }
    print("physicalRAM: \(MachineInfo.gb(MachineInfo.physicalRAM))  availableRAM: \(MachineInfo.gb(MachineInfo.availableRAM))  metalCap: \(MachineInfo.gb(MachineInfo.metalMaxWorkingSet))")
    print("weightsBytes: \(MachineInfo.gb(weights)) (\(weights ?? -1))")
    if let p = profile {
        print("autoProfile: \(p.contextTokens) tokens (\(p.contextTokens / 1024)K)  maxMemory: \(MachineInfo.gb(p.maxMemoryBytes))  kv: \(p.kvFormat)")
    } else {
        print("autoProfile: nil (insufficient headroom; Splash auto-sizes)")
    }
    print("args: splash " + SplashServer.buildArguments(for: eff, revision: entry?.revision).joined(separator: " "))
    return 0
}