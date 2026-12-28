import SwiftUI
import Combine

enum ServerPhase: Equatable {
    case stopped
    case starting
    case ready
    case stopping
    case exited(String)
    // A start was attempted and could not complete -- the engine died before becoming
    // ready, or launch was refused (port taken, install failed, validation). The string
    // is the reason: the footer reads "Failed: <why>" and the toolbar slot goes red
    // (owner, session 9). Distinct from .stopped, which reads as a clean user stop.
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var config: AppConfig {
        didSet {
            // The save is debounced (a full encode + atomic write per keystroke would hammer
            // disk); the live behaviors below run immediately, only the write is coalesced.
            scheduleConfigSave()
            // The Logging tab's LAN toggle is live: the proxy reads its policy per request.
            proxy?.updatePolicy(.init(logLocal: true, logLAN: config.loggingLanClients))
            // The hardware toggle is live too. A flip to true can only originate from the
            // Status tab's Enable/Install button (nothing else writes that field), so honoring
            // it with installAndStart stays inside the opt-in rule; false stops the child.
            if config.hardwareStatsEnabled != oldValue.hardwareStatsEnabled {
                if config.hardwareStatsEnabled {
                    Task { @MainActor in await hardware.installAndStart() }
                } else {
                    hardware.stop()
                }
            }
            if config.taskbarEnabled != oldValue.taskbarEnabled {
                taskbar.applyEnabled()
            } else if config.taskbarStats != oldValue.taskbarStats {
                taskbar.tick()
            }
        }
    }
    // The last config-write failure, surfaced so a persistent disk-full/permissions error is
    // visible instead of silently losing edits (ConfigStore.save swallows the throw into
    // lastSaveError, which we mirror here after each actual save).
    @Published private(set) var configSaveError: String?
    // The last config-load failure, surfaced the same way: a corrupt hand-edit is moved aside and
    // reported here instead of being silently replaced by factory defaults on the next save.
    @Published private(set) var configLoadError: String?
    // The pending debounced save; each config write cancels and restarts it so a keystroke
    // burst coalesces into one write ~0.5 s after the last edit.
    private var configSaveTask: Task<Void, Never>?

