import Foundation

struct RunConfig: Codable, Equatable {
    // The app's default serve port; Splash's own default is 8000.
    static let defaultPort = 8095

    var modelID: String = "unsloth/Qwen3.8-27B-GGUF:UD-IQ3_XXS"
    var port: Int = defaultPort
    // Auto sizes context, memory and KV from the Metal ceiling and the weights, leaving the SSD
    // cache to the engine. Off restores the typed values below.
    var auto: Bool = true
    var maxContext: String = "auto"
    var maxMemory: String = "auto"
    var kvFormat: String = "auto"
    var maxCacheDisk: String = "10G"
    var languageOnly: Bool = false
    var decodeShare: Double = 0.5
    // The longest a prompt's prefill runs at once while other requests decode (serve
    // --decode-gap, engine 1.9.0), whole milliseconds 1–30000; the engine default is 500.
    // Lower keeps in-flight outputs smoother beside a new prompt's prefill, at the cost of
    // that prompt's speed. Blank leaves the engine default. Engine-wide like decodeShare,
    // so it stays here.
    var decodeGap: String = ""
    var showWebUI: Bool = true
    // Bind every IPv4 interface (0.0.0.0) so other machines on the LAN can connect; off leaves the engine's 127.0.0.1 default.
    var lanAccess: Bool = false
    var defaultReasoningEffort: String? = nil
    // How long the engine keeps its memory wired without a request. Its own default is 10m:
    // the first request after an idle minute pays a weight restore and a slower first prefill,
    // which on a 48 GB Mac is a poor trade for the memory it gives back.
    var idleRelease: String = "60m"
    // Keep the SSD KV/state tier across restarts, so a project you come back to restores its
    // prefix instead of prefilling it again.
    var persistentCache: Bool = true
    // Start without contacting the Hugging Face Hub: the installed weights load straight from
    // the local cache. For air-gapped or flaky-network starts; a never-downloaded model fails.
    var offline: Bool = false
    // Thinking tokens for requests that set no budget of their own; blank = no cap (the engine
    // default). A serve-wide guard for clients that ask for thinking but say no length.
    var thinkingTokenBudget: String = ""
    // Decode-verify every row of each draft block. A MoE model's greedy and seeded outputs
    // then repeat run to run like a dense model's, at some decode speed. Off leaves the
    // engine's learned verify budget.
    var verifyRowsAll: Bool = false
    // An additional API model name (e.g. qwen27) so client configs stay short and stable across
    // quants. It names this model, so it swaps with the profile like the serve fields. Setting a
    // name IS choosing the name to serve under: responses report it (session 12 -- no toggle).
    var servedModelName: String = ""
    // The arch-specific memory knobs: PLE and sparse-KV belong to Qwen3.8-Flash-Next GGUFs, expert
    // slots to MoE rows. The Model tab shows only what the selected model has, and the launch path
    // clears the rest, so a typed value never reaches a model without that memory.
    var pleMemory: String = ""
    var expertMemory: String = ""
    var sparseKvMemory: String = ""
    // Read a PLE model's streamed-table rows through the macOS file cache (serve
    // --ple-file-cache): "off" / "auto" / "on", "auto" the engine's default since 1.8.1 (an
    // MLX checkpoint's table on a Mac of 48 GB or more while its file cache is above its
    // floor; off elsewhere). Same streamed_table gate as pleMemory (ple_table before engine 1.9.3).
    var pleFileCache: String = "auto"
    // Read a MoE model's streamed-expert reads through the macOS file cache while memory
    // pressure is normal (serve --expert-file-cache, engine 1.9.1): "off" / "on", "off" the
    // engine default -- on keeps expert-file pages as reclaimable cache outside --max-memory,
    // so a recently-read expert costs no SSD read. Same experts gate as expertMemory.
    var expertFileCache: String = "off"
    // How this model's weights load (serve --weights): "original" as the files store it, "auto"
    // lets the engine Q8_0 the BF16/F16 projections, experts and head. "original" is the engine
    // default, so buildArguments passes the flag only on "auto". A property of the model's files,
    // so it rides the profile.
    var weights: String = "original"
    // Recurrent-state precision of running requests (serve --state-format, fp32|bf16; bf16 halves
    // each state). fp32 is the engine default → flag only on bf16. Needs a recurrent-state model;
    // the Model tab gates the field on the engine fact and the launch path clears it otherwise.
    var stateFormat: String = "fp32"
    // Recurrent-state precision of SSD-cACHED states (serve --cached-states, int8|exact; exact
    // restores bit-for-bit at more cache space). int8 is the engine default → flag only on exact.
    // Same recurrent-state gate as stateFormat.
    var cachedStates: String = "int8"
    // Activation precision (serve --activations): "" = the engine's per-family default (bf16 for
    // Inkling-2 since engine 1.9.3; auto elsewhere), auto rounds to
    // 8-bit where the GPU is faster, bf16 keeps bf16 for evaluations/parity. The engine default
    // is a model fact, so this rides the profile.
    var activations: String = ""
    // Text that closes thinking when thinkingTokenBudget runs out (serve --thinking-end-text),
    // e.g. a sentence turning to the answer then </think>. "" = the chat template's own close.
    // Pairs with thinkingTokenBudget, so it rides the profile.
    var thinkingEndText: String = ""
    // Never end a reply inside its opening thinking block (serve --strict-thinking): while a
    // request's thinking is open, a stop token cannot end the output. "off" / "auto" / "on",
    // "off" the engine's default; auto holds only the requests that offer tools. A
    // thinking-request guard like thinkingTokenBudget, so it rides the profile; the Model tab
    // shows it only where the model's chat format switches reasoning by prompt (the engine's
    // families command does not report that fact -- see capabilityFlags).
    var strictThinking: String = "off"
    // A local PEFT LoRA adapter directory (launcher serve --lora, engine 1.8.1): applied at
    // runtime without changing the base weights. Blank is none (the engine default). Model-
    // specific like loopAdapter -- an adapter names a target -- so it rides the profile.
    var loraDir: String = ""
    // A looped-Qwen4 adapter's folder (serve --loop-adapter, engine 1.7.8): local, or a Hub
    // repository as OWNER/REPO:FOLDER, running its named loop over a Qwen4-35B-A3B target.
    // Blank is none (the engine default). Model-specific like the rest of the profile, and the
    // launch path clears it for a model whose family does not run loops.
    var loopAdapter: String = ""
    // Engine-wide network and cache options (GLOBAL, not per-model -- the opposite of the memory
    // knobs above). They describe the server, not a model, so they stay in RunConfig and never
    // ride into a ModelProfile. Each surfaces a serve flag the app did not pass before; the
    // set grew with the engine (last addition: --cache-history-spacing in 1.7.6).
    // Extra HTTP Host names to accept (repeatable --allowed-host), beyond the LAN address the
    // app auto-adds when Serve on LAN is on. Fixes the Docker case: add host.docker.internal so a
    // container can reach the endpoint by that name. Empty entries are dropped at launch.
    var allowedHosts: [String] = []
    // Origins allowed to call the API from a browser/webview (repeatable --allowed-origin),
    // e.g. tauri://localhost or "*". Empty entries are dropped at launch.
    var allowedOrigins: [String] = []
    // A shared secret the engine requires as a bearer token / x-api-key. SECRET: it reaches the
    // engine only through the SPLASH_API_KEY environment variable, never on its command line
    // (argv is world-readable via `ps`). Empty means no key is required (the engine default).
    var apiKey: String = ""
    // The most the SSD cache writes in a day (e.g. 200G); once spent it keeps to memory until it
    // refills. Blank leaves the engine default (0, no limit). The engine refuses it with the cache
    // off, so buildArguments passes it only when a cache quota is in effect.
    var maxCacheDiskWrites: String = ""
    // Where --persistent-cache keeps its files. Blank leaves the engine default
    // (~/Library/Caches/Splash/prefix-cache). The engine refuses it without persistence, so
    // buildArguments passes it only when persistentCache is on.
    var cacheDir: String = ""
    // How far apart the SSD cache writes the points of a conversation's earlier turns once it
    // goes on (serve --cache-history-spacing), e.g. 8K or 16K tokens. Blank leaves the engine
    // default (8K). The engine refuses a non-default spacing with the tier off, so
    // buildArguments passes it only when a cache quota is in effect.
    var cacheHistorySpacing: String = ""
    // The share of the time the engine keeps the GPU at work (serve --gpu-share, engine
    // 1.8.1): 50 to 100, 100 the default (no pauses). Below 100 each command owes a pause,
    // so the GPU draws less power and the fans may slow while answers come about that much
    // slower. Engine-wide like decodeShare, so it stays in RunConfig.
    var gpuShare: Int = 100
    // ── Schema 10: the full-exposure pass. Every remaining serve option as of engine 1.7.4,
    // split by the
    // (b)/(c) ownership rule: what describes a model rides the profile (weights, stateFormat,
    // cachedStates, activations, thinkingEndText -- below with the other per-model fields); what
    // describes the server stays here.
    // Serve-default sampling for requests that name none (repeatable --sampling-default
    // NAME=VALUE; NAME is one of the engine's seven SAMPLING_FIELDS). Empty entries dropped at
    // launch. The app's five sampling fields mirror their names here on every UI-driven edit
    // (AppModel.syncSamplingDefaults); other names stay manual.
    var samplingDefaults: [String] = []
    // The effort of EVERY request whatever it asks (serve --reasoning-effort). "" = off. The
    // engine mutually excludes it with --default-reasoning-effort, so when this is set
    // buildArguments suppresses the default-effort flag instead of letting the serve refuse to
    // start. Unset leaves each request's own effort (or the default flag's).
    var reasoningEffortOverride: String = ""
    // A Jinja chat template that renders every request in place of the model's own, read once at
    // serve start (serve --chat-template-file). Blank = the model's. A server-wide override, so
    // it does not ride the profile -- but it must be cleared with the rest when it goes blank.
    var chatTemplateFile: String = ""
    // HTTP request body cap (serve --max-request-size, e.g. 128M). Blank = engine default (128M).
    var maxRequestSize: String = ""
    // Most resized pixels per image (serve --max-image-pixels). Blank = engine default. Acts on
    // vision models only; inert elsewhere, so it is not arch-gated.
    var maxImagePixels: String = ""
    // Time before a queued/in-flight request 504s (serve --request-timeout, e.g. 30m). Blank = none.
    var requestTimeout: String = ""
    // Grace for running requests on stop (serve --shutdown-timeout; seconds or s, max 15; 0/off
    // ends at once). Blank = engine default (5s).
    var shutdownTimeout: String = ""
    // Requests admitted at once, running or waiting; more get 503 (serve --queue-size). Explicit
    // values are 1–3000 since engine 1.9.3. Blank = Auto -- twice maxConcurrentRequests, at least 32.
    var queueSize: String = ""
    // Requests the engine runs at once, 1–64 since engine 1.9.1 (was 1–8). Blank = 4.
    var maxConcurrentRequests: String = ""
    // Prefill on the GPU alone (serve --disable-ane). Acts on dense models' long prompts only;
    // inert elsewhere. The engine refuses it together with recalibrateANE.
    var disableANE: Bool = false
    // Recalibrate the ANE's share of long prompts at this start instead of the kept one
    // (serve --recalibrate-ane). buildArguments drops it when disableANE is on.
    var recalibrateANE: Bool = false
    // Let the Mac sleep while requests run (serve --allow-idle-sleep). Off keeps it awake.
    var allowIdleSleep: Bool = false
    // nil = a pre-versioning config (pre-1.0 Splashpad or hand-edited): the migration ladder
    // reads it as 1 and brings it current. The decoder must keep an absent key nil --
    // substituting a stored default here would make the ladder's `?? 1` guards dead and
    // keyless configs would skip migrations 2–6.
    var schemaVersion: Int?

