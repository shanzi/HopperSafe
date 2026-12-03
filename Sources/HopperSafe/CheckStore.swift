import Foundation

struct LoadedManifest {
    var manifest: CheckManifest
    var directory: URL
}

enum StoreError: LocalizedError {
    case http(Int, String)
    case noChecks

    var errorDescription: String? {
        switch self {
        case .http(let code, let u): "HTTP \(code) for \(u)"
        case .noChecks: "No detection rules found in the app bundle"
        }
    }
}

/// Detection rules (check scripts, manifest, blocklist) ship only inside the app bundle and change
/// only with an app update, so no script is ever loaded from the network. Each script's sha256 from
/// the bundled manifest is still verified before it runs.
struct CheckStore {
    static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("HopperSafe", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// `Contents/Resources/rules` in the app bundle; `./rules` (or $HOPPERSAFE_RULES) for `swift run`.
    static var bundledDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["HOPPERSAFE_RULES"] {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        if let res = Bundle.main.resourceURL?.appendingPathComponent("rules", isDirectory: true),
           FileManager.default.fileExists(atPath: res.appendingPathComponent("manifest.json").path) {
            return res
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("rules", isDirectory: true)
    }

    static func loadActive() throws -> LoadedManifest {
        let dir = bundledDirectory
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let m = try? JSONDecoder().decode(CheckManifest.self, from: data) else { throw StoreError.noChecks }
        return LoadedManifest(manifest: m, directory: dir)
    }

    /// Removes what older versions downloaded (rule scripts in Application Support and their settings),
    /// so nothing from the network lingers on disk.
    static func removeLegacyDownloads() {
        let fm = FileManager.default
        for name in ["checks", "Previous"] {      // downloaded rules; app backups from 0.3.0 (revert removed)
            let url = appSupport.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
        }
        for key in ["updateURL", "updatePolicy", "lastUpdateCheck", "lastOfferedUpdate", "lastOfferedUpdateAt"] { UserDefaults.standard.removeObject(forKey: key) }
    }
}