    // Coalesce config writes into one save ~0.5 s after the last edit (see config.didSet).
    private func scheduleConfigSave() {
        configSaveTask?.cancel()
        configSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            saveConfigNow()
        }
    }

    // The actual write, run on the main actor. Mirrors ConfigStore's last failure into
    // configSaveError so the UI can surface it. Called from the debounce and, synchronously,
    // from the willTerminate handler (a posted Task may never run before exit).
    private func saveConfigNow() {
        ConfigStore.shared.save(config)
        configSaveError = ConfigStore.shared.lastSaveError
    }

    @Published var phase: ServerPhase = .stopped
    // Serve tab's picker state lives here, not in @State: the sidebar's un-keyed switch
    // destroys and recreates tab views on every hop, which reset per-tab @State.
    @Published var serveClient: ProviderClient = .pi
    @Published var serveUseLAN: Bool = false
    @Published var logTail: [String] = []
    @Published var status: StatusSnapshot?
    @Published var draftAcceptance: Double?
    @Published var lastError: String?
    @Published var effectiveModel: String?
    @Published var history: [StatusSample] = []
    @Published var adoptedPID: Int?
    @Published var loadProgress: Double?
    @Published var loadStage: String = ""
    @Published var currentStage: SampleStage?
    // Last non-zero context gauge reading, kept so the toolbar bar doesn't reset to 0 when
    // the model is idle -- the gauge only updates while requests run, so it holds the last
    // real value until the next one arrives.
    @Published var lastContextUsedTokens: Int?
    @Published var lastContextUsedFraction: Double?
    @Published var hfCacheBytes: Int?
    // Disk-cache usage cached on the same ~15 s cadence as hfCacheBytes: StatusTab's disk bar
    // used to re-walk the prefix-cache directory on the main actor at 1 Hz from its body.
    // W3 reads model.ssdCacheUsage.
    @Published var ssdCacheUsage: SSDCache.Usage?
    @Published var engineStep: EngineInstaller.Step = .idle
    @Published var engineProgress: Double = 0
    @Published var appUpdateStep: AppUpdater.Step = .idle
    @Published var appUpdateProgress: Double = 0
    // Gates both Check-for-Updates entry points (the ⚙, pane and the app menu): a check
    // started mid-install clobbers the canonical step and hides the HUD.
    var isUpdateBusy: Bool {
        switch appUpdateStep {
        case .checking, .downloading, .verifying, .staging, .installing: return true
        default: return false
        }
    }
    @Published var engineVersion: String?
    @Published var engineResolvedVersion: String?
    // The Homebrew-casked engine's version, if one is installed. Read on demand: `brew
    // upgrade`/`uninstall` can change it while the app runs, and the picker should follow.
    var homebrewEngineVersion: String? { EngineInstaller.externalEngineVersion() }
    private var engineCancels: Set<AnyCancellable> = []
    // Update-flow watcher state (session 20): the previous step lets the watcher tell an
    // install failure from a check failure; the HUD is created lazily and gated off under
    // SPLASHGUI_TEST like every other destructive-at-init path.
    private var prevUpdateStep: AppUpdater.Step = .idle
    private var updateHUD: UpdateHUDController?
    // Depth of the 27B arch every catalog model shares; used only to scale the load-progress bar.
    private static let modelLayerCount = 66.0
    private var weightsSizeModelID: String?
    private var weightsRefreshedThisRun = false
    private var loadStartedAt: Date?

    private func updateLoadProgress() async {
        guard phase == .starting else {
            if loadProgress != nil { loadProgress = nil }
            // Reset the stage alongside the progress: a stale stage string could otherwise
            // linger past stop() (the renderer gates on .starting, so visibility is a nit --
            // but the pair should reset together).
            loadStage = ""
            loadStartedAt = nil
            return
        }
        if loadStartedAt == nil { loadStartedAt = Date() }
        let lines = server.logLines
        var base = 0.06
        var stage = "starting server…"

        if let layer = preparingLayer(from: lines) {
            // Every catalog model is Qwen3.8-27B-shaped (66 layers). The engine prints the layer
            // index but not its total, so the fraction is scaled to that depth -- a different arch
            // would only misshape the progress bar, never the load.
            let frac = min(1.0, Double(layer) / Self.modelLayerCount)
            base = 0.78 + 0.17 * frac
            stage = "preparing weights (one-time): \(Int(frac * 100))%"
            loadProgress = base
            loadStage = stage
            return
        }

        if let fetch = await downloadFraction(from: lines, since: loadStartedAt) {
            stage = "downloading model: \(Int(fetch * 100))%"
            base = 0.03 + 0.55 * fetch
            loadProgress = min(0.95, base)
            loadStage = stage
            return
        }

        if lines.contains(where: { $0.contains("Loading ·") }) {
            base = 0.22
            stage = "loading weights…"
        }
        if lines.contains(where: { $0.contains("Chat template") }) {
            base = 0.45
            stage = "configuring chat template…"
        }
        if lines.contains(where: { $0.contains("Kernel policy") }) {
            base = 0.68
            stage = "preparing Metal kernels…"
        }
        if let started = loadStartedAt {
            let elapsed = Date().timeIntervalSince(started)
            let creep = min(0.26, elapsed * 0.012)
            loadProgress = min(0.95, base + creep)
        }
        loadStage = stage
    }

    private func preparingLayer(from lines: [String]) -> Int? {
        for line in lines.reversed() {
            guard line.contains("Preparing weights") else { continue }
            guard let range = line.range(of: "layer-") else { continue }
            let digits = line[range.upperBound...].prefix(while: { $0.isNumber })
            if let n = Int(digits) { return n }
        }
        return nil
    }

    // Done = in-flight .incomplete files plus blobs completed since this load started. HF renames
    // a blob off its .incomplete name when it finishes, so counting only incomplete files drops
    // each finished shard and the bar jumps backward on multi-blob models.
    private func downloadFraction(from lines: [String], since: Date?) async -> Double? {
        // The engine's own progress line -- "Downloading <id>: 22.54 of 32.18 GB (70%)" -- is
        // authoritative and matches the log tail. Check it first: the "Fetching N file(s), X GB"
        // total can disagree with the real download size (cached files are reused), and the only
        // "%|" tqdm bars in the log can be stale file-count bars from startup ("Fetching 2 files:
        // 100%") that the fallback below would misread as 100% download progress.
        if let pct = engineDownloadPercent(from: lines) { return Double(pct) / 100.0 }

        var totalBytes: Double?
        for line in lines {
            if let gb = AppModel.fetchTotalBytes(from: line) { totalBytes = gb }
        }
        guard let totalBytes, totalBytes > 0 else { return nil }

        guard let cache = MachineInfo.hfCacheDir(for: config.run.modelID) else { return nil }
        let blobsDir = cache.appendingPathComponent("blobs")
        // The blob walk is the expensive part (~18 ms over a few hundred blobs); run it off the
        // main actor on a utility task, like the hfCacheBytes refresh, so the 0.3 s load-progress
        // timer doesn't jank. The byte count hops back for the fraction math.
        let doneBytes = await Task.detached(priority: .utility) {
            AppModel.hfBlobDoneBytes(blobsDir: blobsDir, since: since)
        }.value
        guard doneBytes > 0 else { return nil }
        let frac = Double(doneBytes) / totalBytes
        let tqdm = tqdmPercent(from: lines).map { Double($0) / 100.0 }
        return min(1.0, max(frac, tqdm ?? 0))
    }

    // The HF blob walk, off-main: sums the in-flight .incomplete files plus blobs completed
    // since `since` (HF renames a blob off its .incomplete name when it finishes). Static and
    // self-free so it runs on a detached utility task without touching main-actor state.
    nonisolated private static func hfBlobDoneBytes(blobsDir: URL, since: Date?) -> Int64 {
        var doneBytes: Int64 = 0
        if let en = FileManager.default.enumerator(at: blobsDir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]) {
            for case let f as URL in en {
                guard let vals = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]),
                      vals.isRegularFile == true else { continue }
                if f.lastPathComponent.contains(".incomplete") {
                    doneBytes += Int64(vals.fileSize ?? 0)
                } else if let mtime = vals.contentModificationDate, let since, mtime >= since {
                    doneBytes += Int64(vals.fileSize ?? 0)
                }
            }
        }
        return doneBytes
    }

    // The "Fetching N file(s), X GB, from ..." total (hub.py:665), in bytes, or nil when the
    // line carries no GB total. Non-GB units are skipped (nil) rather than guessed at. Internal
    // so the harness can pin the format: the unit token must be read after skipping the space
    // between the number and "GB" -- reading letters straight off the digits reads "" on the
    // real line and silently disables the fallback this feeds.
    nonisolated static func fetchTotalBytes(from line: String) -> Double? {
        guard let r = line.range(of: "file(s), ") else { return nil }
        let digits = line[r.upperBound...].prefix(while: { $0.isNumber || $0 == "." })
        var rest = line[r.upperBound...][digits.endIndex...]
        while let c = rest.first, !c.isLetter { rest = rest.dropFirst() }
        let unit = rest.prefix(while: { $0.isLetter })
        guard let gb = Double(digits), unit.lowercased() == "gb" else { return nil }
        return gb * 1e9
    }

    // Last "Downloading <id>: X of Y GB (Z%)" line's Z. The engine prints one per tick while a
    // model downloads; nothing else in the log matches this shape.
    private func engineDownloadPercent(from lines: [String]) -> Int? {
        for line in lines.reversed() {
            guard line.hasPrefix("Downloading "),
                  let open = line.lastIndex(of: "("), line.hasSuffix(")") else { continue }
            let digits = line[line.index(after: open)...].dropLast().prefix(while: { $0.isNumber })
            if let value = Int(String(digits)), (0...100).contains(value) {
                return value
            }
        }
        return nil
    }

    private func tqdmPercent(from lines: [String]) -> Int? {
        for line in lines.reversed() {
            guard let marker = line.range(of: "%|") else { continue }
            let before = line[..<marker.lowerBound]
            let digits = before.reversed().prefix(while: { $0.isNumber }).reversed()
            if let value = Int(String(digits)), (0...100).contains(value) {
                return value
            }
        }
        return nil
    }

    // The running server's memory footprint. Views read this per render (Status tab), so it
    // returns a cached value -- refreshed off-main on a dedicated ~5 s countdown in the poll --
    // rather than re-running the kern.proc sysctl walk on every frame. nil while no instance.
    var modelFootprint: Int? {
        guard status?.instancePID != nil else { return nil }
        return modelFootprintCache
    }

    // Per-phase activity from the LIVE scheduler counters, not the single-valued stage: with
    // continuous batching a prefill batch and decode steps coexist, and gating on one stage
    // flag made every consumer show one phase at a time (owner, session 13).
    var prefillActive: Bool { (status?.prefilling ?? 0) > 0 }
    var decodeActive: Bool { (status?.decoding ?? 0) > 0 }

    var prefillGaugeValue: Double? {
        guard let last = history.last else { return nil }
        // The engine's tps gauges are stale-held (they keep the last rate after the phase
        // ends), so each card reads only while its own phase is active.
        guard prefillActive else { return 0 }
        return last.prefillTps ?? 0
    }

    var decodeGaugeValue: Double? {
        guard let last = history.last else { return nil }
        guard decodeActive else { return 0 }
        return last.decodeTps ?? 0
    }

    var lastRequestTTFT: Double? {
        for sample in history.reversed() {
            if let v = sample.ttftP50 { return v }
        }
        return nil
    }

    private func maxTps(_ keyPath: KeyPath<StatusSample, Double?>, within seconds: Double) -> Double? {
        let cutoff = Date().addingTimeInterval(-seconds)
        return history.filter { $0.time >= cutoff }.compactMap { $0[keyPath: keyPath] }.max()
    }

    // Session peaks for the tok/s cards: stored scalars updated per poll, NOT maxima over
    // `history` -- history is an 8-minute ring (480 × 1 s ticks), so computing "session" maxima
    // from it made the displayed peak silently decay as samples evicted (known-issues.md).
    // Reset at each start(); they live until the next engine run or app quit.
    @Published var prefillTpsSessionMax: Double?
    @Published var decodeTpsSessionMax: Double?

    var prefillMax5m: Double? { maxTps(\.prefillTps, within: 300) }
    var decodeMax5m: Double? { maxTps(\.decodeTps, within: 300) }
    var prefillMaxSession: Double? { prefillTpsSessionMax }
    var decodeMaxSession: Double? { decodeTpsSessionMax }

    var reasoningEffortBinding: Binding<String?> {
        Binding(
            get: { self.config.sampling.reasoningEffort ?? self.config.run.defaultReasoningEffort },
            set: {
                self.config.sampling.reasoningEffort = $0
                self.config.run.defaultReasoningEffort = $0
            }
        )
    }

    // The sampling fields ARE the serve defaults (owner, session 10): every UI-driven rewrite
    // of config.sampling mirrors the five field names into run.samplingDefaults (serve
    // --sampling-default). Names the fields don't cover (frequency_penalty, repetition_penalty)
    // stay manual; seed is not an engine sampling-default name and stays client-only.

    func setSamplingDefault(_ name: String, _ value: String) {
        let entry = "\(name)=\(value)"
        if let i = config.run.samplingDefaults.firstIndex(where: { $0.hasPrefix(name + "=") }) {
            config.run.samplingDefaults[i] = entry
        } else {
            config.run.samplingDefaults.append(entry)
        }
    }

    // Re-mirror all five field names after a bulk rewrite (card reset, thinking-off set, model
    // switch). User-initiated paths only -- never at launch.
    func syncSamplingDefaults() {
        setSamplingDefault("temperature", String(config.sampling.temperature))
        setSamplingDefault("top_p", String(config.sampling.topP))
        setSamplingDefault("top_k", String(config.sampling.topK))
        setSamplingDefault("presence_penalty", String(config.sampling.presencePenalty))
        setSamplingDefault("min_p", String(config.sampling.minP))
    }

    // Dual-write binding for one sampling field: the per-model profile value AND its
    // serve-default entry (same pattern as reasoningEffortBinding).
    func samplingBinding(_ name: String, _ keyPath: WritableKeyPath<SamplingDefaults, Double>) -> Binding<Double> {
        Binding(
            get: { self.config.sampling[keyPath: keyPath] },
            set: {
                self.config.sampling[keyPath: keyPath] = $0
                self.setSamplingDefault(name, String($0))
            }
        )
    }

    let server = SplashServer()
    let engine = EngineInstaller()
    // App self-update (GitHub release → DMG → sha256 → bundle swap). Owned here so its state
    // spans tab switches; the Engine tab observes it through the mirrored @Published below.
    let appUpdater = AppUpdater()
    // Hardware stats child-process module (opt-in; see Macmon.swift). Owned here so its life
    // spans tab switches; the Status tab observes it.
    let hardware = HardwareSampler()
    // Menu bar readout (display-only; never launches macmon). Owned here so it survives
    // tab switches; inert in the headless harness (NSApp == nil). Lazy because the stored
    // reference needs self, which a stored-property initializer may not capture.
    private(set) lazy var taskbar = TaskbarController(model: self)
    @Published var launchedRunConfig: RunConfig?
    var hasPendingChanges: Bool {
        guard let launched = launchedRunConfig else { return false }
        return phase == .ready && launched != config.run
    }
    private var client: SplashClient { SplashClient(port: frontedEnginePort ?? config.run.port) }
    private var pollTask: Task<Void, Never>?
    // The in-flight start Task, tracked so stop() can cancel it (M5): an untracked Task
    // could resume after Stop and launch the engine + watchdog anyway.
    private var startTask: Task<Void, Never>?
    // Bumped by stop() and by every start(): a start Task that resumes after either sees a
    // stale generation and bails before it can launch.
    private var startGeneration = 0
    private var pollTick = 0
    private var hfCacheCountdown = 0
    // The server footprint, cached so per-render reads don't each re-run the kern.proc sysctl
    // walk; refreshed off-main on its own ~5 s countdown (a live gauge, not a 15-tick cache).
    // @Published (like hfCacheBytes) because modelFootprint is a computed accessor -- the
    // wrapper is what fires objectWillChange when the cache refreshes.
    @Published private var modelFootprintCache: Int?
    private var footprintCountdown = 0
    private var logTimer: Timer?
    // Session logging. When the serve is fronted, the proxy holds the PUBLIC port and the
    // engine runs on `frontedEnginePort`; status polling goes direct.
    let sessionLog = SessionLog()
    let performanceLog = PerformanceLog()
    @Published var frontedEnginePort: Int?
    private var proxy: SessionProxy?
    // The Logging tab's "applies on next Start" hint: what the running serve was started with.
    @Published var launchedLoggingEnabled = false

    // Pure fronting rule: front only when logging is on AND the app is launching the serve
    // itself onto a picked free internal port. An adopted external serve never gets fronted --
    // its port is already bound by someone else.
    nonisolated static func frontingPlan(enabled: Bool, adopted: Bool, pickedInternalPort: Int?)
        -> (front: Bool, enginePort: Int?) {
        guard enabled, !adopted, let p = pickedInternalPort else { return (false, nil) }
        return (true, p)
    }

    init() {
        config = ConfigStore.shared.load()
        configLoadError = ConfigStore.shared.lastLoadError
        // Warm the `splash families` cache off-main at launch. ModelTab's body reads it
        // (per-model memory knobs), and families() shells the engine synchronously with a 10 s
        // timeout + 2 s grace -- a hung engine binary would freeze the main thread ~12 s on first
        // ModelTab render. Doing it here means the render hits a warm cache.
        Task.detached { _ = EngineFacts.families() }
        logTimer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let new = self.server.logLines
                if new != self.logTail { self.logTail = new }
                await self.updateLoadProgress()
            }
        }
        RunLoop.main.add(logTimer!, forMode: .common)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            // Synchronous, like the engine kill below: a Task posted here may never run
            // before the process exits, which would orphan macmon (and its retry loop
            // could relaunch it after quit). The debounced config save is flushed here for
            // the same reason -- the 0.5 s saveTask may never fire before exit.
            MainActor.assumeIsolated {
                self?.hardware.stop()
                self?.taskbar.destroy()
                self?.configSaveTask?.cancel()
                self?.saveConfigNow()
            }
            if let pid = AppModel.serverKillPID {
                // The grace is derived from the launched --shutdown-timeout, like every other
                // kill path -- a fixed 1.2 s cut a 15 s-drain engine short on quit. The read
                // hops through assumeIsolated: 'server' is main-actor state and this closure
                // is Sendable -- the notification arrives on the main thread, as the
                // hardware/save block above already assumes.
                let graceTicks = MainActor.assumeIsolated {
                    Int((self?.server.killGraceInterval ?? 8.0) * 10)
                }
                kill(Int32(pid), SIGTERM)
                var waited = 0
                while waited < graceTicks {
                    if kill(Int32(pid), 0) != 0 { break }
                    usleep(100_000)
                    waited += 1
                }
                if kill(Int32(pid), 0) == 0 { kill(Int32(pid), SIGKILL) }
            }
        }
        Task { @MainActor in
            // Launch = start (when enabled): wait for the adopt probe first so a server already
            // on the port wins and auto-start never double-launches into a port conflict.
            if !(await self.adoptExistingServer()) { self.autoStartIfNeeded() }
        }
        refreshModelSizeCache()
        // Retention sweep on launch; day-file names older than the window are deleted. Never
        // under SPLASHGUI_TEST: the harness constructs AppModel against the live config, and a
        // test-run purge of the REAL log dirs is a data-loss footgun -- a mutated cutoff once
        // ate a user's session logs that way (2026-12-07).
        if ProcessInfo.processInfo.environment["SPLASHGUI_TEST"] == nil {
            SessionLog.purge(dir: sessionLog.dir, retentionDays: config.loggingRetentionDays)
            SessionLog.purge(dir: performanceLog.dir, retentionDays: config.loggingRetentionDays)
        }

        // A saved "enabled" means the user already consented; start() resolves only and can
        // never download -- if macmon vanished since, the card falls back to its prompt.
        if config.hardwareStatsEnabled { hardware.start() }
        // Seed the HF cache size at launch (owner): the status poll that keeps it fresh only
        // runs while serving, so without this the disk bar's models segment stayed empty until
        // the first Start. The walk is off-main; the write stays on the main actor.
        Task { @MainActor in
            let bytes = await Task.detached(priority: .utility) {
                MachineInfo.hfCacheBytes()
            }.value
            self.hfCacheBytes = bytes
        }
        // The widget is display-only, so a saved "enabled" just re-shows it -- no consent gate.
        if config.taskbarEnabled { taskbar.applyEnabled() }

        engineVersion = engine.installedVersion
        engine.step = EngineInstaller.isInstalled ? .ready : .idle
        // [weak self]: the cancellables are stored on self, so a strong capture here would be a
        // self ↔ cancellable retain cycle.
        engine.$step.receive(on: RunLoop.main).sink { [weak self] v in
            Task { @MainActor in self?.engineStep = v }
        }.store(in: &engineCancels)
        engine.$progress.receive(on: RunLoop.main).sink { [weak self] v in
            Task { @MainActor in self?.engineProgress = v }
        }.store(in: &engineCancels)
        engine.$installedVersion.receive(on: RunLoop.main).sink { [weak self] v in
            Task { @MainActor in self?.engineVersion = v }
        }.store(in: &engineCancels)
        engine.$resolvedVersion.receive(on: RunLoop.main).sink { [weak self] v in
            Task { @MainActor in self?.engineResolvedVersion = v }
        }.store(in: &engineCancels)
        appUpdater.$step.receive(on: RunLoop.main).sink { [weak self] v in
            Task { @MainActor in self?.appUpdateStep = v; self?.handleUpdateStep(v) }
        }.store(in: &engineCancels)
        appUpdater.$progress.receive(on: RunLoop.main).sink { [weak self] v in
            Task { @MainActor in self?.appUpdateProgress = v; self?.updateHUD?.setProgress(v) }
        }.store(in: &engineCancels)
        // Quiet launch-time update check, same posture as the engine's .latest mode: a failure
        // returns to idle silently. Gated off under SPLASHGUI_TEST (no network from the harness).
        if ProcessInfo.processInfo.environment["SPLASHGUI_TEST"] == nil {
            AppUpdater.purgeStaleStaging()
            Task { await appUpdater.check(silent: true) }
        }
    }

    // Drops the cached on-disk size when a model has just finished downloading, so the
    // auto-profile and the download-progress bar re-read it instead of a stale nil. The
    // non-force call on a model switch just re-arms the guard for the next download.
    func refreshModelSizeCache(force: Bool = false) {
        let id = config.run.modelID
        guard force || weightsSizeModelID != id else { return }
        if force { MachineInfo.invalidateModelSize(id) }
        weightsSizeModelID = id
    }

    // Global update-flow watcher (owner backlog, session 20): progress visibility, the restart
    // prompt, and the install-failure alert must not depend on the ⚙, pane being open -- the
    // menu-bar path used to download invisibly and never ask to restart. One observer drives
    // the HUD panel, the restart prompt, and the failure alert from every entry point.
    private func handleUpdateStep(_ step: AppUpdater.Step) {
        let prev = prevUpdateStep
        prevUpdateStep = step
        // Modals are headless-hostile: the harness constructs AppModel against the live tree,
        // so every runModal path here rides the same SPLASHGUI_TEST gate as the HUD.
        let testMode = ProcessInfo.processInfo.environment["SPLASHGUI_TEST"] != nil
        switch step {
        case .downloading, .verifying, .staging, .installing:
            if !testMode {
                let hud = updateHUD ?? UpdateHUDController()
                updateHUD = hud
                // Canonical progress, not the mirror: the step sink's Task can run before the
                // progress sink's, so the mirror may still hold the previous install's value.
                hud.show(step: step, progress: appUpdater.progress)
            }
        case .installedRestart:
            updateHUD?.hide()
            if !testMode { promptRestart() }
        case .failed(let message):
            updateHUD?.hide()
            // A check failure already pops its own alert (presentUpdateCheckResult); only an
            // INSTALL failure needs one here -- the menu-bar path has no other surface, and
            // the ⚙, pane's inline red text is easy to miss behind the modal flow.
            if !testMode && (prev == .downloading || prev == .verifying || prev == .staging || prev == .installing) {
                let alert = NSAlert()
                alert.messageText = "Update failed"
                alert.informativeText = message
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        default:
            updateHUD?.hide()
        }
    }

    private func failureHint() -> String {
        let lines = server.logLines
        for line in lines.reversed() {
            if line.contains("already serving") {
                return "Another Splash server already owns this port (possibly from an earlier session). Stop it or pick a different port in Advanced."
            }
            if line.contains("Address already in use") || line.contains("failed to bind") {
                return "Port \(config.run.port) is taken by another process. Pick a different port in Advanced."
            }
            if line.lowercased().contains("handshake") || line.contains("_ssl")
                || line.lowercased().contains("cannot resolve") || line.lowercased().contains("timed out")
                || line.lowercased().contains("connection refused") {
                return "Couldn't reach Hugging Face to download or resolve this model (network/SSL timeout). Check the connection and try again."
            }
            if line.contains("model download or verification failed") {
                return "The model download failed partway. Check the connection and try again. Partially downloaded files resume."
            }
            if line.contains("cannot prepare") || line.contains("local model preparation failed") {
                return "The engine refused the local model files. Check the entry's path and projector; the reason is in the engine log (Engine tab)."
            }
            if line.lowercased().contains("out of memory") || line.lowercased().contains("not enough memory") {
                return "Not enough free memory to load this model. Close other apps, or lower Max memory in Advanced."
            }
        }
        // No known pattern: surface the engine's own last error-ish line (a traceback's
        // final line, an "Error:" line) -- the reason is usually one line away instead of
        // a bare "exited before becoming ready".
        if let err = Self.lastErrorLine(from: lines) {
            return "splash exited before becoming ready: \(err)"
        }
        return "splash exited before becoming ready; see the log on the Engine tab."
    }

    // The engine's own last error-ish line, newest first: a traceback's final line, an
    // "Error:"/"FAILED" line -- what the failure reason rides on when no known pattern
    // matches. Progress noise (download percentages, tqdm bars) carries none of these
    // markers. Pure + internal so the harness can pin it.
    nonisolated static func lastErrorLine(from lines: [String]) -> String? {
        for line in lines.reversed() {
            let lower = line.lowercased()
            guard lower.contains("error") || lower.contains("failed") || lower.contains("exception")
                  || lower.contains("traceback") || lower.contains("fatal") else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            return trimmed.count > 180 ? String(trimmed.prefix(177)) + "…" : trimmed
        }
        return nil
    }

    nonisolated(unsafe) static var serverKillPID: Int?


    @discardableResult
    private func adoptExistingServer() async -> Bool {
        guard canStart else { return false }
        let probe = await client.probePort()
        guard probe.open, let pid = probe.pid else { return false }
        guard canStart else { return false }
        adoptedPID = pid
        launchedRunConfig = config.run
        server.note("- attached to existing splash on port \(config.run.port) (pid \(pid))")
        if config.loggingEnabled {
            server.note("- session logging inactive while attached to an externally started serve")
        }
        // Never arm a kill path or watchdog for a server we did not launch: the user owns
        // it, and killing it on app quit/stop/restart would reach past the app's own serve.
        phase = await client.ready() ? .ready : .starting
        startPolling()
        return true
    }

    private func autoStartIfNeeded() {
        guard config.startOnLaunch,
              ProcessInfo.processInfo.environment["SPLASHGUI_TEST"] == nil else { return }
        start()
    }

    var effectiveModelID: String { config.run.modelID }

    // The catalog row for the selected model, nil for a Custom ID.
    var catalogEntry: CatalogModel? {
        CatalogModel.catalog.first { $0.id == config.run.modelID }
    }

    // The user's saved entry for the selected model (Hub or local), nil for a catalog row or
    // unsaved custom text.
    var savedEntry: SavedModel? {
        config.savedModels.first { $0.id == config.run.modelID }
    }

    // The local entry being served, if the selection is one.
    var localEntry: SavedModel? {
        guard let e = savedEntry, e.isLocal else { return nil }
        return e
    }

    // Add or update the saved entry for an ID -- a duplicate ID updates in place and keeps its
    // position. False when the engine would refuse the ID as no model ID at all.
    @discardableResult
    func saveModel(id: String, label: String, path: String = "", mmproj: String = "") -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        guard SavedModel.validID(trimmed) else { return false }
        let name = label.trimmingCharacters(in: .whitespaces)
        let entry = SavedModel(id: trimmed, label: name.isEmpty ? trimmed : name,
                               path: path, mmproj: mmproj)
        if let i = config.savedModels.firstIndex(where: { $0.id == trimmed }) {
            config.savedModels[i] = entry
        } else {
            config.savedModels.append(entry)
        }
        return true
    }

    // Removing a saved entry leaves its ModelProfile (and grantedAuto) in place, exactly like
    // a catalog row you stop showing: re-adding by the same ID restores the tuned settings.
    func removeSavedModel(id: String) {
        config.savedModels.removeAll { $0.id == id }
    }

    // Renames a saved entry in place, as typed (the Model tab's field writes every keystroke).
    func renameSavedModel(id: String, to label: String) {
        guard let i = config.savedModels.firstIndex(where: { $0.id == id }) else { return }
        config.savedModels[i].label = label
    }

    // The stock Splash app's stored config, read once per launch: its preferences don't change
    // while we run, and the Model tab reads this to decide whether to offer the import.
    private static let stockSplash: StockSplashConfig? = StockSplashConfig.read()

    var stockSplashAvailable: Bool { Self.stockSplash != nil }

    // The merge importStockSplash would do, run without saving -- what the confirm sheet lists.
    func previewStockImport() -> StockImport? {
        guard let stock = Self.stockSplash else { return nil }
        return StockImport.apply(stock, to: config)
    }

    // Merges the stock Splash config over the live one (mapping and its policy:
    // ConfigImporter.swift) and saves. Returns the applied plan for reporting.
    @discardableResult
    func importStockSplash() -> StockImport? {
        guard let stock = Self.stockSplash else { return nil }
        let result = StockImport.apply(stock, to: config)
        config = result.config
        return result
    }

    // The engine's local-mode refusals, applied before the launch so the message lands in the
    // footer instead of a process that dies in the log: a missing file, and the projector +
    // language-only pair the engine's parser rejects.
    nonisolated static func localStartBlocker(path: String, mmproj: String,
                                              languageOnly: Bool) -> String? {
        if !FileManager.default.fileExists(atPath: path) {
            return "The local model path no longer exists: \(path). Re-point it with Add local model."
        }
        if !mmproj.isEmpty, !FileManager.default.fileExists(atPath: mmproj) {
            return "The vision projector no longer exists: \(mmproj). Re-attach it or clear it."
        }
        if !mmproj.isEmpty, languageOnly {
            return "Language only refuses a vision projector - the engine rejects the pair. Turn Language only off or detach the projector."
        }
        return nil
    }

    // Switching models swaps profiles: the model being left keeps its current settings, the model
    // being entered restores its saved ones, or starts on its card if it has none. Also re-reads
    // the on-disk weights size the auto-profile needs.
    func selectModelID(_ id: String) {
        guard config.run.modelID != id else { return }
        let outgoing = config.run.modelID
        if !outgoing.isEmpty { config.modelProfiles[outgoing] = ModelProfile.snapshot(of: config) }
        config.run.modelID = id
        if let saved = config.modelProfiles[id] {
            config.apply(profile: saved)
        } else {
            applyCardProfile()
        }
        syncSamplingDefaults()
        refreshModelSizeCache()
    }

    // A model with no saved profile starts on its own card -- card sampling, model-default reasoning
    // effort, auto serve fields -- rather than keeping the model you came from.
    private func applyCardProfile() {
        config.apply(profile: catalogEntry?.cardProfile() ?? ModelProfile())
    }

    // Forget this model's saved profile and go back to its card. Global fields (port, storage
    // cache, decode share, web chat) are untouched.
    func resetModelProfile() {
        config.modelProfiles[config.run.modelID] = nil
        applyCardProfile()
        syncSamplingDefaults()
    }

    // Reasoning levels this model accepts -- its card's list, or every level for a hand-typed ID.
    var supportedEfforts: [String] { catalogEntry?.supportedEfforts ?? CatalogModel.allEfforts }

    // The card's non-thinking sampling set, applied only when the user asks for it. Deliberately
    // not automatic: effort is a serve-wide flag while sampling is per-request, and an automatic
    // rewrite would clobber numbers the user tuned for this model.
    func applyCardOffSampling() {
        guard let e = catalogEntry else { return }
        config.sampling.applyCardOff(e)
        syncSamplingDefaults()
    }

    // The context limit to write into client configs: the window Splash actually granted while
    // the server runs; otherwise the configured/Auto value -- the tab flags that as an estimate.
    var providerContextTokens: (tokens: Int, estimate: Bool) {
        if phase == .ready, let granted = status?.maxContextTokens { return (granted, false) }
        if config.run.auto {
            if let p = currentAutoProfile { return (p.contextTokens, true) }
            if let g = config.grantedAuto[config.run.modelID] { return (g.contextTokens, true) }
            return (CatalogModel.windowTokens, true)
        }
        return (Self.parseContext(config.run.maxContext) ?? CatalogModel.windowTokens, true)
    }

    // "100K" → 102_400, "131072" → 131_072; nil for "auto"/garbage.
    static func parseContext(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty || t == "auto" { return nil }
        if t.hasSuffix("k"), let n = Int(t.dropLast()) { return n * 1024 }
        return Int(t)
    }

    func clientConfigText(for client: ProviderClient, useLAN: Bool = false) -> String {
        let (tokens, _) = providerContextTokens
        let modalities = phase == .ready
            ? status?.inputModalities ?? (config.run.languageOnly ? ["text"] : ["text", "image", "pdf"])
            : (config.run.languageOnly ? ["text"] : ["text", "image", "pdf"])
        // LAN configs are for another machine on this network; without a leased address (or
        // with LAN serving off) they fall back to loopback rather than write a broken URL.
        let host = useLAN && config.run.lanAccess
            ? (MachineInfo.lanIPv4Address ?? "127.0.0.1") : "127.0.0.1"
        // The served name, when set, is the name clients should use: the API answers to it and
        // responses report it. The full Hub ID stays the profile key and the /status name.
        let apiName = config.run.servedModelName.isEmpty ? config.run.modelID : config.run.servedModelName
        let off: SamplingDefaults? = catalogEntry.map { e in
            var s = SamplingDefaults()
            s.applyCardOff(e)
            return s
        }
        let ctx = ClientConfigContext(client: client, modelID: apiName,
                                      label: catalogEntry?.label ?? savedEntry?.label ?? config.run.modelID,
                                      host: host, port: config.run.port, contextTokens: tokens,
                                      inputModalities: modalities,
                                      sampling: config.sampling,
                                      offSampling: off,
                                      efforts: supportedEfforts,
                                      laterSystem: status?.rendersLaterSystem ?? false)
        return ClientConfigs.text(for: ctx)
    }

    // Any ID outside the catalog and the saved list reads as Custom… so the popup never goes
    // blank on a hand-typed ID.
    var modelPickerSelection: Binding<String> {
        Binding(
            get: { self.catalogEntry?.id ?? self.savedEntry?.id ?? "custom" },
            set: { newValue in
                if newValue != "custom" { self.selectModelID(newValue) }
                else if self.catalogEntry != nil || self.savedEntry != nil { self.selectModelID("") }
            }
        )
    }

    // Typing a Custom ID: no profile swap (that would clobber edits mid-keystroke), just a size
    // refresh so the auto-profile caption tracks what's being typed.
    var customIDBinding: Binding<String> {
        Binding(
            get: { self.config.run.modelID },
            set: {
                self.config.run.modelID = $0
                self.refreshModelSizeCache()
            }
        )
    }

    // Which arch memory knobs the Model tab shows for the selected model (state = recurrent_state,
    // which gates the two state-precision pickers; nvfp4 and q4 gate the KV picker's Q4-format
    // segments).
    var memoryKnobs: EngineFacts.Knobs {
        CatalogModel.memoryKnobs(forID: config.run.modelID)
    }

    // Which schema-11 capability facts gate the Model tab's two engine-1.7.8 fields.
    var capabilityFlags: (strictThinking: Bool, loops: Bool) {
        CatalogModel.capabilityFlags(forModelID: config.run.modelID)
    }

    // Resolved run profile for the current model, using the catalog weight estimate when the
    // model hasn't downloaded yet. Cheap: weights size is cached, Metal ceiling read once.
    // Local entries size from their files (and get no Auto profile -- the arch gate returns
    // nil for a non-catalog ID and the engine sizes itself).
    var currentAutoProfile: AutoProfile? {
        let id = config.run.modelID
        // autoProfile's arch gate returns nil for every non-catalog / non-qwen27B model, so the
        // local-weights walk (a directory stat) is only worth doing when the profile will
        // actually use the result -- a local entry's ID is non-catalog, so it would otherwise
        // stat the dir and throw the bytes away on every Model-tab repaint.
        guard catalogEntry?.qwen27BArch == true else { return nil }
        let weights = localEntry.map { MachineInfo.localWeightsSize(path: $0.path) }
            ?? catalogEntry?.weightsBytes ?? MachineInfo.cachedModelSize(id)
        return MachineInfo.autoProfile(modelID: id, languageOnly: config.run.languageOnly, weightsBytes: weights)
    }

    // What the four Auto-covered fields show while Auto is on: the profile's values, or for a
    // custom ID the last Splash-granted ones -- blank until the first serve fills them.
    var autoContextText: String {
        if let p = currentAutoProfile { return "\(p.contextTokens / 1024)K" }
        if let g = config.grantedAuto[config.run.modelID] { return "\(g.contextTokens / 1024)K" }
        return ""
    }

    var autoMemoryText: String {
        let bytes = currentAutoProfile?.maxMemoryBytes ?? config.grantedAuto[config.run.modelID]?.memoryBytes
        guard let bytes else { return "" }
        return "\(bytes / 1_073_741_824)G"
    }

    var autoKVFormat: String { currentAutoProfile?.kvFormat ?? "bf16" }

    // The engine's own SSD-cache default: a quarter of the volume's free space, up to 32G.
    var autoCacheText: String {
        guard let free = MachineInfo.freeDisk else { return "engine default" }
        return "\(min(free / 4, 34_359_738_368) / 1_073_741_824)G"
    }

    var canStart: Bool {
        if case .exited = phase { return true }
        if case .failed = phase { return true }
        return phase == .stopped
    }

    // The toolbar slot tints its caption red on a failed start (session 9): == cannot name
    // an associated-value case (.failed carries the reason), so views read this flag.
    var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var portValid: Bool {
        (1...65535).contains(config.run.port)
    }

    var isInstallingEngine: Bool {
        switch engineStep {
        case .checking, .downloading, .verifying, .extracting, .validating, .switching: return true
        default: return false
        }
    }

    // M5 guard, run after every suspension point in the start Task: false once stop() has
    // cancelled it (or a newer start bumped the generation) -- the Task bails before it can
    // launch. `Task.isCancelled` is read from inside the start Task, so it names that Task.
    private func startStillValid(_ gen: Int) -> Bool {
        guard !Task.isCancelled, gen == startGeneration else {
            server.note("- start cancelled before launch")
            return false
        }
        return true
    }

    // A start that could not complete: the phase carries the reason (footer reads "Failed:
    // <why>", toolbar slot red -- owner, session 9), lastError rides along for any .stopped
    // reader, and the log tail gets a line in SplashServer's note style so the failure
    // survives on disk next to the engine's own output.
    private func startBlocked(_ message: String) {
        lastError = message
        phase = .failed(message)
        server.note("- start blocked: \(message)")
    }

    // Which engine build start() installs, as a pure decision: the custom pin applies only
    // in .custom (complete fields install regardless of the update toggle; partial fields keep
    // the pre-picker pinned behavior), .pinned never sees the override fields, and .latest
    // keeps the installed engine on a failed check -- the compiled-in pin would silently
    // DOWNGRADE -- while nothing-installed falls back to the compiled pin.
    // Only .homebrew adopts `externalVersion` -- at ANY version (that is the point: brew can lag
    // the pin) -- and falls back to pinned behavior when brew is absent. .pinned NEVER adopts: it
    // pulls and uses the managed copy, "what's specified" (owner, session 10 -- patch-vs-patch
    // testing needs the exact bytes), so start() counts a brew-adapted `current` as not
    // installed for pinned. .latest never adopts either (its promise is the GitHub check): an
    // installed engine at or above the resolved newest simply stays, so an identical brew copy
    // is not re-downloaded; a newer one installs as the managed override.
    // .custom names an explicit payload and never accepts a stand-in. When external is true,
    // start() adopts it (points `current` at the brew libexec) instead of calling ensureInstalled.
    nonisolated static func enginePlan(mode: EngineMode, customOverride: EnginePin?, installed: Bool,
                                       installedVersion: String? = nil,
                                       checkUpdate: Bool, latest: EnginePin?,
                                       pinnedVersion: String, externalVersion: String?)
        -> (ensure: Bool, override: EnginePin?, external: Bool) {
        var ensure = !installed || checkUpdate
        var override: EnginePin?
        switch mode {
        case .pinned, .homebrew:
            break
        case .custom:
            override = customOverride
            if override != nil { ensure = true }
        case .latest:
            ensure = true
            if let newest = latest {
                // Nothing newer than what is installed (brew or managed) → keep it; the
                // resolver's answer becomes the override only when it would upgrade.
                if let have = installedVersion,
                   EngineInstaller.versionOrder(have, newest.version) != .orderedAscending {
                    ensure = false
                } else {
                    override = newest
                }
            } else if installed {
                ensure = false
            }
        }
        // Only .homebrew adopts -- pinned pulls the managed copy at every version relationship,
        // latest's promise is the GitHub check (see the comment above).
        var external = false
        if mode == .homebrew {
            external = externalVersion != nil
        }
        if external { ensure = false }
        return (ensure, override, external)
    }

    func start() {
        lastError = nil
        // Clear a stale failure reason immediately: an engine re-install can run for minutes,
        // and the footer would otherwise sit on a red "Failed: <old reason>" until the new
        // engine reaches .starting (or .ready).
        if case .failed = phase { phase = .stopped }
        guard canStart else { return }
        weightsRefreshedThisRun = false
        // A new engine run is a new session for the tok/s peaks (known-issues.md).
        prefillTpsSessionMax = nil
        decodeTpsSessionMax = nil
        if config.run.modelID.isEmpty {
            startBlocked("No model ID set. Pick one from the Model popup, or Custom… and type owner/repo[:variant].")
            return
        }
        if let mismatch = MachineInfo.modelHashMismatch(config.run.modelID) {
            startBlocked(mismatch)
            return
        }
        let local = localEntry
        if let entry = local,
           let blocked = Self.localStartBlocker(path: entry.path, mmproj: entry.mmproj,
                                                languageOnly: config.run.languageOnly) {
            startBlocked(blocked)
            return
        }
        startGeneration += 1
        let gen = startGeneration
        // Explicit self: the generation guard below wants a strong capture, and the weak one on
        // px.onNote further down reads as a mismatch against an implicit one without this.
        startTask = Task { [self] in
            let probe = await client.probePort()
            guard startStillValid(gen) else { return }
            if probe.open {
                let pidPart = probe.pid.map { " (pid \($0))" } ?? ""
                self.startBlocked("Port \(self.config.run.port) is taken\(pidPart) by \(probe.detail ?? "unknown process"). Stop it or change the port.")
                return
            }
            // Pinned mode wants the managed pin specifically (owner, session 10: "pull and use
            // what's specified" -- patch-vs-patch testing needs the exact bytes): a brew-adapted
            // `current` never counts as installed for it, so the plan downloads the managed copy.
            let installed = EngineInstaller.isInstalled
                && !(self.config.engineMode == .pinned && EngineInstaller.currentIsExternal)
            // The resolver is only consulted in latest mode; the mode table itself is pure
            // (enginePlan).
            var resolved: EnginePin?
            if case .latest = self.config.engineMode { resolved = await EngineResolver.latest() }
            guard startStillValid(gen) else { return }
            let externalVersion = EngineInstaller.externalEngineVersion()
            let (ensure, override, external) = Self.enginePlan(
                mode: self.config.engineMode, customOverride: self.config.enginePinOverride(),
                installed: installed, installedVersion: EngineInstaller.currentReleaseVersion(),
                checkUpdate: self.config.checkEngineUpdate, latest: resolved,
                pinnedVersion: EngineInstaller.defaultPin.version, externalVersion: externalVersion)
            if !ensure, !external, case .latest = self.config.engineMode {
                // Both keeps land here; the note says which one actually happened -- "unreachable"
                // would be a lie when the check found nothing newer.
                if let newest = resolved {
                    self.server.note("- engine update check: newest release \(newest.version) is not newer than the installed engine; keeping it")
                } else {
                    self.server.note("- engine update check: GitHub unreachable, keeping the installed engine")
                }
            }
            if !external, case .homebrew = self.config.engineMode {
                self.server.note("- engine: no Homebrew install found; using the pinned engine")
            }
            if external {
                // Skip the download: point `current` at the Homebrew payload.
                do {
                    try self.engine.adoptExternal()
                } catch {
                    self.startBlocked((error as? LocalizedError)?.errorDescription ?? "\(error)")
                    return
                }
                self.server.note("- engine: using the Homebrew install (\(externalVersion ?? "?")) - no download")
            } else if ensure {
                do {
                    try await self.engine.ensureInstalled(
                        port: self.config.run.port,
                        override: override)
                } catch {
                    self.startBlocked((error as? LocalizedError)?.errorDescription
                        ?? "Engine install failed: \(error)")
                    return
                }
            }
            guard startStillValid(gen) else { return }
            self.phase = .starting
            self.lastContextUsedTokens = nil
            self.lastContextUsedFraction = nil
            let profile = self.currentAutoProfile
            do {
                var run = self.config.run.effective(using: profile)
                run.clearingUnsupportedMemoryKnobs(forModelID: self.config.run.modelID)
                // Fronted mode: the proxy takes the public port; the engine gets an
                // auto-picked loopback port behind it. No free port → serve starts
                // unfronted with a note rather than failing the Start.
                let picked = self.config.loggingEnabled
                    ? SessionProxy.pickInternalPort(publicPort: self.config.run.port) : nil
                let plan = Self.frontingPlan(enabled: self.config.loggingEnabled,
                                             adopted: false, pickedInternalPort: picked)
                // The engine's Host allow-list is its bind address plus loopback; a LAN client
                // reaches this Mac by its LAN address, so name that address explicitly when LAN
                // serving is on. The user's own allowed-hosts list (Serve tab) always rides --
                // it is how a Docker container reaches the endpoint via host.docker.internal.
                // Deduped so a hand-added LAN address is not passed twice.
                var lanHosts: [String] = []
                if self.config.run.lanAccess, let ip = MachineInfo.lanIPv4Address { lanHosts.append(ip) }
                for host in self.config.run.allowedHosts.map({ $0.trimmingCharacters(in: .whitespaces) })
                where !host.isEmpty && !lanHosts.contains(host) { lanHosts.append(host) }
                if plan.front, let internalPort = plan.enginePort {
                    run.port = internalPort
                    // The proxy is the only LAN-facing listener; keep the engine on loopback.
                    run.lanAccess = false
                } else if self.config.loggingEnabled, picked == nil {
                    self.server.note("- session logging: no free internal port near \(self.config.run.port); serving directly")
                }
                guard startStillValid(gen) else { return }
                // LoRA from Hub (engine 1.8.1): --lora takes a local folder only; a repo
                // spelling is fetched into the Hub cache first and serve gets the resolved
                // path. The config keeps the spelling -- every start re-resolves, a cache hit
                // when nothing moved. The note rides AFTER launch: launch() resets the ring
                // and truncates server.log, and the engine itself never mentions adapters.
                var loraNote = ""
                if SplashServer.loraIsHubRepo(run.loraDir) {
                    let spelling = run.loraDir.trimmingCharacters(in: .whitespaces)
                    let offlineFlag = self.config.run.offline
                    do {
                        // The fetch is a blocking Process (a fresh download runs for minutes):
                        // off the main actor, the status poll's pattern -- the awaits keep the
                        // UI live and Stop pressable; a cancelled start still abandons the
                        // warmed cache (session-17 ruling).
                        run.loraDir = try await Task.detached(priority: .utility) {
                            try SplashServer.fetchLoraComponent(spelling, offline: offlineFlag)
                        }.value
                        loraNote = "- LoRA adapter \(spelling) fetched from the Hub and assembled into the served model"
                    } catch {
                        guard startStillValid(gen) else { return }
                        self.startBlocked((error as? LocalizedError)?.errorDescription
                            ?? "LoRA fetch failed: \(error)")
                        return
                    }
                    guard startStillValid(gen) else { return }
                } else if !run.loraDir.trimmingCharacters(in: .whitespaces).isEmpty {
                    loraNote = "- LoRA adapter \(run.loraDir.trimmingCharacters(in: .whitespaces)) assembled into the served model"
                }
                try self.server.launch(config: run,
                                       revision: self.catalogEntry?.revision,
                                       local: local.map {
                                           SplashServer.LocalLaunch(modelDir: $0.path, mmproj: $0.mmproj)
                                       },
                                       allowedHosts: lanHosts)
                if !loraNote.isEmpty { self.server.note(loraNote) }
                if plan.front, let internalPort = plan.enginePort {
                    let px = try SessionProxy(
                        publicPort: self.config.run.port, internalPort: internalPort,
                        lanBind: self.config.run.lanAccess,
                        policy: .init(logLocal: true, logLAN: self.config.loggingLanClients),
                        log: self.sessionLog)
                    px.onNote = { [weak self] msg in
                        // Resolve the server here so no inner closure captures self at all --
                        // a nested weak capture read as an implicit strong one to the compiler.
                        let server = self?.server
                        Task { @MainActor in server?.note(msg) }
                    }
                    px.start()
                    self.proxy = px
                    self.frontedEnginePort = internalPort
                    self.server.note("- session logging: proxy :\(self.config.run.port) → engine :\(internalPort)" +
                                     (self.config.loggingLanClients ? " (LAN clients recorded)" : " (loopback clients only)"))
                }
                self.launchedRunConfig = self.config.run
                self.launchedLoggingEnabled = self.config.loggingEnabled
                if let pid = self.server.childPID {
                    AppModel.serverKillPID = pid
                    self.server.spawnWatchdog(serverPID: pid,
                                              appPID: Int(ProcessInfo.processInfo.processIdentifier))
                }
                self.startPolling()
            } catch {
                // A SessionProxy failure lands here AFTER server.launch succeeded: without
                // this the engine keeps running with no kill PID / watchdog armed and is
                // orphaned on quit, holding the internal port and its GPU memory.
                if self.server.isRunning { self.server.stop() }
                self.startBlocked(error.localizedDescription)
            }
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        startGeneration += 1
        pollTask?.cancel()
        pollTask = nil
        hardware.pollDriven = false   // no poll → the macmon stream self-drives the history
        proxy?.stop()
        proxy = nil
        frontedEnginePort = nil
        launchedLoggingEnabled = false
        phase = .stopping
        launchedRunConfig = nil
        if adoptedPID != nil {
            // Adopted servers belong to the user -- detach and leave them running.
            adoptedPID = nil
            AppModel.serverKillPID = nil
            phase = .stopped
            status = nil
            lastContextUsedTokens = nil
            lastContextUsedFraction = nil
            draftAcceptance = nil
            effectiveModel = nil
            currentStage = nil
            return
        }
        server.stop()
        Task { @MainActor in
            for _ in 0..<40 {
                if !self.server.isRunning { break }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if self.server.isRunning { self.server.terminateHard() }
            AppModel.serverKillPID = nil
            self.phase = .stopped
            self.status = nil
            self.lastContextUsedTokens = nil
            self.lastContextUsedFraction = nil
            self.draftAcceptance = nil
            self.effectiveModel = nil
            self.currentStage = nil
        }
    }

    func restart() {
        guard phase == .ready || phase == .starting else { return }
        stop()
        Task { @MainActor in
            // Wait for stop() to settle rather than a fixed delay: it flips to .stopped
            // asynchronously once the engine process has actually exited (up to ~10s).
            for _ in 0..<120 {
                if self.phase == .stopped { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if self.phase == .stopped {
                self.start()
            } else {
                // The engine did not exit within the 12 s budget (a stuck drain). Surface it
                // instead of falling through: the UI would otherwise sit in .stopping forever.
                self.server.note("- restart aborted: server did not stop within 12s")
            }
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTick = 0
        hfCacheCountdown = 0
        footprintCountdown = 0
        modelFootprintCache = nil
        // The hardware chart joins this clock while the server runs (see HardwareSampler).
        hardware.pollDriven = true
        let gen = startGeneration
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // A resumed iteration after stop() must not rewrite status, gauges,
                // effectiveModel, or phase over stop()'s resets: stop() cancels this Task
                // and bumps startGeneration, so recheck both after every await -- the same
                // guard pattern start() uses (startStillValid).
                let stillValid = { !Task.isCancelled && gen == self.startGeneration }
                let isReady = await self.client.ready()
                guard stillValid() else { return }
                if isReady {
                    self.phase = .ready
                    // A model that just finished downloading now has a real on-disk size; re-read
                    // it once per run so the weights line and card stop showing the estimate.
                    if !self.weightsRefreshedThisRun {
                        self.weightsRefreshedThisRun = true
                        self.refreshModelSizeCache(force: true)
                        // A finished download changes what the install-state caches assumed:
                        // the new model's family now resolves (memory knobs) and local entries'
                        // files just landed (status line). Both caches would otherwise keep the
                        // pre-install answer until the engine version changes or the app restarts.
                        CatalogModel.invalidateKnobsCache()
                        LocalStatusCache.invalidate()
                    }
                    // The HF cache walk costs ~18 ms over a few hundred blobs -- too much for the
                    // main actor once a second. Off-main, on a slow cadence: that cache only
                    // changes when a model is pulled.
                    if self.hfCacheCountdown <= 0 {
                        self.hfCacheCountdown = 15
                        // Awaiting a detached value keeps the walks off the main actor without
                        // handing `self` to a @Sendable closure; the writes stay on the main actor.
                        // The SSD-cache walk rides the same cadence: StatusTab's disk bar reads
                        // model.ssdCacheUsage instead of re-walking the directory at 1 Hz.
                        let (bytes, cacheUsage) = await Task.detached(priority: .utility) {
                            (MachineInfo.hfCacheBytes(), SSDCache.usage())
                        }.value
                        guard stillValid() else { return }
                        self.hfCacheBytes = bytes
                        self.ssdCacheUsage = cacheUsage
                    }
                    self.hfCacheCountdown -= 1
                    let snap = await self.client.fetchStatus()
                    guard stillValid() else { return }
                    self.status = snap
                    // The footprint is a live gauge (it moves with load), so it gets its own
                    // ~5 s countdown rather than riding the 15-tick cache refresh; the sysctl
                    // walk runs off-main like the cache bytes.
                    if self.footprintCountdown <= 0, let pid = snap?.instancePID {
                        self.footprintCountdown = 5
                        let bytes = await Task.detached(priority: .utility) {
                            MachineInfo.serverFootprint(parentPID: pid)
                        }.value
                        guard stillValid() else { return }
                        self.modelFootprintCache = bytes
                    }
                    self.footprintCountdown -= 1
                    if let used = snap?.contextUsedTokens, used > 0 {
                        self.lastContextUsedTokens = used
                        // Keep the last fraction if this poll lacks one -- otherwise the held
                        // tokens would render with a zero bar.
                        self.lastContextUsedFraction = snap?.contextUsedFraction ?? self.lastContextUsedFraction
                    }
                    if let model = snap?.instanceModel { self.effectiveModel = model }
                    // Custom IDs have no app-side profile -- remember what Splash granted so the
                    // Auto fields show it on the next launch at once. Only write on change:
                    // every config write rewrites config.json.
                    if self.catalogEntry == nil, self.config.run.auto,
                       let ctx = snap?.maxContextTokens, let mem = snap?.hardBudgetBytes {
                        let g = GrantedSettings(contextTokens: ctx, memoryBytes: mem)
                        if self.config.grantedAuto[self.config.run.modelID] != g {
                            self.config.grantedAuto[self.config.run.modelID] = g
                        }
                    }
                    let pre = snap?.prefilling ?? 0
                    let dec = snap?.decoding ?? 0
                    let stage: SampleStage? = pre > 0 ? .prefill : (dec > 0 ? .decode : nil)
                    // One /metrics scrape per tick, and only while a stage is active: the draft
                    // ratio and the prefill/decode TPS are thrown away on an idle tick, so
                    // fetching them would be pure waste.
                    let metrics: [String: Double]
                    if stage != nil {
                        metrics = await self.client.fetchMetrics([
                            "splash_draft_acceptance_ratio",
                            "splash_decode_tokens_per_second",
                            "splash_prefill_tokens_per_second",
                        ])
                    } else {
                        metrics = [:]
                    }
                    guard stillValid() else { return }
                    let draft = metrics["splash_draft_acceptance_ratio"]
                    let decodeTps = metrics["splash_decode_tokens_per_second"]
                    let prefillTps = metrics["splash_prefill_tokens_per_second"]
                    self.draftAcceptance = draft
                    let hw = self.hardware.latest
                    // Fold into the session peaks here, where the samples land -- the ring
                    // eviction must never take a peak with it.
                    if let v = prefillTps, prefillActive { self.prefillTpsSessionMax = max(v, self.prefillTpsSessionMax ?? v) }
                    if let v = decodeTps, decodeActive { self.decodeTpsSessionMax = max(v, self.decodeTpsSessionMax ?? v) }

                    let sample = StatusSample(
                        time: Date(),
                        ttftP50: stage == nil ? nil : snap?.ttftP50,
                        draftAcceptance: stage == nil ? nil : draft,
                        cacheHitRate: stage == nil ? nil : snap?.cacheHitRate,
                        decodeTps: decodeTps,
                        prefillTps: prefillTps,
                        stage: stage
                    )
                    self.history.append(sample)
                    if self.history.count > 480 { self.history.removeFirst(self.history.count - 480) }
                    // The hardware history rides this exact tick -- see HardwareSampler.pollDriven.
                    self.hardware.recordPollTick()
                    self.currentStage = stage
                    // Performance logging rides this poll: the same /status data the Status
                    // tab shows, written every Nth tick. No extra requests to the engine.
                    self.pollTick += 1
                    if self.config.performanceLoggingEnabled, stage != nil,
                       PerformanceLog.shouldSample(tick: self.pollTick,
                                                   interval: self.config.performanceLogInterval) {
                        self.performanceLog.write(PerformanceSample(
                            ts: sample.time,
                            model: self.effectiveModel ?? self.config.run.modelID,
                            engine: self.engineVersion,
                            stage: stage.map { $0 == .prefill ? "prefill" : "decode" },
                            ttftP50: snap?.ttftP50,
                            ttftP95: snap?.ttftP95,
                            itlP50: snap?.itlP50,
                            itlP95: snap?.itlP95,
                            decodeTps: decodeTps,
                            prefillTps: prefillTps,
                            draftAcceptance: draft,
                            cacheHitRate: snap?.cacheHitRate,
                            reusedTokens: snap?.reusedTokens,
                            cacheLookups: snap?.cacheLookups,
                            queued: snap?.queued,
                            prefilling: snap?.prefilling,
                            decoding: snap?.decoding,
                            kvPagesActive: snap?.kvPagesActive,
                            kvBlockTokens: snap?.kvBlockTokens,
                            hardBudgetBytes: snap?.hardBudgetBytes,
                            contextTokens: snap?.maxContextTokens,
                            physicalRAM: MachineInfo.physicalRAM,
                            metalMaxWorkingSet: MachineInfo.metalMaxWorkingSet,
                            // macmon rides along when the sampler runs (latest is nil otherwise,
                            // and stop() clears it, so no stale values leak in after a disable).
                            hwPowerW: hw?.allPower,
                            hwCpuUtil: hw?.cpuScaledRatio,
                            hwGpuUtil: hw?.gpuScaledRatio,
                            hwCpuTempC: hw?.temp.cpuTempAvg,
                            hwGpuTempC: hw?.temp.gpuTempAvg,
                            hwGpuFreqMhz: hw?.gpuFreqMhz))
                    }
                } else if self.phase == .starting {
                    let alive = self.adoptedPID.map { kill(Int32($0), 0) == 0 } ?? self.server.isRunning
                    if !alive {
                        // The engine died before becoming ready: a failure carrying the
                        // reason, not a plain stop -- the footer reads "Failed: <why>" and
                        // the toolbar slot goes red (owner, session 9).
                        let why = self.failureHint()
                        self.lastError = why
                        self.phase = .failed(why)
                        return
                    }
                } else if self.phase == .ready {
                    self.phase = .exited("lost /ready; engine may be recovering or stopped")
                    let snap = await self.client.fetchStatus()
                    guard stillValid() else { return }
                    self.status = snap
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}

enum SampleStage: Equatable {
    case prefill
    case decode
}

struct StatusSample {
    let time: Date
    let ttftP50: Double?
    let draftAcceptance: Double?
    let cacheHitRate: Double?
    let decodeTps: Double?
    let prefillTps: Double?
    let stage: SampleStage?
}