    // The memberwise initializer goes away with any custom initializer; defaults below back missing keys.
    init() {}

    // Explicit decoder: a config.json written by an older build lacks the fields added since,
    // and the synthesized one throws on a missing key, which would drop the whole config --
    // per-model profiles with it -- back to factory defaults.
    enum CodingKeys: String, CodingKey {
        case modelID, port, auto, maxContext, maxMemory, kvFormat, maxCacheDisk
        case languageOnly, decodeShare, showWebUI, lanAccess, defaultReasoningEffort
        case idleRelease, persistentCache, offline, thinkingTokenBudget, verifyRowsAll
        case servedModelName, pleMemory, expertMemory, sparseKvMemory, pleFileCache, expertFileCache
        case allowedHosts, allowedOrigins, apiKey, maxCacheDiskWrites, cacheDir, cacheHistorySpacing
        case samplingDefaults, reasoningEffortOverride, chatTemplateFile
        case maxRequestSize, maxImagePixels, requestTimeout, shutdownTimeout
        case decodeGap, queueSize, maxConcurrentRequests, disableANE, recalibrateANE, allowIdleSleep, gpuShare
        case weights, stateFormat, cachedStates, activations, thinkingEndText
        case strictThinking, loopAdapter, loraDir
        case schemaVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RunConfig()
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID) ?? d.modelID
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? d.auto
        maxContext = try c.decodeIfPresent(String.self, forKey: .maxContext) ?? d.maxContext
        maxMemory = try c.decodeIfPresent(String.self, forKey: .maxMemory) ?? d.maxMemory
        kvFormat = try c.decodeIfPresent(String.self, forKey: .kvFormat) ?? d.kvFormat
        maxCacheDisk = try c.decodeIfPresent(String.self, forKey: .maxCacheDisk) ?? d.maxCacheDisk
        languageOnly = try c.decodeIfPresent(Bool.self, forKey: .languageOnly) ?? d.languageOnly
        decodeShare = try c.decodeIfPresent(Double.self, forKey: .decodeShare) ?? d.decodeShare
        showWebUI = try c.decodeIfPresent(Bool.self, forKey: .showWebUI) ?? d.showWebUI
        lanAccess = try c.decodeIfPresent(Bool.self, forKey: .lanAccess) ?? d.lanAccess
        defaultReasoningEffort = try c.decodeIfPresent(String.self, forKey: .defaultReasoningEffort)
            ?? d.defaultReasoningEffort
        idleRelease = try c.decodeIfPresent(String.self, forKey: .idleRelease) ?? d.idleRelease
        persistentCache = try c.decodeIfPresent(Bool.self, forKey: .persistentCache) ?? d.persistentCache
        offline = try c.decodeIfPresent(Bool.self, forKey: .offline) ?? d.offline
        thinkingTokenBudget = try c.decodeIfPresent(String.self, forKey: .thinkingTokenBudget)
            ?? d.thinkingTokenBudget
        verifyRowsAll = try c.decodeIfPresent(Bool.self, forKey: .verifyRowsAll) ?? d.verifyRowsAll
        servedModelName = try c.decodeIfPresent(String.self, forKey: .servedModelName) ?? d.servedModelName
        pleMemory = try c.decodeIfPresent(String.self, forKey: .pleMemory) ?? d.pleMemory
        expertMemory = try c.decodeIfPresent(String.self, forKey: .expertMemory) ?? d.expertMemory
        sparseKvMemory = try c.decodeIfPresent(String.self, forKey: .sparseKvMemory) ?? d.sparseKvMemory
        pleFileCache = try decodeMode(c, .pleFileCache, legacyTrue: "on", legacyFalse: "auto",
                                      fallback: d.pleFileCache)
        expertFileCache = try c.decodeIfPresent(String.self, forKey: .expertFileCache)
            ?? d.expertFileCache
        allowedHosts = try c.decodeIfPresent([String].self, forKey: .allowedHosts) ?? d.allowedHosts
        allowedOrigins = try c.decodeIfPresent([String].self, forKey: .allowedOrigins) ?? d.allowedOrigins
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? d.apiKey
        maxCacheDiskWrites = try c.decodeIfPresent(String.self, forKey: .maxCacheDiskWrites)
            ?? d.maxCacheDiskWrites
        cacheDir = try c.decodeIfPresent(String.self, forKey: .cacheDir) ?? d.cacheDir
        cacheHistorySpacing = try c.decodeIfPresent(String.self, forKey: .cacheHistorySpacing)
            ?? d.cacheHistorySpacing
        samplingDefaults = try c.decodeIfPresent([String].self, forKey: .samplingDefaults) ?? d.samplingDefaults
        reasoningEffortOverride = try c.decodeIfPresent(String.self, forKey: .reasoningEffortOverride)
            ?? d.reasoningEffortOverride
        chatTemplateFile = try c.decodeIfPresent(String.self, forKey: .chatTemplateFile) ?? d.chatTemplateFile
        maxRequestSize = try c.decodeIfPresent(String.self, forKey: .maxRequestSize) ?? d.maxRequestSize
        maxImagePixels = try c.decodeIfPresent(String.self, forKey: .maxImagePixels) ?? d.maxImagePixels
        requestTimeout = try c.decodeIfPresent(String.self, forKey: .requestTimeout) ?? d.requestTimeout
        shutdownTimeout = try c.decodeIfPresent(String.self, forKey: .shutdownTimeout) ?? d.shutdownTimeout
        queueSize = try c.decodeIfPresent(String.self, forKey: .queueSize) ?? d.queueSize
        maxConcurrentRequests = try c.decodeIfPresent(String.self, forKey: .maxConcurrentRequests)
            ?? d.maxConcurrentRequests
        decodeGap = try c.decodeIfPresent(String.self, forKey: .decodeGap) ?? d.decodeGap
        disableANE = try c.decodeIfPresent(Bool.self, forKey: .disableANE) ?? d.disableANE
        recalibrateANE = try c.decodeIfPresent(Bool.self, forKey: .recalibrateANE) ?? d.recalibrateANE
        allowIdleSleep = try c.decodeIfPresent(Bool.self, forKey: .allowIdleSleep) ?? d.allowIdleSleep
        gpuShare = try c.decodeIfPresent(Int.self, forKey: .gpuShare) ?? d.gpuShare
        weights = try c.decodeIfPresent(String.self, forKey: .weights) ?? d.weights
        stateFormat = try c.decodeIfPresent(String.self, forKey: .stateFormat) ?? d.stateFormat
        cachedStates = try c.decodeIfPresent(String.self, forKey: .cachedStates) ?? d.cachedStates
        activations = try c.decodeIfPresent(String.self, forKey: .activations) ?? d.activations
        thinkingEndText = try c.decodeIfPresent(String.self, forKey: .thinkingEndText) ?? d.thinkingEndText
        strictThinking = try decodeMode(c, .strictThinking, legacyTrue: "on", legacyFalse: "off",
                                        fallback: d.strictThinking)
        loopAdapter = try c.decodeIfPresent(String.self, forKey: .loopAdapter) ?? d.loopAdapter
        loraDir = try c.decodeIfPresent(String.self, forKey: .loraDir) ?? d.loraDir
        // No `?? d.schemaVersion` on purpose: an absent key stays nil (pre-versioning), which
        // is what lets the migration ladder's `?? 1` guards fire for keyless configs.
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
    }

    static func isAuto(_ value: String) -> Bool {
        let v = value.lowercased()
        return v == "auto" || v.isEmpty
    }

    // Resolves what actually launches. Auto on: the covered fields come from the profile (or
    // Splash's own sizing for a custom ID), the SSD cache stays the engine's, typed values stay saved.
    // Auto off: a field still reading "auto" (the pre-switch spelling) falls back to the profile, so
    // SplashServer never sees "auto" for --kv-format.
    func effective(using profile: AutoProfile?) -> RunConfig {
        var out = self
        if auto {
            if let p = profile {
                out.maxContext = String(p.contextTokens)
                out.maxMemory = String(p.maxMemoryBytes)
                out.kvFormat = p.kvFormat
            } else {
                out.maxContext = "auto"
                out.maxMemory = "auto"
                if Self.isAuto(out.kvFormat) { out.kvFormat = "bf16" }
            }
            out.maxCacheDisk = "auto"
            return out
        }
        if let p = profile {
            if Self.isAuto(maxContext) { out.maxContext = String(p.contextTokens) }
            if Self.isAuto(maxMemory) { out.maxMemory = String(p.maxMemoryBytes) }
            if Self.isAuto(kvFormat) { out.kvFormat = p.kvFormat }
        } else if Self.isAuto(kvFormat) {
            out.kvFormat = "bf16"
        }
        return out
    }

    // Launch-copy policy: memory knobs the selected arch lacks are dropped, so the engine never
    // sees them for a model that cannot use them. The saved config keeps the typed values.
    // The schema-10 state precisions join the clear: without a recurrent state the engine's own
    // defaults are what a model runs, so the fields reset to those rather than ride as no-ops.
    // Schema 11 joins too: the two engine-1.7.8 options each act on one family fact, so a stale
    // value must not ride to a model whose family lacks it. Schema 13 (engine 1.8.0): pleFileCache
    // joins the ple gate, and a stale nvfp4 kv-format resets to Auto for a family that was never
    // trained with it (the engine's own refusal names the families that take it). Schema 14
    // (engine 1.8.1): the two cleared fields became mode strings, so they reset to their own
    // defaults ("auto" / "off") rather than riding a stale mode. Schema 15 (engine 1.9.1):
    // expertFileCache joins the expert gate, and a stale q4_gs32_zpf16 kv-format resets to Auto
    // for a family that was never trained with it.
    mutating func clearingUnsupportedMemoryKnobs(forModelID id: String) {
        let k = CatalogModel.memoryKnobs(forID: id)
        if !k.ple { pleMemory = ""; pleFileCache = "auto" }
        if !k.expert { expertMemory = ""; expertFileCache = "off" }
        if !k.sparseKv { sparseKvMemory = "" }
        if !k.state { stateFormat = "fp32"; cachedStates = "int8" }
        if !k.nvfp4, kvFormat == "nvfp4" { kvFormat = "auto" }
        if !k.q4, kvFormat == "q4_gs32_zpf16" { kvFormat = "auto" }
        let caps = CatalogModel.capabilityFlags(forModelID: id)
        if !caps.strictThinking { strictThinking = "off" }
        if !caps.loops { loopAdapter = "" }
    }
}

