import Foundation

/// The config the stock Splash app keeps in its preferences domain, and its import into
/// SplashGUI's AppConfig. Stock stores everything in UserDefaults under `ai.inco.splash`
/// (scratch/splash app/Sources/Splash/Preferences.swift): `model` (a Hub ID, or the path of a
/// local model), `launchOptions` (flag → value, keys carry the `--`, a toggle stores "true"),
/// `localModels` (paths the user added) and `efforts` (the Chat's reasoning effort by model ID).
///
/// Import policy: only what stock actually stored is mapped. A flag the user never set is
/// absent there, and the engine default behind it is not SplashGUI's default (stock's KV runs
/// 8-bit, its port 8000) -- importing absent flags' meaning would overwrite choices the user
/// made in this app with values they never picked in either. Stale flags left by older stock
/// builds are tolerated the way the stock app tolerates them: filtered out, here into a
/// reported skip list.
struct StockSplashConfig {
    static let domain = "ai.inco.splash"

    var model = ""
    var launchOptions: [String: String] = [:]
    var localModels: [String] = []
    var efforts: [String: String] = [:]

    // nil when the domain holds none of the stock app's config keys -- it has never run here.
    // The PID/port bookkeeping keys (serverPID and friends) are not config and do not count.
    static func read(from defaults: UserDefaults? = nil) -> StockSplashConfig? {
        guard let d = defaults ?? UserDefaults(suiteName: domain) else { return nil }
        let model = d.string(forKey: "model")
        let options = d.dictionary(forKey: "launchOptions") as? [String: String]
        let locals = d.stringArray(forKey: "localModels")
        let efforts = d.dictionary(forKey: "efforts") as? [String: String]
        guard model != nil || options != nil || locals != nil || efforts != nil else { return nil }
        return StockSplashConfig(model: model ?? "", launchOptions: options ?? [:],
                                 localModels: locals ?? [], efforts: efforts ?? [:])
    }
}

/// One import of a stock config over an AppConfig: the merged result plus the plain-language
/// lines for the confirm sheet -- what was brought in and what was left behind.
struct StockImport {
    var changes: [String] = []
    var skipped: [String] = []
    var config: AppConfig

