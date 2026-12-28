import Foundation

// SplashGUI self-update: resolve the newest SplashGUI release from GitHub, download its DMG,
// verify the sha256 (GitHub ships one as the asset's `digest` field -- no sidecar file needed,
// unlike the engine releases), stage the .app out of the mounted volume, and swap the running
// bundle in place. The restart prompt lives in the UI: swapping the bundle under a live process
// is safe (the running image stays mapped) but only takes effect on relaunch.
struct AppUpdateInfo: Equatable {
    let version: String
    let sha256: String
    let dmgURL: String
}

final class AppUpdater: ObservableObject {
    enum Step: Equatable {
        case idle
        case checking
        case downloading
        case verifying
        case staging
        case installing
        case upToDate
        case updateAvailable(AppUpdateInfo)
        // Swap done; the running app is still the old one until the user restarts.
        case installedRestart
        case failed(String)
    }

    @Published var step: Step = .idle
    @Published var progress: Double = 0

    static let repo = "cjosie/SplashGUI"
    static let tagPrefix = "splashgui/v"
    static var latestAPI: String { "https://api.github.com/repos/\(repo)/releases/latest" }

    static var currentVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    // MARK: pure half (harness-driven)

    // The release tag as an app version: "splashgui/v1.7.0" → "1.7.0". Anything else is nil --
    // a tag outside our own naming scheme must never resolve to an update.
    static func version(tagName: String) -> String? {
        guard tagName.hasPrefix(tagPrefix) else { return nil }
        let v = tagName.dropFirst(tagPrefix.count)
        return v.isEmpty ? nil : String(v)
    }

    static func assetName(version: String) -> String { "SplashGUI-\(version).dmg" }

    // A release's tag + assets become an AppUpdateInfo -- or nil when the DMG or its digest is
    // missing/malformed. The digest comes from the API's per-asset `digest` field ("sha256:…").
    static func update(tagName: String, assets: [[String: Any]]) -> AppUpdateInfo? {
        guard let v = version(tagName: tagName) else { return nil }
        let file = assetName(version: v)
        guard let asset = assets.first(where: { $0["name"] as? String == file }),
              let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
        let sha = String(digest.dropFirst("sha256:".count)).lowercased()
        guard sha.count == 64, sha.allSatisfy(\.isHexDigit) else { return nil }
        return AppUpdateInfo(version: v, sha256: sha,
            dmgURL: "https://github.com/\(repo)/releases/download/\(tagName)/\(file)")
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        EngineInstaller.versionOrder(candidate, current) == .orderedDescending
    }

    // MARK: live half

    static func latest() async -> AppUpdateInfo? {
        guard let release = try? await GitHubAPI.fetchJSON(latestAPI),
              let tag = release["tag_name"] as? String,
              let assets = release["assets"] as? [[String: Any]] else { return nil }
        return update(tagName: tag, assets: assets)
    }

    // Resolve and publish. silent (the launch-time check) returns to .idle on failure instead
    // of surfacing .failed -- an unreachable GitHub at startup must not look like an error.
    func check(silent: Bool = false) async {
        await MainActor.run { self.step = .checking; self.progress = 0 }
        let info = await Self.latest()
        await MainActor.run {
            // Never clobber an install already in flight (a slow check must not reset the UI).
            guard self.step == .checking else { return }
            guard let info else {
                self.step = silent ? .idle : .failed("Could not reach the SplashGUI releases on GitHub.")
                return
            }
            guard let current = Self.currentVersion else {
                self.step = .failed("This bundle has no version number; cannot compare releases.")
                return
            }
            self.step = Self.isNewer(info.version, than: current)
                ? .updateAvailable(info) : .upToDate
        }
    }