// Schema 14 turned two booleans (--ple-file-cache, --strict-thinking) into mode strings; a
// config written before that carries a JSON boolean under the key, which decoding as a String
// would throw on -- dropping the whole config to factory. This maps the legacy values onto the
// modes: an untouched false meant "the engine's default", which for --ple-file-cache 1.8.1
// flipped off→auto, while --strict-thinking's default stayed off.
fileprivate func decodeMode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K,
                                          legacyTrue: String, legacyFalse: String,
                                          fallback: String) throws -> String {
    if let s = try? c.decode(String.self, forKey: key) { return s }
    if let b = try? c.decode(Bool.self, forKey: key) { return b ? legacyTrue : legacyFalse }
    return fallback
}

// The app's shipped starting point is each catalog row's card or engine-family sampling.
// These values reach Splash through the client configs the Provider tab writes -- the app
// itself sends no requests.
struct SamplingDefaults: Codable, Equatable {
    var temperature: Double = 1.0
    var topP: Double = 0.95
    var topK: Int = 20
    // Engine 1.5.0 accepts and applies both (server/frontend.py SAMPLING_NUMBERS); only
    // logit_bias is refused. The Qwen card asks presence 1.5 with thinking off; Bonsai 2's
    // card asks min_p 0.05 in thinking mode, Bonsai 2.5's asks 0.0 in both modes.
    var presencePenalty: Double = 0
    var minP: Double = 0
    var seed: UInt64? = nil
    var reasoningEffort: String? = nil

    init() {}

    // The model card's thinking-mode set (the catalog's cards publish the same defaults).
    mutating func applyCard(_ e: CatalogModel) {
        temperature = e.cardTemperature
        topP = e.cardTopP
        topK = e.cardTopK
        presencePenalty = e.cardPresencePenalty
        minP = e.cardMinP
    }

    mutating func applyCardOff(_ e: CatalogModel) {
        temperature = e.cardOffTemperature
        topP = e.cardOffTopP
        topK = e.cardOffTopK
        presencePenalty = e.cardOffPresencePenalty
        minP = e.cardOffMinP
    }

    // Tolerant decoder (the Codable trap): configs saved before presencePenalty/minP existed
    // must decode with them defaulted, not throw.
    enum CodingKeys: String, CodingKey {
        case temperature, topP, topK, presencePenalty, minP, seed, reasoningEffort
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SamplingDefaults()
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? d.temperature
        topP = try c.decodeIfPresent(Double.self, forKey: .topP) ?? d.topP
        topK = try c.decodeIfPresent(Int.self, forKey: .topK) ?? d.topK
        presencePenalty = try c.decodeIfPresent(Double.self, forKey: .presencePenalty) ?? d.presencePenalty
        minP = try c.decodeIfPresent(Double.self, forKey: .minP) ?? d.minP
        seed = try c.decodeIfPresent(UInt64.self, forKey: .seed)
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort)
    }
}

// What one model keeps its settings as, so switching models in the picker swaps each model's own
// sampling and serve fields back in. `reasoningEffort` lives in `sampling`; applying a profile also
// mirrors it into `run.defaultReasoningEffort`, which is the serve flag.
struct ModelProfile: Codable, Equatable {
    var sampling = SamplingDefaults()
    var auto: Bool = true
    var maxContext: String = "auto"
    var maxMemory: String = "auto"
    var kvFormat: String = "auto"
    var languageOnly = false
    // The served API name names this model, so it belongs to the profile: switching models
    // must not carry "qwen27" over to a different model's client configs.
    var servedModelName: String = ""
    // The arch-specific memory knobs and the two serve-wide guards used to be global; they are
    // per-model now, so a value typed for one model does not ride over to another on a switch.
    var pleMemory: String = ""
    var expertMemory: String = ""
    var sparseKvMemory: String = ""
    var pleFileCache: String = "auto"
    var expertFileCache: String = "off"
    var thinkingTokenBudget: String = ""
    var verifyRowsAll: Bool = false
    // Schema-10 model-shape fields (see RunConfig for what each flag means): how the weights
    // load, the two recurrent-state precisions, activation precision, and the thinking-end text.
    var weights: String = "original"
    var stateFormat: String = "fp32"
    var cachedStates: String = "int8"
    var activations: String = ""
    var thinkingEndText: String = ""
    // Schema 11 (engine 1.7.8): the finish-thinking guard and the loop adapter -- see RunConfig.
    // Schema 14 (engine 1.8.1): the guard became a mode string, and the LoRA adapter directory
    // joined as a model-specific field.
    var strictThinking: String = "off"
    var loopAdapter: String = ""
    var loraDir: String = ""

    // Tolerant decoder (the Codable trap): profiles saved before `auto` existed must decode
    // with it at its default, not throw -- a nested failure drops the whole config to factory.
    init() {}

    init(sampling: SamplingDefaults, auto: Bool, maxContext: String,
         maxMemory: String, kvFormat: String, languageOnly: Bool,
         servedModelName: String,
         pleMemory: String, expertMemory: String, sparseKvMemory: String,
         pleFileCache: String, expertFileCache: String,
         thinkingTokenBudget: String, verifyRowsAll: Bool,
         weights: String, stateFormat: String, cachedStates: String,
         activations: String, thinkingEndText: String,
         strictThinking: String, loopAdapter: String, loraDir: String) {
        self.sampling = sampling
        self.auto = auto
        self.maxContext = maxContext
        self.maxMemory = maxMemory
        self.kvFormat = kvFormat
        self.languageOnly = languageOnly
        self.servedModelName = servedModelName
        self.pleMemory = pleMemory
        self.expertMemory = expertMemory
        self.sparseKvMemory = sparseKvMemory
        self.pleFileCache = pleFileCache
        self.expertFileCache = expertFileCache
        self.thinkingTokenBudget = thinkingTokenBudget
        self.verifyRowsAll = verifyRowsAll
        self.weights = weights
        self.stateFormat = stateFormat
        self.cachedStates = cachedStates
        self.activations = activations
        self.thinkingEndText = thinkingEndText
        self.strictThinking = strictThinking
        self.loopAdapter = loopAdapter
        self.loraDir = loraDir
    }

