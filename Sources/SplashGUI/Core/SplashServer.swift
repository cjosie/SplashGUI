import Foundation

final class LogRing {
    private let lock = NSLock()
    private var lines: [String] = []
    private let cap = 800

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        if lines.count > cap { lines.removeFirst(lines.count - cap) }
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    // Drop every line from a prior run. The ring outlives stop()/start() (the SplashServer
    // instance and its LogRing are kept alive by AppModel), so without this a previous run's
    // last "Downloading …(100%)" / "layer-66" line is still the newest match when a new run
    // begins -- every log parser reads stale progress for the first few hundred ms. Called from
    // launch() so each run starts with an empty ring.
    func reset() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
    }
}

final class SplashServer {
    private var process: Process?
    private var watchdog: Process?
    private let log = LogRing()
    private var killTimer: Timer?
    // Not private: the harness pins note() persistence without a launch (same tier as
    // ingestCarryCap). SplashServer opens/closes it on main; emit() writes from the pipe queues.
    var logFile: FileHandle?
    // Serializes every logFile write: note() lands on main (and on ingest's drop path, which
    // runs on a pipe queue) while emit() writes from two separate readability queues -- three
    // unlocked writers to one FileHandle interleave lines under load. The in-memory ring has its
    // own lock (LogRing), so only the FileHandle needs this one.
    private let logWriteLock = NSLock()
    // The --shutdown-timeout the launched server was given: the SIGKILL fallback in stop()
    // must clear the engine's own drain of that length, and launch() is the only config
    // the server sees.
    private var launchShutdownTimeout: String = ""

    static let logFileURL = AppPaths.dataDir.appendingPathComponent("server.log")

    // The SIGTERM→SIGKILL grace shared by every kill path (stop()'s timer, the quit handler,
    // the watchdog script): derived from the launched config's --shutdown-timeout so a
    // long-drain engine is never cut short.
    var killGraceInterval: TimeInterval {
        Self.killTimerInterval(shutdownTimeout: launchShutdownTimeout)
    }

