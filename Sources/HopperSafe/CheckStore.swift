import Foundation

/// Where the active check set came from.
enum ChecksOrigin: String {
    case bundled, downloaded
    var label: String { self == .bundled ? "bundled with the app" : "downloaded update" }
}

struct LoadedManifest {
    var manifest: CheckManifest
    var directory: URL
    var origin: ChecksOrigin
}

enum UpdateResult {
    case upToDate(version: Int)
    case updated(from: Int, to: Int, changed: [String])
}

enum StoreError: LocalizedError {
    case badURL(String)
    case http(Int, String)
    case missingHash(String)
    case hashMismatch(String)
    case badID(String)
    case noChecks

    var errorDescription: String? {
        switch self {
        case .badURL(let u): "Only https:// (or file://) URLs are allowed: \(u)"
        case .http(let code, let u): "HTTP \(code) for \(u)"
        case .missingHash(let id): "Check \"\(id)\" has no sha256 in the manifest"
        case .hashMismatch(let id): "Downloaded script for \"\(id)\" does not match its sha256"
        case .badID(let id): "Invalid check id \"\(id)\" (use letters, digits, - and _)"
        case .noChecks: "No check manifest found"
        }
    }
}

/// The app ships a check set in its bundle and can replace it with a newer one fetched from the
/// update URL (by default the GitHub repo). The set with the higher manifest `version` is used.
struct CheckStore {
    static let defaultUpdateURL = "https://raw.githubusercontent.com/shanzi/HopperSafe/main/checks/manifest.json"

    static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("HopperSafe", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var downloadedDirectory: URL { appSupport.appendingPathComponent("checks", isDirectory: true) }

    /// `Contents/Resources/checks` in the app bundle; `./checks` (or $HOPPERSAFE_CHECKS) for `swift run`.
    static var bundledDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["HOPPERSAFE_CHECKS"] {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        if let res = Bundle.main.resourceURL?.appendingPathComponent("checks", isDirectory: true),
           FileManager.default.fileExists(atPath: res.appendingPathComponent("manifest.json").path) {
            return res
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("checks", isDirectory: true)
    }

    static var lastUpdateCheck: Date? {
        get { UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastUpdateCheck") }
    }

    private static func read(_ dir: URL, _ origin: ChecksOrigin) -> LoadedManifest? {
        let file = dir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: file),
              let m = try? JSONDecoder().decode(CheckManifest.self, from: data) else { return nil }
        return LoadedManifest(manifest: m, directory: dir, origin: origin)
    }

    /// The newer of the bundled and downloaded sets (bundled wins a tie, e.g. after an app update).
    static func loadActive() throws -> LoadedManifest {
        let bundled = read(bundledDirectory, .bundled)
        let downloaded = read(downloadedDirectory, .downloaded)
        switch (bundled, downloaded) {
        case let (b?, d?): return d.manifest.version > b.manifest.version ? d : b
        case let (b?, nil): return b
        case let (nil, d?): return d
        default: throw StoreError.noChecks
        }
    }

    /// Fetches the manifest at `urlString`. If its version is newer than the active set, downloads
    /// the scripts (reusing local files whose sha256 already matches), verifies every hash and
    /// swaps the downloaded set in atomically.
    static func update(from urlString: String) async throws -> UpdateResult {
        let raw = urlString.trimmingCharacters(in: .whitespaces)
        let manifestURL = try validated(URL(string: raw), raw)
        var remote = try JSONDecoder().decode(CheckManifest.self, from: try await fetch(manifestURL))
        let active = try? loadActive()
        lastUpdateCheck = Date()

        let current = active?.manifest.version ?? 0
        guard remote.version > current else { return .upToDate(version: current) }

        let fm = FileManager.default
        let staging = appSupport.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var changed: [String] = []
        for i in remote.checks.indices {
            let check = remote.checks[i]
            guard check.id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                throw StoreError.badID(check.id)
            }
            guard let sha = check.sha256?.lowercased(), sha.count == 64 else { throw StoreError.missingHash(check.id) }

            var data: Data?
            if let old = active?.manifest.checks.first(where: { $0.id == check.id }),
               let local = try? Data(contentsOf: active!.directory.appendingPathComponent(old.script)),
               sha256Hex(local) == sha {
                data = local                                   // unchanged, no download
            } else {
                let scriptURL = try validated(URL(string: check.script, relativeTo: manifestURL)?.absoluteURL, check.script)
                let fetched = try await fetch(scriptURL)
                guard sha256Hex(fetched) == sha else { throw StoreError.hashMismatch(check.id) }
                data = fetched
                changed.append(check.id)
            }
            let name = "\(check.id).sh"
            try data!.write(to: staging.appendingPathComponent(name))
            remote.checks[i].script = name
            remote.checks[i].sha256 = sha
        }
        if let ref = remote.blocklist {
            let sha = ref.sha256.lowercased()
            var data: Data
            if let old = active?.manifest.blocklist,
               let local = try? Data(contentsOf: active!.directory.appendingPathComponent(old.file)),
               sha256Hex(local) == sha {
                data = local
            } else {
                let fileURL = try validated(URL(string: ref.file, relativeTo: manifestURL)?.absoluteURL, ref.file)
                data = try await fetch(fileURL)
                guard sha256Hex(data) == sha else { throw StoreError.hashMismatch("blocklist") }
                changed.append("blocklist")
            }
            try data.write(to: staging.appendingPathComponent("blocklist.json"))
            remote.blocklist = ManifestFile(file: "blocklist.json", sha256: sha)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(remote).write(to: staging.appendingPathComponent("manifest.json"))

        if fm.fileExists(atPath: downloadedDirectory.path) { try fm.removeItem(at: downloadedDirectory) }
        try fm.moveItem(at: staging, to: downloadedDirectory)
        return .updated(from: current, to: remote.version, changed: changed)
    }

    private static func validated(_ url: URL?, _ raw: String) throws -> URL {
        guard let url, url.scheme == "https" || url.isFileURL else { throw StoreError.badURL(raw) }
        return url
    }

    private static func fetch(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("HopperSafe", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw StoreError.http(http.statusCode, url.absoluteString)
        }
        return data
    }
}
