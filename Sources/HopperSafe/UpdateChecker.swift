import Foundation

/// Latest published app release (GitHub Releases; drafts and pre-releases are skipped by the API).
struct ReleaseInfo {
    var tag: String
    var version: String
    var name: String
    var url: URL
    var publishedAt: Date?
    /// `HopperSafe-<version>.zip` and its Ed25519 signature `HopperSafe-<version>.zip.sig`, if published.
    var zipURL: URL?
    var signatureURL: URL?

    /// Only signed releases can be installed from the app; others are opened in the browser.
    var isInstallable: Bool { zipURL != nil && signatureURL != nil }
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

        struct Asset: Decodable { var name: String; var browser_download_url: URL }
        struct Payload: Decodable {
            var tag_name: String
            var name: String?
            var html_url: URL
            var published_at: Date?
            var assets: [Asset]?
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let p = try dec.decode(Payload.self, from: data)
        let version = p.tag_name.hasPrefix("v") ? String(p.tag_name.dropFirst()) : p.tag_name
        let zipName = "HopperSafe-\(version).zip"
        let assets = p.assets ?? []
        return ReleaseInfo(tag: p.tag_name, version: version, name: p.name ?? p.tag_name,
                           url: p.html_url, publishedAt: p.published_at,
                           zipURL: assets.first { $0.name == zipName }?.browser_download_url,
                           signatureURL: assets.first { $0.name == zipName + ".sig" }?.browser_download_url)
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

/// Result of "Check for Updates": latest app release vs. the running version.
struct UpdateStatus {
    var message: String
    /// A newer release, if there is one.
    var release: ReleaseInfo?
    /// The lookup itself failed (offline, GitHub error); automatic lookups ignore it.
    var failed = false

    static func fetch() async -> UpdateStatus {
        let current = AppUpdates.currentVersion
        do {
            guard let r = try await AppUpdates.latestRelease() else {
                return UpdateStatus(message: "HopperSafe \(current): no releases have been published yet.")
            }
            guard AppUpdates.isNewer(r.version, than: current) else {
                return UpdateStatus(message: "HopperSafe \(current) is the latest version.")
            }
            return UpdateStatus(message: "HopperSafe \(r.version) is available. You have \(current).", release: r)
        } catch {
            return UpdateStatus(message: "Couldn’t check for updates: \(error.localizedDescription)", failed: true)
        }
    }
}
