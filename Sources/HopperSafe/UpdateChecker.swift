import Foundation

/// Latest published app release (GitHub Releases; drafts and pre-releases are skipped by the API).
struct ReleaseInfo {
    var tag: String
    var version: String
    var name: String
    var url: URL
    var publishedAt: Date?
}

enum AppUpdates {
    static let repo = "shanzi/HopperSafe"

    /// CFBundleShortVersionString of the running app ("dev" for `swift run`).
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    /// The latest release, or nil if the repo has none yet.
    static func latestRelease() async throws -> ReleaseInfo? {
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("HopperSafe", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw StoreError.http(code, url.absoluteString) }

        struct Payload: Decodable {
            var tag_name: String
            var name: String?
            var html_url: URL
            var published_at: Date?
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let p = try dec.decode(Payload.self, from: data)
        let version = p.tag_name.hasPrefix("v") ? String(p.tag_name.dropFirst()) : p.tag_name
        return ReleaseInfo(tag: p.tag_name, version: version, name: p.name ?? p.tag_name,
                           url: p.html_url, publishedAt: p.published_at)
    }

    /// Numeric dotted-version comparison ("0.10.0" > "0.9.2"); missing parts count as 0.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(whereSeparator: { $0 == "." || $0 == "-" }).map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

extension CheckStore {
    /// Version of the manifest at the update URL, without downloading any scripts.
    static func remoteVersion(from urlString: String) async throws -> Int {
        let raw = urlString.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: raw), url.scheme == "https" || url.isFileURL else { throw StoreError.badURL(raw) }
        let data: Data
        if url.isFileURL {
            data = try Data(contentsOf: url)
        } else {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("HopperSafe", forHTTPHeaderField: "User-Agent")
            let (d, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw StoreError.http(http.statusCode, url.absoluteString)
            }
            data = d
        }
        return try JSONDecoder().decode(CheckManifest.self, from: data).version
    }
}

/// Result of "Check for Updates": app release vs. running version, remote rules vs. active rules.
struct UpdateStatus {
    var lines: [String] = []
    var releaseURL: URL?
    var rulesNewer = false
    var hasUpdates: Bool { releaseURL != nil || rulesNewer }

    static func fetch(updateURL: String, localRules: Int) async -> UpdateStatus {
        let current = AppUpdates.currentVersion
        async let releaseResult = Result { try await AppUpdates.latestRelease() }
        async let rulesResult = Result { try await CheckStore.remoteVersion(from: updateURL) }
        var s = UpdateStatus()

        switch await releaseResult {
        case .success(let r?):
            if AppUpdates.isNewer(r.version, than: current) {
                s.releaseURL = r.url
                s.lines.append("HopperSafe \(r.version) is available. You have \(current).")
            } else {
                s.lines.append("HopperSafe \(current) is the latest version.")
            }
        case .success(nil):
            s.lines.append("HopperSafe \(current): no releases have been published yet.")
        case .failure(let e):
            s.lines.append("Couldn’t check the app version: \(e.localizedDescription)")
        }

        switch await rulesResult {
        case .success(let remote) where remote > localRules:
            s.rulesNewer = true
            s.lines.append("Detection rules version \(remote) is available. You have version \(localRules).")
        case .success:
            s.lines.append("Detection rules version \(localRules) are up to date.")
        case .failure(let e):
            s.lines.append("Couldn’t check the detection rules: \(e.localizedDescription)")
        }
        return s
    }
}