    enum CodingKeys: String, CodingKey {
        case sampling, auto, maxContext, maxMemory, kvFormat, languageOnly
        case servedModelName
        case pleMemory, expertMemory, sparseKvMemory, pleFileCache, expertFileCache, thinkingTokenBudget, verifyRowsAll
        case weights, stateFormat, cachedStates, activations, thinkingEndText
        case strictThinking, loopAdapter, loraDir
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ModelProfile()
        sampling = try c.decodeIfPresent(SamplingDefaults.self, forKey: .sampling) ?? d.sampling
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? d.auto
        maxContext = try c.decodeIfPresent(String.self, forKey: .maxContext) ?? d.maxContext
        maxMemory = try c.decodeIfPresent(String.self, forKey: .maxMemory) ?? d.maxMemory
        kvFormat = try c.decodeIfPresent(String.self, forKey: .kvFormat) ?? d.kvFormat
        languageOnly = try c.decodeIfPresent(Bool.self, forKey: .languageOnly) ?? d.languageOnly
        servedModelName = try c.decodeIfPresent(String.self, forKey: .servedModelName) ?? d.servedModelName
        pleMemory = try c.decodeIfPresent(String.self, forKey: .pleMemory) ?? d.pleMemory
        expertMemory = try c.decodeIfPresent(String.self, forKey: .expertMemory) ?? d.expertMemory
        sparseKvMemory = try c.decodeIfPresent(String.self, forKey: .sparseKvMemory) ?? d.sparseKvMemory
        pleFileCache = try decodeMode(c, .pleFileCache, legacyTrue: "on", legacyFalse: "auto",
                                      fallback: d.pleFileCache)
        expertFileCache = try c.decodeIfPresent(String.self, forKey: .expertFileCache)
            ?? d.expertFileCache
        thinkingTokenBudget = try c.decodeIfPresent(String.self, forKey: .thinkingTokenBudget) ?? d.thinkingTokenBudget
        verifyRowsAll = try c.decodeIfPresent(Bool.self, forKey: .verifyRowsAll) ?? d.verifyRowsAll
        weights = try c.decodeIfPresent(String.self, forKey: .weights) ?? d.weights
        stateFormat = try c.decodeIfPresent(String.self, forKey: .stateFormat) ?? d.stateFormat
        cachedStates = try c.decodeIfPresent(String.self, forKey: .cachedStates) ?? d.cachedStates
        activations = try c.decodeIfPresent(String.self, forKey: .activations) ?? d.activations
        thinkingEndText = try c.decodeIfPresent(String.self, forKey: .thinkingEndText) ?? d.thinkingEndText
        strictThinking = try decodeMode(c, .strictThinking, legacyTrue: "on", legacyFalse: "off",
                                        fallback: d.strictThinking)
        loopAdapter = try c.decodeIfPresent(String.self, forKey: .loopAdapter) ?? d.loopAdapter
        loraDir = try c.decodeIfPresent(String.self, forKey: .loraDir) ?? d.loraDir
    }

    // Snapshot of the live settings, for archiving the model you are switching away from.
    static func snapshot(of config: AppConfig) -> ModelProfile {
        ModelProfile(sampling: config.sampling, auto: config.run.auto,
                     maxContext: config.run.maxContext,
                     maxMemory: config.run.maxMemory, kvFormat: config.run.kvFormat,
                     languageOnly: config.run.languageOnly,
                     servedModelName: config.run.servedModelName,
                     pleMemory: config.run.pleMemory,
                     expertMemory: config.run.expertMemory,
                     sparseKvMemory: config.run.sparseKvMemory,
                     pleFileCache: config.run.pleFileCache,
                     expertFileCache: config.run.expertFileCache,
                     thinkingTokenBudget: config.run.thinkingTokenBudget,
                     verifyRowsAll: config.run.verifyRowsAll,
                     weights: config.run.weights,
                     stateFormat: config.run.stateFormat,
                     cachedStates: config.run.cachedStates,
                     activations: config.run.activations,
                     thinkingEndText: config.run.thinkingEndText,
                     strictThinking: config.run.strictThinking,
                     loopAdapter: config.run.loopAdapter,
                     loraDir: config.run.loraDir)
    }
}

// What Splash actually granted a custom model (no app-side profile): the window and memory
// budget from /status, shown as Auto's values on the next launch without waiting for a serve.
struct GrantedSettings: Codable, Equatable {
    var contextTokens: Int
    var memoryBytes: Int
}

// A model the user keeps in the picker: a saved Hub ID or a local GGUF/MLX file. The id IS the
// model ID the app already flows everywhere -- profile key, picker selection, client configs --
// so per-model settings keep working without special cases. Local entries carry the paths as
// plain strings: the app is not sandboxed, so no bookmarks.
struct SavedModel: Codable, Identifiable, Equatable {
    var id: String = ""         // "owner/repo[:variant]" or "local/<name>[:variant]"
    var label: String = ""      // picker display name
    var path: String = ""     // "" = Hub entry; else local GGUF file or model directory
    var mmproj: String = ""   // local only, optional vision projector file
    var isLocal: Bool { !path.isEmpty }

    init() {}

    init(id: String, label: String, path: String = "", mmproj: String = "") {
        self.id = id
        self.label = label
        self.path = path
        self.mmproj = mmproj
    }

    enum CodingKeys: String, CodingKey {
        case id, label, path, mmproj
    }

    // Tolerant decoder (the Codable trap): it applies per element, so one entry written by a
    // future build must not throw the whole saved list -- and with it the config -- to factory.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        mmproj = try c.decodeIfPresent(String.self, forKey: .mmproj) ?? ""
    }

    // Mirrors the engine's parse_model_id (server/serve_options.py): owner/repo[:variant],
    // segments of [A-Za-z0-9._-] starting and ending alphanumeric-or-underscore (repo ≤ 96,
    // variant ≤ 64), no "--" or ".." and no ".git" ending in the repo part, ".." refused in
    // the variant too. The engine never contacts a local/ owner, but the shape still applies.
    static func validID(_ id: String) -> Bool {
        var repo = id
        var variant: String?
        if let colon = id.firstIndex(of: ":") {
            repo = String(id[id.startIndex..<colon])
            variant = String(id[id.index(after: colon)...])
        }
        let segs = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard segs.count == 2,
              isRepoSegment(String(segs[0]), maxCount: nil),
              isRepoSegment(String(segs[1]), maxCount: 96),
              !repo.contains("--"), !repo.contains(".."), !repo.hasSuffix(".git")
        else { return false }
        if let v = variant {
            guard v.count >= 1, v.count <= 64, !v.contains(".."), isVariantSegment(v) else { return false }
        }
        return true
    }

    private static func isRepoSegment(_ s: String, maxCount: Int?) -> Bool {
        guard !s.isEmpty, s.count <= (maxCount ?? Int.max) else { return false }
        guard isSegmentEdge(s.first!), isSegmentEdge(s.last!) else { return false }
        return s.allSatisfy { isSegmentMiddle($0) }
    }

    // Variants start alphanumeric (no leading underscore) and may end on any middle char.
    private static func isVariantSegment(_ s: String) -> Bool {
        guard let first = s.first, first.isASCII, first.isLetter || first.isNumber else { return false }
        return s.allSatisfy { isSegmentMiddle($0) }
    }

    private static func isSegmentEdge(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || c == "_")
    }

    private static func isSegmentMiddle(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || c == "." || c == "_" || c == "-")
    }

    // Drops a trailing ".gguf" extension (case-insensitive) from a file name; shared by
    // localID and the config importer's labels so both agree on what a model is called.
    static func stripGGUF(_ name: String) -> String {
        name.lowercased().hasSuffix(".gguf") ? String(name.dropLast(".gguf".count)) : name
    }

    // The auto API ID for a local file or directory: local/<name>[:variant], sanitized to the
    // repo-ID shape. The variant is the part after the last "-" when it reads like a quant name
    // (no lowercase, with a digit or underscore), e.g. UD-IQ3_XXS's IQ3_XXS.
    static func localID(forPath path: String) -> String {
        var name = stripGGUF((path as NSString).lastPathComponent)
        var variant = ""
        if let dash = name.lastIndex(of: "-") {
            let tail = String(name[name.index(after: dash)...])
            if tail.count >= 2, !tail.contains(where: \.isLowercase),
               tail.contains(where: \.isNumber) || tail.contains("_"),
               isVariantSegment(tail) {
                variant = tail
                name = String(name[..<dash])
            }
        }
        let clean = sanitizeSegment(name)
        let base = clean.isEmpty ? "model" : clean
        return "local/\(base)" + (variant.isEmpty ? "" : ":\(variant)")
    }

    // Keeps [A-Za-z0-9._-], maps everything else to "-", collapses runs of "-" and ".", trims to
    // an alphanumeric-or-underscore on both ends, and drops a ".git" ending -- the exact refusals
    // validID checks, so a sanitized segment is always a valid repo segment.
    static func sanitizeSegment(_ s: String) -> String {
        var out = ""
        for c in s {
            let mapped = isSegmentMiddle(c) ? c : "-"
            if (mapped == "-" || mapped == ".") && out.last == mapped { continue }
            out.append(mapped)
        }
        while let f = out.first, !isSegmentEdge(f) { out.removeFirst() }
        while let l = out.last, !isSegmentEdge(l) { out.removeLast() }
        if out.hasSuffix(".git") {
            out = String(out.dropLast(4))
            while let l = out.last, !isSegmentEdge(l) { out.removeLast() }
        }
        return out
    }
}

struct AppConfig: Codable, Equatable {
    var run = RunConfig()
    var sampling = SamplingDefaults()
    // Archive of per-model settings, keyed by the full model ID including its `:variant` (part of
    // Splash's selection-link name, so never strip it). The live editing state stays in `sampling`/`run`.
    var modelProfiles: [String: ModelProfile] = [:]
    var grantedAuto: [String: GrantedSettings] = [:]
    // The user's kept models shown under "Saved" in the picker: saved Hub IDs and local
    // files, in the order added (see SavedModel). Removing an entry keeps its profile.
    var savedModels: [SavedModel] = []
    var engineVersionOverride: String = ""
    var engineURLOverride: String = ""
    var engineSHA256Override: String = ""
    var checkEngineUpdate: Bool = true
    // Which build to run: the compiled-in pin, the newest release, or a hand-set pin. The override
    // fields above are the custom pin; they decode in every mode so a switch back restores them.
    var engineMode: EngineMode = .pinned
    // Launch = start: serves the saved model on the saved port without a click. Skips when
    // something already owns the port (the adopt path wins), or when SPLASHGUI_TEST is set.
    var startOnLaunch: Bool = false
    // Session logging via the fronting proxy. Applies on the next Start: the proxy can only
    // take the public port while the app launches the serve itself. LAN clients are piped but
    // NOT recorded unless loggingLanClients is on.
    var loggingEnabled: Bool = false
    var loggingLanClients: Bool = false
    var loggingRetentionDays: Int = 90
    // Performance samples ride the existing /status poll (no extra requests). The interval is
    // in seconds and the poll ticks once a second; 1/5/10 are the offered choices.
    var performanceLoggingEnabled: Bool = false
    var performanceLogInterval: Int = 5
    // Hardware stats (macmon module) -- OFF by default and never auto-installed: flipping this
    // true only ever comes from the Status tab's Enable/Install button, which is the consent
    // action (see Macmon.swift's OPTIONAL MODULE rule). Launching with it true re-starts the
    // sampler from an already-installed binary; it cannot download.
    var hardwareStatsEnabled: Bool = false
    // Taskbar widget (menu bar readout) -- OFF by default. Display-only: the widget reads
    // AppModel state and HardwareSampler but can never launch or install macmon (the hardware
    // section stays gated on the Status tab's consent path). `taskbarStats` is the Set of stat
    // ids shown in the compact menu-bar TITLE; every stat NOT in it lives in the drop-down, so
    // no stat is ever hidden entirely. The two lights (serve + memory pressure) are always shown
    // and are not part of this set. Stats are toggled in groups (TaskbarStat.barGroups) -- a pair
    // is stored as both ids present or both absent. Absent = the small default bar set (the master
    // flag is the off switch).
    var taskbarEnabled: Bool = false
    var taskbarStats: Set<String> = Set(TaskbarStat.defaultBar.map { $0.rawValue })

