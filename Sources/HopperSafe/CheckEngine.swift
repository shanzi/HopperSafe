import Foundation

/// Loads the active manifest, runs the enabled checks in parallel and scores them.
@MainActor
final class CheckEngine: ObservableObject {
    static let shared = CheckEngine()

    @Published private(set) var latest: Assessment?
    @Published private(set) var isRunning = false
    @Published private(set) var loaded: LoadedManifest?
    @Published private(set) var lastError: String?

    var onAssessment: ((Assessment) -> Void)?
    /// Used by the CLI to pick a source without changing the saved preference.
    var sourceOverride: ScriptSource?
    private var source: ScriptSource { sourceOverride ?? settings.source }

    private let settings = AppSettings.shared
    private static let lastFile = CheckStore.appSupport.appendingPathComponent("last-assessment.json")

    private init() {
        if let data = try? Data(contentsOf: Self.lastFile) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            latest = try? dec.decode(Assessment.self, from: data)
        }
        reloadManifest()
    }

    func reloadManifest() {
        do {
            loaded = try CheckStore.load(source)
            lastError = nil
        } catch {
            lastError = "\(source.label): \(error.localizedDescription)"
            loaded = try? CheckStore.load(.builtin)   // fall back so checks still run
        }
    }

    func updateRemote() async throws {
        try await CheckStore.updateRemote(from: settings.remoteManifestURL)
        reloadManifest()
    }

    @discardableResult
    func run(trigger: Trigger) async -> Assessment? {
        guard !isRunning else { return nil }
        isRunning = true
        defer { isRunning = false }

        if sourceOverride == nil, settings.source == .remote, settings.autoUpdateRemote, !settings.remoteManifestURL.isEmpty,
           Date().timeIntervalSince(CheckStore.remoteUpdatedAt ?? .distantPast) > 24 * 3600 {
            do { try await CheckStore.updateRemote(from: settings.remoteManifestURL) } catch {
                NSLog("HopperSafe: remote update failed: \(error.localizedDescription)")
            }
        }
        reloadManifest()
        guard let loaded else { return nil }

        let defs = loaded.manifest.checks.filter { settings.isEnabled($0) }
        let dir = loaded.directory
        var byID: [String: CheckResult] = [:]
        await withTaskGroup(of: CheckResult.self) { group in
            for def in defs { group.addTask { await ScriptRunner.run(def, in: dir) } }
            for await r in group { byID[r.id] = r }
        }
        let results = defs.compactMap { byID[$0.id] }
        let assessment = Scorer.assess(results, trigger: trigger,
                                       source: loaded.manifest.name ?? loaded.source.label)
        latest = assessment
        persist(assessment)
        onAssessment?(assessment)
        return assessment
    }

    private func persist(_ a: Assessment) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        try? enc.encode(a).write(to: Self.lastFile)
    }
}

extension Assessment {
    /// Plain-text report used by the popup and the CLI.
    func report(includeAll: Bool) -> String {
        let shown = includeAll ? results.sorted { $0.contribution > $1.contribution } : hits
        var lines = shown.map { r -> String in
            if let e = r.error { return "?  \(r.name): \(e)" }
            let pts = Int(r.contribution.rounded())
            return "\(r.isHit ? "⚠︎" : "✓")  \(r.name) (+\(pts)): \(r.detail)"
        }
        if lines.isEmpty { lines = ["No risk signals found."] }
        return lines.joined(separator: "\n")
    }
}