    // Download → verify → stage → swap. Throws on any failure; the caller shows the message.
    // Ends in .installedRestart: the new bundle sits at the old location, unlaunched.
    func install(_ info: AppUpdateInfo) async throws {
        try Self.prepareStaging()
        let dmg = Self.stagingDir.appendingPathComponent("update.dmg")
        try? Self.fm.removeItem(at: dmg)

        await MainActor.run { self.step = .downloading; self.progress = 0 }
        try await Self.download(dmgURL: info.dmgURL, to: dmg) { [weak self] frac in
            Task { @MainActor in self?.progress = frac }
        }

        await MainActor.run { self.step = .verifying }
        let got = try EngineInstaller.sha256(of: dmg)
        guard got.caseInsensitiveCompare(info.sha256) == .orderedSame else {
            throw InstallError.preflight("Downloaded update failed checksum (expected \(info.sha256.prefix(12))…, got \(got.prefix(12))…).")
        }

        await MainActor.run { self.step = .staging }
        let mount = try Self.attachDMG(dmg)
        defer { try? Self.detach(mount) }
        let stagedApp = Self.stagingDir.appendingPathComponent("SplashGUI-new.app", isDirectory: true)
        try? Self.fm.removeItem(at: stagedApp)
        try Self.run("/usr/bin/ditto",
                     [mount.appendingPathComponent("SplashGUI.app").path, stagedApp.path],
                     timeout: 120)
        // Sanity before touching the live bundle: the staged copy must be a real app at the
        // version we just verified, or the swap would replace a good install with garbage.
        guard let stagedPlist = NSDictionary(contentsOf:
                stagedApp.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              (stagedPlist["CFBundleShortVersionString"] as? String) == info.version,
              Self.fm.isExecutableFile(atPath:
                  stagedApp.appendingPathComponent("Contents/MacOS/SplashGUI").path) else {
            throw InstallError.preflight("The update archive does not contain a matching SplashGUI.app.")
        }

        await MainActor.run { self.step = .installing }
        try Self.swapBundle(newApp: stagedApp)
        try? Self.fm.removeItem(at: dmg)
        await MainActor.run { self.step = .installedRestart }
    }

    // MARK: install mechanics

    static let fm = FileManager.default
    static var stagingDir: URL { AppPaths.dataDir.appendingPathComponent("update-staging", isDirectory: true) }

    static func prepareStaging() throws {
        try? fm.removeItem(at: stagingDir)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    }

    // Move the running bundle aside and put the new one in its place. The old copy lands in
    // staging (purged on next launch) rather than being deleted, so a bad update is recoverable
    // by hand for the session. A failed move-in restores the old bundle before throwing.
    static func swapBundle(newApp: URL) throws {
        let bundle = Bundle.main.bundleURL
        let parent = bundle.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path) else {
            throw InstallError.preflight("Cannot update: \(parent.path) is not writable by this user.")
        }
        let old = stagingDir.appendingPathComponent("SplashGUI-old.app", isDirectory: true)
        try? fm.removeItem(at: old)
        try fm.moveItem(at: bundle, to: old)
        do {
            try fm.moveItem(at: newApp, to: bundle)
        } catch {
            try? fm.moveItem(at: old, to: bundle)
            throw InstallError.preflight("Could not put the new app in place; the previous version was restored.")
        }
    }

    // Wipe leftovers from past updates at launch. Gated off under SPLASHGUI_TEST like every
    // other destructive-at-init path (the harness constructs AppModel against the live tree).
    static func purgeStaleStaging() {
        guard ProcessInfo.processInfo.environment["SPLASHGUI_TEST"] == nil else { return }
        try? fm.removeItem(at: stagingDir)
    }

    // hdiutil's -plist output is the stable surface; the human-readable table is not.
    static func attachDMG(_ dmg: URL) throws -> URL {
        let out = try Macmon.runCapturing("/usr/bin/hdiutil",
                                          ["attach", "-nobrowse", "-plist", dmg.path], timeout: 60)
        guard let data = out.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw InstallError.preflight("Could not mount the update disk image.")
        }
        for e in entities {
            if let mp = e["mount-point"] as? String { return URL(fileURLWithPath: mp, isDirectory: true) }
        }
        throw InstallError.preflight("The update disk image has no mounted volume.")
    }

    static func detach(_ mount: URL) throws {
        try Self.run("/usr/bin/hdiutil", ["detach", mount.path], timeout: 30)
    }

    private static func download(dmgURL: String, to dest: URL,
                                 onProgress: @escaping (Double) -> Void) async throws {
        guard let url = URL(string: dmgURL) else {
            throw InstallError.preflight("Update download URL is malformed.")
        }
        let delegate = UpdateDownloadDelegate { frac in onProgress(frac) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 300
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: url)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            delegate.onFinish = { result in
                switch result {
                case .success(let tmp):
                    do { try fm.moveItem(at: tmp, to: dest); cont.resume() }
                    catch { cont.resume(throwing: error) }
                case .failure(let e):
                    cont.resume(throwing: e)
                }
            }
            task.resume()
        }
    }

    // Same shape as EngineInstaller.run but returns stdout (attach needs the plist); the DMG
    // is ~1 MB, so the budgets here are small.
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval) throws {
        _ = try Macmon.runCapturing(exe, args, timeout: timeout)
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void
    var onFinish: ((Result<URL, Error>) -> Void)?
    init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard !finished else { return }
        // A failed request (rate-limit page, missing asset) still "finishes downloading" its
        // error body; without the status check that HTML lands as a DMG and only surfaces as
        // a confusing checksum failure (same lesson as the engine download).
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finished = true
            onFinish?(.failure(InstallError.preflight(
                "Update download failed: HTTP \(http.statusCode) from \(http.url?.host ?? "server").")))
            return
        }
        finished = true
        onFinish?(.success(location))
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, !finished {
            finished = true
            onFinish?(.failure(error))
        }
    }
    private var finished = false
}