    func spawnWatchdog(serverPID: Int, appPID: Int) {
        stopWatchdog()
        // 0.1 s poll ticks over the derived grace, not a fixed 1.2 s.
        let graceTicks = Int(killGraceInterval * 10)
        let script = """
        exec 2>>/tmp/splashgui-watchdog.log
        SERVER=\(serverPID)
        APP=\(appPID)
        echo "$(date +%T) armed: server=$SERVER app=$APP"
        # Kill the whole tree, not just the wrapper PID: the serve-native grandchild can
        # outlive a KILL of its parent and hold the port (documented orphan fact).
        kill_tree() {
          for c in $(pgrep -P $2 2>/dev/null); do kill_tree $1 $c; done
          kill -$1 $2 2>/dev/null
        }
        # Snapshot the whole tree's PIDs while they are still linked: a grandchild reparented
        # when the wrapper exits becomes unreachable by pgrep -P, and a per-PID kill -0 still
        # works on it. The post-TERM wait checks the snapshot, not just the wrapper: the
        # wrapper can exit while the grandchild is still draining, and a wrapper-only check
        # would log "exited" and never KILL the leftover that holds the port.
        tree_pids() {
          echo "$1"
          for c in $(pgrep -P "$1" 2>/dev/null); do tree_pids "$c"; done
        }
        while kill -0 $SERVER 2>/dev/null; do
          if ! kill -0 $APP 2>/dev/null; then
            echo "$(date +%T) app gone; TERM tree of $SERVER"
            PIDS=$(tree_pids $SERVER)
            kill_tree TERM $SERVER
            i=0
            while [ $i -lt \(graceTicks) ]; do
              alive=0
              for p in $PIDS; do kill -0 $p 2>/dev/null && alive=1; done
              [ $alive -eq 0 ] && { echo "$(date +%T) tree gone"; exit 0; }
              sleep 0.1
              i=$((i+1))
            done
            echo "$(date +%T) still alive; KILL tree of $SERVER"
            for p in $PIDS; do kill -KILL $p 2>/dev/null; done
            exit 0
          fi
          sleep 1
        done
        echo "$(date +%T) server gone on its own"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            watchdog = p
        } catch {
            note("- watchdog failed to spawn: \(error.localizedDescription)")
        }
    }

    func stopWatchdog() {
        if let w = watchdog, w.isRunning {
            kill(w.processIdentifier, SIGKILL)
        }
        watchdog = nil
    }

    var logLines: [String] { log.snapshot() }

    var childPID: Int? {
        guard let p = process, p.isRunning else { return nil }
        return Int(p.processIdentifier)
    }

    // App-side notes land in the ring AND server.log while a run has the file open (nil
    // otherwise): proxy lifecycle and launch/exit markers are only diagnosable after the
    // fact -- sleep/wake rebuild notes especially -- if they survive on disk next to the
    // engine's own output.
    func note(_ line: String) {
        log.append(line)
        logWriteLock.lock()
        logFile?.write(Data((line + "\n").utf8))
        logWriteLock.unlock()
    }

    var isRunning: Bool { process?.isRunning ?? false }

    // The SIGTERM→SIGKILL fallback interval, derived from the user's --shutdown-timeout so
    // the drain the engine was told to honor is never cut short by the app's watchdog.
    // +2 s margin over the drain; floored at the old fixed 8 s so default configs (engine
    // default 5 s drain) keep today's behaviour.
    static func killTimerInterval(shutdownTimeout: String) -> TimeInterval {
        let grace = parseDurationSeconds(shutdownTimeout) ?? 5.0  // engine DEFAULT_SHUTDOWN_TIMEOUT
        return max(8.0, grace + 2.0)
    }

    // Mirror of the engine's _duration_seconds (serve_options.py): seconds, or a number with
    // an s/m/h suffix; nil unless positive and finite. "0"/"off" are the engine's zero-drain
    // spellings (parse_shutdown_timeout).
    static func parseDurationSeconds(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return nil }
        if t == "0" || t == "off" { return 0 }
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600]
        let seconds: Double
        if let last = t.last, let unit = units[last] {
            guard let n = Double(String(t.dropLast())) else { return nil }
            seconds = n * unit
        } else {
            guard let n = Double(t) else { return nil }
            seconds = n
        }
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    struct LaunchTarget {
        let executable: String
        let prefixArgs: [String]
    }

    // The local files a saved local entry serves. SplashServer stays entry-free: it builds
    // argv from these two strings and knows nothing about SavedModel.
    struct LocalLaunch {
        let modelDir: String
        let mmproj: String    // "" = none
    }

    static func resolveLaunch() -> LaunchTarget? {
        let py = EngineInstaller.pythonPath
        if EngineInstaller.isInstalled {
            return LaunchTarget(executable: py.path, prefixArgs: ["-u", EngineInstaller.launcherPath.path])
        }
        #if DEBUG
        // DEBUG-only: release builds never use the Homebrew cask directly and always launch the installed engine.
        let brew = "/opt/homebrew/bin/splash"
        if FileManager.default.isExecutableFile(atPath: brew) {
            return LaunchTarget(executable: brew, prefixArgs: [])
        }
        #endif
        return nil
    }

    func launch(config: RunConfig, revision: String?, local: LocalLaunch? = nil,
                allowedHosts: [String] = []) throws {
        guard process == nil else { return }
        guard let target = Self.resolveLaunch() else {
            throw ServerError.missingExecutable
        }
        // Remember the drain the engine will honor on SIGTERM; stop()'s SIGKILL fallback
        // derives its interval from it.
        launchShutdownTimeout = config.shutdownTimeout

        // A fresh run starts with an empty ring: the LogRing instance outlives stop()/start()
        // (AppModel keeps the SplashServer alive), so without this the prior run's last
        // "Downloading …(100%)" line is still the newest match and poisons every parser for
        // the first few hundred ms of the new run.
        log.reset()
        ingestLock.lock(); ingests = [Data(), Data()]; ingestLock.unlock()

        let p = Process()
        p.executableURL = URL(fileURLWithPath: target.executable)
        p.arguments = target.prefixArgs + Self.buildArguments(for: config, revision: revision,
                                                              local: local, allowedHosts: allowedHosts)
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["TERM"] = "dumb"
        // The API key is a secret: the engine's own option reads SPLASH_API_KEY from its
        // environment as its default (serve_options.py), so it never has to ride on argv where
        // `ps` would expose it. Empty leaves the engine's no-key default.
        if !config.apiKey.isEmpty { env["SPLASH_API_KEY"] = config.apiKey }
        p.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        try? FileManager.default.createDirectory(
            at: Self.logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: Self.logFileURL.path, contents: nil)
        logFile = FileHandle(forWritingAtPath: Self.logFileURL.path)
        logFile?.write(Data("- splash serve launch \(Date())\n".utf8))

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.ingest(data, which: 0)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.ingest(data, which: 1)
        }

        p.terminationHandler = { [weak self] proc in
            // Process.terminationHandler fires on an arbitrary dispatch queue; hop the body
            // to the main queue -- the only queue this class's state is touched on (timers on
            // RunLoop.main, AppModel callers are @MainActor) -- so `process`, `killTimer` and
            // `logFile` never mutate off-main.
            DispatchQueue.main.async {
                // Emit any carried tail first: a final line the engine did not
                // newline-terminate would otherwise sit in the buffer forever.
                self?.flushIngests()
                self?.process = nil
                self?.killTimer?.invalidate()
                self?.killTimer = nil
                self?.note("- exited (\(proc.terminationReason), status \(proc.terminationStatus))")
                try? self?.logFile?.close()
                self?.logFile = nil
            }
        }

        try p.run()
        process = p
        note("- splash serve launched (pid \(p.processIdentifier))")
    }

    func stop() {
        guard let p = process else { return }
        killTimer?.invalidate()
        killTimer = nil
        let pid = p.processIdentifier
        kill(pid, SIGTERM)
        note("- SIGTERM sent (pid \(pid))")
        // The engine drains in-flight requests for its --shutdown-timeout (up to 15 s,
        // serve_options.py MAX_SHUTDOWN_TIMEOUT) before it exits on SIGTERM -- the watchdog
        // must land after that drain or the app's own timer truncates it. Derived from the
        // launched config; floored at the old fixed 8 s inside killTimerInterval.
        let t = Timer(timeInterval: Self.killTimerInterval(shutdownTimeout: launchShutdownTimeout),
                      repeats: false) { [weak self] _ in
            guard let self else { return }
            self.killTimer = nil
            if self.process?.isRunning == true {
                kill(pid, SIGKILL)
                self.note("- SIGKILL fallback (pid \(pid))")
            }
        }
        RunLoop.main.add(t, forMode: .common)
        killTimer = t
    }

    func terminateHard() {
        guard let p = process else { return }
        kill(p.processIdentifier, SIGKILL)
    }

    // Per-stream carry for a multi-byte UTF-8 sequence straddling a read boundary: the old
    // String(data:, encoding: .utf8) returned nil for the whole chunk, dropping complete lines
    // along with the partial tail. Each pipe's handler runs on its own queue, so the carries
    // are lock-guarded (the two streams never share a carry -- cross-stream order is
    // non-deterministic by design, see L7).
    private let ingestLock = NSLock()
    private var ingests: [Data] = [Data(), Data()]
    // A carry with no line end at all that has grown this big is a runaway (binary on the
    // pipe, a bar that never terminates): drop it with a log note rather than grow
    // without bound. Internal so the harness can pin the bound.
    static let ingestCarryCap = 1024 * 1024

    func ingest(_ data: Data, which: Int) {
        ingestLock.lock()
        var buf = ingests[which] + data
        // Split on the last \n or \r: the engine's piped lines end in \n, but a tqdm-style
        // \r-only bar must still surface live (the old code split on \r too; carrying on
        // \n alone would hold the bar until a \n arrived).
        let lastEnd = buf.lastIndex(where: { $0 == 0x0A || $0 == 0x0D })
        if let lastEnd {
            ingests[which] = Data(buf[(buf.index(after: lastEnd))...])
            buf = Data(buf[..<lastEnd])
        } else {
            if ingests[which].count >= Self.ingestCarryCap {
                let dropped = ingests[which].count
                ingests[which] = Data()
                buf = data
                ingestLock.unlock()
                note("- dropped \(dropped) bytes of unterminated pipe data")
                return
            }
            ingests[which] = buf
            ingestLock.unlock()
            return
        }
        ingestLock.unlock()
        emit(buf)
    }

    private func emit(_ buf: Data) {
        guard let text = String(data: buf, encoding: .utf8) else { return }
        for line in text.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            log.append(String(line))
            logWriteLock.lock()
            logFile?.write(Data((String(line) + "\n").utf8))
            logWriteLock.unlock()
        }
    }

    // Emit whatever carry is left when the process exits: a final line the engine did not
    // newline-terminate would otherwise sit in the buffer forever. Called from the
    // termination handler before the "- exited" note.
    func flushIngests() {
        ingestLock.lock()
        let carries = ingests
        ingests = [Data(), Data()]
        ingestLock.unlock()
        for buf in carries where !buf.isEmpty { emit(buf) }
    }

    static func buildArguments(for config: RunConfig, revision: String? = nil,
                               local: LocalLaunch? = nil, allowedHosts: [String] = []) -> [String] {
        var args = ["serve", "--model", config.modelID, "--port", String(config.port)]
        if let local {
            // Local serving: --model stays the ID the API reports, --model-dir names the files.
            // The engine's parser refuses --mmproj with --language-only, so the projector rides
            // only when vision is on (start() blocks that pair before it gets here anyway).
            args += ["--model-dir", local.modelDir]
            if !local.mmproj.isEmpty && !config.languageOnly { args += ["--mmproj", local.mmproj] }
        }
        // LAN serving: bind every IPv4 interface. The engine's Host allow-list is the bind
        // address plus loopback, and 0.0.0.0 is excluded -- so a client reaching this Mac by
        // its LAN address needs that address named with --allowed-host (1.6.x refuses it
        // otherwise). Behind the logging proxy the engine binds loopback and the proxy is the
        // only LAN-facing listener; the allowed host still has to be passed through.
        if config.lanAccess { args += ["--host", "0.0.0.0"] }
        for host in allowedHosts where !host.isEmpty { args += ["--allowed-host", host] }
        // A catalog entry pins an exact HF commit, so the pull is reproducible and a later
        // re-upload under the same name cannot change what this Mac loads. The engine refuses
        // --revision with --model-dir, so a local launch never carries one.
        if let revision, !revision.isEmpty, local == nil { args += ["--revision", revision] }
        if config.maxContext.lowercased() != "auto", !config.maxContext.isEmpty {
            args += ["--max-context", config.maxContext]
        }
        if config.maxMemory.lowercased() != "auto", !config.maxMemory.isEmpty {
            args += ["--max-memory", config.maxMemory]
        }
        // int8 is the engine's default (serve_options.py), so the flag rides only on a resolved
        // non-default value. A launch copy can still carry "auto" after effective(): the fact
        // clearing resets a stale nvfp4/q4 kv-format to it, and the engine refuses "auto"
        // (choices int8/bf16/nvfp4/q4_gs32_zpf16) -- auto/empty drops the flag to the default.
        if config.kvFormat != "int8", !RunConfig.isAuto(config.kvFormat) {
            args += ["--kv-format", config.kvFormat]
        }
        // The SSD tier's quota. "0" turns the tier off and has to be passed; "auto" leaves it
        // to the engine (a quarter of the volume's free space, up to 32G) by leaving the flag
        // out; a size like 10G sets it.
        if !config.maxCacheDisk.isEmpty, config.maxCacheDisk.lowercased() != "auto" {
            args += ["--max-cache-disk", config.maxCacheDisk]
        }
        // The tier's files only outlive the process with this. The engine refuses the flag
        // ONLY when the quota is explicitly 0 (serve_options.py:1041, check_serve_arguments:
        // `if args.persistent_cache and args.max_cache_disk == 0`); a blank quota means
        // "auto" -- a valid quota -- so the toggle alone decides, minus the explicit off.
        // --cache-dir follows this same effective state (see below).
        let cachePersistence = config.persistentCache && config.maxCacheDisk.lowercased() != "0"
        if cachePersistence { args += ["--persistent-cache"] }
        // How long the engine keeps its memory wired without a request. "auto" leaves the
        // engine's own 10m, which costs a weight restore and a slower first prefill.
        if !config.idleRelease.isEmpty, config.idleRelease.lowercased() != "auto" {
            args += ["--idle-release", config.idleRelease]
        }
        if config.languageOnly { args += ["--language-only"] }
        if !config.showWebUI { args += ["--no-webui"] }
        if abs(config.decodeShare - 0.5) > 0.001 {
            args += ["--decode-share", String(format: "%.2f", config.decodeShare)]
        }
        // 500 ms is the engine's default (engine 1.9.0), so the flag rides only on a typed value.
        if !config.decodeGap.isEmpty {
            args += ["--decode-gap", config.decodeGap]
        }
        // 100 is the engine's default (no pauses), so the flag rides only below it.
        if config.gpuShare != 100 { args += ["--gpu-share", String(config.gpuShare)] }
        if config.offline { args += ["--offline"] }
        if !config.thinkingTokenBudget.isEmpty {
            args += ["--thinking-token-budget", config.thinkingTokenBudget]
        }
        if config.verifyRowsAll { args += ["--verify-rows", "all"] }
        if !config.servedModelName.isEmpty {
            args += ["--served-model-name", config.servedModelName]
            // A served name IS the name to serve under (owner, session 12): responses report it
            // and /v1/models lists it first -- no separate toggle.
            args += ["--announce-served-name"]
        }
        if !config.pleMemory.isEmpty { args += ["--ple-memory", config.pleMemory] }
        // "auto" is the engine's default since 1.8.1, so only an explicit off or on rides argv.
        if config.pleFileCache != "auto" { args += ["--ple-file-cache", config.pleFileCache] }
        if !config.expertMemory.isEmpty { args += ["--expert-memory", config.expertMemory] }
        // "off" is the engine's default (engine 1.9.1), so only "on" rides argv.
        if config.expertFileCache == "on" { args += ["--expert-file-cache", config.expertFileCache] }
        if !config.sparseKvMemory.isEmpty { args += ["--sparse-kv-memory", config.sparseKvMemory] }
        // Engine-wide network/cache flags surfaced by the Serve and Engine tabs. apiKey is deliberately
        // absent here -- it goes to the child environment in launch(), never on argv.
        // --allowed-origin is repeatable, like --allowed-host; empty entries are dropped.
        for origin in config.allowedOrigins where !origin.isEmpty {
            args += ["--allowed-origin", origin]
        }
        // The engine refuses a write limit with the SSD tier off (--max-cache-disk 0), so pass it
        // only when a quota is actually in effect. "auto" is a quota, so it rides with Auto on.
        if !config.maxCacheDiskWrites.isEmpty, config.maxCacheDisk.lowercased() != "0" {
            args += ["--max-cache-disk-writes", config.maxCacheDiskWrites]
        }
        // The engine refuses a custom cache dir without --persistent-cache
        // (serve_options.py:1049), so it follows the effective persistence state above --
        // it must never ride when the tier is off.
        if !config.cacheDir.isEmpty, cachePersistence {
            args += ["--cache-dir", config.cacheDir]
        }
        // How far apart the SSD cache writes the points of a conversation's earlier turns. The
        // engine refuses a non-default spacing with the tier off (serve_options.py:1091), so it
        // follows the same gating as the write limit above.
        if !config.cacheHistorySpacing.isEmpty, config.maxCacheDisk.lowercased() != "0" {
            args += ["--cache-history-spacing", config.cacheHistorySpacing]
        }
        // ── Schema-10 full-exposure flags. Model-shape ones first; the launch path already
        // cleared the state precisions for a model without a recurrent state.
        // "original" is the engine's default; "auto" is the only other choice and is meaningful
        // here, so this compares to the default rather than using isAuto.
        if !config.weights.isEmpty, config.weights != "original" {
            args += ["--weights", config.weights]
        }
        if config.stateFormat != "fp32" { args += ["--state-format", config.stateFormat] }
        if config.cachedStates != "int8" { args += ["--cached-states", config.cachedStates] }
        if !config.activations.isEmpty { args += ["--activations", config.activations] }
        if !config.thinkingEndText.isEmpty {
            args += ["--thinking-end-text", config.thinkingEndText]
        }
        // Engine 1.7.8's two model-shape options. Each acts on one family fact; the launch path
        // has already cleared them for a model whose family lacks the fact. Since 1.8.1 the
        // guard carries a mode: "off" is the engine default, so only auto/on ride, with the mode.
        if config.strictThinking != "off" { args += ["--strict-thinking", config.strictThinking] }
        // Trimmed at the argv chokepoint like allowedHosts: a stray space in a pasted value
        // breaks the engine's Hub-repo parsing and fails the whole launch.
        let loop = config.loopAdapter.trimmingCharacters(in: .whitespaces)
        if !loop.isEmpty { args += ["--loop-adapter", loop] }
        // A local PEFT adapter directory (launcher serve --lora, engine 1.8.1), trimmed the same
        // way: the launcher's path parser takes it as-is, and a stray space would miss the folder.
        let lora = config.loraDir.trimmingCharacters(in: .whitespaces)
        if !lora.isEmpty { args += ["--lora", lora] }
        // --reasoning-effort (every request) and --default-reasoning-effort (requests that name
        // none) are mutually exclusive in the engine: the override wins and the default flag
        // stays home, so a serve never refuses to start over a settings combination.
        if !config.reasoningEffortOverride.isEmpty {
            args += ["--reasoning-effort", config.reasoningEffortOverride]
        } else if let effort = config.defaultReasoningEffort, !effort.isEmpty {
            args += ["--default-reasoning-effort", effort]
        }
        for item in config.samplingDefaults where !item.isEmpty {
            args += ["--sampling-default", item]
        }
        if !config.chatTemplateFile.isEmpty {
            args += ["--chat-template-file", config.chatTemplateFile]
        }
        if !config.maxRequestSize.isEmpty { args += ["--max-request-size", config.maxRequestSize] }
        if !config.maxImagePixels.isEmpty { args += ["--max-image-pixels", config.maxImagePixels] }
        if !config.requestTimeout.isEmpty { args += ["--request-timeout", config.requestTimeout] }
        if !config.shutdownTimeout.isEmpty { args += ["--shutdown-timeout", config.shutdownTimeout] }
        if !config.queueSize.isEmpty { args += ["--queue-size", config.queueSize] }
        if !config.maxConcurrentRequests.isEmpty {
            args += ["--max-concurrent-requests", config.maxConcurrentRequests]
        }
        // The engine refuses --recalibrate-ane together with --disable-ane (recalibrating a
        // turned-off ANE is nothing), so the recalibration drops when the off switch is on.
        if config.disableANE { args += ["--disable-ane"] }
        if config.recalibrateANE, !config.disableANE { args += ["--recalibrate-ane"] }
        if config.allowIdleSleep { args += ["--allow-idle-sleep"] }
        return args
    }

    // LoRA from Hub: the engine's --lora takes a local folder only; a Hub spelling
    // (OWNER/REPO[:FOLDER]) is fetched into the engine's Hub cache before launch and
    // serve gets the resolved path. Detection mirrors the engine's own rules (the repo
    // shape of serve_options.check_repo_id via models.py validate_repo_id, the folder
    // safety of components.fetch); anything else -- an existing path, a stray spelling --
    // passes through untouched and the engine words any refusal at serve time.
    static func loraIsHubRepo(_ value: String) -> Bool {
        let t = value.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !FileManager.default.fileExists(atPath: t) else { return false }
        let parts = t.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        // The repo shape is the engine's own: serve_options.check_repo_id's REPO_ID -- first and
        // last character alnum-or-underscore, middle A-Za-z0-9._-, repo name at most 96 -- reached
        // through models.py validate_repo_id. Its extra whole-value guards (no "--", no "..", no
        // ".git" suffix) are deliberately NOT mirrored: a spelling that trips them is still
        // Hub-shaped, and letting the fetch run surfaces the engine's precise refusal instead of
        // a local-path one.
        guard parts[0].range(of: "^[A-Za-z0-9_](?:[A-Za-z0-9._-]*[A-Za-z0-9_])?/[A-Za-z0-9_](?:[A-Za-z0-9._-]{0,94}[A-Za-z0-9_])?$",
                             options: .regularExpression) != nil else { return false }
        guard parts.count == 2 else { return true }
        let folder = parts[1]
        // Stricter than the engine's is_safe_path (part-level ".."): a substring check also
        // rejects folders like "a..b" -- the strict side is traversal-safe, and an HF folder
        // named that is vanishingly rare.
        return !folder.isEmpty && !folder.contains("..")
            && folder.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
    }

    // The component command prints one JSON line per event on stdout; the last
    // "component" carries the resolved folder, an "error" the engine's own wording.
    static func lastComponentEvent(from output: String) -> [String: Any]? {
        for line in output.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let event = obj["event"] as? String, event == "component" || event == "error"
            else { continue }
            return obj
        }
        return nil
    }

    // Fetch a Hub-spelling adapter into the engine's Hub cache and return its resolved
    // local folder. Runs on the start task before launch; no timeout or cancellation of
    // its own -- the engine's HTTP layer bounds the download, and a cancelled start simply
    // abandons the warmed cache. Offline mirrors serve's --offline: cache-only.
    static func fetchLoraComponent(_ source: String, offline: Bool) throws -> String {
        let modelsPy = EngineInstaller.currentLink.appendingPathComponent("install/models.py")
        guard FileManager.default.fileExists(atPath: modelsPy.path) else {
            throw ServerError.missingExecutable
        }
        let p = Process()
        p.executableURL = EngineInstaller.pythonPath
        p.arguments = ["-u", modelsPy.path, "component", "--kind", "lora", "--repo", source]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        if offline { env["HF_HUB_OFFLINE"] = "1" }
        p.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do { try p.run() } catch {
            throw ServerError.loraFetchFailed("could not run the component fetch: \(error.localizedDescription)")
        }
        // Drain stderr concurrently: a download's progress fills it while stdout waits,
        // and a sequential full read of one can deadlock on the other's buffer.
        let group = DispatchGroup()
        var errData = Data()
        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        group.wait()   // the drain's write happens-before this return
        let event = lastComponentEvent(from: String(data: outData, encoding: .utf8) ?? "")
        if p.terminationStatus == 0, event?["event"] as? String == "component",
           let path = event?["path"] as? String, !path.isEmpty {
            return path
        }
        var message = event?["event"] as? String == "error" ? event?["message"] as? String : nil
        if message == nil || message?.isEmpty == true {
            let errLines = (String(data: errData, encoding: .utf8) ?? "")
                .split(separator: "\n").map(String.init)
            message = errLines.reversed().first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        throw ServerError.loraFetchFailed(message ?? "the component command exited \(p.terminationStatus)")
    }
}

enum ServerError: LocalizedError {
    case missingExecutable
    case loraFetchFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingExecutable:
            return "Splash engine is not installed yet. Use the Engine tab to install it."
        case .loraFetchFailed(let message):
            return "Could not fetch the LoRA adapter: \(message)"
        }
    }
}