    init() {}

    // Explicit decoder so an older config.json (written before a field existed) still loads with
    // that field at its default. The synthesized one throws on a missing key, which would drop
    // the whole config back to factory defaults and lose the user's settings.
    enum CodingKeys: String, CodingKey {
        case run, sampling, modelProfiles, grantedAuto, savedModels
        case engineVersionOverride, engineURLOverride, engineSHA256Override, checkEngineUpdate
        case engineMode
        case startOnLaunch
        case loggingEnabled, loggingLanClients, loggingRetentionDays
        case performanceLoggingEnabled, performanceLogInterval
        case hardwareStatsEnabled
        case taskbarEnabled, taskbarStats
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        run = try c.decodeIfPresent(RunConfig.self, forKey: .run) ?? RunConfig()
        sampling = try c.decodeIfPresent(SamplingDefaults.self, forKey: .sampling) ?? SamplingDefaults()
        modelProfiles = try c.decodeIfPresent([String: ModelProfile].self, forKey: .modelProfiles) ?? [:]
        grantedAuto = try c.decodeIfPresent([String: GrantedSettings].self, forKey: .grantedAuto) ?? [:]
        savedModels = try c.decodeIfPresent([SavedModel].self, forKey: .savedModels) ?? []
        engineVersionOverride = try c.decodeIfPresent(String.self, forKey: .engineVersionOverride) ?? ""
        engineURLOverride = try c.decodeIfPresent(String.self, forKey: .engineURLOverride) ?? ""
        engineSHA256Override = try c.decodeIfPresent(String.self, forKey: .engineSHA256Override) ?? ""
        checkEngineUpdate = try c.decodeIfPresent(Bool.self, forKey: .checkEngineUpdate) ?? true
        // Decoded as a string and mapped, never as the enum directly: a value written by a
        // future build must fall back to .pinned, not throw and drop the whole config to
        // factory defaults (the Codable trap).
        engineMode = EngineMode(rawValue: try c.decodeIfPresent(String.self, forKey: .engineMode) ?? "pinned") ?? .pinned
        startOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .startOnLaunch) ?? false
        loggingEnabled = try c.decodeIfPresent(Bool.self, forKey: .loggingEnabled) ?? false
        loggingLanClients = try c.decodeIfPresent(Bool.self, forKey: .loggingLanClients) ?? false
        loggingRetentionDays = try c.decodeIfPresent(Int.self, forKey: .loggingRetentionDays) ?? 90
        performanceLoggingEnabled = try c.decodeIfPresent(Bool.self, forKey: .performanceLoggingEnabled) ?? false
        performanceLogInterval = try c.decodeIfPresent(Int.self, forKey: .performanceLogInterval) ?? 5
        hardwareStatsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hardwareStatsEnabled) ?? false
        taskbarEnabled = try c.decodeIfPresent(Bool.self, forKey: .taskbarEnabled) ?? false
        taskbarStats = try c.decodeIfPresent(Set<String>.self, forKey: .taskbarStats)
            ?? Set(TaskbarStat.defaultBar.map { $0.rawValue })
    }

    func enginePinOverride() -> EnginePin? {
        guard !engineVersionOverride.isEmpty, !engineURLOverride.isEmpty,
              !engineSHA256Override.isEmpty else { return nil }
        // The version is interpolated into managed directory names (EngineInstaller.dirName),
        // so a slash, ".." or a leading dot could steer the install outside engineRoot --
        // treat it as no override, like the empty check above.
        guard !engineVersionOverride.contains("/"), !engineVersionOverride.contains(".."),
              !engineVersionOverride.hasPrefix(".") else { return nil }
        // The URL is fetched, not named, so "/" is legitimate there; a ".." segment or a
        // leading dot (a relative path) is not.
        guard !engineURLOverride.contains(".."), !engineURLOverride.hasPrefix(".") else { return nil }
        // The sha may be pasted with GitHub's "sha256:" label attached (owner UAT, session
        // 11); normalizedSHA strips it so the verbatim copy-paste verifies as-is.
        return EnginePin(version: engineVersionOverride, sha256: EngineInstaller.normalizedSHA(engineSHA256Override),
                         url: engineURLOverride)
    }

    // Writes a model's saved profile into the live fields. reasoningEffort is also the serve
    // flag, so it lands in both places, exactly as the reasoning-effort control writes them.
    mutating func apply(profile: ModelProfile) {
        sampling = profile.sampling
        run.auto = profile.auto
        run.maxContext = profile.maxContext
        run.maxMemory = profile.maxMemory
        run.kvFormat = profile.kvFormat
        run.languageOnly = profile.languageOnly
        run.servedModelName = profile.servedModelName
        run.pleMemory = profile.pleMemory
        run.expertMemory = profile.expertMemory
        run.sparseKvMemory = profile.sparseKvMemory
        run.pleFileCache = profile.pleFileCache
        run.expertFileCache = profile.expertFileCache
        run.thinkingTokenBudget = profile.thinkingTokenBudget
        run.verifyRowsAll = profile.verifyRowsAll
        run.weights = profile.weights
        run.stateFormat = profile.stateFormat
        run.cachedStates = profile.cachedStates
        run.activations = profile.activations
        run.thinkingEndText = profile.thinkingEndText
        run.strictThinking = profile.strictThinking
        run.loopAdapter = profile.loopAdapter
        run.loraDir = profile.loraDir
        run.defaultReasoningEffort = profile.sampling.reasoningEffort
    }
}

struct CatalogModel: Identifiable, Equatable {
    static let windowTokens = 262_144  // Qwen3.8 native window (no YaRN); Splash's own ceiling

    let id: String
    let label: String
    let note: String
    // Whole assembly (target + draft + vision), used to size the auto-profile before a download.
    var approxBytes: Int? = nil
    // The tsv's MEMORY column: the smallest Mac RAM the vendor says the variant is meant for.
    // The picker's too-large warning gates on this, so note and warning agree by construction.
    var memoryGB: Int? = nil
    // Immutable HF commit the pull is pinned to, so an entry always names one exact set of bytes;
    // nil = the repository's default branch (unpinned). Passed as serve --revision.
    var revision: String? = nil
    // The GGUF the engine links into assembly target/, and the sha256 Hugging Face publishes for
    // it (the LFS oid) -- the same digest the engine records in model.json, which the pre-flight
    // check compares against.
    var targetFile: String? = nil
    var sha256: String? = nil
    // Sampling the model's own card recommends, so defaults come from the card instead of being
    // guessed from the model name. Read from the HF cards 2026-10-29 (unsloth/Qwen3.8-27B-GGUF
    // and prism-ml/Ternary-Bonsai-2-27B-gguf Best Practices): both publish the thinking-mode set
    // below; the GGUFs carry temp/top_p/top_k as general.sampling.*. Engine 1.5.0 accepts every
    // card value -- presence penalty and min_p are applied; only logit_bias is refused.
    var cardTemperature: Double = 1.0
    var cardTopP: Double = 0.95
    var cardTopK: Int = 20
    var cardPresencePenalty: Double = 0
    var cardMinP: Double = 0
    // The same card's non-thinking set, relevant when reasoning effort is `none`. Offered as a
    // link, never applied automatically -- effort is a serve-wide flag while sampling is per-request.
    var cardOffTemperature: Double = 0.7
    var cardOffTopP: Double = 0.80
    var cardOffTopK: Int = 20
    var cardOffPresencePenalty: Double = 1.5
    var cardOffMinP: Double = 0
    // Reasoning levels this model offers; nil = every level the API accepts. Curated lists
    // exclude levels the engine aliases or cannot turn off (Bonsai, Muse Glimmer, Mistral 5).
    var supportedEfforts: [String]? = nil
    var cardEffortNote: String = "The card recommends thinking mode; leave the effort at model default unless answers run long."
    // Auto's KV-per-token and window constants are measured on this arch only; other rows get
    // nil from autoProfile and the engine sizes itself.
    var qwen27BArch: Bool = false
    // Which arch-specific serve memory knobs this row's model actually has, kept equal to the
    // engine's arch-derived facts (experts = a MoE layout; streamed_table = models with a
    // streamed token table, including Flash-Next, Qwen4 and Mistral; sparse_kv = Flash-Next
    // and Qwen4). The harness drift-guard checks these against `splash families` via `family` below.
    // The Model tab shows a knob only where its row (or the typed-ID heuristics below) says true.
    var supportsPleMemory: Bool = false
    var supportsExpertMemory: Bool = false
    var supportsSparseKvMemory: Bool = false
    // The family takes --kv-format nvfp4 (Qwen4-35B-A3B alone at the 1.8.0 pin -- the 4-bit KV
    // its attention was trained with, ~0.58× int8's memory; the engine refuses it elsewhere).
    // The engine's families report carries it as each family's kv_formats list since 1.8.0;
    // the harness drift-guard checks this curated fact against it when the engine reports it.
    var supportsNvfp4: Bool = false
    // The family takes --kv-format q4_gs32_zpf16 (Muse Glimmer alone at the 1.9.1 pin -- the 4-bit
    // KV its attention was trained with, sliding windows staying bf16). Same kv_formats source
    // and drift-guard treatment as supportsNvfp4.
    var supportsQ4Kv: Bool = false
    // The family has a recurrent (GDN) state -- the engine's recurrent_state fact -- which
    // --state-format and --cached-states act on. The harness drift-guard checks it against
    // `splash families` like the three above.
    var supportsRecurrentState: Bool = false
    // The engine's family name for this row (install/families.py FAMILIES). The profile-test
    // harness runs `splash families` and asserts the supports* facts above equal the
    // engine's fact for this family, so they are the engine's truth, not a name guess. Empty for
    // a stock model with no engine family (Ternary-Bonsai: a rotated-PQ2_0 dense Qwen) -- its
    // facts stay curated here and are exempt from the drift-guard.
    var family: String = ""

