// Headless assertions for SplashGUI's config store and per-model profiles -- no GUI, no Xcode.
// Run via ./run.sh (it handles the config.json backup/fixture dance). Exits non-zero on any failure.
import Foundation
import SwiftUI
import Network

let A = "unsloth/Qwen3.8-27B-GGUF:UD-IQ3_XXS"
let B = "prism-ml/Ternary-Bonsai-2.5-27B-GGUF:PQ2_0"
let C = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"

var failures = 0
var skips = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    print((cond ? "PASS  " : "FAIL  ") + label + (detail.isEmpty ? "" : "  -- " + detail))
    if !cond { failures += 1 }
}
// A precondition that does not hold on this machine is a SKIP, never a PASS: counting it
// green hides untested paths behind a passing score (false-positive audit, 2026-12-07).
func skip(_ label: String, _ reason: String) {
    print("SKIP  " + label + "  -- " + reason)
    skips += 1
}

@MainActor
func runTests() {
    // A: a pre-profiles config still decodes (no fallback to factory) and migrates.
    let cfg = ConfigStore.shared.load()
    check("old config decodes -- typed values survived",
          cfg.run.maxContext == "100K" && cfg.sampling.temperature == 0.23,
          "\(cfg.run.maxContext) / \(cfg.sampling.temperature)")
    check("schemaVersion migrated to 15", cfg.run.schemaVersion == 15, "\(cfg.run.schemaVersion ?? -1)")
    let brew = EngineInstaller.externalEngineVersion()
    check("schema 7 prefers a Homebrew engine when one is installed",
          brew == nil ? cfg.engineMode == .pinned : cfg.engineMode == .homebrew,
          "\(cfg.engineMode) brew \(brew ?? "none")")
    // v2 flipped int8→bf16, v3 flipped bf16→auto; v6 then resolved the still-auto KV because
    // the typed maxContext keeps Auto off. The endpoint that matters: a concrete KV pick.
    check("typed serve fields migrate to Auto off", cfg.run.auto == false)
    check("auto KV resolved on the Auto-off migration",
          cfg.run.kvFormat == "bf16" || cfg.run.kvFormat == "int8", cfg.run.kvFormat)
    check("v4->v5 turned the SSD tier on", cfg.run.maxCacheDisk == "10G", cfg.run.maxCacheDisk)
    check("idle release defaults to 60m", cfg.run.idleRelease == "60m", cfg.run.idleRelease)
    check("persistent cache defaults on", cfg.run.persistentCache == true)
    check("current model got a seeded profile", cfg.modelProfiles[A] != nil)
    check("seed keeps tuned temp 0.23", cfg.modelProfiles[A]?.sampling.temperature == 0.23)
    check("key keeps the :variant suffix", cfg.modelProfiles.keys.contains { $0.contains(":UD-IQ3_XXS") })

    // v7→v8: the memory knobs, thinking budget and verify-rows-all go per-model. The current
    // model's live values back-fill into its profile so a switch away and back preserves them.
    var v7 = AppConfig()
    v7.run.schemaVersion = 7
    v7.run.modelID = A
    v7.run.pleMemory = "2G"
    v7.run.expertMemory = "16G"
    v7.run.sparseKvMemory = "1200M"
    v7.run.thinkingTokenBudget = "16384"
    v7.run.verifyRowsAll = true
    ConfigStore.migrate(&v7)
    check("v7 config migrates through to schema 15", v7.run.schemaVersion == 15, "\(v7.run.schemaVersion ?? -1)")
    check("v8 seeds a profile with the current model's live knobs",
          v7.modelProfiles[A]?.pleMemory == "2G"
            && v7.modelProfiles[A]?.expertMemory == "16G"
            && v7.modelProfiles[A]?.sparseKvMemory == "1200M"
            && v7.modelProfiles[A]?.thinkingTokenBudget == "16384"
            && v7.modelProfiles[A]?.verifyRowsAll == true,
          "\(v7.modelProfiles[A]?.expertMemory ?? "nil")")
    // v8 back-fill onto an EXISTING profile keeps its other fields, adds the five, and leaves
    // any other model's profile alone (there is no live value to take for it).
    var v7b = AppConfig()
    v7b.run.schemaVersion = 7
    v7b.run.modelID = A
    v7b.run.expertMemory = "16G"
    var aProf = ModelProfile(); aProf.sampling.temperature = 0.31
    var bProf = ModelProfile(); bProf.expertMemory = "9G"
    v7b.modelProfiles[A] = aProf
    v7b.modelProfiles[B] = bProf
    ConfigStore.migrate(&v7b)
    check("v8 back-fill keeps existing profile fields and adds the live knob",
          v7b.modelProfiles[A]?.sampling.temperature == 0.31
            && v7b.modelProfiles[A]?.expertMemory == "16G",
          "\(v7b.modelProfiles[A]?.sampling.temperature ?? -1)")
    check("v8 leaves a non-current model's profile untouched",
          v7b.modelProfiles[B]?.expertMemory == "9G", "\(v7b.modelProfiles[B]?.expertMemory ?? "nil")")

    // v8→v9: the Settings pane's engine-wide network/cache flags. All additive with empty
    // defaults, so the step is a version bump and must not rewrite anything already set.
    var v8 = AppConfig()
    v8.run.schemaVersion = 8
    v8.run.modelID = A
    v8.run.allowedHosts = ["host.docker.internal"]
    v8.run.apiKey = "s3cret"
    ConfigStore.migrate(&v8)
    check("v8 config migrates through to schema 15", v8.run.schemaVersion == 15, "\(v8.run.schemaVersion ?? -1)")
    check("v8→v9 preserves already-set additive fields", v8.run.allowedHosts == ["host.docker.internal"]
          && v8.run.apiKey == "s3cret", v8.run.allowedHosts.joined(separator: ","))

    // v9→v10: the full-exposure pass surfaces the last 17 serve flags. All additive with
    // engine-matching defaults, so the step is a version bump and rewrites nothing.
    var v9 = AppConfig()
    v9.run.schemaVersion = 9
    v9.run.modelID = A
    v9.run.reasoningEffortOverride = "high"
    v9.run.samplingDefaults = ["temperature=0.7"]
    ConfigStore.migrate(&v9)
    check("v9 config migrates to schema 15", v9.run.schemaVersion == 15, "\(v9.run.schemaVersion ?? -1)")
    check("v9→v10 preserves already-set additive fields and defaults the rest",
          v9.run.reasoningEffortOverride == "high" && v9.run.samplingDefaults == ["temperature=0.7"]
            && v9.run.weights == "original" && v9.run.stateFormat == "fp32"
            && v9.run.cachedStates == "int8" && v9.run.activations.isEmpty
            && v9.run.disableANE == false && v9.run.maxRequestSize.isEmpty,
          v9.run.weights)

    // v10→v11: engine 1.7.8's --strict-thinking and --loop-adapter join as per-model fields.
    // Additive with the engine's own defaults, so the step rewrites nothing already set.
    var v10 = AppConfig()
    v10.run.schemaVersion = 10
    v10.run.modelID = A
    v10.run.weights = "auto"
    ConfigStore.migrate(&v10)
    check("v10 config migrates to schema 15", v10.run.schemaVersion == 15, "\(v10.run.schemaVersion ?? -1)")
    check("v10→v11 preserves set fields and defaults the two new ones",
          v10.run.weights == "auto" && v10.run.strictThinking == "off"
            && v10.run.loopAdapter.isEmpty, v10.run.loopAdapter)

    // B: switching to an untuned model starts it on its CARD -- the thinking-mode set both cards
    // publish (1.0 / 0.95 / 20, reasoning left at model default).
    let m = AppModel()
    m.config.sampling.temperature = 0.42
    m.config.sampling.reasoningEffort = "low"
    m.config.run.defaultReasoningEffort = "low"
    m.config.run.maxContext = "100K"
    m.config.run.languageOnly = true
    // Serve-default mirror setup (session 10): a manual entry that must survive the switch and
    // a stale temperature entry it must replace.
    m.config.run.samplingDefaults = ["frequency_penalty=0.3", "temperature=9"]
    m.selectModelID(B)
    check("modelID switched", m.config.run.modelID == B)
    check("outgoing temp archived", m.config.modelProfiles[A]?.sampling.temperature == 0.42)
    check("outgoing maxContext archived", m.config.modelProfiles[A]?.maxContext == "100K")
    check("Bonsai card temp 1.0", m.config.sampling.temperature == 1.0, "\(m.config.sampling.temperature)")
    check("Bonsai card topP 0.95", m.config.sampling.topP == 0.95, "\(m.config.sampling.topP)")
    check("Bonsai card topK 20", m.config.sampling.topK == 20, "\(m.config.sampling.topK)")
    check("card leaves reasoning effort at model default",
          m.config.sampling.reasoningEffort == nil && m.config.run.defaultReasoningEffort == nil)
    // Session tok/s peaks are stored scalars: they must survive the 8-minute history ring
    // evicting their samples (known-issues.md regression -- the peak used to be a max over the
    // ring, so it decayed ~8 min after the burst that set it).
    m.prefillTpsSessionMax = 512.5
    m.decodeTpsSessionMax = 42.0
    check("session tok/s peaks read the stored scalars, not the ring",
          m.prefillMaxSession == 512.5 && m.decodeMaxSession == 42.0 && m.history.isEmpty,
          "\(m.prefillMaxSession ?? -1)")
    check("untuned model: maxContext back to auto", m.config.run.maxContext == "auto", m.config.run.maxContext)
    check("untuned model: languageOnly off", m.config.run.languageOnly == false)
    // W4: ONE guarded binding for the Bonsai row, shared by every Bonsai pin in this run --
    // a curated row that disappears must SKIP its pins, never crash the harness (the old code
    // force-unwrapped the same row under several names below).
    let bonsaiRow = CatalogModel.catalog.first { $0.id == B }
    if let bonsaiCard = bonsaiRow {
        check("switch mirrors the new model's fields into the serve defaults, manual entries ride",
              m.config.run.samplingDefaults == ["frequency_penalty=0.3",
                                                "temperature=\(bonsaiCard.cardTemperature)",
                                                "top_p=\(bonsaiCard.cardTopP)",
                                                "top_k=\(bonsaiCard.cardTopK)",
                                                "presence_penalty=\(bonsaiCard.cardPresencePenalty)",
                                                "min_p=\(bonsaiCard.cardMinP)"],
              "\(m.config.run.samplingDefaults)")
    } else {
        skip("switch mirrors the new model's fields into the serve defaults, manual entries ride",
             "Bonsai 2.5 row removed from catalog")
    }

    // C: switching back restores the saved profile.
    m.selectModelID(A)
    check("restored temp 0.42", m.config.sampling.temperature == 0.42, "\(m.config.sampling.temperature)")
    check("restored maxContext 100K", m.config.run.maxContext == "100K")
    check("restored reasoning effort (both places)",
          m.config.sampling.reasoningEffort == "low" && m.config.run.defaultReasoningEffort == "low")

    // The served name names the model, so it swaps with the profile, and a model entered
    // without a saved name starts blank rather than keeping the name of the one left.
    m.config.run.servedModelName = "qwen27"
    m.selectModelID(B)
    check("served name archived with the outgoing profile",
          m.config.modelProfiles[A]?.servedModelName == "qwen27")
    check("switching restores a blank served name for a model without one",
          m.config.run.servedModelName.isEmpty)
    m.selectModelID(A)
    check("served name restored with the profile",
          m.config.run.servedModelName == "qwen27")

    // D: a second Qwen row is also card-driven, and card data is per row.
    m.selectModelID(C)
    check("Qwen Q4_K_M card temp 1.0", m.config.sampling.temperature == 1.0, "\(m.config.sampling.temperature)")
    check("Qwen Q4_K_M card topP 0.95", m.config.sampling.topP == 0.95)
    // Bonsai 2.5's card recommends min_p 0.0 in both modes (Bonsai 2 asked 0.05 in thinking
    // mode -- both read off the live HF cards 2026-12-09; sweep R1-F9).
    if let bonsai = bonsaiRow {
        check("Bonsai 2.5 hides the unsupported 'low' effort",
              bonsai.supportedEfforts?.contains("low") == false
                && bonsai.supportedEfforts?.contains("xhigh") == true,
              "\(bonsai.supportedEfforts ?? [])")
        check("Bonsai 2.5 keeps its card's min_p 0.0", bonsai.cardMinP == 0.0)
    } else {
        skip("Bonsai 2.5 hides the unsupported 'low' effort", "Bonsai 2.5 row removed from catalog")
        skip("Bonsai 2.5 keeps its card's min_p 0.0", "Bonsai 2.5 row removed from catalog")
    }
    m.config.run.modelID = B
    if let bonsai = bonsaiRow {
        check("model exposes the filtered effort list", m.supportedEfforts == bonsai.supportedEfforts)
    } else {
        skip("model exposes the filtered effort list", "Bonsai 2.5 row removed from catalog")
    }
    m.config.run.modelID = "someone/Custom-Model:x"
    check("hand-typed ID offers every effort", m.supportedEfforts == CatalogModel.allEfforts)

    // E: reset forgets this model's profile and returns to its card.
    m.config.run.modelID = A
    m.resetModelProfile()
    check("reset cleared the stored profile", m.config.modelProfiles[A] == nil)
    check("reset re-applies the card (1.0 / 0.95 / 20)",
          m.config.sampling.temperature == 1.0 && m.config.sampling.topP == 0.95 && m.config.sampling.topK == 20,
          "\(m.config.sampling.temperature)/\(m.config.sampling.topP)/\(m.config.sampling.topK)")
    check("reset returns serve fields to auto",
          m.config.run.maxContext == "auto" && m.config.run.kvFormat == "auto" && m.config.run.languageOnly == false)
    check("reset re-mirrors the card into the serve defaults",
          m.config.run.samplingDefaults.contains("temperature=1.0")
            && m.config.run.samplingDefaults.contains("top_p=0.95"),
          "\(m.config.run.samplingDefaults)")

    // G: thinking off offers the card's non-thinking set, and only on click.
    m.config.sampling.reasoningEffort = "none"
    m.config.run.defaultReasoningEffort = "none"
    m.applyCardOffSampling()
    check("card's non-thinking set applied on request (0.7 / 0.80 / 20)",
          m.config.sampling.temperature == 0.7 && m.config.sampling.topP == 0.8 && m.config.sampling.topK == 20,
          "\(m.config.sampling.temperature)/\(m.config.sampling.topP)/\(m.config.sampling.topK)")
    check("the thinking-off set re-mirrors into the serve defaults",
          m.config.run.samplingDefaults.contains("temperature=0.7")
            && m.config.run.samplingDefaults.contains("top_p=0.8"),
          "\(m.config.run.samplingDefaults)")
    m.config.sampling.temperature = 0.55          // hand-tuned value must survive
    m.config.run.modelID = "someone/Custom-Model:x"
    m.applyCardOffSampling()
    check("hand-typed ID has no card, so nothing is rewritten",
          m.config.sampling.temperature == 0.55, "\(m.config.sampling.temperature)")
    check("the refused rewrite leaves the serve defaults alone (still the thinking-off mirror)",
          m.config.run.samplingDefaults.contains("temperature=0.7"),
          "\(m.config.run.samplingDefaults)")

    // H: what landed on disk reloads the same. The save is DEBOUNCED (~0.5 s after the last
    // edit), so pump the main actor until the coalesced write lands -- this also proves the
    // debounce actually fires; then the reread tests the round-trip.
    let landed = lgWaitMain(3) { ConfigStore.shared.load().sampling.temperature == 0.55 }
    check("debounced config save lands on disk", landed)
    let reread = ConfigStore.shared.load()
    check("B's card profile persisted", reread.modelProfiles[B]?.sampling.temperature == 1.0,
          "\(reread.modelProfiles[B]?.sampling.temperature ?? -1)")
    check("typed temp 0.55 survives a save", reread.sampling.temperature == 0.55,
          "\(reread.sampling.temperature)")
    check("schemaVersion stays 15", reread.run.schemaVersion == 15)
    // startOnLaunch is absent from this v2 fixture -- the tolerant decoder must default it
    // false, not throw the whole config back to factory (the Codable missing-key trap).
    check("startOnLaunch defaults false when the key is absent", reread.startOnLaunch == false)
    // The field bindings dual-write (session 10): an edit lands in the profile AND the
    // serve-default entry of the same name.
    let minPBinding = m.samplingBinding("min_p", \.minP)
    minPBinding.wrappedValue = 0.25
    check("a sampling field edit mirrors into the serve defaults",
          m.config.sampling.minP == 0.25 && m.config.run.samplingDefaults.contains("min_p=0.25"),
          "\(m.config.run.samplingDefaults)")

    // F: the SSD tier and the idle release reach the engine's command line, and the tier's
    // persistence follows the quota (the engine refuses it without one).
    var run = RunConfig()
    run.maxCacheDisk = "10G"
    run.persistentCache = true
    run.idleRelease = "60m"
    let args = SplashServer.buildArguments(for: run)
    check("serve carries the SSD quota", args.contains("--max-cache-disk") && args.contains("10G"))
    check("serve carries the persistent cache", args.contains("--persistent-cache"))
    check("serve carries the idle release", args.contains("--idle-release") && args.contains("60m"))
    var off = RunConfig()
    off.maxCacheDisk = "0"
    off.persistentCache = true
    check("no persistent cache without a quota",
          !SplashServer.buildArguments(for: off).contains("--persistent-cache"))
    off.persistentCache = false
    off.idleRelease = "auto"
    let offArgs = SplashServer.buildArguments(for: off)
    check("persistent cache can be turned off", !offArgs.contains("--persistent-cache"))
    check("auto leaves the engine's own idle release", !offArgs.contains("--idle-release"))
    off.maxCacheDisk = "auto"
    check("auto leaves the SSD quota to the engine", !SplashServer.buildArguments(for: off).contains("--max-cache-disk"))

    // F3: --persistent-cache follows the engine's real rule (serve_options.py:1041): it is
    // refused only when the quota is EXPLICITLY "0". A blank quota means auto -- a valid
    // quota -- so the flag still emits; and --cache-dir must never ride without it
    // (serve_options.py:1049 refuses the pair the other way).
    var pc = RunConfig()
    pc.persistentCache = true
    pc.maxCacheDisk = ""   // blank == auto
    pc.cacheDir = "/tmp/splash-cache"
    let pcAutoArgs = SplashServer.buildArguments(for: pc)
    check("blank quota (auto) still emits --persistent-cache",
          pcAutoArgs.contains("--persistent-cache"), pcAutoArgs.joined(separator: " "))
    check("--cache-dir rides with the auto-quota persistent cache",
          flagValue(pcAutoArgs, "--cache-dir") == "/tmp/splash-cache",
          pcAutoArgs.joined(separator: " "))
    pc.maxCacheDisk = "0"
    let pcOffArgs = SplashServer.buildArguments(for: pc)
    check("explicit 0 quota withholds --persistent-cache",
          !pcOffArgs.contains("--persistent-cache"), pcOffArgs.joined(separator: " "))
    check("--cache-dir never rides without --persistent-cache",
          !pcOffArgs.contains("--cache-dir"), pcOffArgs.joined(separator: " "))

    // F2: LAN serving. --host goes to the engine only when the toggle is on, and a config
    // written before the toggle existed must decode it defaulted, not throw (the Codable trap).
    check("loopback default: no --host on the command line",
          !SplashServer.buildArguments(for: RunConfig()).contains("--host"))
    var lan = RunConfig()
    lan.lanAccess = true
    let lanArgs = SplashServer.buildArguments(for: lan)
    check("LAN on: --host 0.0.0.0 reaches the engine",
          lanArgs.firstIndex(of: "--host").map { $0 + 1 < lanArgs.count && lanArgs[$0 + 1] == "0.0.0.0" } == true,
          lanArgs.joined(separator: " "))
    let lanHostArgs = SplashServer.buildArguments(for: lan, allowedHosts: ["10.0.0.221"])
    check("LAN on: --allowed-host carries the LAN address",
          lanHostArgs.firstIndex(of: "--allowed-host").map {
              $0 + 1 < lanHostArgs.count && lanHostArgs[$0 + 1] == "10.0.0.221"
          } == true, lanHostArgs.joined(separator: " "))
    check("no --allowed-host when none is passed",
          !SplashServer.buildArguments(for: lan).contains("--allowed-host"))

    // F2b: the Settings pane's engine-wide network/cache flags. Repeatable allowed-origin; the
    // write limit and cache dir each gated by the engine's own constraint; and the API key never
    // reaching argv (it goes to the child environment in launch(), not here).
    var net = RunConfig()
    net.allowedOrigins = ["tauri://localhost", "", "app://local"]
    let netArgs = SplashServer.buildArguments(for: net)
    check("allowed-origin is repeatable and drops empties",
          netArgs.reduce(into: 0) { if $1 == "--allowed-origin" { $0 += 1 } } == 2
            && netArgs.contains("tauri://localhost") && netArgs.contains("app://local"),
          netArgs.joined(separator: " "))
    var wr = RunConfig()
    wr.maxCacheDisk = "10G"
    wr.maxCacheDiskWrites = "200G"
    wr.cacheDir = "/tmp/splash-cache"
    wr.persistentCache = true
    let wrArgs = SplashServer.buildArguments(for: wr)
    check("write limit reaches the engine when the cache is on",
          flagValue(wrArgs, "--max-cache-disk-writes") == "200G", wrArgs.joined(separator: " "))
    check("cache dir reaches the engine with persistence on",
          flagValue(wrArgs, "--cache-dir") == "/tmp/splash-cache")
    wr.maxCacheDisk = "0"
    check("write limit withheld when the cache is off",
          !SplashServer.buildArguments(for: wr).contains("--max-cache-disk-writes"))
    wr.maxCacheDisk = "10G"
    wr.persistentCache = false
    check("cache dir withheld without persistence",
          !SplashServer.buildArguments(for: wr).contains("--cache-dir"))
    // The 40th option (engine 1.7.6): the spacing the SSD cache writes a conversation's earlier
    // turns at. Gated by the tier like the write limit -- the engine refuses a non-default
    // spacing with the tier off (serve_options.py:1091).
    var chs = RunConfig()
    chs.maxCacheDisk = "10G"
    chs.cacheHistorySpacing = "16K"
    check("cache history spacing reaches the engine when the cache is on",
          flagValue(SplashServer.buildArguments(for: chs), "--cache-history-spacing") == "16K",
          SplashServer.buildArguments(for: chs).joined(separator: " "))
    chs.maxCacheDisk = "0"
    check("cache history spacing withheld when the cache is off",
          !SplashServer.buildArguments(for: chs).contains("--cache-history-spacing"))
    // The 41st/42nd options (engine 1.7.8): finish-thinking and the loop adapter. Both are
    // model-shape; the launch path clears them for a model whose family lacks the fact.
    var s11 = RunConfig()
    s11.strictThinking = "on"
    s11.loopAdapter = "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2"
    let s11Args = SplashServer.buildArguments(for: s11)
    check("strict thinking reaches the engine when on", flagValue(s11Args, "--strict-thinking") == "on",
          s11Args.joined(separator: " "))
    check("loop adapter reaches the engine",
          flagValue(s11Args, "--loop-adapter") == "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2",
          s11Args.joined(separator: " "))
    let s11Defaults = SplashServer.buildArguments(for: RunConfig())
    check("schema-11 flags stay off the command line by default",
          !s11Defaults.contains("--strict-thinking") && !s11Defaults.contains("--loop-adapter"),
          s11Defaults.joined(separator: " "))
    // A pasted value with stray spaces must not ride to the engine: its Hub-repo parser
    // rejects them and the launch dies (observed in UAT, 2026-12-07).
    var wsLoop = RunConfig()
    wsLoop.loopAdapter = "  o/r:f  "
    check("loop adapter is trimmed at the argv chokepoint",
          flagValue(SplashServer.buildArguments(for: wsLoop), "--loop-adapter") == "o/r:f",
          SplashServer.buildArguments(for: wsLoop).joined(separator: " "))
    wsLoop.loopAdapter = "   "
    check("a whitespace-only loop adapter emits no flag",
          !SplashServer.buildArguments(for: wsLoop).contains("--loop-adapter"))
    // Absent → defaulted, present → round-tripped (the Codable trap, schema-11 edition).
    let preS11 = #"{"run":{"port":8123,"modelID":"someone/Model:x"}}"#
    if let p11d = preS11.data(using: .utf8),
       let p11 = try? JSONDecoder().decode(AppConfig.self, from: p11d) {
        check("schema-11 fields absent decode defaulted without losing the config",
              p11.run.strictThinking == "off" && p11.run.loopAdapter.isEmpty
                && p11.run.port == 8123 && p11.run.modelID == "someone/Model:x")
    } else {
        check("schema-11 fields absent decode defaulted without losing the config", false, "decoder threw")
    }
    var s11cfg = AppConfig()
    s11cfg.run.strictThinking = "on"
    s11cfg.run.loopAdapter = "o/r:f"
    if let s11e = try? JSONEncoder().encode(s11cfg),
       let s11back = try? JSONDecoder().decode(AppConfig.self, from: s11e) {
        check("schema-11 fields round-trip through a save",
              s11back.run.strictThinking == "on" && s11back.run.loopAdapter == "o/r:f")
    } else {
        check("schema-11 fields round-trip through a save", false, "encode/decode threw")
    }
    // The capability facts gate the Model tab and the launch clear. Every curated row resolves
    // by its family (installed or not -- the recorded family agrees with the curated one by the
    // drift guard's construction); a typed ID not on disk offers both. Stock rows (empty curated
    // family, e.g. Bonsai) are exempt: when installed, the engine's recorded family decides.
    let capsDrift = CatalogModel.catalog.filter { entry in
        guard !entry.family.isEmpty else { return false }
        let want = (CatalogModel.reasoningSwitchFamilies.contains(entry.family),
                    CatalogModel.loopingFamilies.contains(entry.family))
        let got = CatalogModel.capabilityFlags(forModelID: entry.id)
        return got != want
    }.map(\.id)
    check("capability flags match each catalog row's family", capsDrift.isEmpty, "\(capsDrift)")
    check("a Qwen4 row runs loops, a Qwen3.8 row does not",
          CatalogModel.capabilityFlags(forModelID: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M") == (true, true)
            && CatalogModel.capabilityFlags(forModelID: "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M") == (true, false)
            && CatalogModel.capabilityFlags(forModelID: "unsloth/flint-GGUF:UD-Q4_K_XL") == (false, false))
    // Bonsai resolves the deferred caveat: installed, the engine records it as Qwen3.8-27B
    // (a dense Qwen), so its card offers reasoning switching -- the recorded family wins over
    // the empty curated one. Skipped where Bonsai isn't installed.
    let bonsaiID = "prism-ml/Ternary-Bonsai-2-27B-gguf:PQ2_0"
    if EngineFacts.installedFamily(forModelID: bonsaiID) == "Qwen3.8-27B" {
        check("an installed Bonsai offers reasoning switching per its recorded family",
              CatalogModel.capabilityFlags(forModelID: bonsaiID) == (true, false),
              "\(CatalogModel.capabilityFlags(forModelID: bonsaiID))")
    } else {
        skip("an installed Bonsai offers reasoning switching per its recorded family",
             "Bonsai not installed")
    }
    check("a typed ID not on disk offers both flags",
          CatalogModel.capabilityFlags(forModelID: "someone/New-Model:x") == (true, true))
    // The launch clear: a stale strict-thinking / loop-adapter must not ride to a model whose
    // family lacks the fact (the saved config keeps them).
    var clr = RunConfig()
    clr.modelID = "unsloth/flint-GGUF:UD-Q4_K_XL"
    clr.strictThinking = "on"
    clr.loopAdapter = "o/r:f"
    clr.clearingUnsupportedMemoryKnobs(forModelID: clr.modelID)
    check("launch clear drops the schema-11 fields for a family that lacks the fact",
          clr.strictThinking == "off" && clr.loopAdapter.isEmpty,
          "\(clr.strictThinking) \(clr.loopAdapter)")
    // Schema 13 (engine 1.8.0): --ple-file-cache rides the profile behind the streamed_table gate
    // (ple_table before engine 1.9.3),
    // and --kv-format gains nvfp4 for Qwen4-35B-A3B alone (the engine's families report carries
    // it as kv_formats since 1.8.0; curated on the rows, drift-guarded when the engine reports).
    var s13 = RunConfig()
    s13.pleFileCache = "on"
    s13.kvFormat = "nvfp4"
    let s13Args = SplashServer.buildArguments(for: s13)
    check("PLE file cache reaches the engine when on", flagValue(s13Args, "--ple-file-cache") == "on",
          s13Args.joined(separator: " "))
    check("kv-format nvfp4 reaches the engine", flagValue(s13Args, "--kv-format") == "nvfp4",
          s13Args.joined(separator: " "))
    let s13Defaults = SplashServer.buildArguments(for: RunConfig())
    check("schema-13 flags stay off the command line by default",
          !s13Defaults.contains("--ple-file-cache"), s13Defaults.joined(separator: " "))
    let preS13 = #"{"run":{"port":8124,"modelID":"someone/Model:x"}}"#
    if let p13d = preS13.data(using: .utf8),
       let p13 = try? JSONDecoder().decode(AppConfig.self, from: p13d) {
        check("schema-13 fields absent decode defaulted without losing the config",
              p13.run.pleFileCache == "auto" && p13.run.port == 8124)
    } else {
        check("schema-13 fields absent decode defaulted without losing the config", false, "decoder threw")
    }
    var s13cfg = AppConfig()
    s13cfg.run.pleFileCache = "on"
    if let s13e = try? JSONEncoder().encode(s13cfg),
       let s13back = try? JSONDecoder().decode(AppConfig.self, from: s13e) {
        check("schema-13 fields round-trip through a save", s13back.run.pleFileCache == "on")
    } else {
        check("schema-13 fields round-trip through a save", false, "encode/decode threw")
    }
    // Schema 14 (engine 1.8.1): the two booleans became mode strings, --gpu-share and the LoRA
    // adapter directory joined. The legacy JSON booleans must map onto the modes (an untouched
    // false meant the engine's default: ple off→auto since 1.8.1, strict stayed off), and the
    // new fields back-fill.
    let legacyBools = #"{"run":{"port":8125,"modelID":"someone/Model:x","pleFileCache":false,"strictThinking":true}}"#
    if let lbData = legacyBools.data(using: .utf8),
       let lb = try? JSONDecoder().decode(AppConfig.self, from: lbData) {
        check("legacy boolean modes decode onto the engine-1.8.1 defaults without losing the config",
              lb.run.pleFileCache == "auto" && lb.run.strictThinking == "on"
                && lb.run.port == 8125 && lb.run.modelID == "someone/Model:x")
    } else {
        check("legacy boolean modes decode onto the engine-1.8.1 defaults without losing the config", false, "decoder threw")
    }
    let legacyProfile = #"{"modelProfiles":{"someone/Model:x":{"pleFileCache":true,"strictThinking":false}}}"#
    if let lpData = legacyProfile.data(using: .utf8),
       let lp = try? JSONDecoder().decode(AppConfig.self, from: lpData),
       let prof = lp.modelProfiles["someone/Model:x"] {
        check("a legacy profile's booleans decode onto the modes too",
              prof.pleFileCache == "on" && prof.strictThinking == "off")
    } else {
        check("a legacy profile's booleans decode onto the modes too", false, "decoder threw")
    }
    let legacyNulls = #"{"run":{"port":8126,"modelID":"someone/Model:x","pleFileCache":null,"strictThinking":5}}"#
    if let lnData = legacyNulls.data(using: .utf8),
       let ln = try? JSONDecoder().decode(AppConfig.self, from: lnData) {
        check("null/wrong-type mode keys fall back to the defaults without losing the config",
              ln.run.pleFileCache == "auto" && ln.run.strictThinking == "off"
                && ln.run.port == 8126 && ln.run.modelID == "someone/Model:x")
    } else {
        check("null/wrong-type mode keys fall back to the defaults without losing the config",
              false, "decoder threw")
    }
    let s14Defaults = SplashServer.buildArguments(for: RunConfig())
    check("schema-14 flags stay off the command line at their defaults",
          !s14Defaults.contains("--ple-file-cache") && !s14Defaults.contains("--gpu-share")
            && !s14Defaults.contains("--lora"), s14Defaults.joined(separator: " "))
    var s14 = RunConfig()
    s14.pleFileCache = "off"
    s14.strictThinking = "auto"
    s14.gpuShare = 80
    s14.loraDir = "  /tmp/adapters/qwen-lora  "
    let s14Args = SplashServer.buildArguments(for: s14)
    check("an explicit PLE mode rides with its value", flagValue(s14Args, "--ple-file-cache") == "off",
          s14Args.joined(separator: " "))
    check("strict thinking's auto mode rides", flagValue(s14Args, "--strict-thinking") == "auto",
          s14Args.joined(separator: " "))
    check("gpu share rides below the default", flagValue(s14Args, "--gpu-share") == "80",
          s14Args.joined(separator: " "))
    check("the LoRA directory rides trimmed, like the loop adapter",
          flagValue(s14Args, "--lora") == "/tmp/adapters/qwen-lora", s14Args.joined(separator: " "))
    var wsLora = RunConfig()
    wsLora.loraDir = "   "
    check("a whitespace-only LoRA directory emits no flag",
          !SplashServer.buildArguments(for: wsLora).contains("--lora"))
    var s14cfg = AppConfig()
    s14cfg.run.pleFileCache = "on"
    s14cfg.run.strictThinking = "auto"
    s14cfg.run.gpuShare = 75
    s14cfg.run.loraDir = "/tmp/adapters/qwen-lora"
    if let s14e = try? JSONEncoder().encode(s14cfg),
       let s14back = try? JSONDecoder().decode(AppConfig.self, from: s14e) {
        check("schema-14 fields round-trip through a save",
              s14back.run.pleFileCache == "on" && s14back.run.strictThinking == "auto"
                && s14back.run.gpuShare == 75 && s14back.run.loraDir == "/tmp/adapters/qwen-lora")
    } else {
        check("schema-14 fields round-trip through a save", false, "encode/decode threw")
    }
    // v13→v14: the decoder maps the legacy booleans and back-fills the new fields, so the step
    // rewrites nothing already set.
    var v13 = AppConfig()
    v13.run.schemaVersion = 13
    v13.run.modelID = A
    v13.run.pleFileCache = "on"
    v13.run.gpuShare = 90
    ConfigStore.migrate(&v13)
    check("v13 config migrates to schema 15 with its values untouched",
          v13.run.schemaVersion == 15 && v13.run.pleFileCache == "on" && v13.run.gpuShare == 90,
          "\(v13.run.schemaVersion ?? -1)")
    // Schema 15 (engine 1.9.1): --decode-gap joins as a global numeric field and
    // --expert-file-cache as a per-model mode beside pleFileCache; the q4_gs32_zpf16 kv choice
    // rides the families' kv_formats fact.
    var s15 = RunConfig()
    s15.decodeGap = "250"
    s15.expertFileCache = "on"
    let s15Args = SplashServer.buildArguments(for: s15)
    check("decode gap reaches the engine when set", flagValue(s15Args, "--decode-gap") == "250",
          s15Args.joined(separator: " "))
    check("expert file cache reaches the engine when on",
          flagValue(s15Args, "--expert-file-cache") == "on", s15Args.joined(separator: " "))
    let s15Defaults = SplashServer.buildArguments(for: RunConfig())
    check("schema-15 flags stay off the command line by default",
          !s15Defaults.contains("--decode-gap") && !s15Defaults.contains("--expert-file-cache"),
          s15Defaults.joined(separator: " "))
    let preS15 = #"{"run":{"port":8127,"modelID":"someone/Model:x"}}"#
    if let p15d = preS15.data(using: .utf8),
       let p15 = try? JSONDecoder().decode(AppConfig.self, from: p15d) {
        check("schema-15 fields absent decode defaulted without losing the config",
              p15.run.decodeGap.isEmpty && p15.run.expertFileCache == "off" && p15.run.port == 8127)
    } else {
        check("schema-15 fields absent decode defaulted without losing the config", false, "decoder threw")
    }
    var s15cfg = AppConfig()
    s15cfg.run.decodeGap = "750"
    s15cfg.run.expertFileCache = "on"
    if let s15e = try? JSONEncoder().encode(s15cfg),
       let s15back = try? JSONDecoder().decode(AppConfig.self, from: s15e) {
        check("schema-15 fields round-trip through a save",
              s15back.run.decodeGap == "750" && s15back.run.expertFileCache == "on")
    } else {
        check("schema-15 fields round-trip through a save", false, "encode/decode threw")
    }
    // The per-model plumbing: snapshot captures expertFileCache, apply writes it back.
    var snapCfg = AppConfig()
    snapCfg.run.modelID = A
    snapCfg.run.expertFileCache = "on"
    let snapProfile = ModelProfile.snapshot(of: snapCfg)
    var applied = AppConfig()
    applied.apply(profile: snapProfile)
    check("expert file cache rides the model profile",
          snapProfile.expertFileCache == "on" && applied.run.expertFileCache == "on",
          "\(snapProfile.expertFileCache) \(applied.run.expertFileCache)")
    // v14→v15: additive fields, so the step rewrites nothing already set.
    var v14 = AppConfig()
    v14.run.schemaVersion = 14
    v14.run.modelID = A
    v14.run.decodeGap = "300"
    ConfigStore.migrate(&v14)
    check("v14 config migrates to schema 15 with its values untouched",
          v14.run.schemaVersion == 15 && v14.run.decodeGap == "300",
          "\(v14.run.schemaVersion ?? -1)")
    // LoRA from Hub: AppModel fetches a repo spelling into the engine's cache before launch
    // and serve gets the resolved folder; buildArguments itself passes whatever loraDir holds.
    check("a Hub repo spelling is detected for the pre-launch fetch",
          SplashServer.loraIsHubRepo("sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2")
            && SplashServer.loraIsHubRepo("owner/repo")
            && SplashServer.loraIsHubRepo("_owner/repo")
            && !SplashServer.loraIsHubRepo("/Models/my-adapter")
            && !SplashServer.loraIsHubRepo("~/my-adapter")
            && !SplashServer.loraIsHubRepo("my-adapter")
            && !SplashServer.loraIsHubRepo("owner/repo:a..b")
            && !SplashServer.loraIsHubRepo("owner/repo:")
            && !SplashServer.loraIsHubRepo("owner/repo.")
            && !SplashServer.loraIsHubRepo("bad repo")
            && !SplashServer.loraIsHubRepo(""),
          "detection table")
    // The fileExists branch needs a string that BOTH matches the repo regex and exists -- an
    // absolute path fails the regex regardless, so stage a nested relative fixture under the
    // harness cwd (run.sh cd's to scripts/profile-test/).
    let loraFixtureRoot = "splashgui-lora-pin-\(UUID().uuidString)"
    if (try? FileManager.default.createDirectory(
            atPath: FileManager.default.currentDirectoryPath + "/" + loraFixtureRoot + "/inner",
            withIntermediateDirectories: true)) != nil {
        check("an existing local path stays local -- the fileExists branch on a regex-matched spelling",
              !SplashServer.loraIsHubRepo(loraFixtureRoot + "/inner"))
        try? FileManager.default.removeItem(
            atPath: FileManager.default.currentDirectoryPath + "/" + loraFixtureRoot)
    } else {
        skip("existing local path stays local (fileExists branch)",
             "could not stage the cwd-relative fixture")
    }
    let compOut = #"{"event": "progress", "pct": 50}"# + "\n"
        + #"{"event": "component", "kind": "lora", "repo": "owner/repo", "path": "/cache/snap/folder"}"#
    check("the component event's path is parsed out of the fetch output",
          SplashServer.lastComponentEvent(from: compOut)?["path"] as? String == "/cache/snap/folder")
    check("an error event's message is the failure wording",
          SplashServer.lastComponentEvent(from: #"{"event": "error", "message": "cannot fetch owner/repo"}"#)?["message"] as? String
            == "cannot fetch owner/repo")
    check("output without a component or error event yields none",
          SplashServer.lastComponentEvent(from: "plain text\n") == nil)
    var hubLora = RunConfig()
    hubLora.loraDir = "owner/repo:folder"
    check("a repo spelling rides --lora as typed until the fetch replaces it",
          flagValue(SplashServer.buildArguments(for: hubLora), "--lora") == "owner/repo:folder")
    let nvfp4Rows = CatalogModel.catalog.filter { $0.supportsNvfp4 }.map(\.id)
    check("only the Qwen4-35B-A3B rows claim nvfp4",
          Set(nvfp4Rows) == ["unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", "mlx-community/Qwen4-35B-A3B-4bit",
                             "unsloth/Qwen4-35B-A3B-GGUF:UD-Q2_K_XL"],
          "\(nvfp4Rows)")
    let q4Rows = CatalogModel.catalog.filter { $0.supportsQ4Kv }.map(\.id)
    check("only the Muse-Glimmer rows claim q4",
          Set(q4Rows) == ["meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K",
                          "mlx-community/Muse-Glimmer-1.5-30B-MLX-4bit"],
          "\(q4Rows)")
    // Engine 1.9.3 adds Mistral 5 Nano in this exact TSV order. These rows also pin the
    // family-specific sampling and reasoning choices that differ from the generic card defaults.
    let mistralRows = CatalogModel.catalog.filter { $0.family == "NemoChonk-Nano-95B-A7B" }
    check("1.9.3 catalog adds all three Mistral rows in engine order",
          mistralRows.map(\.id) == [
              "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp",
              "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS",
              "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS",
          ], "\(mistralRows.map(\.id))")
    check("Mistral rows carry streamed-table, expert and recurrent-state facts",
          mistralRows.count == 3 && mistralRows.allSatisfy {
              $0.supportsPleMemory && $0.supportsExpertMemory && $0.supportsRecurrentState
                && !$0.supportsSparseKvMemory && !$0.supportsNvfp4 && !$0.supportsQ4Kv
          })
    check("Mistral rows use family sampling and effort choices",
          mistralRows.count == 3 && mistralRows.allSatisfy {
              $0.cardTemperature == 1.0 && $0.cardTopP == 1.0 && $0.cardTopK == 0
                && $0.cardMinP == 0.005 && $0.supportedEfforts == ["low", "high", "max"]
          })
    let museRows = CatalogModel.catalog.filter { $0.family == "Muse-Glimmer-1.5-30B" }
    check("Muse Glimmer rows omit reasoning-off",
          museRows.count == 2 && museRows.allSatisfy {
              $0.supportedEfforts == ["low", "medium", "high", "xhigh"]
          })
    check("Mistral does not offer strict-thinking or loops",
          CatalogModel.capabilityFlags(forModelID: "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp") == (false, false))
    var clr13 = RunConfig()
    clr13.modelID = "unsloth/flint-GGUF:UD-Q4_K_XL"
    clr13.kvFormat = "nvfp4"
    clr13.clearingUnsupportedMemoryKnobs(forModelID: clr13.modelID)
    check("launch clear drops a stale nvfp4 for a family that lacks it", clr13.kvFormat == "auto",
          clr13.kvFormat)
    // Schema 15 (engine 1.9.1): expertFileCache joins the expert gate, and a stale
    // q4_gs32_zpf16 resets to Auto for a family that was never trained with it. Qwen3.8-27B
    // has neither experts nor a q4 kv_formats entry.
    var clr15 = RunConfig()
    clr15.modelID = A
    clr15.expertFileCache = "on"
    clr15.kvFormat = "q4_gs32_zpf16"
    clr15.clearingUnsupportedMemoryKnobs(forModelID: clr15.modelID)
    check("launch clear drops expert file cache and a stale q4 for families that lack them",
          clr15.expertFileCache == "off" && clr15.kvFormat == "auto",
          "\(clr15.expertFileCache) \(clr15.kvFormat)")
    // The cleared launch copy must not ride "auto" to argv: the engine's --kv-format choices are
    // int8/bf16/nvfp4/q4_gs32_zpf16 (serve_options.py), so buildArguments drops auto/empty.
    var clrArgv = RunConfig()
    clrArgv.modelID = A
    clrArgv.kvFormat = "q4_gs32_zpf16"
    clrArgv.clearingUnsupportedMemoryKnobs(forModelID: clrArgv.modelID)
    check("cleared kv-format auto never rides argv (the engine refuses the value)",
          !SplashServer.buildArguments(for: clrArgv).contains("--kv-format"),
          SplashServer.buildArguments(for: clrArgv).joined(separator: " "))
    var efcOn = RunConfig()
    efcOn.expertFileCache = "on"
    var efcHandEdited = RunConfig()
    efcHandEdited.expertFileCache = "true"
    check("expert file cache rides only on == on; hand-edited modes stay off argv",
          flagValue(SplashServer.buildArguments(for: efcOn), "--expert-file-cache") == "on"
            && !SplashServer.buildArguments(for: efcHandEdited).contains("--expert-file-cache"),
          SplashServer.buildArguments(for: efcOn).joined(separator: " "))
    var key = RunConfig()
    key.apiKey = "s3cret"
    check("api key never appears in argv (secret → env)",
          !SplashServer.buildArguments(for: key).contains("--api-key")
            && !SplashServer.buildArguments(for: key).contains("s3cret"),
          SplashServer.buildArguments(for: key).joined(separator: " "))
    // Defaults keep every new flag off the command line.
    let netDefaults = SplashServer.buildArguments(for: RunConfig())
    check("new network/cache flags stay off the command line by default",
          !netDefaults.contains("--allowed-origin") && !netDefaults.contains("--max-cache-disk-writes")
            && !netDefaults.contains("--cache-dir") && !netDefaults.contains("--cache-history-spacing"),
          netDefaults.joined(separator: " "))
    // A config written before these fields existed decodes them defaulted -- not the whole config
    // to factory (the Codable missing-key trap).
    let preSettings = #"{"run":{"port":8123,"modelID":"someone/Model:x"}}"#
    if let psd = preSettings.data(using: .utf8),
       let pscfg = try? JSONDecoder().decode(AppConfig.self, from: psd) {
        check("new engine-wide fields absent decode defaulted without losing the config",
              pscfg.run.allowedHosts.isEmpty && pscfg.run.allowedOrigins.isEmpty
                && pscfg.run.apiKey.isEmpty && pscfg.run.maxCacheDiskWrites.isEmpty
                && pscfg.run.cacheDir.isEmpty && pscfg.run.cacheHistorySpacing.isEmpty
                && pscfg.run.port == 8123
                && pscfg.run.modelID == "someone/Model:x")
    } else {
        check("new engine-wide fields absent decode defaulted without losing the config", false, "decoder threw")
    }
    var sround = AppConfig()
    sround.run.allowedHosts = ["host.docker.internal", "mymac.local"]
    sround.run.allowedOrigins = ["tauri://localhost"]
    sround.run.apiKey = "abc123"
    sround.run.maxCacheDiskWrites = "200G"
    sround.run.cacheDir = "/tmp/c"
    sround.run.cacheHistorySpacing = "16K"
    if let sd = try? JSONEncoder().encode(sround),
       let sback = try? JSONDecoder().decode(AppConfig.self, from: sd) {
        check("new engine-wide fields round-trip through a save",
              sback.run.allowedHosts == ["host.docker.internal", "mymac.local"]
                && sback.run.allowedOrigins == ["tauri://localhost"]
                && sback.run.apiKey == "abc123" && sback.run.maxCacheDiskWrites == "200G"
                && sback.run.cacheDir == "/tmp/c" && sback.run.cacheHistorySpacing == "16K")
    } else {
        check("new engine-wide fields round-trip through a save", false, "encode/decode threw")
    }
    let noLan = #"{"run":{"port":8123,"modelID":"someone/Model:x"}}"#
    if let nd = noLan.data(using: .utf8),
       let ncfg = try? JSONDecoder().decode(AppConfig.self, from: nd) {
        check("lanAccess absent decodes false without losing the config",
              ncfg.run.lanAccess == false && ncfg.run.port == 8123
                && ncfg.run.modelID == "someone/Model:x")
    } else {
        check("lanAccess absent decodes false without losing the config", false, "decoder threw")
    }
    var lcfg = AppConfig()
    lcfg.run.lanAccess = true
    if let ld = try? JSONEncoder().encode(lcfg),
       let lback = try? JSONDecoder().decode(AppConfig.self, from: ld) {
        check("lanAccess round-trips through a save", lback.run.lanAccess == true)
    } else {
        check("lanAccess round-trips through a save", false, "encode/decode threw")
    }

    // F3: the serve options (offline, thinking budget, verify-rows, served name, arch memory
    // knobs). Defaults stay off the command line, a config written before they existed decodes
    // them defaulted (the Codable trap), and the arch knobs reach only models that have the
    // memory they tune.
    func flagValue(_ args: [String], _ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    let plainArgs = SplashServer.buildArguments(for: RunConfig())
    check("new serve options stay off the command line by default",
          !plainArgs.contains("--offline") && !plainArgs.contains("--thinking-token-budget")
            && !plainArgs.contains("--verify-rows") && !plainArgs.contains("--served-model-name")
            && !plainArgs.contains("--announce-served-name") && !plainArgs.contains("--ple-memory")
            && !plainArgs.contains("--expert-memory") && !plainArgs.contains("--sparse-kv-memory"),
          plainArgs.joined(separator: " "))
    var so = RunConfig()
    so.offline = true
    so.thinkingTokenBudget = "16384"
    so.verifyRowsAll = true
    so.servedModelName = "qwen27"
    so.pleMemory = "2G"
    so.expertMemory = "16G"
    so.sparseKvMemory = "1200M"
    let soArgs = SplashServer.buildArguments(for: so)
    check("offline reaches the engine", soArgs.contains("--offline"))
    check("thinking budget reaches the engine",
          flagValue(soArgs, "--thinking-token-budget") == "16384", soArgs.joined(separator: " "))
    check("verify-rows all reaches the engine", flagValue(soArgs, "--verify-rows") == "all")
    check("served name reaches the engine", flagValue(soArgs, "--served-model-name") == "qwen27")
    check("a served name rides --announce-served-name automatically", soArgs.contains("--announce-served-name"))
    check("PLE memory reaches the engine", flagValue(soArgs, "--ple-memory") == "2G")
    check("expert memory reaches the engine", flagValue(soArgs, "--expert-memory") == "16G")
    check("sparse-KV memory reaches the engine", flagValue(soArgs, "--sparse-kv-memory") == "1200M")
    let noOptions = #"{"run":{"port":8123,"modelID":"someone/Model:x"}}"#
    if let od = noOptions.data(using: .utf8),
       let ocfg = try? JSONDecoder().decode(AppConfig.self, from: od) {
        check("serve options absent decode defaulted without losing the config",
              ocfg.run.offline == false && ocfg.run.thinkingTokenBudget.isEmpty
                && ocfg.run.verifyRowsAll == false && ocfg.run.servedModelName.isEmpty
                && ocfg.run.pleMemory.isEmpty
                && ocfg.run.expertMemory.isEmpty && ocfg.run.sparseKvMemory.isEmpty
                && ocfg.run.port == 8123 && ocfg.run.modelID == "someone/Model:x")
    } else {
        check("serve options absent decode defaulted without losing the config", false, "decoder threw")
    }
    var ocfg2 = AppConfig()
    ocfg2.run.offline = true
    ocfg2.run.thinkingTokenBudget = "16384"
    ocfg2.run.servedModelName = "qwen27"
    ocfg2.run.pleMemory = "2G"
    if let od2 = try? JSONEncoder().encode(ocfg2),
       let oback = try? JSONDecoder().decode(AppConfig.self, from: od2) {
        check("serve options round-trip through a save",
              oback.run.offline == true && oback.run.thinkingTokenBudget == "16384"
                && oback.run.servedModelName == "qwen27"
                && oback.run.pleMemory == "2G")
    } else {
        check("serve options round-trip through a save", false, "encode/decode threw")
    }
    // A config written before the announce toggle existed carries the key; the tolerant decoder
    // ignores it, and the served name alone drives the flag (owner, session 12).
    let legacyAnnounce = #"{"run":{"servedModelName":"qwen27","announceServedName":true}}"#
    if let ld = legacyAnnounce.data(using: .utf8),
       let lcfg = try? JSONDecoder().decode(AppConfig.self, from: ld) {
        check("legacy announceServedName key decodes; the name drives the flag",
              lcfg.run.servedModelName == "qwen27"
                && SplashServer.buildArguments(for: lcfg.run).contains("--announce-served-name"))
    } else {
        check("legacy announceServedName key decodes; the name drives the flag", false, "decoder threw")
    }
    // The arch gate on the launch copy: knobs (and the state precisions) typed for a model
    // that lacks the memory never reach the engine; the models that have them keep them.
    let flashNextID = "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0"
    let moeID = "unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q4_K_M"
    func knobsKept(_ id: String) -> (ple: Bool, expert: Bool, sparseKv: Bool, state: Bool) {
        var r = RunConfig()
        r.pleMemory = "2G"
        r.expertMemory = "16G"
        r.sparseKvMemory = "1200M"
        r.stateFormat = "bf16"
        r.cachedStates = "exact"
        r.clearingUnsupportedMemoryKnobs(forModelID: id)
        return (!r.pleMemory.isEmpty, !r.expertMemory.isEmpty, !r.sparseKvMemory.isEmpty,
                // kept = still at the typed non-default values; cleared = reset to the engine's
                r.stateFormat == "bf16" && r.cachedStates == "exact")
    }
    let denseKept = knobsKept(A)
    check("knobs dropped for a dense 27B row",
          !denseKept.ple && !denseKept.expert && !denseKept.sparseKv)
    // The 27B HAS a recurrent state (engine fact), so the state precisions survive on it;
    // Flint does not, so the launch copy resets them to the engine defaults.
    check("the 27B keeps the state precisions (recurrent_state true)", denseKept.state)
    let flintKept = knobsKept("unsloth/flint-GGUF:UD-Q4_K_XL")
    check("Flint drops the state precisions (recurrent_state false)", !flintKept.state)
    let fnKept = knobsKept(flashNextID)
    check("Flash-Next keeps PLE, sparse-KV and experts",
          fnKept.ple && fnKept.sparseKv && fnKept.expert)
    let moeKept = knobsKept(moeID)
    check("MoE keeps experts, drops PLE and sparse-KV",
          moeKept.expert && !moeKept.ple && !moeKept.sparseKv)
    let customFN = knobsKept("someone/MyQwen3.8-Flash-Next-Quant:Q4")
    let customNone = knobsKept("someone/Custom-Model:x")
    // A typed ID not yet on disk has an unknown arch (no model.json, not a catalog row), so every
    // knob is offered and kept -- the engine ignores the ones the model lacks. The old name
    // heuristic is gone: it mis-tagged re-quants, which is the whole reason for the engine path.
    check("a typed ID not yet on disk shows every knob (arch unknown until installed)",
          customFN.ple && customFN.expert && customFN.sparseKv && customFN.state
            && customNone.ple && customNone.expert && customNone.sparseKv && customNone.state)

    // F4: the schema-10 full-exposure flags. Defaults keep every flag off the command line;
    // set values reach it; the two engine-mutually-exclusive pairs are guarded at emission
    // (reasoning override vs default effort, ANE off vs recalibrate); and the fields decode
    // defaulted when absent (the Codable trap) and round-trip through a save.
    let s10Defaults = SplashServer.buildArguments(for: RunConfig())
    check("schema-10 flags stay off the command line by default",
          !s10Defaults.contains("--weights") && !s10Defaults.contains("--state-format")
            && !s10Defaults.contains("--cached-states") && !s10Defaults.contains("--activations")
            && !s10Defaults.contains("--thinking-end-text") && !s10Defaults.contains("--sampling-default")
            && !s10Defaults.contains("--reasoning-effort") && !s10Defaults.contains("--chat-template-file")
            && !s10Defaults.contains("--max-request-size") && !s10Defaults.contains("--max-image-pixels")
            && !s10Defaults.contains("--request-timeout") && !s10Defaults.contains("--shutdown-timeout")
            && !s10Defaults.contains("--queue-size") && !s10Defaults.contains("--max-concurrent-requests")
            && !s10Defaults.contains("--disable-ane") && !s10Defaults.contains("--recalibrate-ane")
            && !s10Defaults.contains("--allow-idle-sleep"),
          s10Defaults.joined(separator: " "))
    var s10 = RunConfig()
    s10.weights = "auto"
    s10.stateFormat = "bf16"
    s10.cachedStates = "exact"
    s10.activations = "bf16"
    s10.thinkingEndText = "now answer</think>"
    s10.samplingDefaults = ["temperature=0.7", "", "top_k=40"]
    s10.chatTemplateFile = "/tmp/tpl.jinja"
    s10.maxRequestSize = "256M"
    s10.maxImagePixels = "1048576"
    s10.requestTimeout = "30m"
    s10.shutdownTimeout = "off"
    s10.queueSize = "16"
    s10.maxConcurrentRequests = "2"
    s10.disableANE = true
    s10.recalibrateANE = true   // set together with disableANE: the engine refuses the pair
    s10.allowIdleSleep = true
    let s10Args = SplashServer.buildArguments(for: s10)
    check("weights auto reaches the engine", flagValue(s10Args, "--weights") == "auto")
    check("state format reaches the engine", flagValue(s10Args, "--state-format") == "bf16")
    check("cached states reaches the engine", flagValue(s10Args, "--cached-states") == "exact")
    check("activations reach the engine", flagValue(s10Args, "--activations") == "bf16")
    check("thinking end text reaches the engine",
          flagValue(s10Args, "--thinking-end-text") == "now answer</think>")
    check("sampling-default is repeatable and drops empties",
          s10Args.reduce(into: 0) { if $1 == "--sampling-default" { $0 += 1 } } == 2
            && s10Args.contains("temperature=0.7") && s10Args.contains("top_k=40"),
          s10Args.joined(separator: " "))
    check("chat template file reaches the engine",
          flagValue(s10Args, "--chat-template-file") == "/tmp/tpl.jinja")
    check("the six request limits reach the engine",
          flagValue(s10Args, "--max-request-size") == "256M"
            && flagValue(s10Args, "--max-image-pixels") == "1048576"
            && flagValue(s10Args, "--request-timeout") == "30m"
            && flagValue(s10Args, "--shutdown-timeout") == "off"
            && flagValue(s10Args, "--queue-size") == "16"
            && flagValue(s10Args, "--max-concurrent-requests") == "2")
    check("ANE off reaches the engine", s10Args.contains("--disable-ane"))
    check("recalibrate is withheld while the ANE is off",
          !s10Args.contains("--recalibrate-ane"), s10Args.joined(separator: " "))
    var recal = RunConfig()
    recal.recalibrateANE = true
    check("recalibrate reaches the engine when the ANE is on",
          SplashServer.buildArguments(for: recal).contains("--recalibrate-ane"))
    check("idle sleep reaches the engine", s10Args.contains("--allow-idle-sleep"))
    // The reasoning-effort pair: the override wins and the default flag stays home, so the
    // engine's mutual exclusion can never refuse the start over a settings combination.
    var both = RunConfig()
    both.defaultReasoningEffort = "high"
    both.reasoningEffortOverride = "minimal"
    let bothArgs = SplashServer.buildArguments(for: both)
    check("override emits --reasoning-effort and suppresses the default flag",
          flagValue(bothArgs, "--reasoning-effort") == "minimal"
            && !bothArgs.contains("--default-reasoning-effort"), bothArgs.joined(separator: " "))
    var defaultOnly = RunConfig()
    defaultOnly.defaultReasoningEffort = "high"
    let defArgs = SplashServer.buildArguments(for: defaultOnly)
    check("no override: the default effort flag rides as before",
          flagValue(defArgs, "--default-reasoning-effort") == "high"
            && !defArgs.contains("--reasoning-effort"), defArgs.joined(separator: " "))
    // Codable: absent → defaulted (config kept), present → round-tripped.
    let preS10 = #"{"run":{"port":8123,"modelID":"someone/Model:x"}}"#
    if let p10d = preS10.data(using: .utf8),
       let p10 = try? JSONDecoder().decode(AppConfig.self, from: p10d) {
        check("schema-10 fields absent decode defaulted without losing the config",
              p10.run.weights == "original" && p10.run.stateFormat == "fp32"
                && p10.run.cachedStates == "int8" && p10.run.activations.isEmpty
                && p10.run.thinkingEndText.isEmpty && p10.run.samplingDefaults.isEmpty
                && p10.run.reasoningEffortOverride.isEmpty && p10.run.chatTemplateFile.isEmpty
                && p10.run.maxRequestSize.isEmpty && p10.run.maxImagePixels.isEmpty
                && p10.run.requestTimeout.isEmpty && p10.run.shutdownTimeout.isEmpty
                && p10.run.queueSize.isEmpty && p10.run.maxConcurrentRequests.isEmpty
                && p10.run.disableANE == false && p10.run.recalibrateANE == false
                && p10.run.allowIdleSleep == false
                && p10.run.port == 8123 && p10.run.modelID == "someone/Model:x")
    } else {
        check("schema-10 fields absent decode defaulted without losing the config", false, "decoder threw")
    }
    var s10cfg = AppConfig()
    s10cfg.run.weights = "auto"
    s10cfg.run.cachedStates = "exact"
    s10cfg.run.samplingDefaults = ["min_p=0.1"]
    s10cfg.run.reasoningEffortOverride = "low"
    s10cfg.run.queueSize = "8"
    s10cfg.run.allowIdleSleep = true
    if let s10e = try? JSONEncoder().encode(s10cfg),
       let s10back = try? JSONDecoder().decode(AppConfig.self, from: s10e) {
        check("schema-10 fields round-trip through a save",
              s10back.run.weights == "auto" && s10back.run.cachedStates == "exact"
                && s10back.run.samplingDefaults == ["min_p=0.1"]
                && s10back.run.reasoningEffortOverride == "low"
                && s10back.run.queueSize == "8" && s10back.run.allowIdleSleep == true)
    } else {
        check("schema-10 fields round-trip through a save", false, "encode/decode threw")
    }
    // The model-shape fields ride the profile: snapshot captures, apply restores, and a
    // profile written before they existed decodes them at the engine defaults (the trap).
    var pcfg = AppConfig()
    pcfg.run.modelID = A
    pcfg.run.weights = "auto"
    pcfg.run.stateFormat = "bf16"
    pcfg.run.cachedStates = "exact"
    pcfg.run.activations = "bf16"
    pcfg.run.thinkingEndText = "answer now</think>"
    pcfg.run.strictThinking = "on"
    pcfg.run.loopAdapter = "o/r:f"
    pcfg.run.loraDir = "/tmp/adapters/x-lora"
    pcfg.modelProfiles[A] = ModelProfile.snapshot(of: pcfg)
    var pleft = pcfg
    pleft.run.weights = "original"
    pleft.run.stateFormat = "fp32"
    pleft.run.cachedStates = "int8"
    pleft.run.activations = ""
    pleft.run.thinkingEndText = ""
    pleft.run.strictThinking = "off"
    pleft.run.loopAdapter = ""
    pleft.run.loraDir = ""
    if let psnap = pcfg.modelProfiles[A] {
        pleft.apply(profile: psnap)
        check("the model-shape fields ride the profile",
              pleft.run.weights == "auto" && pleft.run.stateFormat == "bf16"
                && pleft.run.cachedStates == "exact" && pleft.run.activations == "bf16"
                && pleft.run.thinkingEndText == "answer now</think>"
                && pleft.run.strictThinking == "on" && pleft.run.loopAdapter == "o/r:f"
                && pleft.run.loraDir == "/tmp/adapters/x-lora")
    } else {
        check("the model-shape fields ride the profile", false, "snapshot missing")
    }
    let legacyS10Profile = #"{"sampling":{"temperature":0.5},"auto":true}"#
    if let lpd = legacyS10Profile.data(using: .utf8),
       let lp = try? JSONDecoder().decode(ModelProfile.self, from: lpd) {
        check("legacy profile without the schema-10/11 fields decodes defaulted",
              lp.weights == "original" && lp.stateFormat == "fp32" && lp.cachedStates == "int8"
                && lp.activations.isEmpty && lp.thinkingEndText.isEmpty
                && lp.strictThinking == "off" && lp.loopAdapter.isEmpty
                && lp.sampling.temperature == 0.5)
    } else {
        check("legacy profile without the schema-10/11 fields decodes defaulted", false, "decoder threw")
    }

    // I: the Auto switch resolves the four covered fields at launch.
    let prof = AutoProfile(maxMemoryBytes: 40_000_000_000, contextTokens: 131_072, kvFormat: "int8")
    var arun = RunConfig()   // shipped default: Auto on
    let effAuto = arun.effective(using: prof)
    check("Auto on: profile sizes context and memory",
          effAuto.maxContext == "131072" && effAuto.maxMemory == "40000000000",
          "\(effAuto.maxContext) / \(effAuto.maxMemory)")
    check("Auto on: KV follows the profile", effAuto.kvFormat == "int8")
    check("Auto on: the SSD cache goes to the engine",
          effAuto.maxCacheDisk == "auto"
            && !SplashServer.buildArguments(for: effAuto).contains("--max-cache-disk"))
    let effCustom = arun.effective(using: nil)
    check("Auto on with no profile: Splash sizes context and memory, KV falls back to bf16",
          !SplashServer.buildArguments(for: effCustom).contains("--max-context")
            && !SplashServer.buildArguments(for: effCustom).contains("--max-memory")
            && effCustom.kvFormat == "bf16")
    arun.auto = false
    arun.maxContext = "64K"; arun.maxMemory = "24G"; arun.kvFormat = "bf16"; arun.maxCacheDisk = "10G"
    let effTyped = arun.effective(using: prof)
    check("Auto off: the typed values launch untouched",
          effTyped.maxContext == "64K" && effTyped.maxMemory == "24G"
            && effTyped.kvFormat == "bf16" && effTyped.maxCacheDisk == "10G")

    // J: the Codable trap on the fields -- a profile saved before `auto` existed must
    // decode with it defaulted, and grantedAuto must round-trip.
    let legacy = #"{"sampling":{"temperature":0.5,"topP":0.9,"topK":10},"maxContext":"50K","maxMemory":"auto","kvFormat":"bf16","languageOnly":false}"#
    if let pdata = legacy.data(using: .utf8),
       let prof2 = try? JSONDecoder().decode(ModelProfile.self, from: pdata) {
        check("legacy profile without auto decodes defaulted",
              prof2.auto == true && prof2.maxContext == "50K")
    } else {
        check("legacy profile without auto decodes defaulted", false, "decoder threw")
    }
    var gcfg = AppConfig()
    gcfg.grantedAuto["someone/Custom-Model:x"] = GrantedSettings(contextTokens: 65536, memoryBytes: 25_769_803_776)
    if let gd = try? JSONEncoder().encode(gcfg),
       let back = try? JSONDecoder().decode(AppConfig.self, from: gd) {
        check("grantedAuto round-trips",
              back.grantedAuto["someone/Custom-Model:x"]?.contextTokens == 65536
                && back.grantedAuto["someone/Custom-Model:x"]?.memoryBytes == 25_769_803_776)
    } else {
        check("grantedAuto round-trips", false, "encode/decode threw")
    }

    // K: a schema-5 config whose four covered fields are all "auto" migrates to Auto ON,
    // leaving the KV field alone for the launch-time resolution.
    let cfgURL = AppPaths.dataDir.appendingPathComponent("config.json")
    if let raw = try? Data(contentsOf: cfgURL),
       var dict = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
       var runDict = dict["run"] as? [String: Any] {
        runDict["schemaVersion"] = 5
        runDict["maxContext"] = "auto"
        runDict["maxMemory"] = "auto"
        runDict["kvFormat"] = "auto"
        runDict["maxCacheDisk"] = "auto"
        dict["run"] = runDict
        if let out = try? JSONSerialization.data(withJSONObject: dict) {
            try? out.write(to: cfgURL)
            let migrated = ConfigStore.shared.load()
            check("all-auto schema 5 migrates to Auto on", migrated.run.auto == true)
            check("all-auto migration leaves KV at auto",
                  migrated.run.kvFormat == "auto", migrated.run.kvFormat)
            check("all-auto migration lands on schema 15", migrated.run.schemaVersion == 15)
        } else {
            check("all-auto schema 5 migrates to Auto on", false, "fixture write failed")
        }
    } else {
        check("all-auto schema 5 migrates to Auto on", false, "fixture unreadable")
    }

    // L: the Provider tab's sampling fields and client configs.
    let legacySampling = #"{"temperature":0.5,"topP":0.9,"topK":10,"maxTokens":null,"seed":null,"reasoningEffort":"none"}"#
    if let sdata = legacySampling.data(using: .utf8),
       let sam = try? JSONDecoder().decode(SamplingDefaults.self, from: sdata) {
        check("legacy sampling without presencePenalty/minP decodes defaulted",
              sam.presencePenalty == 0 && sam.minP == 0 && sam.reasoningEffort == "none")
    } else {
        check("legacy sampling without presencePenalty/minP decodes defaulted", false, "threw")
    }
    if let bonsai = bonsaiRow {
        check("Bonsai 2.5 card: min_p 0.0, presence 0 in thinking mode",
              bonsai.cardProfile().sampling.minP == 0.0
                && bonsai.cardProfile().sampling.presencePenalty == 0)
    } else {
        skip("Bonsai 2.5 card: min_p 0.0, presence 0 in thinking mode", "Bonsai 2.5 row removed from catalog")
    }
    m.config.run.modelID = A
    m.applyCardOffSampling()
    check("card-off applies presence 1.5 and min_p 0",
          m.config.sampling.presencePenalty == 1.5 && m.config.sampling.minP == 0
            && m.config.sampling.temperature == 0.7)
    check("parseContext reads the field spellings",
          AppModel.parseContext("100K") == 102_400 && AppModel.parseContext("131072") == 131_072
            && AppModel.parseContext("auto") == nil)

    var sam = SamplingDefaults()
    sam.seed = 12_345_678_901
    let base = ClientConfigContext(client: .opencode, modelID: "someone/Model:x", label: "Model X",
                                   port: 8095, contextTokens: 65_536,
                                   inputModalities: ["text", "image", "pdf"], sampling: sam)
    if let data = ClientConfigs.text(for: base).data(using: .utf8),
       let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let provider = (root["providers"] as? [String: Any])?["splashgui"] as? [String: Any],
       let models = provider["models"] as? [String: Any],
       let model = models["someone/Model:x"] as? [String: Any] {
        let body = model["body"] as? [String: Any]
        check("OpenCode: sampling in the model body",
              (body?["temperature"] as? Double) == 1.0 && (body?["top_k"] as? Int) == 20
                && (body?["presence_penalty"] as? Double) == 0 && (body?["min_p"] as? Double) == 0)
        check("OpenCode: seed passes through body", body?["seed"] != nil)
        let limit = model["limit"] as? [String: Any]
        check("OpenCode: limit math at 64K -- out 16384, in 49152",
              (limit?["context"] as? Int) == 65_536 && (limit?["output"] as? Int) == 16_384
                && (limit?["input"] as? Int) == 49_152)
        check("OpenCode: no root model/small_model or agent overrides",
              root["model"] == nil && root["small_model"] == nil
                && root["agent"] == nil && root["agents"] == nil)
        let variants = model["variants"] as? [[String: Any]]
        let variantIDs = variants?.compactMap { $0["id"] as? String }
        let highBody = variants?.first { ($0["id"] as? String) == "high" }?["body"] as? [String: Any]
        check("OpenCode: one variant per effort, reasoning_effort in the body",
              variantIDs == CatalogModel.allEfforts
                && (highBody?["reasoning_effort"] as? String) == "high")
        let reasoning = (model["capabilities"] as? [String: Any])?["reasoning"] as? [String: Any]
        check("OpenCode: reasoning capability advertises the efforts",
              (reasoning?["supported"] as? Bool) == true && (reasoning?["toggle"] as? Bool) == true
                && (reasoning?["effort"] as? [String])?.contains("high") == true)
        let settings = provider["settings"] as? [String: Any]
        let compatibility = model["compatibility"] as? [String: Any]
        check("OpenCode: V2 package + baseURL, reasoning_content and max_tokens compatibility",
              (provider["package"] as? String) == "@opencode/ai/providers/openai-compatible"
                && (settings?["baseURL"] as? String) == "http://127.0.0.1:8095/v1"
                && (compatibility?["reasoningField"] as? String) == "reasoning_content"
                && (compatibility?["maxTokensField"] as? String) == "max_tokens")
    } else {
        check("OpenCode: sampling in the model body", false, "config did not parse")
    }
    let zctx = ClientConfigContext(client: .zed, modelID: base.modelID, label: base.label,
                                   port: base.port, contextTokens: base.contextTokens,
                                   inputModalities: base.inputModalities, sampling: base.sampling)
    let ztext = ClientConfigs.text(for: zctx)
    check("Zed: openai_compatible + api_url + temperature only",
          ztext.contains("openai_compatible") && ztext.contains("api_url")
            && ztext.contains("model_parameters") && !ztext.contains("top_k")
            && ztext.contains("interleaved_reasoning"))
    var offSam = SamplingDefaults()
    offSam.temperature = 0.7; offSam.topP = 0.8; offSam.topK = 20
    offSam.presencePenalty = 1.5; offSam.minP = 0.05
    let pctx = ClientConfigContext(client: .pi, modelID: base.modelID, label: base.label,
                                   port: base.port, contextTokens: base.contextTokens,
                                   inputModalities: base.inputModalities, sampling: base.sampling,
                                   offSampling: offSam, laterSystem: true)
    if let data = ClientConfigs.text(for: pctx).data(using: .utf8),
       let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let provider = (root["providers"] as? [String: Any])?["splash"] as? [String: Any],
       let models = provider["models"] as? [[String: Any]],
       let model = models.first {
        let sp = model["samplingParams"] as? [String: Any]
        let byLevel = model["samplingParamsByThinkingLevel"] as? [String: Any]
        let off = byLevel?["off"] as? [String: Any]
        check("Pi: provider shape matches splash pi",
              (provider["baseUrl"] as? String) == "http://127.0.0.1:8095/v1"
                && (provider["api"] as? String) == "openai-completions"
                && (provider["apiKey"] as? String) == "local"
                && (model["id"] as? String) == "someone/Model:x"
                && (model["reasoning"] as? Bool) == true
                && (model["contextWindow"] as? Int) == 65_536
                && (model["maxTokens"] as? Int) == 32_768
                && (model["input"] as? [String]) == ["text", "image"]
                && ((model["thinkingLevelMap"] as? [String: Any])?["off"] as? String) == "none"
                && ((model["compat"] as? [String: Any])?["supportsMidConvoSystemMessages"] as? Bool) == true)
        check("Pi: samplingParams carry the model's sampling",
              (sp?["temperature"] as? Double) == 1.0 && (sp?["top_p"] as? Double) == 0.95
                && (sp?["top_k"] as? Int) == 20 && (sp?["presence_penalty"] as? Double) == 0
                && (sp?["min_p"] as? Double) == 0 && (sp?["seed"] as? UInt64) == 12_345_678_901)
        check("Pi: thinking-off set rides samplingParamsByThinkingLevel.off",
              (off?["temperature"] as? Double) == 0.7 && (off?["top_p"] as? Double) == 0.8
                && (off?["top_k"] as? Int) == 20 && (off?["presence_penalty"] as? Double) == 1.5
                && (off?["min_p"] as? Double) == 0.05)
    } else {
        check("Pi: provider shape matches splash pi", false, "config did not parse")
    }
    let pOff = ClientConfigContext(client: .pi, modelID: base.modelID, label: base.label,
                                   port: 9000, contextTokens: base.contextTokens,
                                   inputModalities: ["text"], sampling: base.sampling)
    let pOffText = ClientConfigs.text(for: pOff)
    check("Pi: off-default port names the provider splash-<port>, text-only, no compat",
          pOffText.contains("\"splash-9000\"") && pOffText.contains("\"text\"")
            && !pOffText.contains("image")
            && !pOffText.contains("supportsMidConvoSystemMessages")
            && !pOffText.contains("samplingParamsByThinkingLevel"))
    let noOffCtx = ClientConfigContext(client: .pi, modelID: base.modelID, label: base.label,
                                       port: base.port, contextTokens: base.contextTokens,
                                       inputModalities: base.inputModalities, sampling: base.sampling,
                                       offSampling: offSam, efforts: ["low", "high", "max"])
    let noOffText = ClientConfigs.text(for: noOffCtx)
    if let data = noOffText.data(using: .utf8),
       let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let provider = (root["providers"] as? [String: Any])?["splash"] as? [String: Any],
       let models = provider["models"] as? [[String: Any]],
       let model = models.first,
       let levelMap = model["thinkingLevelMap"] as? [String: Any] {
        check("Pi: no reasoning-off emits a complete thinkingLevelMap and omits off sampling",
              levelMap.count == 6
                && (levelMap["low"] as? String) == "low"
                && (levelMap["high"] as? String) == "high"
                && (levelMap["max"] as? String) == "max"
                && levelMap["off"] is NSNull
                && levelMap["medium"] is NSNull
                && levelMap["xhigh"] is NSNull
                && model["samplingParamsByThinkingLevel"] == nil
                && model["samplingParams"] != nil)
    } else {
        check("Pi: no reasoning-off emits a complete thinkingLevelMap and omits off sampling", false,
              "config did not parse")
    }
    // The Provider tab's LAN toggle swaps the loopback host for this Mac's LAN address in
    // every client's endpoint (the API has no key; the caption warns about that).
    var lanBase = base
    lanBase.host = "10.0.0.221"
    let lanPi = ClientConfigContext(client: .pi, modelID: base.modelID,
                                    label: base.label, host: "10.0.0.221", port: base.port,
                                    contextTokens: base.contextTokens,
                                    inputModalities: base.inputModalities,
                                    sampling: base.sampling)
    let lanZed = ClientConfigContext(client: .zed, modelID: base.modelID,
                                     label: base.label, host: "10.0.0.221", port: base.port,
                                     contextTokens: base.contextTokens,
                                     inputModalities: base.inputModalities,
                                     sampling: base.sampling)
    check("LAN host reaches every client endpoint",
          ClientConfigs.text(for: lanBase).contains("http://10.0.0.221:8095/v1")
            && ClientConfigs.text(for: lanPi).contains("http://10.0.0.221:8095/v1")
            && ClientConfigs.text(for: lanZed).contains("http://10.0.0.221:8095/v1")
            && !ClientConfigs.text(for: lanPi).contains("127.0.0.1"))

    // The served name, when set, replaces the Hub ID in the configs the Provider tab writes.
    let priorID = m.config.run.modelID
    m.config.run.modelID = A
    m.config.run.servedModelName = "qwen27"
    let stext = m.clientConfigText(for: .pi)
    check("served name: client configs name the model by it",
          stext.contains("\"qwen27\"") && !stext.contains(A))
    m.config.run.servedModelName = ""
    let ftext = m.clientConfigText(for: .pi)
    check("no served name: the full Hub ID is written as before",
          ftext.contains(A) && !ftext.contains("qwen27"))
    m.config.run.modelID = priorID

    // M: engine source -- the mode field's tolerant decode and the latest-release resolver.
    // Synthetic JSON, not the live fixture: the app writes engineMode, so the on-disk
    // config always has the key and cannot prove the absent-key default.
    let noMode = #"{"engineURLOverride":"keep-me","sampling":{"temperature":0.3}}"#
    if let nm = noMode.data(using: .utf8),
       let ncfg = try? JSONDecoder().decode(AppConfig.self, from: nm) {
        check("engineMode absent decodes pinned without losing the config",
              ncfg.engineMode == .pinned && ncfg.sampling.temperature == 0.3
                && ncfg.engineURLOverride == "keep-me")
    } else {
        check("engineMode absent decodes pinned without losing the config", false, "decoder threw")
    }
    let oddMode = #"{"engineMode":"sideways","sampling":{"temperature":0.3}}"#
    if let od = oddMode.data(using: .utf8),
       let om = try? JSONDecoder().decode(AppConfig.self, from: od) {
        check("unknown engineMode falls back to pinned without losing the config",
              om.engineMode == .pinned && om.sampling.temperature == 0.3)
    } else {
        check("unknown engineMode falls back to pinned without losing the config", false, "decoder threw")
    }
    var mcfg = AppConfig()
    mcfg.engineMode = .latest
    if let md = try? JSONEncoder().encode(mcfg),
       let mback = try? JSONDecoder().decode(AppConfig.self, from: md) {
        check("engineMode round-trips", mback.engineMode == .latest)
    } else {
        check("engineMode round-trips", false, "encode/decode threw")
    }
    // The resolver's pure half, fed a fixture built FROM the compiled-in pin (so a pin bump
    // cannot stale this check). A latest that equals the pin must produce the identical URL
    // so EngineInstaller reuses its directory instead of keying a hash-named twin off the URL.
    let pinV = EngineInstaller.defaultPin.version
    let assetsPin = ["splash-\(pinV)-arm64-macos26.tar.gz", "splash-\(pinV)-arm64-macos26.tar.gz.sha256",
                     "Splash-\(pinV).dmg", "SHA256SUMS", "appcast.xml"]
    if let lp = EngineResolver.pin(tagName: pinV, assetNames: assetsPin, sha256Text: EngineInstaller.defaultPin.sha256 + "\n") {
        check("latest equal to the compiled-in pin resolves to the identical pin",
              lp == EngineInstaller.defaultPin, "\(lp.version) \(lp.url)")
        check("latest-equals-pinned reuses the pinned install dir",
              EngineInstaller.dirName(for: lp) == EngineInstaller.dirName(for: EngineInstaller.defaultPin))
    } else {
        check("latest equal to the compiled-in pin resolves to the identical pin", false, "pin() returned nil")
        check("latest-equals-pinned reuses the pinned install dir", false)
    }
    // A latest NEWER than the pin: the URL diverges, so
    // dirName keys a hash-named twin -- and the payload still installs because the extracted
    // directory is DISCOVERED (findExtractedRoot, above), not assumed (the redownload-loop bug).
    let v150 = "1ddc28bf7bfda8833859a913d7072e2aac9072addb9eb5664f3bf1a83a8d6ee2"
    let assets150 = ["splash-1.5.0-arm64-macos26.tar.gz", "splash-1.5.0-arm64-macos26.tar.gz.sha256"]
    if let older = EngineResolver.pin(tagName: "1.5.0", assetNames: assets150, sha256Text: v150 + "\n") {
        check("a resolved pin with a URL diverging from the compiled pin keys a hash-named dir",
              EngineInstaller.dirName(for: older) != EngineInstaller.dirName(for: EngineInstaller.defaultPin)
                && EngineInstaller.dirName(for: older).hasPrefix("splash-1.5.0-"),
              EngineInstaller.dirName(for: older))
    } else {
        check("a resolved pin with a URL diverging from the compiled pin keys a hash-named dir", false, "pin() returned nil")
    }
    if let vp = EngineResolver.pin(tagName: "v1.6.1", assetNames: ["splash-1.6.1-arm64-macos26.tar.gz",
                                                                   "splash-1.6.1-arm64-macos26.tar.gz.sha256"],
                                   sha256Text: String(repeating: "A", count: 64)) {
        check("v-prefixed tag: version stripped, download URL keeps the tag",
              vp.version == "1.6.1" && vp.url == "https://github.com/incoai/splash/releases/download/v1.6.1/splash-1.6.1-arm64-macos26.tar.gz"
                && vp.sha256 == String(repeating: "a", count: 64), "\(vp.version) \(vp.url)")
    } else {
        check("v-prefixed tag: version stripped, download URL keeps the tag", false, "pin() returned nil")
    }
    check("release without the .sha256 asset resolves to nil",
          EngineResolver.pin(tagName: "1.6.0", assetNames: ["splash-1.6.0-arm64-macos26.tar.gz"],
                             sha256Text: v150) == nil)
    check("release with a malformed checksum resolves to nil",
          EngineResolver.pin(tagName: "1.6.0", assetNames: assets150.map { $0.replacingOccurrences(of: "1.5.0", with: "1.6.0") },
                             sha256Text: "not-hex") == nil)
    check("release with a renamed payload resolves to nil",
          EngineResolver.pin(tagName: "1.6.0", assetNames: ["splash-1.6.0-x64-macos15.tar.gz",
                                                            "splash-1.6.0-x64-macos15.tar.gz.sha256"],
                             sha256Text: v150) == nil)
    var ccfg = AppConfig()
    ccfg.engineMode = .custom
    ccfg.engineVersionOverride = "1.4.1"
    ccfg.engineURLOverride = "https://github.com/incoai/splash/releases/download/1.4.1/splash-1.4.1-arm64-macos26.tar.gz"
    ccfg.engineSHA256Override = String(repeating: "b", count: 64)
    check("custom mode with all three fields yields the override pin",
          ccfg.enginePinOverride()?.version == "1.4.1")
    ccfg.engineSHA256Override = ""
    check("custom mode with a blank SHA falls back to no override", ccfg.enginePinOverride() == nil)

    // The mode table start() installs by: the custom pin applies only in custom mode, pinned
    // mode ignores the override fields, and latest falls back to the installed engine, never
    // downward to the compiled pin. No Homebrew engine (externalVersion nil) in these rows.
    let stale = EnginePin(version: "1.4.1", sha256: String(repeating: "b", count: 64),
                          url: "https://github.com/incoai/splash/releases/download/1.4.1/splash-1.4.1-arm64-macos26.tar.gz")
    let PIN = "1.6.0"
    let pinnedPlan = AppModel.enginePlan(mode: .pinned, customOverride: stale, installed: true,
                                         checkUpdate: true, latest: nil, pinnedVersion: PIN, externalVersion: nil)
    check("pinned mode ignores complete custom fields",
          pinnedPlan.override == nil && pinnedPlan.ensure == true, "\(pinnedPlan)")
    let customPlan = AppModel.enginePlan(mode: .custom, customOverride: stale, installed: true,
                                         checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: nil)
    check("custom mode installs the custom pin regardless of the update toggle",
          customPlan.ensure == true && customPlan.override == stale)
    let partialPlan = AppModel.enginePlan(mode: .custom, customOverride: nil, installed: true,
                                          checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: nil)
    check("custom mode with partial fields keeps pinned behavior",
          partialPlan.ensure == false && partialPlan.override == nil)
    let latestHit = AppModel.enginePlan(mode: .latest, customOverride: nil, installed: true,
                                        checkUpdate: false, latest: stale, pinnedVersion: PIN, externalVersion: nil)
    check("latest mode installs the resolver answer",
          latestHit.ensure == true && latestHit.override == stale)
    let latestKeep = AppModel.enginePlan(mode: .latest, customOverride: nil, installed: true,
                                         checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: nil)
    check("latest mode offline keeps the installed engine",
          latestKeep.ensure == false && latestKeep.override == nil)
    let latestBootstrap = AppModel.enginePlan(mode: .latest, customOverride: nil, installed: false,
                                              checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: nil)
    check("latest mode offline with nothing installed installs the compiled pin",
          latestBootstrap.ensure == true && latestBootstrap.override == nil)

    // Homebrew rows (owner, session 10 -- pinned OVERRULES adoption): .pinned pulls and uses the
    // managed copy at EVERY version relationship -- brew never stands in for it (patch-vs-patch
    // testing needs the exact bytes; start() counts a brew-adapted `current` as not installed
    // for pinned, which is what forces ensure). .homebrew takes brew at ANY version. LATEST
    // never adopts -- it compares the resolver's answer against what is INSTALLED and keeps it
    // when nothing is newer. Custom never accepts a stand-in.
    let extPinned = AppModel.enginePlan(mode: .pinned, customOverride: nil, installed: false,
                                        checkUpdate: true, latest: nil, pinnedVersion: PIN, externalVersion: "1.6.0")
    check("pinned pulls the managed copy even when brew has the same version",
          !extPinned.external && extPinned.ensure == true, "\(extPinned)")
    let extNewerAdopted = AppModel.enginePlan(mode: .pinned, customOverride: nil, installed: false,
                                              checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: "1.7.2")
    check("pinned never adopts a NEWER brew copy -- the managed pin is what runs",
          !extNewerAdopted.external && extNewerAdopted.ensure == true, "\(extNewerAdopted)")
    let extOlder = AppModel.enginePlan(mode: .pinned, customOverride: nil, installed: false,
                                       checkUpdate: true, latest: nil, pinnedVersion: PIN, externalVersion: "1.5.0")
    check("brew engine older than the pin installs the managed copy",
          !extOlder.external && extOlder.ensure == true)
    let future = EnginePin(version: "9.9.9", sha256: String(repeating: "c", count: 64),
                           url: "https://github.com/incoai/splash/releases/download/9.9.9/splash-9.9.9-arm64-macos26.tar.gz")
    // Fed from the compiled pin (same philosophy as assetsPin above): a bump must not stale
    // this fixture -- the test is about plan logic at equality, not about any one version.
    let equalPin = EnginePin(version: pinV, sha256: String(repeating: "d", count: 64),
                             url: "https://github.com/incoai/splash/releases/download/\(pinV)/splash-\(pinV)-arm64-macos26.tar.gz")
    let extLatestKeep = AppModel.enginePlan(mode: .latest, customOverride: nil, installed: true,
                                            installedVersion: "1.6.0", checkUpdate: false,
                                            latest: stale, pinnedVersion: PIN, externalVersion: "1.6.0")
    check("latest never adopts: brew at or above the resolved newest keeps the installed engine",
          !extLatestKeep.external && extLatestKeep.ensure == false && extLatestKeep.override == nil,
          "\(extLatestKeep)")
    let latestEqual = AppModel.enginePlan(mode: .latest, customOverride: nil, installed: true,
                                          installedVersion: pinV, checkUpdate: false,
                                          latest: equalPin, pinnedVersion: PIN, externalVersion: pinV)
    check("latest with the resolver answer equal to what is installed keeps it -- no duplicate download",
          !latestEqual.external && latestEqual.ensure == false && latestEqual.override == nil,
          "\(latestEqual)")
    let extLatestOlder = AppModel.enginePlan(mode: .latest, customOverride: nil, installed: true,
                                             installedVersion: "1.6.0", checkUpdate: false,
                                             latest: future, pinnedVersion: PIN, externalVersion: "1.6.0")
    check("brew older than the resolved latest installs the managed copy",
          !extLatestOlder.external && extLatestOlder.ensure == true && extLatestOlder.override == future,
          "\(extLatestOlder)")
    let extCustom = AppModel.enginePlan(mode: .custom, customOverride: stale, installed: true,
                                        checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: "9.9.9")
    check("custom mode never substitutes the brew engine",
          !extCustom.external && extCustom.ensure == true && extCustom.override == stale)
    let brewMode = AppModel.enginePlan(mode: .homebrew, customOverride: nil, installed: true,
                                       checkUpdate: true, latest: nil, pinnedVersion: PIN, externalVersion: "1.5.0")
    check("homebrew mode takes a brew engine older than the pin, no download",
          brewMode.external && brewMode.ensure == false)
    let brewMissing = AppModel.enginePlan(mode: .homebrew, customOverride: nil, installed: true,
                                          checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: nil)
    check("homebrew mode without brew keeps the installed engine",
          !brewMissing.external && brewMissing.ensure == false)
    let brewMissingFresh = AppModel.enginePlan(mode: .homebrew, customOverride: nil, installed: false,
                                               checkUpdate: false, latest: nil, pinnedVersion: PIN, externalVersion: nil)
    check("homebrew mode without brew and nothing installed installs the pin",
          !brewMissingFresh.external && brewMissingFresh.ensure == true)

    // Custom-pin URL guards (owner UAT, session 10): the two copy-paste mistakes fail before
    // any download with the fix spelled out; a well-formed asset link passes.
    check("a .dmg custom URL is blocked before download",
          EngineInstaller.customURLBlocker("https://github.com/incoai/splash/releases/download/1.7.8/Splash-1.7.8.dmg")?.contains(".tar.gz") == true)
    check("a #fragment custom URL is blocked -- the releases page, not an asset",
          EngineInstaller.customURLBlocker("https://github.com/incoai/splash/releases#release-1.7.8")?.contains("download link") == true)
    check("a well-formed asset link passes the guard",
          EngineInstaller.customURLBlocker("https://github.com/incoai/splash/releases/download/1.7.8/splash-1.7.8-arm64-macos26.tar.gz") == nil)

    // Prefixed-digest tolerance (owner UAT, session 11): GitHub's copy button hands back the
    // digest with a "sha256:" label and owners paste it verbatim; the custom pin strips the
    // label so the paste verifies as-is. Raw hex, case and padding land on the same digest.
    check("a sha256:-prefixed digest normalizes to bare hex",
          EngineInstaller.normalizedSHA("sha256:6d92a0fdf7b4347e19290519750496b11f365ee4033ed5fdb457a72dc63fa1c2")
            == "6d92a0fdf7b4347e19290519750496b11f365ee4033ed5fdb457a72dc63fa1c2")
    check("a bare digest normalizes to itself; case and padding don't matter",
          EngineInstaller.normalizedSHA("  B7C16546F663A8BA40270951248DB0EE7C72EC482F644FA574CAC30E80A9255A \n")
            == "b7c16546f663a8ba40270951248db0ee7c72ec482f644fa574cac30e80a9255a")
    let shaPin = #"{"engineMode":"custom","engineVersionOverride":"1.7.8","engineURLOverride":"https://github.com/incoai/splash/releases/download/1.7.8/splash-1.7.8-arm64-macos26.tar.gz","engineSHA256Override":"sha256:6d92a0fdf7b4347e19290519750496b11f365ee4033ed5fdb457a72dc63fa1c2"}"#
    if let sp = shaPin.data(using: .utf8),
       let scfg = try? JSONDecoder().decode(AppConfig.self, from: sp) {
        check("custom pin with a prefixed sha builds the bare-digest EnginePin",
              scfg.enginePinOverride()?.sha256 == "6d92a0fdf7b4347e19290519750496b11f365ee4033ed5fdb457a72dc63fa1c2")
    } else {
        check("custom pin with a prefixed sha builds the bare-digest EnginePin", false, "decoder threw")
    }

    // Dotted version compare: numeric segments, not lexicographic.
    check("versionOrder is numeric per segment",
          EngineInstaller.versionOrder("1.10.0", "1.6.0") == .orderedDescending
            && EngineInstaller.versionOrder("1.6.0", "1.10.0") == .orderedAscending
            && EngineInstaller.versionOrder("1.6.0", "1.6.0") == .orderedSame
            && EngineInstaller.versionOrder("1.6", "1.6.0") == .orderedSame
            && EngineInstaller.versionOrder("1.6.0+build7", "1.6.0") == .orderedSame
            && EngineInstaller.versionOrder("1.5.9", "1.6.0") == .orderedAscending)

    // Brew probe against a fixture libexec: complete layout reports its version, any
    // missing piece (or a dangling brew symlink) returns nil.
    let brewFixture = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-brew-fixture-\(UUID().uuidString)", isDirectory: true)
    func brewProbe(_ root: URL) -> String? { EngineInstaller.externalEngineVersion(at: root) }
    try? FileManager.default.createDirectory(at: brewFixture.appendingPathComponent("python/bin", isDirectory: true),
                                             withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: brewFixture.appendingPathComponent("install", isDirectory: true),
                                             withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: brewFixture.appendingPathComponent("python/bin/python3").path,
                                   contents: Data())
    try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                           ofItemAtPath: brewFixture.appendingPathComponent("python/bin/python3").path)
    FileManager.default.createFile(atPath: brewFixture.appendingPathComponent("install/launcher.py").path,
                                   contents: Data())
    FileManager.default.createFile(atPath: brewFixture.appendingPathComponent("release.json").path,
                                   contents: Data("{ \"version\": \"9.9.9\" }".utf8))
    check("brew fixture reports its version", brewProbe(brewFixture) == "9.9.9", "\(brewProbe(brewFixture) ?? "nil")")
    try? FileManager.default.removeItem(at: brewFixture.appendingPathComponent("install/launcher.py"))
    check("brew fixture without launcher.py is not usable", brewProbe(brewFixture) == nil)
    check("a dangling path is not a brew engine",
          brewProbe(brewFixture.appendingPathComponent("nope")) == nil)
    try? FileManager.default.removeItem(at: brewFixture)

    // Extracted-payload discovery: the archive's top dir is named for the version while a
    // URL-diverging pin stages under a hashed name -- the install must find the real payload
    // (this was the redownload-every-restart bug), and a payload-free staging area is nil.
    let stageFixture = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-stage-fixture-\(UUID().uuidString)", isDirectory: true)
    let hashed = stageFixture.appendingPathComponent("splash-9.9.9-abcd1234-arm64-macos26", isDirectory: true)
    let canonical = stageFixture.appendingPathComponent("splash-9.9.9-arm64-macos26", isDirectory: true)
    try? FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: canonical.appendingPathComponent("release.json").path, contents: Data())
    check("findExtractedRoot discovers the archive-named payload",
          EngineInstaller.findExtractedRoot(in: stageFixture, preferring: hashed)?.lastPathComponent
              == "splash-9.9.9-arm64-macos26")
    try? FileManager.default.createDirectory(at: hashed, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: hashed.appendingPathComponent("release.json").path, contents: Data())
    check("findExtractedRoot prefers the name-keyed payload when it exists",
          EngineInstaller.findExtractedRoot(in: stageFixture, preferring: hashed)?.lastPathComponent
              == "splash-9.9.9-abcd1234-arm64-macos26")
    try? FileManager.default.removeItem(at: stageFixture)
    check("an empty staging area yields no payload dir",
          EngineInstaller.findExtractedRoot(in: stageFixture, preferring: hashed) == nil)

    // N: the catalog must track the installed engine's suggested list. Skips when no engine
    // is installed on the test machine.
    let tsv = EngineInstaller.currentLink.appendingPathComponent("install/suggested-models.tsv")
    if let tsvText = try? String(contentsOf: tsv, encoding: .utf8) {
        let ids = tsvText.split(separator: "\n").compactMap { line -> String? in
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty, !s.hasPrefix("#") else { return nil }
            return s.split(separator: "\t").first.map(String.init)
        }
        let cat = CatalogModel.catalog.map(\.id).filter { $0 != "custom" }
        check("catalog matches the installed engine's suggested list",
              cat == ids, "catalog \(cat.count) vs tsv \(ids.count)"
                + (cat == ids ? "" : " diff: \(Set(cat).symmetricDifference(ids).sorted())"))
        let mem = tsvText.split(separator: "\n").compactMap { line -> (String, Int)? in
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty, !s.hasPrefix("#") else { return nil }
            let cols = s.split(separator: "\t").map(String.init)
            guard cols.count >= 3, let gb = Int(cols[2]) else { return nil }
            return (cols[0], gb)
        }
        let tsvMemory = Dictionary(mem.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        let memoryDrift = CatalogModel.catalog.filter { $0.id != "custom" }.compactMap { entry -> String? in
            guard let gb = entry.memoryGB else { return "\(entry.id): catalog row lacks MEMORY" }
            return tsvMemory[entry.id] == gb ? nil : "\(entry.id): tsv \(tsvMemory[entry.id] ?? -1) vs catalog \(gb)"
        }
        check("catalog MEMORY figures match the engine's suggested list",
              memoryDrift.isEmpty, memoryDrift.joined(separator: "; "))
        // The catalog's memory-knob facts must equal the engine's arch-derived familyFacts, so
        // they are the engine's truth and not a name guess. Runs `splash families` on the
        // installed engine -- the same source the launcher's needs="experts" gate reads.
        let engineBin = EngineInstaller.currentLink.appendingPathComponent("engine/splash")
        let famProc = Process()
        famProc.executableURL = engineBin
        famProc.arguments = ["families"]
        let famPipe = Pipe()
        famProc.standardOutput = famPipe
        famProc.standardError = FileHandle.nullDevice
        var famFacts: [String: [String: Any]] = [:]
        do {
            try famProc.run()
            let famData = famPipe.fileHandleForReading.readDataToEndOfFile()
            famProc.waitUntilExit()
            famFacts = (try? JSONSerialization.jsonObject(with: famData) as? [String: [String: Any]]) ?? [:]
        } catch {}
        check("catalog knows the engine's families it claims",
              CatalogModel.catalog.filter { !$0.family.isEmpty && famFacts[$0.family] == nil }.isEmpty,
              CatalogModel.catalog.compactMap { !$0.family.isEmpty && famFacts[$0.family] == nil ? $0.family : nil }.sorted().joined(separator: ", "))
        let knobDrift = CatalogModel.catalog.filter { $0.id != "custom" && !$0.family.isEmpty }.compactMap { entry -> String? in
            guard let f = famFacts[entry.family] else { return nil }   // family-absent caught above
            var bad: [String] = []
            if entry.supportsExpertMemory != (f["experts"] as? Bool ?? false) { bad.append("expert") }
            let streamedTable = f["streamed_table"] as? Bool ?? f["ple_table"] as? Bool ?? false
            if entry.supportsPleMemory != streamedTable { bad.append("ple") }
            if entry.supportsSparseKvMemory != (f["sparse_kv"] as? Bool ?? false) { bad.append("sparseKv") }
            if entry.supportsRecurrentState != (f["recurrent_state"] as? Bool ?? false) { bad.append("state") }
            // kv_formats arrived with engine 1.8.0; a pre-1.8.0 report lacks the key and there
            // is no fact to check against -- skip the assertion rather than fail it.
            if let formats = f["kv_formats"] as? [String] {
                if entry.supportsNvfp4 != formats.contains("nvfp4") { bad.append("nvfp4") }
                if entry.supportsQ4Kv != formats.contains("q4_gs32_zpf16") { bad.append("q4") }
            }
            return bad.isEmpty ? nil : "\(entry.id): \(bad.joined(separator: ",")) != engine \(entry.family)"
        }
        check("catalog memory-knob facts match the engine's families report",
              knobDrift.isEmpty, knobDrift.joined(separator: "; "))
    } else {
        skip("catalog matches the installed engine's suggested list", "no engine installed")
    }

    // Auto sizing constants are 27B-arch-only: other archs return nil so the engine sizes itself.
    // The synthetic weight is small so nil can only come from the arch gate, not the budget.
    check("Auto sizing skips non-27B arch rows",
          MachineInfo.autoProfile(modelID: "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0",
                                  languageOnly: false, weightsBytes: 1_000_000_000) == nil)
    check("Auto sizing still covers the 27B arch",
          MachineInfo.autoProfile(modelID: A, languageOnly: false, weightsBytes: 10_000_000_000) != nil)

    // The memory-knob support flags follow the archs: Flash-Next tunes PLE, sparse-KV and
    // experts; the A3B/Flint/Inkling/Ornith rows tune experts; the 27B and Bonsai rows tune nothing.
    let fnK = CatalogModel.memoryKnobs(forID: flashNextID)
    let moeK = CatalogModel.memoryKnobs(forID: moeID)
    let mlxK = CatalogModel.memoryKnobs(forID: "mlx-community/Qwen3.6-35B-A3B-4bit")
    let q2K = CatalogModel.memoryKnobs(forID: "unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q2_K_XL")
    let denseK = CatalogModel.memoryKnobs(forID: A)
    let flintK = CatalogModel.memoryKnobs(forID: "unsloth/flint-GGUF:UD-Q4_K_XL")
    let inkK = CatalogModel.memoryKnobs(forID: "unsloth/Inkling-2-Mini-GGUF:UD-IQ3_XXS")
    check("catalog rows carry their memory-knob support",
          fnK.ple && fnK.sparseKv && fnK.expert && fnK.state
            && moeK.expert && !moeK.ple && !moeK.sparseKv && moeK.state
            && mlxK.expert && q2K.expert
            && !denseK.ple && !denseK.expert && !denseK.sparseKv && denseK.state
            && !flintK.state && !inkK.state,
          "flint.state=\(flintK.state) ink.state=\(inkK.state)")

    // Phase 2 (typed / re-quant path): an installed model resolves its knobs from the family its
    // assembly recorded in model.json, mapped through the engine facts -- this is how a differently-
    // named re-quant is classified. Skips when the model is not on disk (a test machine
    // may not have it cached).
    func installedKnobs(_ id: String) -> (family: String?, expert: Bool?) {
        guard EngineFacts.installedFamily(forModelID: id) != nil else { return (nil, nil) }
        return (EngineFacts.installedFamily(forModelID: id), CatalogModel.memoryKnobs(forID: id).expert)
    }
    let denseInstalled = installedKnobs(A)
    if denseInstalled.family == nil {
        skip("installed dense model: family from model.json, no expert knob", "model not on disk")
    } else {
        check("installed dense model: family from model.json, no expert knob",
              denseInstalled.family == "Qwen3.8-27B" && denseInstalled.expert == false,
              "\(denseInstalled.family ?? "?")")
    }
    let moeInstalled = installedKnobs("mlx-community/Qwen3.6-35B-A3B-4bit")
    if moeInstalled.family == nil {
        skip("installed MoE model: family from model.json, expert knob on", "model not on disk")
    } else {
        check("installed MoE model: family from model.json, expert knob on",
              moeInstalled.family == "Qwen3.6-35B-A3B" && moeInstalled.expert == true,
              "\(moeInstalled.family ?? "?")")
    }

    // O: local models + the saved custom list.
    // The Codable trap on the list, the engine's argv rules for --model-dir/--mmproj/
    // --revision, the ID validator mirroring parse_model_id, the local file validators, and
    // the saved entry behaving like a catalog row for profiles.
    let noSaved = #"{"run":{"port":8123,"modelID":"someone/Model:x"},"sampling":{"temperature":0.4}}"#
    if let nsd = noSaved.data(using: .utf8),
       let nscfg = try? JSONDecoder().decode(AppConfig.self, from: nsd) {
         check("savedModels absent decodes [] without losing the config",
               nscfg.savedModels.isEmpty && nscfg.run.port == 8123 && nscfg.sampling.temperature == 0.4)
    } else {
        check("savedModels absent decodes [] without losing the config", false, "decoder threw")
    }
    let minEntry = #"{"id":"a/b","label":"B"}"#
    if let med = minEntry.data(using: .utf8),
       let ment = try? JSONDecoder().decode(SavedModel.self, from: med) {
        check("SavedModel without path/mmproj decodes defaulted",
              ment.path.isEmpty && ment.mmproj.isEmpty && ment.isLocal == false)
    } else {
        check("SavedModel without path/mmproj decodes defaulted", false, "decoder threw")
    }
    var scfg = AppConfig()
    scfg.savedModels = [SavedModel(id: "someone/Model:x", label: "X"),
                        SavedModel(id: "local/test", label: "test",
                                   path: "/m/test.gguf", mmproj: "/m/mmproj.gguf")]
    if let sd = try? JSONEncoder().encode(scfg),
       let sback = try? JSONDecoder().decode(AppConfig.self, from: sd) {
        check("the saved list round-trips through a save, order kept",
              sback.savedModels.count == 2
                && sback.savedModels[0].id == "someone/Model:x" && !sback.savedModels[0].isLocal
                && sback.savedModels[1].path == "/m/test.gguf" && sback.savedModels[1].isLocal
                && sback.savedModels[1].mmproj == "/m/mmproj.gguf")
    } else {
        check("the saved list round-trips through a save, order kept", false, "encode/decode threw")
    }
    var lrun = RunConfig()
    lrun.modelID = "local/test"
    let localLaunch = SplashServer.LocalLaunch(modelDir: "/m/test.gguf", mmproj: "")
    let largs = SplashServer.buildArguments(for: lrun, local: localLaunch)
    check("--model-dir reaches the engine for a local entry",
          flagValue(largs, "--model-dir") == "/m/test.gguf", largs.joined(separator: " "))
    check("no --model-dir for a Hub entry",
          !SplashServer.buildArguments(for: RunConfig()).contains("--model-dir"))
    let visArgs = SplashServer.buildArguments(
        for: lrun, local: SplashServer.LocalLaunch(modelDir: "/m/t.gguf", mmproj: "/m/mm.gguf"))
    check("the projector passes with vision", flagValue(visArgs, "--mmproj") == "/m/mm.gguf")
    var loRun = lrun
    loRun.languageOnly = true
    let loArgs = SplashServer.buildArguments(
        for: loRun, local: SplashServer.LocalLaunch(modelDir: "/m/t.gguf", mmproj: "/m/mm.gguf"))
    check("the projector never rides with language-only (engine parser rule)",
          !loArgs.contains("--mmproj"), loArgs.joined(separator: " "))
    let revArgs = SplashServer.buildArguments(for: lrun, revision: "deadbeef", local: localLaunch)
    check("revision never accompanies a local entry, and still rides for a Hub one",
          !revArgs.contains("--revision")
            && flagValue(SplashServer.buildArguments(for: RunConfig(), revision: "abc"), "--revision") == "abc",
          revArgs.joined(separator: " "))
    check("the ID validator mirrors parse_model_id",
          SavedModel.validID("local/Quant:Q4") && SavedModel.validID("a/b:C")
            && SavedModel.validID("local/test")
            && !SavedModel.validID("nope") && !SavedModel.validID("a//b")
            && !SavedModel.validID("a b/c") && !SavedModel.validID("local/a..b")
            && !SavedModel.validID("a/b:Q4..X") && !SavedModel.validID("a/b:")
            && !SavedModel.validID("a/b:c:d"))

    // Local file validators and sizes against temp fixtures.
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("splashgui-localtest-\(ProcessInfo.processInfo.processIdentifier)")
    try? FileManager.default.removeItem(at: tmp)
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let ggufFile = tmp.appendingPathComponent("m.gguf")
    let junkFile = tmp.appendingPathComponent("junk.gguf")
    let projFile = tmp.appendingPathComponent("mmproj.gguf")
    try? Data([UInt8]("GGUF".utf8) + [UInt8](repeating: 0, count: 100)).write(to: ggufFile)
    try? Data([UInt8](repeating: 7, count: 64)).write(to: junkFile)
    try? Data([UInt8]("GGUF".utf8) + [UInt8](repeating: 0, count: 16)).write(to: projFile)
    let mlxDir = tmp.appendingPathComponent("mlx")
    let emptyDir = tmp.appendingPathComponent("empty")
    try? FileManager.default.createDirectory(at: mlxDir, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
    try? Data("{}".utf8).write(to: mlxDir.appendingPathComponent("config.json"))
    try? Data([UInt8](repeating: 3, count: 120)).write(to: mlxDir.appendingPathComponent("model.safetensors"))
    let linkFile = tmp.appendingPathComponent("link.gguf")
    try? FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: ggufFile)
    check("the GGUF magic and directory validators read the files like the engine",
          MachineInfo.localLooksLikeModel(path: ggufFile.path)
            && !MachineInfo.localLooksLikeModel(path: junkFile.path)
            && MachineInfo.localLooksLikeModel(path: mlxDir.path)
            && !MachineInfo.localLooksLikeModel(path: emptyDir.path)
            && !MachineInfo.localLooksLikeModel(path: tmp.appendingPathComponent("gone.gguf").path))
    check("local weights size sums the file or the directory's model files",
          MachineInfo.localWeightsSize(path: ggufFile.path) == 104
            && MachineInfo.localWeightsSize(path: mlxDir.path) == 120
            && MachineInfo.localWeightsSize(path: junkFile.path) == 64
            && MachineInfo.localWeightsSize(path: linkFile.path) == 104
            && MachineInfo.localWeightsSize(path: tmp.appendingPathComponent("gone.gguf").path) == nil)
    check("the local start blocker mirrors the engine's refusals",
          AppModel.localStartBlocker(path: tmp.appendingPathComponent("gone.gguf").path,
                                     mmproj: "", languageOnly: false) != nil
            && AppModel.localStartBlocker(path: ggufFile.path, mmproj: projFile.path,
                                          languageOnly: true) != nil
            && AppModel.localStartBlocker(path: ggufFile.path, mmproj: tmp.appendingPathComponent("gone.gguf").path,
                                          languageOnly: false) != nil
            && AppModel.localStartBlocker(path: ggufFile.path, mmproj: projFile.path,
                                          languageOnly: false) == nil
            && AppModel.localStartBlocker(path: ggufFile.path, mmproj: "",
                                          languageOnly: true) == nil)
    try? FileManager.default.removeItem(at: tmp)
    check("the auto local ID follows the sanitized repo shape",
          SavedModel.localID(forPath: "/x/Qwen3.8-27B-UD-IQ3_XXS.gguf") == "local/Qwen3.8-27B-UD:IQ3_XXS"
            && SavedModel.localID(forPath: "/x/model-v2.gguf") == "local/model-v2"
            && SavedModel.localID(forPath: "/x/weird name (v3)!!") == "local/weird-name-v3"
            && SavedModel.validID(SavedModel.localID(forPath: "/x/a..b__c!!.gguf"))
            && SavedModel.validID(SavedModel.localID(forPath: "/x/!!!.gguf")))

    // The saved entry flows through the picker and profiles like a catalog row.
    let S = "someone/My-Qwen3.8-27B-Quant:Q4"
    m.config.savedModels.removeAll()
    m.selectModelID(A)
    check("saveModel refuses an ID the engine would not accept",
          m.saveModel(id: "nope", label: "N") == false && m.config.savedModels.isEmpty)
    m.saveModel(id: S, label: "My Quant")
    m.selectModelID(S)
    check("the picker selection names a saved entry",
          m.modelPickerSelection.wrappedValue == S && m.savedEntry?.label == "My Quant")
    m.config.sampling.temperature = 0.11
    m.selectModelID(A)
    check("a saved entry's profile archives on switch away",
          m.config.modelProfiles[S]?.sampling.temperature == 0.11)
    m.selectModelID(S)
    check("a saved entry restores its profile like a catalog row",
          m.config.sampling.temperature == 0.11, "\(m.config.sampling.temperature)")
    m.saveModel(id: S, label: "Renamed")
    check("saving a duplicate ID updates the entry instead of appending",
          m.config.savedModels.count == 1 && m.config.savedModels.first?.label == "Renamed",
          "\(m.config.savedModels)")
    m.removeSavedModel(id: S)
    check("remove drops the entry but keeps the profile and grantedAuto",
          m.config.savedModels.isEmpty && m.config.modelProfiles[S]?.sampling.temperature == 0.11
            && m.modelPickerSelection.wrappedValue == "custom")
    m.selectModelID(A)

    // The memory knobs + thinking budget + verify-rows-all are per-model now: they archive on
    // switch away and restore on switch back, so a value typed for one model never rides over.
    // (Run last: every m.config write saves to disk, so this must not precede a reread check.)
    m.config.modelProfiles[B] = nil          // make B a fresh card model, blank knobs guaranteed
    m.config.run.pleMemory = "2G"
    m.config.run.expertMemory = "16G"
    m.config.run.sparseKvMemory = "1200M"
    m.config.run.thinkingTokenBudget = "16384"
    m.config.run.verifyRowsAll = true
    m.selectModelID(B)
    check("memory knobs archived with the outgoing profile",
          m.config.modelProfiles[A]?.expertMemory == "16G"
            && m.config.modelProfiles[A]?.sparseKvMemory == "1200M"
            && m.config.modelProfiles[A]?.thinkingTokenBudget == "16384"
            && m.config.modelProfiles[A]?.verifyRowsAll == true,
          "\(m.config.modelProfiles[A]?.expertMemory ?? "nil")")
    check("switching to a card model blanks the per-model knobs",
          m.config.run.pleMemory.isEmpty && m.config.run.expertMemory.isEmpty
            && m.config.run.thinkingTokenBudget.isEmpty && m.config.run.verifyRowsAll == false)
    m.selectModelID(A)
    check("memory knobs restored with the profile",
          m.config.run.pleMemory == "2G" && m.config.run.expertMemory == "16G"
            && m.config.run.sparseKvMemory == "1200M"
            && m.config.run.thinkingTokenBudget == "16384" && m.config.run.verifyRowsAll == true)

    // M8: EngineInstaller.run must not wait forever -- a wedged child is killed at the
    // deadline (SIGTERM, short grace, SIGKILL) and the timeout carries the pid, so the
    // process is verifiably gone afterwards (kill -0 must fail: reaped, not zombie).
    var wedgedPID: Int?
    do {
        try EngineInstaller.run("/bin/sleep", ["5"], timeout: 0.5)
        check("installer run() times out a wedged child", false, "no error thrown")
    } catch let e as InstallError {
        if case .timedOut(_, let pid, _) = e {
            check("installer run() times out a wedged child", true)
            wedgedPID = pid
        } else {
            check("installer run() times out a wedged child", false, "\(e)")
        }
    } catch {
        check("installer run() times out a wedged child", false, "\(error)")
    }
    if let pid = wedgedPID {
        check("timed-out child is gone (kill -0 fails)", kill(Int32(pid), 0) != 0)
    }

    // M9: the SIGKILL fallback derives from the user's --shutdown-timeout (engine max 15 s)
    // so the drain is never truncated by the app's own watchdog; floored at the old fixed
    // 8 s so default configs keep today's behaviour.
    check("watchdog floors a 5s stop grace at 8s",
          SplashServer.killTimerInterval(shutdownTimeout: "5") == 8.0)
    check("watchdog clears a 15s stop grace plus margin",
          SplashServer.killTimerInterval(shutdownTimeout: "15") >= 17.0,
          "\(SplashServer.killTimerInterval(shutdownTimeout: "15"))")
    check("watchdog parses the s-suffix form",
          SplashServer.killTimerInterval(shutdownTimeout: "10s") >= 12.0)
    check("watchdog floors empty/0/off grace at 8s",
          SplashServer.killTimerInterval(shutdownTimeout: "") == 8.0
            && SplashServer.killTimerInterval(shutdownTimeout: "0") == 8.0
            && SplashServer.killTimerInterval(shutdownTimeout: "off") == 8.0)

    checkStockImport()
    checkLoggingParses()
    checkLoggingStore()
    checkPerformanceLog()
    checkLoggingPlanning()
    checkProxyListenerRecovery()
    checkLoggingE2E()
    checkProxyCaps()
    checkX1Wave2()
    checkAppUpdater()

    checkClientBadPort()
    checkStartStopRace()
    checkFailureSurfacing()
    checkCacheRefreshAndQuarantine()

    print("\(failures) failure(s), \(skips) skipped")
    exit(failures == 0 ? 0 : 1)
}

// The cache-refresh and quarantine paths the sweep fixes introduced: each fix did what its
// finding asked, but the paths next to it (the sheet sharing a cache, an install mid-session,
// a failed move-aside) are what these pin down.
func checkCacheRefreshAndQuarantine() {
    // The download-fallback parser: the engine prints "Fetching N file(s), X GB, from ..."
    // with a space before the unit (hub.py:665) -- the parser must skip it, or the fallback
    // is silently dead.
    check("fetch total reads the unit past the space",
          AppModel.fetchTotalBytes(from: "Fetching 2 file(s), 32.18 GB, from repo@abc123; cached files are reused.") == 32.18e9
            && AppModel.fetchTotalBytes(from: "Fetching 1 file(s), 0.93 GB, from x@y;") == 0.93e9,
          "\(AppModel.fetchTotalBytes(from: "Fetching 2 file(s), 32.18 GB, from r@e;") ?? -1)")
    check("fetch total skips non-GB units and non-matching lines",
          AppModel.fetchTotalBytes(from: "Fetching 1 file(s), 930 MB, from x@y;") == nil
            && AppModel.fetchTotalBytes(from: "no match here, 5 GB") == nil)

    // knobsCache: an install changes installedFamily without changing the engine version, so
    // the download-completion hook clears the whole cache (invalidateKnobsCache).
    CatalogModel.knobsCache = nil
    _ = CatalogModel.memoryKnobs(forID: "unsloth/Qwen3.8-27B-GGUF:UD-IQ3_XXS")
    let hadEntries = (CatalogModel.knobsCache?.values.count ?? 0) > 0
    CatalogModel.invalidateKnobsCache()
    check("knobs cache holds an entry and clears on invalidate",
          hadEntries && CatalogModel.knobsCache == nil)

    // LocalStatusCache TTL: a file that appears after a cached "not found" is picked up once
    // the entry expires -- the stale-row bug the never-invalidated cache had.
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("splashgui-lsc-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let gguf = tmp.appendingPathComponent("m.gguf")
    let sm = SavedModel(id: "o/r", label: "r", path: gguf.path, mmproj: "")
    let oldTTL = LocalStatusCache.ttl
    LocalStatusCache.ttl = 0.05
    let s1 = LocalStatusCache.status(sm)
    try? (Data("GGUF".utf8) + Data(repeating: 0, count: 16)).write(to: gguf)
    let s2 = LocalStatusCache.status(sm)          // within TTL: still the cached miss
    Thread.sleep(forTimeInterval: 0.12)
    let s3 = LocalStatusCache.status(sm)          // expired: re-walked, file found
    LocalStatusCache.ttl = oldTTL
    LocalStatusCache.invalidate()
    check("local status cache expires: a file that appears is picked up",
          !s1.ok && s2 == s1 && s3.ok, "s1 \(s1.text) s3 \(s3.text)")
    try? FileManager.default.removeItem(at: tmp)

    // Corrupt-config quarantine: a successful move-aside is reported as such; a failed one is
    // reported honestly and blocks saving, so the debounced save cannot overwrite the only
    // copy of the file -- the exact bug the quarantine exists to prevent.
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("splashgui-quarantine-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let cfgPath = dir.appendingPathComponent("config.json")
    try? "{not json".write(to: cfgPath, atomically: true, encoding: .utf8)
    let okStore = ConfigStore(dir: dir)
    _ = okStore.load()
    let quarantined = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
        .contains { $0.hasPrefix("config.json.corrupt-") } ?? false
    check("corrupt config is moved aside and reported",
          okStore.lastLoadError?.contains("moved aside") == true
            && !FileManager.default.fileExists(atPath: cfgPath.path) && quarantined
            && !okStore.saveBlocked,
          okStore.lastLoadError ?? "nil")
    try? FileManager.default.removeItem(at: dir)

    let dir2 = FileManager.default.temporaryDirectory
        .appendingPathComponent("splashgui-quarantine2-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
    let cfgPath2 = dir2.appendingPathComponent("config.json")
    try? "{not json".write(to: cfgPath2, atomically: true, encoding: .utf8)
    // Read-only dir: the move-aside fails.
    try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir2.path)
    let blocked = ConfigStore(dir: dir2)
    _ = blocked.load()
    blocked.save(AppConfig())
    let intact = (try? String(contentsOf: cfgPath2, encoding: .utf8)) == "{not json"
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir2.path)
    try? FileManager.default.removeItem(at: dir2)
    check("failed move-aside is reported and blocks saving",
          blocked.saveBlocked
            && blocked.lastLoadError?.contains("moving it aside failed") == true
            && blocked.lastSaveError != nil && intact,
          "load \(blocked.lastLoadError ?? "nil") save \(blocked.lastSaveError ?? "nil")")

    // The reassembler's truncation flag: an empty delta at the cap must not flag it --
    // engines send empty content deltas between real chunks.
    let capped = SSEReassembler(cap: 8)
    let c1 = lgJSON(["choices": [["delta": ["content": "12345678"]]]])
    let c2 = lgJSON(["choices": [["delta": ["content": ""]]]])
    capped.feed(Data("data: \(c1)\ndata: \(c2)\n\n".utf8))
    let atCap = capped.result()
    let c3 = lgJSON(["choices": [["delta": ["content": "9"]]]])
    capped.feed(Data("data: \(c3)\n\n".utf8))
    let overCap = capped.result()
    check("empty delta at the cap does not flag truncation; one past it does",
          !atCap.truncated && atCap.text.count == 8 && overCap.truncated,
          "text \(atCap.text.count) truncated \(overCap.truncated)")

    // The log ingest: bare-\r bars surface live (the old code split on \r too), an
    // unterminated tail waits for the exit flush, and a runaway carry is dropped rather
    // than growing without bound.
    let srv = SplashServer()
    srv.ingest(Data("bar one\rbar two\r".utf8), which: 0)
    check("ingest splits on bare \\r (tqdm-style bars)",
          srv.logLines == ["bar one", "bar two"], "\(srv.logLines)")
    srv.ingest(Data("unterminated tail".utf8), which: 0)
    check("unterminated line waits in the carry", srv.logLines.count == 2)
    srv.flushIngests()
    check("exit flush emits the carried tail", srv.logLines.last == "unterminated tail",
          srv.logLines.last ?? "nil")
    srv.ingest(Data(repeating: 0x41, count: SplashServer.ingestCarryCap + 16), which: 1)
    srv.ingest(Data("x".utf8), which: 1)   // still no line end: the old carry is dropped
    check("runaway unterminated carry is dropped with a note",
          srv.logLines.contains { $0.contains("dropped") }, "\(srv.logLines.suffix(2))")
    // note() persists to server.log while a run has the file open -- sleep/wake proxy
    // rebuild notes must survive on disk for post-hoc diagnosis; ring-only when none is.
    let noteFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("splashgui-note-test-\(UUID().uuidString).log")
    FileManager.default.createFile(atPath: noteFile.path, contents: nil)
    srv.logFile = FileHandle(forWritingAtPath: noteFile.path)
    srv.note("- persisted note")
    try? srv.logFile?.close()
    srv.logFile = nil
    let persisted = (try? String(contentsOf: noteFile, encoding: .utf8)) ?? ""
    check("note persists to the log file while one is open",
          persisted.contains("- persisted note"), "\(persisted)")
    srv.note("- ring only")
    check("note with no open file lands in the ring only",
          srv.logLines.contains("- ring only"))
    try? FileManager.default.removeItem(at: noteFile)
}

// The stock Splash (ai.inco.splash) import: pure merge, no store or defaults involved.
func checkStockImport() {
    var stock = StockSplashConfig()
    stock.model = "mlx-community/Inkling-2-Mini-oQ4e-mtp"
    stock.launchOptions = [
        "--port": "8099", "--max-context": "131072", "--max-memory": "40G",
        "--kv-format": "bf16", "--max-cache-disk": "0", "--language-only": "true",
        "--decode-share": "0.25", "--host": "0.0.0.0", "--default-reasoning-effort": "high",
        "--idle-release": "30m", "--persistent-cache": "true", "--thinking-token-budget": "4096",
        "--verify-rows": "all", "--served-model-name": "ink, inkling", "--announce-served-name": "true",
        "--ple-memory": "2G", "--expert-memory": "off", "--sparse-kv-memory": "1200M",
        "--no-webui": "true", "--request-timeout": "5m", "--bogus-from-neverland": "x",
        "--allowed-host": "MyServer, docker-host", "--allowed-origin": "tauri://localhost",
        "--max-cache-disk-writes": "200G", "--cache-dir": "/tmp/splash-cache",
        "--cache-history-spacing": "16K", "--api-key": "sekrit",
        "--weights": "auto", "--state-format": "bf16", "--cached-states": "exact",
        "--activations": "bf16", "--thinking-end-text": "answer now</think>",
        "--strict-thinking": "true", "--loop-adapter": "o/r:f",
        "--sampling-default": "temperature=0.7, top_k=40", "--reasoning-effort": "minimal",
        "--chat-template-file": "/tmp/tpl.jinja", "--max-request-size": "256M",
        "--max-image-pixels": "1048576", "--shutdown-timeout": "10", "--queue-size": "16",
        "--max-concurrent-requests": "2", "--disable-ane": "true", "--recalibrate-ane": "true",
        "--allow-idle-sleep": "true", "--decode-gap": "250", "--expert-file-cache": "on",
    ]
    stock.localModels = ["/Models/Qwen3.8-27B-UD-IQ3_XXS.gguf"]
    stock.efforts = [stock.model: "low"]
    var base = AppConfig()
    base.run.modelID = A
    let r = StockImport.apply(stock, to: base)
    let c = r.config

    check("import sets the model, port and typed serve fields",
          c.run.modelID == stock.model && c.run.port == 8099
            && c.run.maxContext == "131072" && c.run.maxMemory == "40G"
            && c.run.kvFormat == "bf16" && c.run.maxCacheDisk == "0")
    check("typed serve values turn Auto off", c.run.auto == false)
    check("import carries the simple toggles and numbers",
          c.run.languageOnly && abs(c.run.decodeShare - 0.25) < 0.0001
            && c.run.lanAccess && c.run.idleRelease == "30m"
            && c.run.persistentCache && c.run.thinkingTokenBudget == "4096"
            && c.run.verifyRowsAll && c.run.showWebUI == false && c.run.decodeGap == "250")
    check("effort lands in both places and wins over the Chat's per-model effort",
          c.run.defaultReasoningEffort == "high" && c.sampling.reasoningEffort == "high")
    check("served name takes the first name and reports the drop",
          c.run.servedModelName == "ink"
            && r.changes.contains { $0.contains("dropped") })
    check("memory knobs ride through", c.run.pleMemory == "2G" && c.run.expertMemory == "off"
          && c.run.sparseKvMemory == "1200M" && c.run.expertFileCache == "on")
    // The engine-wide network/cache flags the Settings pane now surfaces (schema 9). The list
    // flag splits on comma/whitespace like stock's items().
    check("the Settings-pane network/cache flags import",
          c.run.allowedHosts == ["MyServer", "docker-host"]
            && c.run.allowedOrigins == ["tauri://localhost"]
            && c.run.maxCacheDiskWrites == "200G" && c.run.cacheDir == "/tmp/splash-cache"
            && c.run.cacheHistorySpacing == "16K",
          "\(c.run.allowedHosts) \(c.run.allowedOrigins)")
    check("an api-key option is skipped without echoing the secret",
          r.skipped.contains { $0.contains("--api-key") } && !r.skipped.joined().contains("sekrit")
            && c.run.apiKey.isEmpty, r.skipped.joined(separator: " | "))
    check("local model joins the Saved list with the app's own ID",
          c.savedModels.contains { $0.id == "local/Qwen3.8-27B-UD:IQ3_XXS" && $0.path == "/Models/Qwen3.8-27B-UD-IQ3_XXS.gguf" },
          "\(c.savedModels.map(\.id))")
    check("bogus flags are skipped, not dropped silently",
          r.skipped.contains { $0.hasPrefix("--bogus-from-neverland") })
    // The schema-10 flags: stock's Server screen offers nearly all of them, so a stock value
    // must import rather than sit in the "Not imported" list (obfuscation-by-omission).
    check("the schema-10 flags import",
          c.run.requestTimeout == "5m" && c.run.weights == "auto" && c.run.stateFormat == "bf16"
            && c.run.cachedStates == "exact" && c.run.activations == "bf16"
            && c.run.thinkingEndText == "answer now</think>"
            && c.run.strictThinking == "on" && c.run.loopAdapter == "o/r:f"
            && c.run.samplingDefaults == ["temperature=0.7", "top_k=40"]
            && c.run.reasoningEffortOverride == "minimal"
            && c.run.chatTemplateFile == "/tmp/tpl.jinja" && c.run.maxRequestSize == "256M"
            && c.run.maxImagePixels == "1048576" && c.run.shutdownTimeout == "10"
            && c.run.queueSize == "16" && c.run.maxConcurrentRequests == "2"
            && c.run.disableANE && c.run.recalibrateANE && c.run.allowIdleSleep,
          "\(c.run.samplingDefaults) \(c.run.weights)")
    check("nothing among the surfaced flags lands in Not imported",
          !r.skipped.contains { $0.hasPrefix("--request-timeout") || $0.hasPrefix("--weights")
              || $0.hasPrefix("--state-format") || $0.hasPrefix("--sampling-default")
              || $0.hasPrefix("--max-concurrent-requests") || $0.hasPrefix("--activations")
              || $0.hasPrefix("--cache-history-spacing") || $0.hasPrefix("--strict-thinking")
              || $0.hasPrefix("--loop-adapter") })
    check("the imported model got a profile snapshot",
          c.modelProfiles[stock.model]?.maxContext == "131072"
            && c.modelProfiles[stock.model]?.sampling.reasoningEffort == "high"
            && c.modelProfiles[stock.model]?.weights == "auto"
            && c.modelProfiles[stock.model]?.thinkingEndText == "answer now</think>"
            && c.modelProfiles[stock.model]?.strictThinking == "on"
            && c.modelProfiles[stock.model]?.loopAdapter == "o/r:f")

    // Absent flags are the stock app's UNSET, whose engine defaults differ from this app's --
    // they must leave this app's values alone (port, persistent cache) but say so for port.
    let bare = StockImport.apply(StockSplashConfig(model: B, launchOptions: [:], localModels: [], efforts: [:]), to: base)
    check("an absent flag keeps this app's default",
          bare.config.run.port == RunConfig.defaultPort && bare.config.run.persistentCache == true
            && bare.config.run.auto == true && bare.config.run.kvFormat == "auto")
    check("the kept port is reported as not imported",
          bare.skipped.contains { $0.contains("8000") })
    check("a bare model import rewrites no profile",
          bare.config.modelProfiles[B] == nil && bare.config.run.modelID == B)

    // The Chat's per-model effort fills in only when the serve flag said nothing.
    var chatOnly = StockSplashConfig()
    chatOnly.model = B
    chatOnly.efforts = [B: "medium"]
    let chat = StockImport.apply(chatOnly, to: base)
    check("the Chat's effort applies when no serve effort is set",
          chat.config.run.defaultReasoningEffort == "medium"
            && chat.config.sampling.reasoningEffort == "medium")

    // A path as the selected model: stock's spelling of a local model.
    var pathModel = StockSplashConfig()
    pathModel.model = "/Models/my model v2.gguf"
    let local = StockImport.apply(pathModel, to: base)
    check("a path model becomes its local/ ID and a Saved entry",
          local.config.run.modelID == "local/my-model-v2"
            && local.config.savedModels.contains { $0.id == "local/my-model-v2" && $0.path == "/Models/my model v2.gguf" },
          local.config.run.modelID)

    // Applying twice stays idempotent for the saved list (a re-import after a Cancel-less pass).
    let twice = StockImport.apply(stock, to: c)
    check("re-import does not duplicate saved entries",
          twice.config.savedModels.count == c.savedModels.count)
    check("re-import does not duplicate allowed hosts/origins",
          twice.config.run.allowedHosts == c.run.allowedHosts
            && twice.config.run.allowedOrigins == c.run.allowedOrigins,
          "\(twice.config.run.allowedHosts)")
    check("re-import does not duplicate sampling defaults",
          twice.config.run.samplingDefaults == c.run.samplingDefaults,
          "\(twice.config.run.samplingDefaults)")

    // A lone --ple-memory (a real stock case) sets a per-model knob and nothing Auto covers.
    // Since schema 8 the knobs are profile fields, so the import must still snapshot the profile
    // -- and Auto stays on, because no max-context/memory/kv/cache flag was present.
    var knobOnly = StockSplashConfig()
    knobOnly.model = A
    knobOnly.launchOptions = ["--ple-memory": "2G"]
    let kr = StockImport.apply(knobOnly, to: base)
    check("a lone --ple-memory snapshots the profile and leaves Auto on",
          kr.config.modelProfiles[A]?.pleMemory == "2G" && kr.config.run.auto == true,
          "\(kr.config.modelProfiles[A]?.pleMemory ?? "nil") auto=\(kr.config.run.auto)")

    // The schema-13 twin of the pin above: a stock import whose ONLY per-model delta is
    // --ple-file-cache must still snapshot the profile (W1 adds the missing profileTouched
    // clause in ConfigImporter.swift), and Auto stays on.
    var fileCacheOnly = StockSplashConfig()
    fileCacheOnly.model = A
    fileCacheOnly.launchOptions = ["--ple-file-cache": "true"]
    let fcr = StockImport.apply(fileCacheOnly, to: base)
    check("a lone --ple-file-cache snapshots the profile and leaves Auto on",
          fcr.config.modelProfiles[A]?.pleFileCache == "on" && fcr.config.run.auto == true,
          "profile pleFileCache=\(String(describing: fcr.config.modelProfiles[A]?.pleFileCache)) auto=\(fcr.config.run.auto)")

    // Engine 1.8.1's new spellings: strict-thinking's auto MODE, ple-file-cache's "on" spelling,
    // and the GPU-share knob (global, validated against protocol.py's 50–100 floor -- a bad value
    // skips the way --port's does). The two mode flags ride the imported model's profile.
    var strictAuto = StockSplashConfig()
    strictAuto.model = A
    strictAuto.launchOptions = ["--strict-thinking": "auto"]
    let sar = StockImport.apply(strictAuto, to: base)
    check("stock's --strict-thinking auto mode reaches the model's profile",
          sar.config.run.strictThinking == "auto"
            && sar.config.modelProfiles[A]?.strictThinking == "auto"
            && sar.config.run.auto == true,
          "profile strictThinking=\(String(describing: sar.config.modelProfiles[A]?.strictThinking))")

    var cacheOn = StockSplashConfig()
    cacheOn.model = A
    cacheOn.launchOptions = ["--ple-file-cache": "on"]
    let cor = StockImport.apply(cacheOn, to: base)
    check("stock's --ple-file-cache on reaches the model's profile",
          cor.config.run.pleFileCache == "on"
            && cor.config.modelProfiles[A]?.pleFileCache == "on"
            && cor.config.run.auto == true,
          "profile pleFileCache=\(String(describing: cor.config.modelProfiles[A]?.pleFileCache))")

    var gpuOk = StockSplashConfig()
    gpuOk.model = A
    gpuOk.launchOptions = ["--gpu-share": "75"]
    let gok = StockImport.apply(gpuOk, to: base)
    check("a valid --gpu-share lands and is reported",
          gok.config.run.gpuShare == 75
            && gok.changes.contains { $0.contains("GPU share → 75") },
          gok.changes.joined(separator: " | "))

    var gpuBad = StockSplashConfig()
    gpuBad.model = A
    gpuBad.launchOptions = ["--gpu-share": "120"]
    let gbr = StockImport.apply(gpuBad, to: base)
    check("an out-of-range --gpu-share keeps the default and reports the skip",
          gbr.config.run.gpuShare == 100
            && gbr.skipped.contains("--gpu-share 120 - not a GPU share"),
          gbr.skipped.joined(separator: " | "))

    // read() finds nothing in a defaults suite that never held the app's keys.
    let fresh = UserDefaults(suiteName: "SplashGUI-stockimport-test-\(UUID().uuidString)")!
    check("read reports no stock config for a fresh domain", StockSplashConfig.read(from: fresh) == nil)
    fresh.set("someone/Model:x", forKey: "model")
    check("read picks up the stock keys once present",
          StockSplashConfig.read(from: fresh)?.model == "someone/Model:x")
}

MainActor.assumeIsolated { runTests() }

// MARK: - session logging checks (pure parses, store, planning, live pipe)

func lgWaitUntil(_ seconds: TimeInterval = 4, _ cond: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if cond() { return true }
        usleep(40_000)
    }
    return cond()
}

// Like lgWaitUntil but pumps RunLoop.main, so MAIN-ACTOR work can progress while we wait --
// required for conditions that depend on @MainActor Tasks (AppModel's start/settle Tasks).
// Plain usleep() starves them: the wait itself is the reason the condition never turns true.
@MainActor
func lgWaitMain(_ seconds: TimeInterval = 4, _ cond: @MainActor () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if cond() { return true }
    }
    return cond()
}

func lgRequest(_ url: String, post: String? = nil) -> Int? {
    guard let u = URL(string: url) else { return nil }
    var req = URLRequest(url: u, timeoutInterval: 5)
    if let post {
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = Data(post.utf8)
    }
    let sem = DispatchSemaphore(value: 0)
    var code: Int?
    URLSession.shared.dataTask(with: req) { _, resp, _ in
        code = (resp as? HTTPURLResponse)?.statusCode
        sem.signal()
    }.resume()
    if sem.wait(timeout: .now() + 6) == .timedOut { return nil }
    return code
}

final class FakeEngine {
    let listener: NWListener
    let queue = DispatchQueue(label: "fake.engine")
    init(port: Int) throws {
        listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: UInt16(port))!)
        listener.newConnectionHandler = { [queue] conn in FakeEngine.serve(conn, on: queue) }
    }
    func start() { listener.start(queue: queue) }
    func stop() { listener.cancel() }

    static func serve(_ conn: NWConnection, on queue: DispatchQueue) {
        conn.start(queue: queue)
        var buf = Data()
        func read() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, complete, _ in
                if let d { buf.append(d) }
                guard let range = buf.range(of: Data("\r\n\r\n".utf8)) else {
                    if complete { conn.cancel(); return }
                    read(); return
                }
                let headS = String(decoding: buf[buf.startIndex..<range.lowerBound], as: UTF8.self)
                var cl = 0
                for line in headS.components(separatedBy: "\r\n")
                where line.lowercased().hasPrefix("content-length:") {
                    cl = Int(line.split(separator: ":", maxSplits: 1).last?
                        .trimmingCharacters(in: .whitespaces) ?? "") ?? 0
                }
                if buf.count - range.upperBound < cl {
                    if complete { conn.cancel(); return }
                    read(); return
                }
                respond(conn, firstLine: headS.components(separatedBy: "\r\n").first ?? "")
            }
        }
        read()
    }

    static func respond(_ conn: NWConnection, firstLine: String) {
        let out: Data
        if firstLine.contains("/v1/chat/completions") {
            let c1 = "data: " + lgJSON(["choices": [["delta": ["content": "hel"]]]])
            let c2 = "data: " + lgJSON(["choices": [["delta": ["content": "lo", "reasoning_content": "thin",
                "tool_calls": [["index": 0, "id": "c1", "function": ["name": "read", "arguments": "{\"a\""]]]]]]])
            let c3 = "data: " + lgJSON(["choices": [["delta": ["tool_calls": [["index": 0, "function": ["arguments": ":1}"]]]],
                "finish_reason": "stop"]], "usage": ["prompt_tokens": 7, "completion_tokens": 3,
                "completion_tokens_details": ["reasoning_tokens": 2], "prompt_tokens_details": ["cached_tokens": 1]]])
            let body = c1 + "\n\n" + c2 + "\n\n" + c3 + "\n\ndata: [DONE]\n\n"
            out = Data(("HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n\r\n" + body).utf8)
        } else if firstLine.contains("/v1/models") {
            let body = #"{"object":"list","data":[{"id":"m1"}]}"#
            out = Data("HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: \(body.count)\r\n\r\n\(body)".utf8)
        } else {
            out = Data("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok".utf8)
        }
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }
}

