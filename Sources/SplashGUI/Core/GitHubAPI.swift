import Foundation

// The anonymous GitHub REST helpers shared by the two release resolvers (EngineResolver for
// the engine, AppUpdater for SplashGUI itself). Anonymous API is capped at 60 requests/
// hour/IP; both callers hit it once per start at most.
enum GitHubAPI {
    static func request(_ url: String) -> URLRequest? {
        guard let u = URL(string: url) else { return nil }
        var r = URLRequest(url: u, timeoutInterval: 15)
        // The API serves versioned JSON only by default; pin the media type so a change cannot rename tag_name/assets.
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return r
    }

    static func fetchJSON(_ url: String) async throws -> [String: Any] {
        guard let r = request(url) else { throw URLError(.badURL) }
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        return obj
    }
}