    // The knobs that apply to a model ID, resolved from the engine's arch truth (EngineFacts):
    // the installed model's recorded family, else this catalog row's family. A typed model not yet
    // on disk has an unknown arch, so all knobs are offered -- --expert-memory and friends are inert
    // for a model that lacks them, so a wrong knob degrades quietly until the model is installed
    // and its family is known. No engine installed: catalog rows fall back to their curated facts
    // (harness-asserted equal to the engine's), and an unknown typed ID still shows all knobs.
    // Cached per model ID on the engine-version key (same pattern as EngineFacts.families):
    // callers would otherwise re-read the model's model.json from disk on every call. The
    // engine-version key is not the whole story:
    // a model's install state changes without the version changing -- a download that just
    // finished makes installedFamily resolve for it -- so AppModel clears the cache at download
    // completion (invalidateKnobsCache). The harness resets nothing (fresh process per run).
    // Internal (not private) so the harness can assert on the entries.
    static var knobsCache: (key: String, values: [String: EngineFacts.Knobs])?

    // Schema-11 capability facts, resolved and cached like the knobs above (same invalidation):
    // ModelTab's body reads them per render, and each call would otherwise re-read model.json.
    static var capsCache: (key: String, values: [String: (strictThinking: Bool, loops: Bool)])?

    static func invalidateKnobsCache() { knobsCache = nil; capsCache = nil }

    static func memoryKnobs(forID id: String) -> EngineFacts.Knobs {
        let key = EngineInstaller.currentReleaseVersion() ?? "?"
        var cached = knobsCache
        if cached?.key != key { cached = (key, [:]) }
        if let hit = cached?.values[id] { return hit }
        let result = computeMemoryKnobs(forID: id)
        cached?.values[id] = result
        knobsCache = cached
        return result
    }

    private static func computeMemoryKnobs(forID id: String) -> EngineFacts.Knobs {
        let facts = EngineFacts.families()
        if let family = EngineFacts.installedFamily(forModelID: id), let knobs = facts[family] {
            return knobs
        }
        if let e = catalog.first(where: { $0.id == id }) {
            return facts[e.family] ?? (e.supportsPleMemory, e.supportsExpertMemory,
                                       e.supportsSparseKvMemory, e.supportsRecurrentState,
                                       e.supportsNvfp4, e.supportsQ4Kv)
        }
        return (true, true, true, true, true, true)
    }

    // The two engine-1.7.8 options' family facts, which the engine's families command does not
    // report (they live in install/families.py, curated here at the 1.8.0 pin, re-verified
    // unchanged): prompt_switches_reasoning belongs to the QWEN chat format -- all five Qwen
    // families; Flint and Inkling-2-Mini reason another way, and Muse Glimmer and Mistral 5
    // open their own reasoning -- and loops is Qwen4-35B-A3B's alone.
    // (Engine 1.8.0 moved --thinking-token-budget/--thinking-end-text to a derived thinking_budget
    // fact that is true for every family -- prompt-switching or think-start tokens -- so those two
    // fields need no gate.) Resolution mirrors
    // computeMemoryKnobs: the installed model's recorded family, else the catalog row's family;
    // a typed ID not yet on disk gets both, since the flags are inert where the fact is missing
    // and the launch path clears what the model lacks anyway.
    static let reasoningSwitchFamilies: Set<String> = ["Qwen3.8-27B", "Qwen3.6-35B-A3B",
                                                       "Qwen3.5-122B-A10B", "Qwen3.8-Flash-Next",
                                                       "Qwen4-35B-A3B"]
    static let loopingFamilies: Set<String> = ["Qwen4-35B-A3B"]

    static func capabilityFlags(forModelID id: String) -> (strictThinking: Bool, loops: Bool) {
        let key = EngineInstaller.currentReleaseVersion() ?? "?"
        var cached = capsCache
        if cached?.key != key { cached = (key, [:]) }
        if let hit = cached?.values[id] { return hit }
        let result = computeCapabilityFlags(forModelID: id)
        cached?.values[id] = result
        capsCache = cached
        return result
    }

    private static func computeCapabilityFlags(forModelID id: String) -> (strictThinking: Bool, loops: Bool) {
        let family: String
        if let installed = EngineFacts.installedFamily(forModelID: id) {
            family = installed
        } else if let e = catalog.first(where: { $0.id == id }) {
            family = e.family
        } else {
            return (true, true)
        }
        return (reasoningSwitchFamilies.contains(family), loopingFamilies.contains(family))
    }

    // Every level Splash's API accepts. A model's supportedEfforts filters this list.
    static let allEfforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    // The card as a starting profile: the model's card sampling, model-default reasoning effort,
    // and auto serve fields.
    func cardProfile() -> ModelProfile {
        var p = ModelProfile()
        p.sampling.applyCard(self)
        return p
    }

    var owner: String { id.split(separator: "/").first.map(String.init) ?? "" }
    // Includes the :variant suffix, which is how Splash names its selection link.
    var repo: String {
        let parts = id.split(separator: "/")
        return parts.count > 1 ? String(parts[1]) : id
    }
    // The bare repository, which is what Hugging Face names its cache directory by.
    var hfRepo: String { String(repo.split(separator: ":").first ?? Substring(repo)) }

    var downloadURL: String? {
        guard let revision, let targetFile else { return nil }
        return "https://huggingface.co/\(owner)/\(hfRepo)/resolve/\(revision)/\(targetFile)"
    }

    var onDisk: Bool { MachineInfo.weightsDir(for: id) != nil }

    // The one disk-size-or-catalog-estimate rule: the live launch path, the headless probe, and
    // the auto-profile all read this so they cannot drift apart.
    var weightsBytes: Int? { MachineInfo.cachedModelSize(id) ?? approxBytes }

    var fitsThisMac: Bool {
        guard let memoryGB else { return true }
        return MachineInfo.physicalRAM >= memoryGB * 1_073_741_824
    }

