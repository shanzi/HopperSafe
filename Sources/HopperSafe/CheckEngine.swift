import Foundation

/// Loads the active manifest, runs the enabled checks in parallel and scores them.
@MainActor
final class CheckEngine: ObservableObject {
    static let shared = CheckEngine()

    @Published private(set) var latest: Assessment?
    @Published private(set) var isRunning = false
    @Published private(set) var loaded: LoadedManifest?
    @Published private(set) var lastError: String?
    @Published private(set) var isUpdating = false
    /// Outcome of the last update check, for Settings and the report.
    @Published private(set) var updateStatus: String?

    var onAssessment: ((Assessment) -> Void)?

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
            loaded = try CheckStore.loadActive()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Fetches the latest check set from the update URL. Errors are reported in `updateStatus`
    /// and also thrown for callers that want to show them.
    @discardableResult
    /// `url` overrides the saved update URL for this one fetch (it is not saved).
    func updateChecks(from url: String? = nil) async throws -> UpdateResult {
        isUpdating = true
        defer { isUpdating = false }
        do {
            let result = try await CheckStore.update(from: url ?? settings.updateURL)
            switch result {
            case .upToDate(let v):
                updateStatus = "Up to date (version \(v))"
            case .updated(let from, let to, let changed):
                updateStatus = "Updated from version \(from) to \(to)"
                    + (changed.isEmpty ? "" : " · changed: \(changed.joined(separator: ", "))")
            }
            reloadManifest()
            return result
        } catch {
            updateStatus = "Update failed: \(error.localizedDescription)"
            throw error
        }
    }

    @discardableResult
    func run(trigger: Trigger) async -> Assessment? {
        guard !isRunning else { return nil }
        isRunning = true
        defer { isRunning = false }

        if settings.updateIsDue {
            do { try await updateChecks() } catch {
                NSLog("HopperSafe: check update failed: \(error.localizedDescription)")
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
                                       source: "\(loaded.manifest.name ?? "Checks") v\(loaded.manifest.version)")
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
