import Foundation

// The engine's arch-derived truth about which serve memory knobs a model has. The engine reads a
// model's layout from its own bytes (familyFacts: experts = a SparseMoe layout, from the GGUF
// header's routed-expert count), so a re-quant named anything is classified by what it is, not what
// it is called. We resolve a model to its engine family -- the installed assembly's recorded family,
// else the catalog row's curated family -- and map that family through `splash families`.
//
// Callers are the main actor (the Model tab, the launch path in AppModel) plus one detached
// warm-up at launch (AppModel init), so the families map -- cached per engine version because
// shelling the engine on every view render would be wasteful -- is lock-guarded: a plain
// static var written from two threads at once can crash the app.
enum EngineFacts {
    // `state` = recurrent_state: the model has GDN state, which --state-format and
    // --cached-states act on (serve_options.py needs=). `nvfp4` = the family takes
    // --kv-format nvfp4 (the 4-bit KV it was trained with), reported as the family's
    // kv_formats list since engine 1.8.0 -- an older engine's report lacks the key and
    // reads false, which is right: that engine refuses the value. `q4` = the same for
    // q4_gs32_zpf16, Muse Glimmer's trained 4-bit KV, a choice since engine 1.9.1.
    // Engine 1.9.3 renamed ple_table to streamed_table; both names are read so older
    // engine overrides keep their PLE controls.
    typealias Knobs = (ple: Bool, expert: Bool, sparseKv: Bool, state: Bool, nvfp4: Bool, q4: Bool)

    static func knobs(from f: [String: Any]) -> Knobs {
        let kvFormats = f["kv_formats"] as? [String] ?? []
        let streamedTable = f["streamed_table"] as? Bool ?? f["ple_table"] as? Bool ?? false
        return (ple: streamedTable,
                expert: f["experts"] as? Bool ?? false,
                sparseKv: f["sparse_kv"] as? Bool ?? false,
                state: f["recurrent_state"] as? Bool ?? false,
                nvfp4: kvFormats.contains("nvfp4"),
                q4: kvFormats.contains("q4_gs32_zpf16"))
    }

    private static let fm = FileManager.default

    // ~/Library/Application Support/Splash/models -- the engine's model assemblies, shared with the
    // installed app (the PACKAGED MODELS root in the engine's install/paths.py). Each model is a
    // symlink <owner>/<repo>[:variant] to an assembly holding a model.json that records its family.
    private static var modelsDir: URL {
        (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser)
            .appendingPathComponent("Splash/models", isDirectory: true)
    }

    private static let familiesLock = NSLock()
    private static var familiesCache: (key: String, facts: [String: Knobs])?

    // family -> knobs, from `splash families` on the resolved engine. Cached per engine version;
    // empty when no engine is installed to shell, in which case callers fall back to the catalog.
    // The shell-out (up to 10 s) runs outside the lock: two threads may compute at once, which
    // is harmless -- same engine version, same facts, last write wins.
    static func families() -> [String: Knobs] {
        let key = EngineInstaller.currentReleaseVersion() ?? "?"
        familiesLock.lock()
        let cached = familiesCache
        familiesLock.unlock()
        if let cached, cached.key == key { return cached.facts }
        let facts = loadFamilies()
        familiesLock.lock()
        if familiesCache?.key != key { familiesCache = (key, facts) }
        familiesLock.unlock()
        return facts
    }

    private static func loadFamilies() -> [String: Knobs] {
        let bin = EngineInstaller.currentLink.appendingPathComponent("engine/splash").path
        guard let out = try? Macmon.runCapturing(bin, ["families"], timeout: 10),
              let data = out.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
        else { return [:] }
        var result: [String: Knobs] = [:]
        for (family, f) in obj {
            result[family] = knobs(from: f)
        }
        return result
    }

    // The family an installed model's assembly recorded in its model.json, or nil when the model is
    // not on disk (a typed ID entered but not yet downloaded) or the record cannot be read.
    static func installedFamily(forModelID id: String) -> String? {
        guard !id.isEmpty else { return nil }
        let record = URL(fileURLWithPath: id, relativeTo: modelsDir).appendingPathComponent("model.json")
        guard let data = try? Data(contentsOf: record),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj["family"] as? String
    }
}
