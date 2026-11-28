import Foundation

enum ScriptSource: String, CaseIterable, Codable {
    case builtin, remote
    var label: String { self == .builtin ? "Built-in" : "Remote manifest" }
}

struct LoadedManifest {
    var manifest: CheckManifest
    var directory: URL
    var source: ScriptSource
}

enum StoreError: LocalizedError {
    case badURL(String)
    case http(Int, String)
    case missingHash(String)
    case hashMismatch(String)
    case badID(String)
    case notDownloaded

    var errorDescription: String? {
        switch self {
        case .badURL(let u): "Only https:// (or file://) URLs are allowed: \(u)"
        case .http(let code, let u): "HTTP \(code) for \(u)"
        case .missingHash(let id): "Check \"\(id)\" has no sha256 in the remote manifest"
        case .hashMismatch(let id): "Downloaded script for \"\(id)\" does not match its sha256"
        case .badID(let id): "Invalid check id \"\(id)\" (use letters, digits, - and _)"
        case .notDownloaded: "Remote checks have not been downloaded yet"
        }
    }
}

/// Locates built-in checks and downloads/verifies remote ones.
struct CheckStore {
    static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("HopperSafe", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var remoteDirectory: URL { appSupport.appendingPathComponent("remote-checks", isDirectory: true) }

    /// `Contents/Resources/checks` in the app bundle; `./checks` (or $HOPPERSAFE_CHECKS) for `swift run`.
    static var builtinDirectory: URL {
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

    static func directory(for source: ScriptSource) -> URL {
        source == .builtin ? builtinDirectory : remoteDirectory
    }

    static func load(_ source: ScriptSource) throws -> LoadedManifest {
        let dir = directory(for: source)
        let file = dir.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: file.path) else {
            if source == .remote { throw StoreError.notDownloaded }
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: file.path])
        }
        let manifest = try JSONDecoder().decode(CheckManifest.self, from: Data(contentsOf: file))
        return LoadedManifest(manifest: manifest, directory: dir, source: source)
    }

    /// Downloads a remote manifest and every script it lists. Each script must carry a sha256,
    /// which is verified now and again before every run. The current set is replaced atomically.
    @discardableResult
    static func updateRemote(from urlString: String) async throws -> CheckManifest {
        let manifestURL = try validated(URL(string: urlString.trimmingCharacters(in: .whitespaces)), urlString)
        var manifest = try JSONDecoder().decode(CheckManifest.self, from: try await fetch(manifestURL))

        let fm = FileManager.default
        let staging = appSupport.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for i in manifest.checks.indices {
            let check = manifest.checks[i]
            guard check.id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                throw StoreError.badID(check.id)
            }
            guard let sha = check.sha256?.lowercased(), sha.count == 64 else { throw StoreError.missingHash(check.id) }
            let scriptURL = try validated(URL(string: check.script, relativeTo: manifestURL)?.absoluteURL, check.script)
            let data = try await fetch(scriptURL)
            guard sha256Hex(data) == sha else { throw StoreError.hashMismatch(check.id) }
            let name = "\(check.id).sh"
            try data.write(to: staging.appendingPathComponent(name))
            manifest.checks[i].script = name
            manifest.checks[i].sha256 = sha
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(manifest).write(to: staging.appendingPathComponent("manifest.json"))

        if fm.fileExists(atPath: remoteDirectory.path) { try fm.removeItem(at: remoteDirectory) }
        try fm.moveItem(at: staging, to: remoteDirectory)
        UserDefaults.standard.set(Date(), forKey: "remoteUpdatedAt")
        return manifest
    }

    static var remoteUpdatedAt: Date? { UserDefaults.standard.object(forKey: "remoteUpdatedAt") as? Date }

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