    static func apply(_ stock: StockSplashConfig, to base: AppConfig) -> StockImport {
        var out = base
        var changes: [String] = []
        var skipped: [String] = []

        // The selected model. Stock names a local model by its path; the ID follows the same
        // rule Add local model gives it, so profiles and client configs behave as usual.
        var importedID = ""
        if !stock.model.isEmpty {
            if stock.model.hasPrefix("/") {
                importedID = SavedModel.localID(forPath: stock.model)
                out.run.modelID = importedID
                addLocal(stock.model, to: &out, changes: &changes)
                changes.append("model → \(importedID) (local files at \(stock.model))")
            } else if SavedModel.validID(stock.model) {
                importedID = stock.model
                out.run.modelID = stock.model
                changes.append("model → \(stock.model)")
            } else {
                skipped.append("model \(stock.model) - not an ID this app can serve")
            }
        }
        for path in stock.localModels { addLocal(path, to: &out, changes: &changes) }

        // Any serve field Auto overwrites, set explicitly in stock, means the user sized it on
        // purpose: typedServe turns Auto off to let the values through.
        // Sorted so the confirm sheet lists flags in a stable order across launches.
        var typedServe = false
        for (flag, value) in stock.launchOptions.sorted(by: { $0.key < $1.key }) {
            switch flag {
            case "--port":
                if let p = Int(value), (1...65535).contains(p) {
                    out.run.port = p; changes.append("port → \(p)")
                } else { skipped.append("\(flag) \(value) - not a port") }
            case "--max-context": out.run.maxContext = value; typedServe = true; changes.append("max context → \(value)")
            case "--max-memory": out.run.maxMemory = value; typedServe = true; changes.append("max memory → \(value)")
            case "--kv-format" where value == "bf16" || value == "int8" || value == "nvfp4" || value == "q4_gs32_zpf16":
                out.run.kvFormat = value; typedServe = true; changes.append("KV format → \(value)")
            case "--max-cache-disk": out.run.maxCacheDisk = value; typedServe = true; changes.append("SSD cache → \(value)")
            case "--language-only" where value == "true": out.run.languageOnly = true; changes.append("language only on")
            case "--decode-share":
                if let d = Double(value) { out.run.decodeShare = d; changes.append("decode share → \(value)") }
                else { skipped.append("\(flag) \(value) - not a number") }
            case "--decode-gap":
                if let g = Int(value), (1...30000).contains(g) {
                    out.run.decodeGap = value; changes.append("decode gap → \(value)")
                } else { skipped.append("\(flag) \(value) - not a decode gap (whole ms, 1-30000)") }
            case "--host" where value == "0.0.0.0": out.run.lanAccess = true; changes.append("serve on LAN")
            case "--default-reasoning-effort":
                out.run.defaultReasoningEffort = value
                out.sampling.reasoningEffort = value  // the pair apply(profile:) keeps in step
                changes.append("reasoning effort → \(value)")
            case "--idle-release": out.run.idleRelease = value; changes.append("idle release → \(value)")
            case "--persistent-cache":
                out.run.persistentCache = value == "true"
                changes.append("persistent SSD cache \(value == "true" ? "on" : "off")")
            case "--thinking-token-budget": out.run.thinkingTokenBudget = value; changes.append("thinking budget → \(value)")
            case "--verify-rows" where value == "all": out.run.verifyRowsAll = true; changes.append("verify all draft rows")
            case "--served-model-name":
                let names = value.split(whereSeparator: { $0 == "," || $0 == " " || $0.isNewline }).map(String.init)
                if let first = names.first {
                    out.run.servedModelName = first
                    changes.append(names.count > 1
                                   ? "served name → \(first) (\(names.count - 1) extra names dropped - this app serves one)"
                                   : "served name → \(first)")
                }
            // No longer a setting here (owner, session 12): a served name implies announcement,
            // so stock's flag needs no mapping -- accepted silently, not listed as skipped.
            case "--announce-served-name": break
            case "--ple-memory": out.run.pleMemory = value; changes.append("PLE memory → \(value)")
            // Engine 1.8.1 made this a mode; stock's older boolean spellings map onto it.
            case "--ple-file-cache" where value == "true" || value == "on":
                out.run.pleFileCache = "on"; changes.append("PLE file cache on")
            case "--ple-file-cache" where value == "auto":
                out.run.pleFileCache = "auto"; changes.append("PLE file cache auto")
            case "--expert-memory": out.run.expertMemory = value; changes.append("expert memory → \(value)")
            // Engine 1.9.1 made this an off/on mode; stock's older boolean spellings map onto it.
            case "--expert-file-cache" where value == "true" || value == "on":
                out.run.expertFileCache = "on"; changes.append("expert file cache on")
            case "--sparse-kv-memory": out.run.sparseKvMemory = value; changes.append("sparse-KV memory → \(value)")
            case "--no-webui" where value == "true": out.run.showWebUI = false; changes.append("built-in web chat off")
            // Engine-wide network/cache flags surfaced by the Serve tab (schema 9). The list
            // flags store one comma/whitespace-separated value, split the way stock's items() does.
            case "--allowed-host":
                for host in listItems(value) where !out.run.allowedHosts.contains(host) {
                    out.run.allowedHosts.append(host); changes.append("allowed host → \(host)")
                }
            case "--allowed-origin":
                for origin in listItems(value) where !out.run.allowedOrigins.contains(origin) {
                    out.run.allowedOrigins.append(origin); changes.append("allowed origin → \(origin)")
                }
            case "--max-cache-disk-writes": out.run.maxCacheDiskWrites = value; changes.append("daily write limit → \(value)")
            case "--cache-dir": out.run.cacheDir = value; changes.append("cache folder → \(value)")
            case "--cache-history-spacing": out.run.cacheHistorySpacing = value; changes.append("cache history spacing → \(value)")
            // Schema-10 flags: stock's Server screen offers all of these, so a stock value that
            // landed here must import rather than sit in the "Not imported" list. The five
            // model-shape ones land on the live run fields and ride the imported model's
            // profile (profileTouched below); the rest are server-wide.
            case "--weights" where value == "original" || value == "auto":
                out.run.weights = value; changes.append("weights load → \(value)")
            case "--state-format" where value == "fp32" || value == "bf16":
                out.run.stateFormat = value; changes.append("recurrent state → \(value)")
            case "--cached-states" where value == "int8" || value == "exact":
                out.run.cachedStates = value; changes.append("cached states → \(value)")
            case "--activations" where value == "auto" || value == "bf16":
                out.run.activations = value; changes.append("activations → \(value)")
            case "--thinking-end-text":
                out.run.thinkingEndText = value; changes.append("thinking end text → \(value)")
            // Schema-11 flags (engine 1.7.8), model-shape like the ones above. Engine 1.8.1
            // made the guard a mode; stock's older boolean spellings map onto it.
            case "--strict-thinking" where value == "true" || value == "on":
                out.run.strictThinking = "on"; changes.append("finish thinking")
            case "--strict-thinking" where value == "auto":
                out.run.strictThinking = "auto"; changes.append("finish thinking (auto)")
            case "--loop-adapter":
                out.run.loopAdapter = value; changes.append("loop adapter → \(value)")
            case "--sampling-default":
                for item in listItems(value) where !out.run.samplingDefaults.contains(item) {
                    out.run.samplingDefaults.append(item); changes.append("serve sampling default → \(item)")
                }
            case "--reasoning-effort":
                // Stock does not offer the every-request override; tolerate it from a hand-edited
                // domain. It wins over the default effort at launch (engine-mutually exclusive).
                out.run.reasoningEffortOverride = value
                changes.append("reasoning effort OVERRIDE (every request) → \(value)")
            case "--chat-template-file":
                out.run.chatTemplateFile = value; changes.append("chat template file → \(value)")
            case "--max-request-size": out.run.maxRequestSize = value; changes.append("request size cap → \(value)")
            case "--max-image-pixels": out.run.maxImagePixels = value; changes.append("image pixels cap → \(value)")
            case "--request-timeout": out.run.requestTimeout = value; changes.append("request timeout → \(value)")
            case "--shutdown-timeout": out.run.shutdownTimeout = value; changes.append("stop grace → \(value)")
            case "--queue-size": out.run.queueSize = value; changes.append("queue limit → \(value)")
            case "--max-concurrent-requests":
                out.run.maxConcurrentRequests = value; changes.append("concurrency limit → \(value)")
            // Stock persists Energy Mode as the preset's percent string ("75"/"50" --
            // GpuShare.presets, stock Preferences.swift). The floor is protocol.py's
            // LEAST_GPU_SHARE_PERCENT; anything else skips the way --port's bad values do.
            case "--gpu-share":
                if let s = Int(value), (50...100).contains(s) {
                    out.run.gpuShare = s; changes.append("GPU share → \(s)")
                } else { skipped.append("\(flag) \(value) - not a GPU share") }
            case "--disable-ane" where value == "true": out.run.disableANE = true; changes.append("Neural Engine off")
            case "--recalibrate-ane" where value == "true":
                out.run.recalibrateANE = true; changes.append("recalibrate Neural Engine")
            case "--allow-idle-sleep" where value == "true":
                out.run.allowIdleSleep = true; changes.append("let the Mac sleep while answering")
            case "--api-key":
                // Stock keeps the key in the macOS Keychain, not these options; if one ever lands
                // here, skip it WITHOUT echoing the secret value onto the confirm sheet.
                skipped.append("--api-key - kept in Splash's Keychain; set your API key by hand here")
            default: skipped.append("\(flag) \(value)")
            }
        }
        if typedServe {
            out.run.auto = false
            changes.append("Auto sizing off - Splash held explicit serve values")
        }

        // The Chat's per-model effort, used only when the serve-wide flag said nothing. Ours is
        // the same pair the reasoning-effort control writes.
        if !importedID.isEmpty, out.run.defaultReasoningEffort == nil,
           let effort = stock.efforts[stock.model] ?? stock.efforts[importedID] {
            out.run.defaultReasoningEffort = effort
            out.sampling.reasoningEffort = effort
            changes.append("reasoning effort → \(effort) (from Splash's Chat setting)")
        }

        // Stock ran on its default port unless the flag says otherwise; clients that were
        // pointed at it need to know this app kept its own.
        if stock.launchOptions["--port"] == nil, out.run.port != 8000 {
            skipped.append("--port: Splash served 8000; this app keeps \(out.run.port) - set it if your clients point at 8000")
        }

        // The serve fields just written belong to the imported model: archive them as its
        // profile so switching away and back restores them like any tuned model's. Only the
        // profile's own fields count: importing a model ID or adding local models must not
        // rewrite a profile with serve values that came from the model being left.
        // The per-model serve fields that decide whether to snapshot a profile. This includes the
        // memory knobs, thinking budget and verify-rows that became per-model in schema 8 -- an
        // import that sets only --ple-memory (a real stock case) must still archive it.
        let profileTouched = out.run.auto != base.run.auto
            || out.run.maxContext != base.run.maxContext
            || out.run.maxMemory != base.run.maxMemory
            || out.run.kvFormat != base.run.kvFormat
            || out.run.languageOnly != base.run.languageOnly
            || out.run.servedModelName != base.run.servedModelName
            || out.run.pleMemory != base.run.pleMemory
            || out.run.pleFileCache != base.run.pleFileCache
            || out.run.expertMemory != base.run.expertMemory
            || out.run.expertFileCache != base.run.expertFileCache
            || out.run.sparseKvMemory != base.run.sparseKvMemory
            || out.run.thinkingTokenBudget != base.run.thinkingTokenBudget
            || out.run.verifyRowsAll != base.run.verifyRowsAll
            || out.run.weights != base.run.weights
            || out.run.stateFormat != base.run.stateFormat
            || out.run.cachedStates != base.run.cachedStates
            || out.run.activations != base.run.activations
            || out.run.thinkingEndText != base.run.thinkingEndText
            || out.run.strictThinking != base.run.strictThinking
            || out.run.loopAdapter != base.run.loopAdapter
            || out.run.loraDir != base.run.loraDir
            || out.sampling.reasoningEffort != base.sampling.reasoningEffort
        if !out.run.modelID.isEmpty, profileTouched {
            out.modelProfiles[out.run.modelID] = ModelProfile.snapshot(of: out)
        }
        return StockImport(changes: changes, skipped: skipped, config: out)
    }

    // Adds a stock local-model path to the Saved list when it is missing. Stock's vision
    // projector lives in localModelFiles' per-path metadata, not the plain path list, so it
    // does not ride.
    private static func addLocal(_ path: String, to out: inout AppConfig, changes: inout [String]) {
        let id = SavedModel.localID(forPath: path)
        guard !out.savedModels.contains(where: { $0.id == id || $0.path == path }) else { return }
        out.savedModels.append(SavedModel(id: id, label: label(forPath: path), path: path))
        changes.append("saved local model \(id)")
    }

    // Splits a stock list-option value (one string) into entries the way LaunchOption.items does:
    // comma or whitespace, empty runs dropped by split.
    private static func listItems(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    private static func label(forPath path: String) -> String {
        SavedModel.stripGGUF((path as NSString).lastPathComponent)
    }
}