    // The catalog IS Splash's own suggested list (install/suggested-models.tsv as shipped by
    // engine 1.9.3): same order (best first), same facts. The note line carries the tsv's
    // MEMORY / SIZE / ABOUT columns verbatim in meaning -- SIZE is the vendor's download figure
    // including the vision projector and DFlash2 draft (the auto-profile's weight basis), and
    // MEMORY feeds fitsThisMac directly, so note and the too-large warning agree by
    // construction. Re-sync on every engine pin bump; the profile-test harness diffs IDs,
    // order and MEMORY against the installed engine's tsv. Hand-verified revision pins and
    // digests are kept only for entries actually measured on hardware (IQ3_XXS, Bonsai);
    // everything else is unpinned, and the free-form Custom slot (see README "Confirmed
    // models") covers the rest.
    static let catalog: [CatalogModel] = [
        CatalogModel(id: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", label: "Qwen4-35B-A3B Q4_K_M",
                     note: "for 24 GB Macs · 37 GB download · Newest, 1M-token context",
                     approxBytes: 37_000_000_000, memoryGB: 24,
                     supportsPleMemory: true, supportsExpertMemory: true, supportsSparseKvMemory: true,
                     supportsNvfp4: true, supportsRecurrentState: true, family: "Qwen4-35B-A3B"),
        CatalogModel(id: "mlx-community/Qwen4-35B-A3B-4bit", label: "Qwen4-35B-A3B MLX 4-bit",
                     note: "for 24 GB Macs · 33 GB download · Newest, 1M-token context",
                     approxBytes: 33_000_000_000, memoryGB: 24,
                     supportsPleMemory: true, supportsExpertMemory: true, supportsSparseKvMemory: true,
                     supportsNvfp4: true, supportsRecurrentState: true, family: "Qwen4-35B-A3B"),
        CatalogModel(id: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q2_K_XL", label: "Qwen4-35B-A3B Q2_K_XL",
                     note: "for 16 GB Macs · 29 GB download · Newest, 1M-token context",
                     approxBytes: 29_000_000_000, memoryGB: 16,
                     supportsPleMemory: true, supportsExpertMemory: true, supportsSparseKvMemory: true,
                     supportsNvfp4: true, supportsRecurrentState: true, family: "Qwen4-35B-A3B"),
        CatalogModel(id: "unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q4_K_M", label: "Qwen3.6-35B-A3B Q4_K_M",
                     note: "for 36 GB Macs · 24 GB download · Fast all-rounder",
                     approxBytes: 24_000_000_000, memoryGB: 36, supportsExpertMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.6-35B-A3B"),
        CatalogModel(id: "mlx-community/Qwen3.6-35B-A3B-4bit", label: "Qwen3.6-35B-A3B MLX 4-bit",
                     note: "for 36 GB Macs · 21 GB download · Fast all-rounder",
                     approxBytes: 21_000_000_000, memoryGB: 36, supportsExpertMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.6-35B-A3B"),
        CatalogModel(id: "unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q2_K_XL", label: "Qwen3.6-35B-A3B Q2_K_XL",
                     note: "for 16 GB Macs · 14 GB download · Fast all-rounder",
                     approxBytes: 14_000_000_000, memoryGB: 16, supportsExpertMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.6-35B-A3B"),
        CatalogModel(id: "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M", label: "Qwen3.8-27B Q4_K_M",
                     note: "for 36 GB Macs · 21 GB download · Strongest at this size, slower",
                     approxBytes: 21_000_000_000, memoryGB: 36, qwen27BArch: true,
                     supportsRecurrentState: true, family: "Qwen3.8-27B"),
        CatalogModel(id: "mlx-community/Qwen3.8-27B-4bit", label: "Qwen3.8-27B MLX 4-bit",
                     note: "for 36 GB Macs · 20 GB download · Strongest at this size, slower",
                     approxBytes: 20_000_000_000, memoryGB: 36, qwen27BArch: true,
                     supportsRecurrentState: true, family: "Qwen3.8-27B"),
        CatalogModel(id: "unsloth/Qwen3.8-27B-GGUF:UD-IQ3_XXS", label: "Qwen3.8-27B IQ3_XXS",
                     note: "for 24 GB Macs · 16 GB download · Strongest at this size, slower",
                     approxBytes: 16_000_000_000, memoryGB: 24, revision: "4ca720788d1e01f1bff70c033e0d0028fd02e502",
                     targetFile: "Qwen3.8-27B-UD-IQ3_XXS.gguf",
                     sha256: "c0b7c3038681ed2e3040456c1dd45f9858b6c2290bed172c70388a94874f3eee",
                     qwen27BArch: true, supportsRecurrentState: true, family: "Qwen3.8-27B"),
        CatalogModel(id: "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K", label: "Muse-Glimmer-1.5-30B INT4-Q4_K",
                     note: "for 36 GB Macs · 23 GB download · Images, 1M-token context",
                     approxBytes: 23_000_000_000, memoryGB: 36,
                     supportedEfforts: ["low", "medium", "high", "xhigh"], supportsQ4Kv: true,
                     family: "Muse-Glimmer-1.5-30B"),
        CatalogModel(id: "mlx-community/Muse-Glimmer-1.5-30B-MLX-4bit", label: "Muse-Glimmer-1.5-30B MLX 4-bit",
                     note: "for 36 GB Macs · 25 GB download · Images, 1M-token context",
                     approxBytes: 25_000_000_000, memoryGB: 36,
                     supportedEfforts: ["low", "medium", "high", "xhigh"], supportsQ4Kv: true,
                     family: "Muse-Glimmer-1.5-30B"),
        CatalogModel(id: "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp", label: "Mistral-5-Nano MLX oQ4e-mtp",
                     note: "for 96 GB Macs · 60 GB download · Text and images",
                     approxBytes: 60_000_000_000, memoryGB: 96,
                     cardTopP: 1.0, cardTopK: 0, cardMinP: 0.005,
                     supportedEfforts: ["low", "high", "max"],
                     supportsPleMemory: true, supportsExpertMemory: true, supportsRecurrentState: true,
                     family: "NemoChonk-Nano-95B-A7B"),
        CatalogModel(id: "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS", label: "Mistral-5-Nano GGUF IQ3_XXS",
                     note: "for 48 GB Macs · 42 GB download · Text and images",
                     approxBytes: 42_000_000_000, memoryGB: 48,
                     cardTopP: 1.0, cardTopK: 0, cardMinP: 0.005,
                     supportedEfforts: ["low", "high", "max"],
                     supportsPleMemory: true, supportsExpertMemory: true, supportsRecurrentState: true,
                     family: "NemoChonk-Nano-95B-A7B"),
        CatalogModel(id: "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS", label: "Mistral-5-Nano GGUF UD-IQ2_XXS",
                     note: "for 36 GB Macs · 31 GB download · Text and images",
                     approxBytes: 31_000_000_000, memoryGB: 36,
                     cardTopP: 1.0, cardTopK: 0, cardMinP: 0.005,
                     supportedEfforts: ["low", "high", "max"],
                     supportsPleMemory: true, supportsExpertMemory: true, supportsRecurrentState: true,
                     family: "NemoChonk-Nano-95B-A7B"),
        CatalogModel(id: "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:IQ3_S", label: "Qwen3.8-Flash-Next IQ3_S",
                     note: "for 96 GB Macs · 86 GB download · Most capable",
                     approxBytes: 86_000_000_000, memoryGB: 96,
                     supportsPleMemory: true, supportsExpertMemory: true, supportsSparseKvMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.8-Flash-Next"),
        CatalogModel(id: "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0", label: "Qwen3.8-Flash-Next Q2_0",
                     note: "for 64 GB Macs · 69 GB download · Most capable",
                     approxBytes: 69_000_000_000, memoryGB: 64,
                     supportsPleMemory: true, supportsExpertMemory: true, supportsSparseKvMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.8-Flash-Next"),
        CatalogModel(id: "mlx-community/Qwen3.8-Flash-Next-4bit", label: "Qwen3.8-Flash-Next MLX 4-bit",
                     note: "for 96 GB Macs · 113 GB download · Most capable",
                     approxBytes: 113_000_000_000, memoryGB: 96,
                     supportsPleMemory: true, supportsExpertMemory: true, supportsSparseKvMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.8-Flash-Next"),
        CatalogModel(id: "unsloth/flint-GGUF:UD-Q4_K_XL", label: "Flint Q4_K_XL",
                     note: "for 48 GB Macs · 26 GB download · Text only",
                     approxBytes: 26_000_000_000, memoryGB: 48, supportsExpertMemory: true,
                     family: "Flint"),
        CatalogModel(id: "mlx-community/flint-mixed-3-4bit", label: "Flint MLX 3-4bit",
                     note: "for 36 GB Macs · 19 GB download · Text only",
                     approxBytes: 19_000_000_000, memoryGB: 36, supportsExpertMemory: true,
                     family: "Flint"),
        CatalogModel(id: "unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M", label: "Inkling-2-Mini Q4_K_M",
                     note: "for 36 GB Macs · 18 GB download · Agentic all-rounder",
                     approxBytes: 18_000_000_000, memoryGB: 36, supportsExpertMemory: true,
                     family: "Inkling-2-Mini"),
        CatalogModel(id: "mlx-community/Inkling-2-Mini-4bit", label: "Inkling-2-Mini MLX 4-bit",
                     note: "for 36 GB Macs · 18 GB download · Agentic all-rounder",
                     approxBytes: 18_000_000_000, memoryGB: 36, supportsExpertMemory: true,
                     family: "Inkling-2-Mini"),
        CatalogModel(id: "unsloth/Inkling-2-Mini-GGUF:UD-IQ3_XXS", label: "Inkling-2-Mini IQ3_XXS",
                     note: "for 24 GB Macs · 13 GB download · Agentic all-rounder",
                     approxBytes: 13_000_000_000, memoryGB: 24, supportsExpertMemory: true,
                     family: "Inkling-2-Mini"),
        CatalogModel(id: "unsloth/Inkling-2-Mini-GGUF:UD-Q2_K_XL", label: "Inkling-2-Mini Q2_K_XL",
                     note: "for 16 GB Macs · 11 GB download · Agentic all-rounder",
                     approxBytes: 11_000_000_000, memoryGB: 16, supportsExpertMemory: true,
                     family: "Inkling-2-Mini"),
        CatalogModel(id: "unsloth/Ornith-1.5-122B-GGUF:UD-Q4_K_XL", label: "Ornith-1.5-122B Q4_K_XL",
                     note: "for 128 GB Macs · 82 GB download · Largest model",
                     approxBytes: 82_000_000_000, memoryGB: 128, supportsExpertMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.5-122B-A10B"),
        CatalogModel(id: "ornith-ai/Ornith-1.5-122B-MLX-4bit", label: "Ornith-1.5-122B MLX 4-bit",
                     note: "for 128 GB Macs · 71 GB download · Largest model",
                     approxBytes: 71_000_000_000, memoryGB: 128, supportsExpertMemory: true,
                     supportsRecurrentState: true, family: "Qwen3.5-122B-A10B"),
        CatalogModel(id: "prism-ml/Ternary-Bonsai-2.5-27B-GGUF:PQ2_0", label: "Bonsai 2.5 27B (PQ2_0)",
                     note: "for 24 GB Macs · 12 GB download · Agentic, smallest download",
                     approxBytes: 12_000_000_000, memoryGB: 24,
                     supportedEfforts: ["none", "minimal", "medium", "high", "xhigh", "max"],
                     cardEffortNote: "Card: thinking by default at xhigh effort; medium for shorter answers; `low` is NOT supported (it behaves like xhigh). The card recommends min_p 0.0 in both modes; Bonsai 2 asks 0.05 in thinking mode.",
                     supportsRecurrentState: true),
        CatalogModel(id: "custom", label: "Custom…", note: "owner/repo[:variant]")
    ]
}

enum AppPaths {
    // ~/Library/Application Support/SplashGUI. Builds before 1.0 were named Splashpad; their
    // folder (config, engine) is moved here on the first launch that finds no SplashGUI
    // folder. The engine's `current` symlink is relative, so the move keeps it valid.
    static let dataDir: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser
        let dir = base.appendingPathComponent("SplashGUI", isDirectory: true)
        let old = base.appendingPathComponent("Splashpad", isDirectory: true)
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) {
            try? fm.moveItem(at: old, to: dir)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
}

final class ConfigStore {
    static let shared = ConfigStore()

    // The last save's failure, if any: set when encode or write throws, cleared by a
    // successful save. AppModel surfaces it -- saves used to swallow failures with try?.
    private(set) var lastSaveError: String?
    // The last load's failure, if any: set when a config file exists but won't decode. AppModel
    // surfaces it, so a corrupt hand-edit is visible instead of being silently replaced.
    private(set) var lastLoadError: String?
    // Set when a corrupt config could NOT be moved aside: saving is blocked for the session so
    // the debounced save cannot overwrite the only copy of the file -- the exact bug the
    // quarantine exists to prevent.
    private(set) var saveBlocked = false

    private let fileURL: URL

    init(dir: URL = AppPaths.dataDir) {
        fileURL = dir.appendingPathComponent("config.json")
    }

    func load() -> AppConfig {
        guard let data = try? Data(contentsOf: fileURL) else {
            return AppConfig()
        }
        guard var cfg = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            // A config that won't decode must NOT be silently replaced by factory defaults: the
            // next debounced save would then overwrite the only copy of a hand-edited file. Move
            // the bad file aside so the owner can recover it, and surface the failure.
            let corruptURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent("config.json.corrupt-\(Self.corruptStamp())")
            do {
                try FileManager.default.moveItem(at: fileURL, to: corruptURL)
                // Guided recovery (owner, session 20): the old message named the file but not
                // the fix -- the kept-old-copy user who hits this had no idea the restore is one
                // mv away. The banner wraps, so the full recipe fits.
                lastLoadError = "config.json could not be decoded; moved aside as \(corruptURL.lastPathComponent). "
                    + "This session runs on default settings. To recover: quit all SplashGUI copies, then in "
                    + "~/Library/Application Support/SplashGUI/ run mv \(corruptURL.lastPathComponent) config.json "
                    + "and open the newest SplashGUI."
            } catch {
                // The quarantine failed: report that honestly and block saving for the session,
                // or the next debounced save would overwrite the only copy -- the exact bug the
                // quarantine exists to prevent.
                lastLoadError = "config.json could not be decoded, and moving it aside failed "
                    + "(\(error.localizedDescription)). Saving is disabled this session so the file is not overwritten."
                saveBlocked = true
            }
            return AppConfig()
        }
        Self.migrate(&cfg)
        return cfg
    }

    // Filename-safe stamp for quarantined configs: no colons, sortable, unique to the second.
    private static func corruptStamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: Date())
    }

    // Applies every pending schema migration, oldest first. Static and pure so the harness can
    // drive it from an in-memory config pinned at any version, without touching config.json.
    static func migrate(_ cfg: inout AppConfig) {
        if (cfg.run.schemaVersion ?? 1) < 2 {
            if cfg.run.kvFormat == "int8" { cfg.run.kvFormat = "bf16" }
            cfg.run.schemaVersion = 2
        }
        if (cfg.run.schemaVersion ?? 1) < 3 {
            if cfg.run.kvFormat == "bf16" { cfg.run.kvFormat = "auto" }
            cfg.run.schemaVersion = 3
        }
        if (cfg.run.schemaVersion ?? 1) < 4 {
            // Give the model already selected a profile entry, so its shipped-or-tuned
            // settings survive the first switch away from it and are editable on disk.
            let id = cfg.run.modelID
            if !id.isEmpty && cfg.modelProfiles[id] == nil {
                cfg.modelProfiles[id] = ModelProfile.snapshot(of: cfg)
            }
            cfg.run.schemaVersion = 4
        }
        if (cfg.run.schemaVersion ?? 1) < 5 {
            // 1.0 shipped with the SSD tier off. A 64K context costs 2.0 GiB of KV pages
            // there (33,280 bytes a token) plus a 152 MiB state, so 10 GB holds about
            // five of them, and the tier only pays for itself if it survives a restart.
            if cfg.run.maxCacheDisk == "0" { cfg.run.maxCacheDisk = "10G" }
            cfg.run.schemaVersion = 5
        }
        if (cfg.run.schemaVersion ?? 1) < 6 {
            // The Auto switch: on only when every field it covers was still "auto".
            // Otherwise off, with the existing values as the typed ones. A field reading its
            // current default counts as untouched: step 5 rewrote the shipped "0" tier to the
            // default "10G" for every <6 config, and judging that rewrite as a typed choice
            // would flip every migrating config to Auto OFF while a fileless fresh config
            // (default-valued from the start) stays Auto ON.
            let allAuto = RunConfig.isAuto(cfg.run.maxContext) && RunConfig.isAuto(cfg.run.maxMemory)
                && RunConfig.isAuto(cfg.run.kvFormat)
                && (cfg.run.maxCacheDisk == RunConfig().maxCacheDisk || RunConfig.isAuto(cfg.run.maxCacheDisk))
            cfg.run.auto = allAuto
            if !allAuto && RunConfig.isAuto(cfg.run.kvFormat) {
                // The KV picker no longer has an Auto segment -- resolve what Auto would
                // have picked once, so the typed set is complete.
                let id = cfg.run.modelID
                let weights = CatalogModel.catalog.first { $0.id == id }?.weightsBytes
                    ?? MachineInfo.cachedModelSize(id)
                let p = MachineInfo.autoProfile(modelID: id, languageOnly: cfg.run.languageOnly,
                                                weightsBytes: weights)
                cfg.run.kvFormat = p?.kvFormat ?? "bf16"
            }
            cfg.run.schemaVersion = 6
        }
        if (cfg.run.schemaVersion ?? 1) < 7 {
            // Prefer a Homebrew-installed engine when one is present: it updates with
            // `brew upgrade splash` and needs no duplicate download. Only the untouched
            // default (.pinned) flips; an explicit .latest/.custom choice stays.
            if cfg.engineMode == .pinned, EngineInstaller.externalEngineVersion() != nil {
                cfg.engineMode = .homebrew
            }
            cfg.run.schemaVersion = 7
        }
        if (cfg.run.schemaVersion ?? 1) < 8 {
            // The PLE/expert/sparse-KV memory knobs, the thinking-token budget and
            // verify-rows-all used to be global; they are per-model now. Capture the current
            // model's live values into its profile so a switch away and back preserves them
            // (mirror the v4 seed). An existing profile keeps its other fields; only these
            // five are back-filled from the live run config.
            let id = cfg.run.modelID
            if !id.isEmpty {
                if var profile = cfg.modelProfiles[id] {
                    profile.pleMemory = cfg.run.pleMemory
                    profile.expertMemory = cfg.run.expertMemory
                    profile.sparseKvMemory = cfg.run.sparseKvMemory
                    profile.thinkingTokenBudget = cfg.run.thinkingTokenBudget
                    profile.verifyRowsAll = cfg.run.verifyRowsAll
                    cfg.modelProfiles[id] = profile
                } else {
                    cfg.modelProfiles[id] = ModelProfile.snapshot(of: cfg)
                }
            }
            cfg.run.schemaVersion = 8
        }
        if (cfg.run.schemaVersion ?? 1) < 9 {
            // The Serve/Engine tabs surface engine-wide network/cache/ANE flags (allowed-hosts list,
            // allowed-origins, api-key, max-cache-disk-writes, cache-dir). All are additive with
            // empty defaults that the tolerant decoder already back-fills, so no value needs
            // rewriting -- this step only records that a ≥9 build has seen the config.
            cfg.run.schemaVersion = 9
        }
        if (cfg.run.schemaVersion ?? 1) < 10 {
            // The full-exposure pass surfaces the last 17 serve options. All are additive with
            // defaults that match the engine's own (the tolerant decoder back-fills them), so no
            // value needs rewriting -- this step only records that a ≥10 build has seen the config.
            cfg.run.schemaVersion = 10
        }
        if (cfg.run.schemaVersion ?? 1) < 11 {
            // Engine 1.7.8 surfaces its two new options (--strict-thinking, --loop-adapter) as
            // per-model fields. Both are additive with the engine's own defaults (off / none),
            // which the tolerant decoder back-fills, so this step only records that a ≥11 build
            // has seen the config.
            cfg.run.schemaVersion = 11
        }
        if (cfg.run.schemaVersion ?? 1) < 12 {
            // The taskbar widget is additive with defaults the tolerant decoder back-fills --
            // this step only records that a ≥12 build has seen the config.
            cfg.run.schemaVersion = 12
        }
        if (cfg.run.schemaVersion ?? 1) < 13 {
            // Engine 1.8.0: --ple-file-cache rides the profile as an additive Bool and
            // --kv-format gains the nvfp4 choice -- both back-filled by the tolerant decoder,
            // so this step only records that a ≥13 build has seen the config.
            cfg.run.schemaVersion = 13
        }
        if (cfg.run.schemaVersion ?? 1) < 14 {
            // Engine 1.8.1: --ple-file-cache and --strict-thinking became mode strings and
            // --gpu-share / --lora joined. The tolerant decoder maps the legacy booleans onto
            // the modes and back-fills the new fields, so this step only records that a ≥14
            // build has seen the config.
            cfg.run.schemaVersion = 14
        }
        if (cfg.run.schemaVersion ?? 1) < 15 {
            // Engine 1.9.1: --decode-gap joins as a global numeric field and --expert-file-cache
            // as a per-model mode beside pleFileCache, plus the q4_gs32_zpf16 kv choice. All
            // additive with the engine's own defaults (blank / "off" / none), which the tolerant
            // decoder back-fills, so this step only records that a ≥15 build has seen the config.
            cfg.run.schemaVersion = 15
        }
    }

    func save(_ config: AppConfig) {
        guard !saveBlocked else {
            lastSaveError = "save blocked: the corrupt config.json could not be moved aside"
            return
        }
        do {
            let data = try JSONEncoder().encode(config)
            try data.write(to: fileURL, options: [.atomic])
            lastSaveError = nil
        } catch {
            lastSaveError = error.localizedDescription
        }
    }
}