// Build fixture JSON via JSONSerialization so hand-counted braces can never silently
// produce a malformed chunk the reassembler rightly refuses.
func lgJSON(_ o: Any) -> String {
    let d = (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8)
    return String(decoding: d, as: UTF8.self)
}

func checkLoggingParses() {
    let reqHead = Data("POST /v1/chat/completions HTTP/1.1\r\ncontent-type: application/json\r\nContent-Length: 12\r\nuser-agent: tester\r\n\r\n".utf8)
    let h = HTTPParse.parseHead(reqHead[reqHead.startIndex..<reqHead.endIndex - 2])
    check("request head parses method/path/lowered headers",
          h?.method == "POST" && h?.path == "/v1/chat/completions"
            && h?.headers["content-length"] == "12" && h?.headers["user-agent"] == "tester")
    let resHead = HTTPParse.parseHead(Data("HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n\r\n".utf8))
    check("response head parses status + content-type",
          resHead?.status == 200 && resHead?.headers["content-type"] == "text/event-stream")
    check("framing: GET none / chunked / content-length", { () -> Bool in
        guard let g = HTTPParse.parseHead(Data("GET /m HTTP/1.1\r\n\r\n".utf8)),
              let c = HTTPParse.parseHead(Data("POST /m HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)),
              let l = HTTPParse.parseHead(Data("POST /m HTTP/1.1\r\ncontent-length: 9\r\n\r\n".utf8))
        else { return false }
        if case .none = HTTPParse.bodyFraming(head: g),
           case .chunked = HTTPParse.bodyFraming(head: c),
           case .length(9) = HTTPParse.bodyFraming(head: l) { return true }
        return false
    }())

    let dec = HTTPParse.ChunkedDecoder()
    var body = Data()
    body.append(dec.feed(Data("5\r\nhel".utf8)))
    body.append(dec.feed(Data("lo\r\n16;ext=1\r\n01234567890123456789".utf8)))   // 0x16 = 22
    body.append(dec.feed(Data("01\r\n0\r\n\r\n".utf8)))
    check("chunked decoder: hex sizes, extensions, split feeds",
          body == Data("hello0123456789012345678901".utf8) && dec.isComplete, "\(body.count)")

    let summary = HTTPParse.summarizeRequest(Data(#"{"model":"test-model","stream":true,"messages":[{"role":"system","content":"sys"},{"role":"user","content":"hi"}],"tools":[{"function":{"name":"read"}}]}"#.utf8))
    check("request summary pulls model/stream/system/tools",
          summary.model == "test-model" && summary.stream
            && summary.systemChars == 3 && summary.toolNames == ["read"])

    let sse = SSEReassembler()
    let d1 = lgJSON(["choices": [["delta": ["content": "a"]]]])
    let d2 = lgJSON(["choices": [["delta": ["content": "b", "tool_calls": [["index": 0, "id": "c1", "function": ["name": "read", "arguments": "{\"a\""]]]]]]])
    let d3 = lgJSON(["choices": [["delta": ["tool_calls": [["index": 0, "function": ["arguments": ":1}"]]]], "finish_reason": "stop"]], "usage": ["prompt_tokens": 7, "completion_tokens": 3]])
    sse.feed(Data("event: x\ndata: \(d1)\n\ndata: \(d2)\n\ndata: \(d3)\n\ndata: [DONE]\n\n".utf8))
    let r = sse.result()
    check("SSE reassembly joins split deltas and tool-call fragments",
          r.text == "ab" && r.finish == "stop" && r.sawDone
            && r.toolCalls.count == 1 && r.toolCalls.first?.argumentsJSON == "{\"a\":1}"
            && r.usage?.input == 7 && r.usage?.output == 3, "\(r.text) \(r.toolCalls)")

    let resp = SSEReassembler()
    let r1 = lgJSON(["type": "response.output_text.delta", "delta": "hey"])
    let r2 = lgJSON(["type": "response.function_call_arguments.delta", "item_id": "fc1", "delta": "{\"x\":1}"])
    let r3 = lgJSON(["type": "response.completed", "response": ["status": "completed", "usage": ["input_tokens": 5, "output_tokens": 2]]])
    resp.feed(Data("data: \(r1)\n\ndata: \(r2)\n\ndata: \(r3)\n\n".utf8))
    let rr = resp.result()
    check("Responses-API events fold into the same record",
          rr.text == "hey" && rr.finish == "completed"
            && rr.toolCalls.first?.argumentsJSON == "{\"x\":1}" && rr.usage?.input == 5)

    let chat = HTTPParseTee.parseJSONBody(Data(#"{"choices":[{"message":{"content":"hi","tool_calls":[{"id":"t","function":{"name":"f","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":2}}"#.utf8))
    check("non-streaming chat body parses",
          chat.parsed && chat.text == "hi" && chat.finish == "tool_calls"
            && chat.toolCalls?.first?.name == "f" && chat.usage?.output == 2)
    let respObj = HTTPParseTee.parseJSONBody(Data(#"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"yo"}]},{"type":"function_call","call_id":"c","name":"g","arguments":"{}"}],"usage":{"input_tokens":3,"output_tokens":4}}"#.utf8))
    check("Responses object body parses",
          respObj.parsed && respObj.text == "yo" && respObj.toolCalls?.first?.name == "g"
            && respObj.usage?.input == 3)
    check("unknown JSON shape keeps parsed=false",
          HTTPParseTee.parseJSONBody(Data(#"{"ok":true}"#.utf8)).parsed == false)
}

func checkLoggingStore() {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-log-\(UUID().uuidString)", isDirectory: true)
    var rec = SessionRecord(tsStart: Date(), clientHint: "ua", clientLoopback: true, path: "/v1/chat/completions")
    rec.model = "m"; rec.requestJSON = #"{"model":"m"}"#
    rec.responseText = "hi"; rec.parsed = true
    let line = SessionLog.encodeLine(rec)
    check("record round-trips through JSONL",
          line != nil && SessionLog.decodeLine(line!)?.model == "m"
            && SessionLog.decodeLine(line!)?.responseText == "hi")
    check("day file name is YYYY-MM-DD.jsonl",
          SessionLog.dayFileName(Date()).count == 16
            && SessionLog.dayFileName(Date()).hasSuffix(".jsonl"))

    let log = SessionLog(dir: tmp)
    log.write(rec)
    var old = SessionRecord(tsStart: Date().addingTimeInterval(-100 * 86400), path: "/v1/old")
    old.model = "old"
    log.write(old)
    check("both day files land and tail reads the newest",
          lgWaitUntil(4) { (try? FileManager.default.contentsOfDirectory(atPath: tmp.path).count) == 2 }
            && SessionLog.tail(dir: tmp, limit: 5).first?.path == "/v1/chat/completions")
    // Export range: the day-file name pre-filters, the exact ts filter decides. "old" sits
    // 100 days back, "rec" is now.
    let recent = SessionLog.records(dir: tmp, from: Date().addingTimeInterval(-3600))
    let upToYesterday = SessionLog.records(dir: tmp, to: Date().addingTimeInterval(-86_400))
    check("session export range filters by exact timestamp",
          recent.count == 1 && recent.first?.path == "/v1/chat/completions"
            && upToYesterday.count == 1 && upToYesterday.first?.path == "/v1/old"
            && SessionLog.records(dir: tmp).count == 2)
    let md = SessionLog.markdown(SessionLog.records(dir: tmp))
    check("markdown transcript renders turns readably",
          md.contains("## ") && md.contains("### Reply") && md.contains("hi")
            && md.contains("/v1/chat/completions") && md.contains("### Prompt"))
    let jl = SessionLog.jsonl(SessionLog.records(dir: tmp))
    check("session JSONL export matches the day-file line shape",
          jl.split(separator: "\n").count == 2
            && SessionLog.decodeLine(String(jl.split(separator: "\n").last!))?.model == "m")
    // Boundary-day records (mutation-tested 2026-12-07): the day-file pre-filter keeps a whole
    // day, so only the exact-ts filter can drop same-day records outside [from, to] -- and it
    // must not drop the boundary day itself. Anchored at local noon: every offset stays on a
    // known calendar day no matter when the harness runs.
    let tmp2 = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-log-bounds-\(UUID().uuidString)", isDirectory: true)
    let cal = Calendar(identifier: .gregorian)
    var noonComps = cal.dateComponents([.year, .month, .day], from: Date())
    noonComps.hour = 12; noonComps.minute = 0; noonComps.second = 0
    if let noon = cal.date(from: noonComps) {
        let log2 = SessionLog(dir: tmp2)
        for (ts, path) in [(noon.addingTimeInterval(-3 * 3600), "/a-morning"),
                           (noon.addingTimeInterval(3600), "/b-afternoon"),
                           (noon.addingTimeInterval(-27 * 3600), "/c-yesterday")] {
            var r = SessionRecord(tsStart: ts, path: path)
            r.model = "m"
            log2.write(r)
        }
        _ = lgWaitUntil(4) { SessionLog.records(dir: tmp2).count == 3 }
        check("range excludes a same-day record before the from bound",
              SessionLog.records(dir: tmp2, from: noon.addingTimeInterval(-3600)).map(\.path)
                == ["/b-afternoon"],
              "\(SessionLog.records(dir: tmp2, from: noon.addingTimeInterval(-3600)).map(\.path))")
        check("range includes the to-boundary day's in-range records",
              SessionLog.records(dir: tmp2, to: noon).map(\.path) == ["/c-yesterday", "/a-morning"],
              "\(SessionLog.records(dir: tmp2, to: noon).map(\.path))")
        check("range from-boundary day keeps its in-range records",
              SessionLog.records(dir: tmp2, from: noon.addingTimeInterval(-27 * 3600)).map(\.path)
                == ["/c-yesterday", "/a-morning", "/b-afternoon"],
              "\(SessionLog.records(dir: tmp2, from: noon.addingTimeInterval(-27 * 3600)).map(\.path))")
    } else {
        check("session range boundary-day checks build a noon anchor", false, "calendar failed")
    }
    let removed = SessionLog.purge(dir: tmp, retentionDays: 90, now: Date())
    let stats = SessionLog.stats(dir: tmp, now: Date())
    check("retention purges only out-of-window day files",
          removed.count == 1 && stats.fileCount == 1 && stats.sessionsToday == 1
            && stats.totalBytes > 0, "\(removed) \(stats.sessionsToday)")
    try? FileManager.default.removeItem(at: tmp)
    try? FileManager.default.removeItem(at: tmp2)
}

func checkPerformanceLog() {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-perf-\(UUID().uuidString)", isDirectory: true)
    var s = PerformanceSample(ts: Date())
    s.model = "someone/Model:x"; s.engine = "1.6.1"; s.stage = "decode"
    s.ttftP50 = 120; s.ttftP95 = 300; s.itlP50 = 18; s.itlP95 = 40
    s.decodeTps = 42.5; s.prefillTps = 900; s.draftAcceptance = 0.72
    s.cacheHitRate = 0.5; s.reusedTokens = 1234; s.cacheLookups = 9
    s.queued = 0; s.prefilling = 0; s.decoding = 1
    s.kvPagesActive = 12; s.kvBlockTokens = 256; s.hardBudgetBytes = 40_000_000_000
    s.contextTokens = 65_536; s.physicalRAM = 64_000_000_000
    s.metalMaxWorkingSet = 48_000_000_000
    s.hwPowerW = 31.5; s.hwCpuUtil = 0.4; s.hwGpuUtil = 0.92
    s.hwCpuTempC = 54.0; s.hwGpuTempC = 61.5; s.hwGpuFreqMhz = 1398
    let line = PerformanceLog.encodeLine(s)
    check("performance sample round-trips through JSONL",
          line != nil && PerformanceLog.decodeLine(line!)?.decodeTps == 42.5
            && PerformanceLog.decodeLine(line!)?.stage == "decode"
            && PerformanceLog.decodeLine(line!)?.hwPowerW == 31.5
            && PerformanceLog.decodeLine(line!)?.hwGpuFreqMhz == 1398)
    check("performance sampling follows the tick interval",
          PerformanceLog.shouldSample(tick: 1, interval: 1)
            && !PerformanceLog.shouldSample(tick: 4, interval: 5)
            && PerformanceLog.shouldSample(tick: 5, interval: 5)
            && PerformanceLog.shouldSample(tick: 10, interval: 10)
            && PerformanceLog.shouldSample(tick: 3, interval: 0))
    let log = PerformanceLog(dir: tmp)
    log.write(s)
    var idle = PerformanceSample(ts: Date().addingTimeInterval(1))
    idle.model = "someone/Model:x"; idle.stage = nil
    log.write(idle)
    check("performance day file lands and stats count it",
          lgWaitUntil(4) { PerformanceLog.stats(dir: tmp).samplesToday == 2 }
            && PerformanceLog.stats(dir: tmp).fileCount == 1)
    let csv = PerformanceLog.csv(PerformanceLog.samples(dir: tmp))
    let rows = csv.split(separator: "\n")
    check("performance CSV has a stable header and one row per sample",
          rows.count == 3 && rows[0].hasPrefix("timestamp,model,engine,stage")
            && rows[0].hasSuffix("hw_gpu_freq_mhz")
            && rows[1].contains("42.5") && rows[1].contains("decode")
            && rows[1].contains("31.5")
            && rows[2].contains("someone/Model:x"))
    // Export range + JSONL shape: a third sample well in the past lands in its own day file
    // (a day back at least, so it cannot share today's) and drops out of a recent window but
    // not of the unbounded read.
    var older = PerformanceSample(ts: Date().addingTimeInterval(-5 * 86_400))
    older.model = "someone/Model:x"; older.stage = "decode"; older.decodeTps = 1.0
    log.write(older)
    check("performance day files land for both windows",
          lgWaitUntil(4) { PerformanceLog.stats(dir: tmp).fileCount == 2 })
    let recentSamples = PerformanceLog.samples(dir: tmp, from: Date().addingTimeInterval(-600))
    check("performance export range filters by exact timestamp",
          recentSamples.count == 2 && recentSamples.allSatisfy { $0.decodeTps != 1.0 }
            && PerformanceLog.samples(dir: tmp).count == 3
            && PerformanceLog.samples(dir: tmp, to: Date().addingTimeInterval(-1800)).count == 1)
    let pjl = PerformanceLog.jsonl(recentSamples)
    check("performance JSONL export matches the day-file line shape",
          pjl.split(separator: "\n").count == 2
            && PerformanceLog.decodeLine(String(pjl.split(separator: "\n").first!))?.decodeTps == 42.5)
    // Boundary-day records, same contract as the session store's (see checkLoggingStore).
    let tmp2 = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-perf-bounds-\(UUID().uuidString)", isDirectory: true)
    let cal2 = Calendar(identifier: .gregorian)
    var noonComps2 = cal2.dateComponents([.year, .month, .day], from: Date())
    noonComps2.hour = 12; noonComps2.minute = 0; noonComps2.second = 0
    if let noon2 = cal2.date(from: noonComps2) {
        let log2 = PerformanceLog(dir: tmp2)
        for (ts, tps) in [(noon2.addingTimeInterval(-3 * 3600), 1.0),
                          (noon2.addingTimeInterval(3600), 2.0),
                          (noon2.addingTimeInterval(-27 * 3600), 3.0)] {
            var s2 = PerformanceSample(ts: ts)
            s2.model = "someone/Model:x"; s2.stage = "decode"; s2.decodeTps = tps
            log2.write(s2)
        }
        _ = lgWaitUntil(4) { PerformanceLog.samples(dir: tmp2).count == 3 }
        check("perf range excludes a same-day sample before the from bound",
              PerformanceLog.samples(dir: tmp2, from: noon2.addingTimeInterval(-3600)).map(\.decodeTps)
                == [2.0],
              "\(PerformanceLog.samples(dir: tmp2, from: noon2.addingTimeInterval(-3600)).map(\.decodeTps))")
        check("perf range includes the to-boundary day's in-range samples",
              PerformanceLog.samples(dir: tmp2, to: noon2).map(\.decodeTps) == [3.0, 1.0],
              "\(PerformanceLog.samples(dir: tmp2, to: noon2).map(\.decodeTps))")
        check("perf range from-boundary day keeps its in-range samples",
              PerformanceLog.samples(dir: tmp2, from: noon2.addingTimeInterval(-27 * 3600)).map(\.decodeTps)
                == [3.0, 1.0, 2.0],
              "\(PerformanceLog.samples(dir: tmp2, from: noon2.addingTimeInterval(-27 * 3600)).map(\.decodeTps))")
    } else {
        check("perf range boundary-day checks build a noon anchor", false, "calendar failed")
    }
    try? FileManager.default.removeItem(at: tmp)
    try? FileManager.default.removeItem(at: tmp2)
}

// Sleep/wake recovery, deterministically: simulateListenerFailure reproduces what macOS does
// when it fails the listener across sleep (listener dies, handler sees .failed), because the
// real failure is intermittent -- a green UAT cycle proves nothing by itself.
func checkProxyListenerRecovery() {
    guard let pub = SessionProxy.pickInternalPort(publicPort: 43000 + Int.random(in: 0..<900)),
          let internalPort = SessionProxy.pickInternalPort(publicPort: pub) else {
        check("failed listener is rebuilt and the port answers again", false, "no free test ports")
        return
    }
    let engine = try? FakeEngine(port: internalPort)
    engine?.start()
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-proxyrec-\(UUID().uuidString)", isDirectory: true)
    let log = SessionLog(dir: tmp)
    guard let proxy = try? SessionProxy(publicPort: pub, internalPort: internalPort,
                                        lanBind: false,
                                        policy: .init(logLocal: true, logLAN: false), log: log)
    else { check("failed listener is rebuilt and the port answers again", false, "proxy init failed"); return }
    let notesLock = NSLock()
    var notes: [String] = []
    proxy.onNote = { msg in notesLock.lock(); notes.append(msg); notesLock.unlock() }
    func noteCount(_ frag: String) -> Int {
        notesLock.lock(); defer { notesLock.unlock() }
        return notes.filter { $0.contains(frag) }.count
    }
    proxy.start()
    let cameUp = lgWaitUntil(3) { lgRequest("http://127.0.0.1:\(pub)/status") != nil }
    guard cameUp else {
        check("failed listener is rebuilt and the port answers again", false, "proxy never came up")
        return
    }

    // 1) One failure: the rebuild fires on the ladder's first rung and the fresh listener serves.
    proxy.simulateListenerFailure(NWError.posix(.EPERM))
    let recovered = lgWaitUntil(5) { lgRequest("http://127.0.0.1:\(pub)/status") != nil }
    check("failed listener is rebuilt and the port answers again",
          recovered && noteCount("rebuilt on") >= 1, "recovered \(recovered)")
    proxy.stop()

    // 2) Failures that never recover walk the ladder to the give-up note instead of spinning;
    // then a pending rebuild must not survive stop() (the stopped-guard).
    notesLock.lock(); notes.removeAll(); notesLock.unlock()
    guard let pub2 = SessionProxy.pickInternalPort(publicPort: pub + 1),
          let internal2 = SessionProxy.pickInternalPort(publicPort: pub2),
          let proxy2 = try? SessionProxy(publicPort: pub2, internalPort: internal2,
                                         lanBind: false,
                                         policy: .init(logLocal: true, logLAN: false), log: log)
    else { check("six straight failures end in the give-up note", false, "no second test port"); return }
    proxy2.onNote = { msg in notesLock.lock(); notes.append(msg); notesLock.unlock() }
    let engine2 = try? FakeEngine(port: internal2)
    engine2?.start()
    proxy2.start()
    // .ready arrives async on the proxy queue and resets the attempt counter -- wait for the
    // listener to actually serve before firing, or a mid-burst reset keeps the ladder from
    // ever reaching give-up.
    _ = lgWaitUntil(3) { lgRequest("http://127.0.0.1:\(pub2)/status") != nil }
    for _ in 0..<6 { proxy2.simulateListenerFailure(NWError.posix(.EPERM)) }
    let gaveUp = lgWaitUntil(1) { noteCount("keeps failing") >= 1 }
    check("six straight failures end in the give-up note", gaveUp, "\(noteCount("keeps failing"))")
    proxy2.stop()
    usleep(1_500_000) // past the first rung (1 s): any pending rebuild must be stopped-guarded
    let deadAfterStop = lgRequest("http://127.0.0.1:\(pub2)/status") == nil
    check("stop() after failed listeners resurrects nothing",
          deadAfterStop && noteCount("rebuilt on") == 0,
          "port dead \(deadAfterStop), rebuilt notes \(noteCount("rebuilt on"))")
    engine2?.stop()
    engine?.stop()
    try? FileManager.default.removeItem(at: tmp)
}

func checkLoggingPlanning() {
    let p = AppModel.frontingPlan(enabled: true, adopted: false, pickedInternalPort: 8199)
    check("fronting only when enabled, app-launched and a port was picked",
          p.front && p.enginePort == 8199
            && AppModel.frontingPlan(enabled: true, adopted: true, pickedInternalPort: 8199).front == false
            && AppModel.frontingPlan(enabled: false, adopted: false, pickedInternalPort: 8199).front == false
            && AppModel.frontingPlan(enabled: true, adopted: false, pickedInternalPort: nil).front == false)
    let pol = SessionProxy.Policy(logLocal: true, logLAN: false)
    check("LAN clients pipe but are not recorded by default",
          SessionProxy.shouldRecord(policy: pol, loopbackPeer: true)
            && !SessionProxy.shouldRecord(policy: pol, loopbackPeer: false)
            && SessionProxy.shouldRecord(policy: .init(logLocal: true, logLAN: true), loopbackPeer: false))
    check("loopback peer detection covers IPv4, IPv6 and localhost",
          SessionProxy.isLoopbackEndpoint(.hostPort(host: "127.0.0.1", port: 1))
            && SessionProxy.isLoopbackEndpoint(.hostPort(host: "::1", port: 1))
            && SessionProxy.isLoopbackEndpoint(.hostPort(host: "localhost", port: 1))
            && !SessionProxy.isLoopbackEndpoint(.hostPort(host: "10.0.0.5", port: 1)))
    // Sleep/wake recovery: the failed listener is replaced on a backoff ladder, then the app
    // gives up with a note instead of spinning (the public port used to stay dead until restart).
    check("proxy listener rebuild ladder backs off then gives up",
          SessionProxy.rebuildDelay(attempt: 1) == 1 && SessionProxy.rebuildDelay(attempt: 2) == 2
            && SessionProxy.rebuildDelay(attempt: 3) == 5 && SessionProxy.rebuildDelay(attempt: 4) == 10
            && SessionProxy.rebuildDelay(attempt: 5) == 30
            && SessionProxy.rebuildDelay(attempt: 6) == nil && SessionProxy.rebuildDelay(attempt: 0) == nil)

    let occupied = (41000 + Int.random(in: 0..<9000))
    if SessionProxy.isPortFree(occupied) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(occupied).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bound == 0 {
            let picked = SessionProxy.pickInternalPort(publicPort: occupied - 1)
            check("internal port pick skips occupied ports",
                  picked != occupied - 1 && picked != occupied && picked != nil
                    && (picked ?? 0) > occupied - 1, "\(picked ?? -1)")
        } else {
            skip("internal port pick skips occupied ports", "bind raced")
        }
        close(fd)
    } else {
        skip("internal port pick skips occupied ports", "port raced")
    }
}

func checkLoggingE2E() {
    guard let pub = SessionProxy.pickInternalPort(publicPort: 40000 + Int.random(in: 0..<1000)),
          let internalPort = SessionProxy.pickInternalPort(publicPort: pub) else {
        check("E2E proxy pipe", false, "no free test ports"); return
    }
    let engine = try? FakeEngine(port: internalPort)
    engine?.start()
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-e2e-\(UUID().uuidString)", isDirectory: true)
    let log = SessionLog(dir: tmp)
    guard let proxy = try? SessionProxy(publicPort: pub, internalPort: internalPort,
                                        lanBind: false,
                                        policy: .init(logLocal: true, logLAN: false), log: log)
    else {
        check("E2E proxy pipe", false, "proxy init failed"); return
    }
    proxy.start()
    _ = lgWaitUntil(3) { lgRequest("http://127.0.0.1:\(pub)/status") == 200 }

    check("proxy forwards non-/v1 traffic unlogged", {
        usleep(300_000)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        let lines = files.flatMap { name -> [Substring] in
            guard let d = try? Data(contentsOf: tmp.appendingPathComponent(name)),
                  let s = String(data: d, encoding: .utf8) else { return [] }
            return s.split(separator: "\n")
        }
        return lines.isEmpty
    }())

    let chatBody = #"{"model":"test-model","stream":true,"messages":[{"role":"system","content":"sys prompt"},{"role":"user","content":"hi"}]}"#
    let code = lgRequest("http://127.0.0.1:\(pub)/v1/chat/completions", post: chatBody)
    let gotRecord = lgWaitUntil(5) { SessionLog.tail(dir: tmp, limit: 10).count >= 1 }
    check("chat through the proxy returns 200 and records one turn",
          code == 200 && gotRecord, "code \(code ?? -1)")
    let rec = SessionLog.tail(dir: tmp, limit: 1).first
    check("record holds the full request and the reassembled SSE reply",
          rec?.model == "test-model" && rec?.stream == true
            && rec?.requestJSON?.contains("sys prompt") == true
            && rec?.systemChars == 10
            && rec?.responseText == "hello" && rec?.responseReasoning == "thin"
            && rec?.toolCalls?.first?.argumentsJSON == "{\"a\":1}"
            && rec?.finishReason == "stop" && rec?.status == 200
            && rec?.usage?.input == 7 && rec?.usage?.reasoning == 2 && rec?.usage?.cached == 1,
          "\(rec?.responseText ?? "nil") \(rec?.error ?? "ok")")

    if let lan = MachineInfo.lanIPv4Address,
       let pub2 = SessionProxy.pickInternalPort(publicPort: pub + 100),
       let proxy2 = try? SessionProxy(publicPort: pub2, internalPort: internalPort,
                                      lanBind: true, policy: .init(logLocal: true, logLAN: false),
                                      log: log) {
        proxy2.start()
        let lanCode = lgWaitUntil(3) { lgRequest("http://\(lan):\(pub2)/v1/models") == 200 }
        usleep(400_000)
        let stillOne = SessionLog.tail(dir: tmp, limit: 10).count == 1
        proxy2.stop()
        check("a LAN-facing bind serves remote-IP clients without recording them (LAN off)",
              lanCode && stillOne)
    } else {
        skip("a LAN-facing bind serves remote-IP clients without recording them (LAN off)",
             "no LAN IPv4 leased")
    }

    proxy.stop()
    engine?.stop()
    try? FileManager.default.removeItem(at: tmp)
}

// MARK: - proxy cap / policy-liveness / bad-port checks (live pipe on loopback)

// Raw loopback socket helpers for the overflow and keep-alive tests (URLSession can't
// trickle a body in small writes or hold one connection open across a mid-stream policy flip).
func lgConnect(_ port: Int) -> Int32 {
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(UInt16(port)).bigEndian
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if rc != 0 { close(fd); return -1 }
    var tv = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    return fd
}

func lgSend(_ fd: Int32, _ s: String) {
    _ = s.withCString { send(fd, $0, strlen($0), 0) }
}

func lgReadSome(_ fd: Int32, _ n: Int = 65536) -> Data {
    var buf = [UInt8](repeating: 0, count: n)
    let r = recv(fd, &buf, n, 0)
    guard r > 0 else { return Data() }
    return Data(buf[0..<r])
}

// A keep-alive-capable fake engine: answers every request (parsing content-length) and keeps
// the connection open, so the policy-liveness test can drive two requests on one connection.
final class KeepAliveEngine {
    let listener: NWListener
    let queue = DispatchQueue(label: "ka.engine")
    init(port: Int) throws {
        listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: UInt16(port))!)
        listener.newConnectionHandler = { [queue] conn in KeepAliveEngine.serve(conn, on: queue) }
    }
    func start() { listener.start(queue: queue) }
    func stop() { listener.cancel() }

    static func serve(_ conn: NWConnection, on queue: DispatchQueue) {
        conn.start(queue: queue)
        var buf = Data()
        func read() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, complete, _ in
                if let d { buf.append(d) }
                // Answer each complete request (head + declared body) without closing the
                // connection, so the client can send the next one on the same socket.
                while let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                    let headS = String(decoding: buf[buf.startIndex..<range.lowerBound], as: UTF8.self)
                    var cl = 0
                    for line in headS.components(separatedBy: "\r\n")
                    where line.lowercased().hasPrefix("content-length:") {
                        cl = Int(line.split(separator: ":", maxSplits: 1).last?
                            .trimmingCharacters(in: .whitespaces) ?? "") ?? 0
                    }
                    let headEnd = range.upperBound
                    guard buf.count - headEnd >= cl else { break }   // wait for the full body
                    buf = Data(buf[buf.index(headEnd, offsetBy: cl)...])
                    let body = #"{"object":"list","data":[{"id":"m1"}]}"#
                    let out = Data("HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: \(body.count)\r\n\r\n\(body)".utf8)
                    conn.send(content: out, completion: .contentProcessed { _ in })
                }
                if complete { conn.cancel(); return }
                read()
            }
        }
        read()
    }
}

func checkProxyCaps() {
    // M6-secondary: an out-of-range publicPort must throw through the existing path, not
    // trap in UInt16(publicPort) before the guard can run.
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-caps-\(UUID().uuidString)", isDirectory: true)
    for badPort in [-1, 70000] {
        do {
            // A random ephemeral port, never the live dev endpoint's 8096: init throws before
            // any traffic, but a fixture must not name a port something might be listening on.
            _ = try SessionProxy(publicPort: badPort, internalPort: Int.random(in: 20000...40000),
                                 lanBind: false, policy: .init(), log: SessionLog(dir: scratch))
            check("SessionProxy port \(badPort) throws instead of trapping", false, "init did not throw")
        } catch {
            check("SessionProxy port \(badPort) throws instead of trapping", true)
        }
    }

    // M2/M3: a request declaring a content-length just over the 8 MiB bodyCap, trickled in
    // small writes, must stop buffering at the cap and keep the prefix marked truncated -- while the
    // client is still proxied (the engine answers once it has the full declared body).
    guard let pub = SessionProxy.pickInternalPort(publicPort: 43000 + Int.random(in: 0..<1000)),
          let internalPort = SessionProxy.pickInternalPort(publicPort: pub) else {
        check("proxy overflow: body over the cap is kept truncated, still proxied, no crash", false, "no free test ports")
        return
    }
    let engine = try? FakeEngine(port: internalPort)
    engine?.start()
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-caps-\(UUID().uuidString)", isDirectory: true)
    let log = SessionLog(dir: tmp)
    guard let proxy = try? SessionProxy(publicPort: pub, internalPort: internalPort,
                                        lanBind: false, policy: .init(logLocal: true, logLAN: false), log: log)
    else {
        check("proxy overflow: body over the cap is kept truncated, still proxied, no crash", false, "proxy init failed")
        return
    }
    proxy.start()
    _ = lgWaitUntil(3) { lgRequest("http://127.0.0.1:\(pub)/status") == 200 }

    let bigCL = 8 * 1024 * 1024 + 8 * 1024   // 8 MiB + 8 KiB, just over the cap
    let head = "POST /v1/chat/completions HTTP/1.1\r\nhost: x\r\ncontent-type: application/json\r\ncontent-length: \(bigCL)\r\n\r\n"
    var got200 = false
    let fd = lgConnect(pub)
    if fd >= 0 {
        lgSend(fd, head)
        let chunk = Data(repeating: 0x41, count: 4096)
        var sent = 0
        while sent < bigCL {
            let n = min(4096, bigCL - sent)
            let w = chunk.withUnsafeBytes { ptr in send(fd, ptr.baseAddress, n, 0) }
            guard w > 0 else { break }
            sent += Int(w)
        }
        let resp = lgReadSome(fd)
        got200 = String(decoding: resp.prefix(12), as: UTF8.self).hasPrefix("HTTP/1.1 200")
        close(fd)
    }
    let rec = lgWaitUntil(6) { SessionLog.tail(dir: tmp, limit: 10).first?.error?.contains("truncated") == true }
        ? SessionLog.tail(dir: tmp, limit: 1).first : nil
    // M9: the capped prefix is kept (1 MiB, under SessionLog.tail's 2 MiB read window) and
    // labelled oversized (not "malformed"), with the truncated marker in the error string AND
    // as a first-class field: requestTruncated survives the JSONL round-trip so an export can
    // tell "prefix of the body" from "the whole body" without parsing the message.
    check("proxy overflow: body over the cap is kept truncated, still proxied, no crash",
          got200 && rec?.error?.contains("truncated") == true
            && rec?.requestJSON?.count == 1 * 1024 * 1024
            && rec?.parsed == nil
            && rec?.requestTruncated == true,
          "resp200 \(got200) err \(rec?.error ?? "nil") json \(rec?.requestJSON?.count ?? -1) trunc \(rec?.requestTruncated.map(String.init) ?? "nil")")
    proxy.stop()
    engine?.stop()
    try? FileManager.default.removeItem(at: tmp)

    // M4: policy liveness on a keep-alive connection -- one connection, two requests, a policy
    // flip between them. The first (logLocal on) is recorded; after flipping logLocal off,
    // the second request on the SAME connection must not be recorded.
    guard let pub2 = SessionProxy.pickInternalPort(publicPort: pub + 200),
          let internalPort2 = SessionProxy.pickInternalPort(publicPort: pub2) else {
        check("proxy policy liveness: a keep-alive request follows the NEW policy", false, "no free test ports")
        return
    }
    let kaEngine = try? KeepAliveEngine(port: internalPort2)
    kaEngine?.start()
    let tmp2 = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("splash-caps-\(UUID().uuidString)", isDirectory: true)
    let log2 = SessionLog(dir: tmp2)
    guard let proxy2 = try? SessionProxy(publicPort: pub2, internalPort: internalPort2,
                                         lanBind: false, policy: .init(logLocal: true, logLAN: false), log: log2)
    else {
        check("proxy policy liveness: a keep-alive request follows the NEW policy", false, "proxy init failed")
        return
    }
    proxy2.start()
    _ = lgWaitUntil(3) { lgRequest("http://127.0.0.1:\(pub2)/status") == 200 }

    let fd2 = lgConnect(pub2)
    if fd2 >= 0 {
        lgSend(fd2, "GET /v1/models HTTP/1.1\r\nhost: x\r\n\r\n")
        _ = lgReadSome(fd2)
        let firstRecorded = lgWaitUntil(4) { SessionLog.tail(dir: tmp2, limit: 10).count >= 1 }
        proxy2.updatePolicy(.init(logLocal: false, logLAN: false))
        lgSend(fd2, "GET /v1/models HTTP/1.1\r\nhost: x\r\n\r\n")
        _ = lgReadSome(fd2)
        usleep(400_000)
        let tail = SessionLog.tail(dir: tmp2, limit: 10)
        check("proxy policy liveness: first request recorded (logLocal on)", firstRecorded)
        check("proxy policy liveness: second keep-alive request follows the NEW policy (not recorded)",
              tail.count == 1, "tail \(tail.count)")
        close(fd2)
    } else {
        check("proxy policy liveness: first request recorded (logLocal on)", false, "could not connect")
        check("proxy policy liveness: second keep-alive request follows the NEW policy (not recorded)",
              false, "could not connect")
    }
    proxy2.stop()
    kaEngine?.stop()
    try? FileManager.default.removeItem(at: tmp2)
}

// M6: a hand-edited out-of-range port (70000, -1) used to force-unwrap URL(string:) and
// crash the app at launch via the adopt probe. Now every call reports not-ready/nil.
// SplashClient is nonisolated, so the async calls run off the main actor while this
// thread waits -- no deadlock.
func checkClientBadPort() {
    for badPort in [70000, -1] {
        let client = SplashClient(port: badPort)
        let sem = DispatchSemaphore(value: 0)
        var ready = true
        var status: StatusSnapshot? = StatusSnapshot(raw: [:])
        var metric: Double? = 1.0
        var probe: (open: Bool, pid: Int?, detail: String?) = (true, 1, "sentinel")
        Task.detached {
            ready = await client.ready()
            status = await client.fetchStatus()
            metric = await client.fetchMetric("splash_decode_tokens_per_second")
            probe = await client.probePort()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 5)
        let ok = !ready && status == nil && metric == nil && !probe.open && probe.pid == nil
        check("SplashClient port \(badPort): no crash, every call reports not-ready", ok,
              "ready \(ready) statusNil \(status == nil) metric \(metric ?? -1) probeOpen \(probe.open)")
    }
}

// M5: start() spawns a Task that stop() must be able to void. The seam IS drivable here:
// a listener that accepts but never answers suspends probePort inside the start Task, and
// stop() lands in that window. After the probe returns, the generation/cancel guard must
// bail before server.launch -- the observable is the bail note plus no engine process.
@MainActor
func checkStartStopRace() {
    guard let p = SessionProxy.pickInternalPort(publicPort: 42000 + Int.random(in: 0..<5000)) else {
        check("start/stop race: a cancelled start cannot reach launch", false, "no free test port")
        return
    }
    let m2 = AppModel()
    guard m2.canStart else {
        skip("start/stop race: a cancelled start cannot reach launch",
             "adopted a live engine on the fixture port")
        return
    }
    let silent = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: UInt16(p))!)
    guard let silent else {
        skip("start/stop race: a cancelled start cannot reach launch", "bind raced")
        return
    }
    let silentQueue = DispatchQueue(label: "splashgui.silent")
    silent.newConnectionHandler = { conn in conn.start(queue: silentQueue) }
    silent.start(queue: silentQueue)
    // A custom ID not on disk keeps start()'s synchronous pre-checks deterministic
    // (no local entry, no catalog hash mismatch) so the only interesting path is the race.
    m2.config.run.modelID = "someone/Model:x"
    m2.config.run.port = p
    m2.start()
    // Pump the main actor for 0.4 s so the start Task genuinely reaches probePort and
    // suspends against the silent listener before Stop lands (the real interleaving).
    _ = lgWaitMain(0.4) { false }
    m2.stop()         // cancels the start Task and bumps the generation
    let bailed = lgWaitMain(4) { m2.server.logLines.contains { $0.contains("start cancelled before launch") } }
    let settled = lgWaitMain(2) { m2.phase == .stopped }
    check("start/stop race: a cancelled start bails before launch",
          bailed && !m2.server.isRunning, bailed ? "bailed, no engine process" : "no bail note")
    check("start/stop race: phase settles to .stopped after the cancelled start", settled, "\(m2.phase)")
    silent.cancel()
    m2.config.run.modelID = A   // leave the fixture model for any later reader
}

// MARK: - start-failure surfacing (pure)

// Session 9 (owner): a failed start reads "Failed" with the reason -- footer, toolbar slot,
// taskbar -- instead of the plain "Stopped" a user stop reads as. The phase carries the
// reason; these pin the pure half: the error-line extraction that feeds failureHint's
// fallback, and the start gate from .failed.
@MainActor
func checkFailureSurfacing() {
    // The extraction: newest error-ish line wins; progress noise carries no marker.
    let log = [
        "Fetching 2 files, 32.18 GB, from https://huggingface.co",
        "Downloading someone/Model: 22.54 of 32.18 GB (70%)",
        "  File \"splash/serve.py\", line 42, in load_weights",
        "ValueError: weights shard 3/8 is truncated",
    ]
    check("failure reason picks the engine's last error line",
          AppModel.lastErrorLine(from: log) == "ValueError: weights shard 3/8 is truncated",
          AppModel.lastErrorLine(from: log) ?? "nil")
    // Trailing lifecycle notes (no marker) must not displace the error found above them.
    check("failure reason survives trailing exit notes",
          AppModel.lastErrorLine(from: log + ["- splash serve launched (pid 42)",
                                              "- exited (exit, status 1)"])
              == "ValueError: weights shard 3/8 is truncated")
    // A runaway line truncates with an ellipsis instead of wrapping the footer.
    let got = AppModel.lastErrorLine(from: ["Error: " + String(repeating: "x", count: 300)]) ?? ""
    check("failure reason truncates a runaway error line",
          got.count == 178 && got.hasSuffix("…"), "\(got.count) chars")
    // No marker anywhere: nil, and the caller falls back to the bare message.
    check("failure reason is nil when no line carries an error marker",
          AppModel.lastErrorLine(from: ["Downloading x: 1 of 2 GB (50%)",
                                        "Kernel policy: default"]) == nil)
    // The gate: a failed start offers Start again -- the phase carries the reason; canStart
    // must not strand the user on the failure screen.
    let m = AppModel()
    m.phase = .failed("boom")
    check("a failed start can be retried", m.canStart)
    m.phase = .starting
    check("starting blocks a second Start", !m.canStart)
    m.phase = .stopped
    check("a clean stop can start", m.canStart)
    m.appUpdateStep = .installing
    check("an in-flight update blocks a second check", m.isUpdateBusy)
    m.appUpdateStep = .idle
    check("a settled update frees the check button", !m.isUpdateBusy)
}

// MARK: - app self-update resolution (pure)

// The pure half of AppUpdater: tag/asset/digest parsing and the newer-than rule. The install
// mechanics (download, hdiutil, bundle swap) touch the live tree and stay out of the harness.
func checkAppUpdater() {
    let sha = String(repeating: "a", count: 64)
    func assets(_ name: String, _ digest: String?) -> [[String: Any]] {
        var a: [String: Any] = ["name": name]
        if let digest { a["digest"] = digest }
        return [a]
    }
    // Only our own tag scheme resolves -- an engine-style or foreign tag must never become an update.
    check("app update tag parses only the splashgui/v scheme",
          AppUpdater.version(tagName: "splashgui/v1.7.0") == "1.7.0"
            && AppUpdater.version(tagName: "v1.7.0") == nil
            && AppUpdater.version(tagName: "1.7.0") == nil
            && AppUpdater.version(tagName: "splashgui/v") == nil)
    check("app update asset naming",
          AppUpdater.assetName(version: "1.7.0") == "SplashGUI-1.7.0.dmg")
    let good = AppUpdater.update(tagName: "splashgui/v1.7.0",
                                 assets: assets("SplashGUI-1.7.0.dmg", "sha256:" + sha))
    check("app update resolves a well-formed release",
          good?.version == "1.7.0" && good?.sha256 == sha
            && good?.dmgURL == "https://github.com/cjosie/SplashGUI/releases/download/splashgui/v1.7.0/SplashGUI-1.7.0.dmg",
          "url=\(good?.dmgURL ?? "nil")")
    check("app update rejects missing/wrong asset or malformed digest",
          AppUpdater.update(tagName: "splashgui/v1.7.0", assets: assets("SplashGUI-1.7.0.dmg", nil)) == nil
            && AppUpdater.update(tagName: "splashgui/v1.7.0", assets: assets("SplashGUI-1.7.0.dmg", sha)) == nil
            && AppUpdater.update(tagName: "splashgui/v1.7.0", assets: assets("SplashGUI-1.7.0.dmg", "md5:" + sha)) == nil
            && AppUpdater.update(tagName: "splashgui/v1.7.0", assets: assets("SplashGUI-1.7.0.zip", "sha256:" + sha)) == nil
            && AppUpdater.update(tagName: "splashgui/v1.7.0", assets: assets("SplashGUI-1.7.0.dmg", "sha256:" + String(repeating: "a", count: 63))) == nil
            && AppUpdater.update(tagName: "splashgui/v1.7.0", assets: assets("SplashGUI-1.7.0.dmg", "sha256:" + String(repeating: "z", count: 64))) == nil)
    // Hex digits normalize to lowercase so the case-insensitive compare downstream sees one shape.
    check("app update lowercases the digest hex",
          AppUpdater.update(tagName: "splashgui/v1.7.0",
                            assets: assets("SplashGUI-1.7.0.dmg", "sha256:" + String(repeating: "A", count: 64)))?.sha256 == sha)
    check("app update newer-than uses numeric version order",
          AppUpdater.isNewer("1.7.0", than: "1.6.2")
            && AppUpdater.isNewer("1.10.0", than: "1.6.2")
            && !AppUpdater.isNewer("1.6.2", than: "1.7.0")
            && !AppUpdater.isNewer("1.6.2", than: "1.6.2"))
}

// MARK: - wave-2 X1: schemaVersion absent-key migration, save errors, pin-override sanitization

// M10: a keyless config (pre-1.0 Splashpad or hand-edited) must run the WHOLE ladder --
// the old decoder substituted the stored default 6 for an absent key, which made the
// ladder's `?? 1` guards dead and skipped migrations 2–6.
// L11: save failures must surface via lastSaveError, not be swallowed by try?.
// L4: the engine-override triple is sanitized -- path-shaping characters mean no override.
func checkX1Wave2() {
    // M10 THE key case: the dict is built MINUS the schemaVersion key (the :622 fixture
    // style), so the decoder's absent-key path is what is under test.
    let runDict: [String: Any] = [
        "modelID": "someone/Model:x",
        "maxContext": "64K",
        "maxMemory": "24G",
        "kvFormat": "int8",
        "maxCacheDisk": "0",
    ]
    check("M10 fixture has no schemaVersion key", runDict["schemaVersion"] == nil)
    if let data = try? JSONSerialization.data(withJSONObject: ["run": runDict]),
       var cfg = try? JSONDecoder().decode(AppConfig.self, from: data) {
        check("M10 keyless config decodes with schemaVersion nil",
              cfg.run.schemaVersion == nil, "\(cfg.run.schemaVersion ?? -1)")
        ConfigStore.migrate(&cfg)
        check("M10 keyless config migrates 1→15", cfg.run.schemaVersion == 15,
              "\(cfg.run.schemaVersion ?? -1)")
        check("M10 v2 ran: the int8 KV pick no longer survives", cfg.run.kvFormat != "int8",
              cfg.run.kvFormat)
        check("M10 v3+v6 ran: KV resolved to a concrete pick, not auto",
              cfg.run.kvFormat != "auto", cfg.run.kvFormat)
        check("M10 v4 ran: the selected model got a seeded profile",
              cfg.modelProfiles["someone/Model:x"] != nil)
        check("M10 v5 ran: the SSD tier turned on", cfg.run.maxCacheDisk == "10G",
              cfg.run.maxCacheDisk)
        check("M10 v6 ran: typed serve values land Auto off", cfg.run.auto == false,
              "auto=\(cfg.run.auto)")
    } else {
        check("M10 keyless fixture decodes", false, "encode/decode threw")
    }
    // Key present at 5 → the same ladder tail (in-memory twin of the on-disk :622 fixture).
    if let d5 = try? JSONSerialization.data(withJSONObject: ["run": [
        "schemaVersion": 5,
        "maxContext": "auto", "maxMemory": "auto",
        "kvFormat": "auto", "maxCacheDisk": "auto",
    ]]),
       var cfg5 = try? JSONDecoder().decode(AppConfig.self, from: d5) {
        ConfigStore.migrate(&cfg5)
        check("M10 schema 5 migrates to Auto on and schema 15",
              cfg5.run.auto == true && cfg5.run.kvFormat == "auto"
                && cfg5.run.schemaVersion == 15,
              "auto=\(cfg5.run.auto) kv=\(cfg5.run.kvFormat) v=\(cfg5.run.schemaVersion ?? -1)")
    } else {
        check("M10 schema 5 fixture decodes", false, "encode/decode threw")
    }
    // Key present at 11 → migrates through 12 (taskbar), 13 (engine 1.8.0), 14 (engine 1.8.1)
    // and 15 (engine 1.9.1), values untouched.
    if let d11 = try? JSONSerialization.data(withJSONObject: ["run": [
        "schemaVersion": 11, "modelID": "someone/Model:x",
        "maxContext": "64K", "kvFormat": "bf16", "maxCacheDisk": "10G",
    ]]),
       var cfg11 = try? JSONDecoder().decode(AppConfig.self, from: d11) {
        ConfigStore.migrate(&cfg11)
        check("M10 schema 11 config migrates to 15 untouched",
              cfg11.run.schemaVersion == 15 && cfg11.run.kvFormat == "bf16"
                && cfg11.run.maxCacheDisk == "10G" && cfg11.run.auto == true
                && cfg11.modelProfiles.isEmpty,
              "v=\(cfg11.run.schemaVersion ?? -1) kv=\(cfg11.run.kvFormat)")
    } else {
        check("M10 schema 11 fixture decodes", false, "encode/decode threw")
    }
    // A freshly constructed config (nil) migrates 1→15, so the first save writes 15.
    var fresh = AppConfig()
    check("M10 a fresh config starts keyless", fresh.run.schemaVersion == nil)
    ConfigStore.migrate(&fresh)
    check("M10 a fresh config migrates 1→15", fresh.run.schemaVersion == 15,
          "\(fresh.run.schemaVersion ?? -1)")

    // L11: a save failure sets lastSaveError; a good save clears it.
    let tmpDir = URL(fileURLWithPath: "/tmp/splashgui-x1-\(UUID().uuidString)")
    let badDir = tmpDir.appendingPathComponent("nonexistent-dir")
    let store = ConfigStore(dir: badDir)
    store.save(AppConfig())
    check("L11 save to an unwritable path sets lastSaveError", store.lastSaveError != nil,
          store.lastSaveError ?? "nil")
    try? FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
    store.save(AppConfig())
    check("L11 a good save clears lastSaveError and writes the file",
          store.lastSaveError == nil
            && FileManager.default.fileExists(atPath: badDir.appendingPathComponent("config.json").path),
          store.lastSaveError ?? "ok")
    try? FileManager.default.removeItem(at: tmpDir)

    // L4: path-shaping characters in the override triple mean "no override".
    func pin(_ version: String, _ url: String) -> EnginePin? {
        var c = AppConfig()
        c.engineVersionOverride = version
        c.engineURLOverride = url
        c.engineSHA256Override = String(repeating: "a", count: 64)
        return c.enginePinOverride()
    }
    check("L4 a clean override still resolves",
          pin("1.6.1", "https://example.com/splash-1.6.1.tar.gz") != nil)
    check("L4 version with a slash is refused",
          pin("1/6.1", "https://example.com/splash-1.6.1.tar.gz") == nil)
    check("L4 version with .. is refused",
          pin("../evil", "https://example.com/splash-1.6.1.tar.gz") == nil)
    check("L4 version with a leading dot is refused",
          pin(".hidden", "https://example.com/splash-1.6.1.tar.gz") == nil)
    check("L4 url with a .. segment is refused",
          pin("1.6.1", "https://example.com/../splash-1.6.1.tar.gz") == nil)
    check("L4 url with a leading dot is refused",
          pin("1.6.1", "./splash-1.6.1.tar.gz") == nil)

    // Taskbar widget config: defaults, round-trip, tolerant decode, stat parsing.
    check("taskbar defaults: off, small bar set",
          AppConfig().taskbarEnabled == false
            && AppConfig().taskbarStats == Set(TaskbarStat.defaultBar.map { $0.rawValue }),
          "enabled=\(AppConfig().taskbarEnabled) stats=\(AppConfig().taskbarStats.count)")
    var tc = AppConfig()
    tc.taskbarEnabled = true
    tc.taskbarStats = ["power", "cpu", "nonsense"]
    let tcData = try? JSONEncoder().encode(tc)
    let tcRoundTrip = try? JSONDecoder().decode(AppConfig.self, from: tcData ?? Data())
    check("taskbar round-trips enabled + stats",
          tcRoundTrip?.taskbarEnabled == true
            && tcRoundTrip?.taskbarStats == ["power", "cpu", "nonsense"],
          "\(tcRoundTrip?.taskbarEnabled ?? false) \(tcRoundTrip?.taskbarStats ?? [])")
    if let noTaskbar = try? JSONSerialization.data(withJSONObject: ["run": ["schemaVersion": 11]]),
       let legacy = try? JSONDecoder().decode(AppConfig.self, from: noTaskbar) {
        check("taskbar tolerant decode: absent keys fall back to defaults",
              legacy.taskbarEnabled == false
                && legacy.taskbarStats == Set(TaskbarStat.defaultBar.map { $0.rawValue }),
              "enabled=\(legacy.taskbarEnabled)")
    } else {
        check("taskbar tolerant-decode fixture encodes", false, "encode/decode threw")
    }
    // A config written by the pre-group build still carries the dropped `taskbarStacked` key; the
    // decoder must ignore it, not throw and drop the whole config to factory defaults.
    if let oldStacked = try? JSONSerialization.data(withJSONObject: [
            "run": ["schemaVersion": 11], "taskbarEnabled": true,
            "taskbarStacked": true, "taskbarStats": ["power", "temp"]]),
       let migrated = try? JSONDecoder().decode(AppConfig.self, from: oldStacked) {
        check("taskbar ignores the removed taskbarStacked key without losing the config",
              migrated.taskbarEnabled == true && migrated.taskbarStats == ["power", "temp"],
              "enabled=\(migrated.taskbarEnabled) stats=\(migrated.taskbarStats)")
    } else {
        check("taskbar legacy-stacked fixture decodes", false, "encode/decode threw")
    }
    check("taskbar stat parsing drops unknown ids",
          TaskbarStat.parse(["power", "cpu", "nonsense"]) == [.power, .cpu],
          "\(TaskbarStat.parse(["power", "cpu", "nonsense"]))")
    check("taskbar default bar set is the power/temp pair",
          Set(TaskbarStat.defaultBar.map { $0.rawValue }) == ["power", "temp"])
    check("taskbar memory stat is hardware, bar prefix M (owner), opt-in (not in default bar)",
          TaskbarStat.memory.isHardware
            && TaskbarStat.memory.barLabel == "M"
            && TaskbarStat.parse(["memory"]) == [.memory]
            && !TaskbarStat.defaultBar.contains(.memory))
    check("taskbar fans hidden by default (owner)",
          !TaskbarStat.defaultBar.contains(.fans))
    // Groups are the menu's toggle units: every stat except the always-on serve light appears in
    // exactly one group. context/memory leads the bar (owner: the context counter is what people
    // keep up with), then P/D, then the hardware pairs.
    let groupStats = TaskbarStat.barGroups.flatMap { $0.stats }
    let toggledStats = Set(TaskbarStat.allCases).subtracting([.status])
    check("taskbar groups cover every toggleable stat exactly once, lights excluded",
          Set(groupStats) == toggledStats && groupStats.count == toggledStats.count,
          "groups=\(groupStats.count) toggleable=\(toggledStats.count)")
    check("taskbar groups: context/memory leads, then P/D, cpu/gpu, power/temp",
          TaskbarStat.barGroups.first == .pair(.context, .memory)
            && TaskbarStat.barGroups.contains(.pair(.prefill, .decode))
            && TaskbarStat.barGroups.contains(.pair(.cpu, .gpu))
            && TaskbarStat.barGroups.contains(.pair(.power, .temp)),
          "first=\(TaskbarStat.barGroups.first.map { $0.title } ?? "nil")")
    check("taskbar prefixes: temp is T, ttft is Q (owner)",
          TaskbarStat.temp.barLabel == "T" && TaskbarStat.ttft.barLabel == "Q")
    check("taskbar pd cells: no prefix letter, tk/s unit names them (owner)",
          TaskbarStat.prefill.barLabel == "" && TaskbarStat.decode.barLabel == ""
            && TaskbarStat.prefill.unit == "tk/s" && TaskbarStat.decode.unit == "tk/s")
    // The menu's toggle set (owner, 2026-12-08): the four settled pairs keep toggles; the
    // singles (Fans/Scheduler/TTFT/Cache hit) dropped theirs and are drop-down rows only --
    // a stale saved id for those never renders in the bar.
    check("taskbar menu: four pair toggles in bar order (context/memory leads); singles dropdown-only",
          TaskbarStat.menuGroups == [.pair(.context, .memory), .pair(.prefill, .decode),
                                     .pair(.cpu, .gpu), .pair(.power, .temp)],
          "menu=\(TaskbarStat.menuGroups.map { $0.title })")
    // Uniform title grid: every stat's cell (prefix + right-aligned numeric field + unit) must
    // fit inside cellWidth, and the one-letter prefixes must be unique -- a shared letter makes
    // two stats read alike in the bar. Prefill/decode carry no letter (their tk/s unit names
    // them). The controller pads each cell to its stat's barCellWidth (cellWidth, or +1 for the
    // prefill/decode pair) so all numeric columns land on the same character position within a
    // group whatever is enabled.
    check("taskbar grid: every stat's cell fits cellWidth, prefixes unique",
          TaskbarStat.allCases.filter { $0 != .status }.allSatisfy {
              $0.barLabel.count + $0.numericField + $0.unit.count <= TaskbarStat.cellWidth
          }
            && Set(TaskbarStat.allCases.filter { $0 != .status && !$0.barLabel.isEmpty }
                    .map { $0.barLabel }).count == 10,
          "cellWidth=\(TaskbarStat.cellWidth)")
    check("taskbar barCellWidth: P/D slots run one wider than the base grid",
          TaskbarStat.prefill.barCellWidth == 8 && TaskbarStat.decode.barCellWidth == 8
            && TaskbarStat.allCases.filter { $0 != .prefill && $0 != .decode }
                .allSatisfy { $0.barCellWidth == 7 })
    check("taskbar grid: numeric fields are 3 except power's 5 (prefix-marked, no suffix)",
          TaskbarStat.allCases.filter { $0 != .status && $0 != .power }
              .allSatisfy { $0.numericField == 3 }
            && TaskbarStat.power.numericField == 5
            && TaskbarStat.power.unit == ""
            && TaskbarStat.power.barLabel == "W")
    // Collapse rule: a stat with no data right now skips its bar cell (the dropdown keeps it).
    func has(_ s: TaskbarStat, serverReady: Bool = false, status: Bool = false,
             isPre: Bool = false, isDec: Bool = false,
             ttft: Double? = nil, hw: Bool = false) -> Bool {
        TaskbarStat.hasData(s, serverReady: serverReady, statusPresent: status,
                            prefillActive: isPre, decodeActive: isDec,
                            ttft: ttft, hardwareSampled: hw)
    }
    check("taskbar collapse: engine stats hidden until the server has data",
          !has(.prefill) && !has(.decode) && !has(.context) && !has(.cacheHit)
            && !has(.scheduler) && !has(.ttft))
    check("taskbar collapse: hardware stats ride the sample, not the server",
          !has(.power) && !has(.temp) && has(.power, hw: true) && has(.memory, hw: true)
            && !has(.fans, hw: false))
    check("taskbar collapse: per-stat data gates",
          has(.prefill, serverReady: true, isPre: true)
            && has(.decode, serverReady: true, isDec: true)
            && !has(.decode, serverReady: true)   // ready but not decoding -- the gauge reads 0
            && !has(.prefill, serverReady: true)  // ready but idle (the phase gate, not gauge nil)
            && has(.context, serverReady: true, status: true)
            && has(.ttft, ttft: 842)
            && !has(.status))
    // Continuous batching: a prefill batch and decode steps coexist, so BOTH cells must stay
    // (the single-stage flag collapsed the other phase's cell -- owner, session 13).
    check("taskbar collapse: prefill and decode cells coexist under continuous batching",
          has(.prefill, serverReady: true, isPre: true, isDec: true)
            && has(.decode, serverReady: true, isPre: true, isDec: true))
}
