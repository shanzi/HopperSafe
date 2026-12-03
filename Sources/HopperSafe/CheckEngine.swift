import Foundation

/// Loads the bundled rules, runs the enabled checks in parallel and scores them.
@MainActor
final class CheckEngine: ObservableObject {
    static let shared = CheckEngine()

    @Published private(set) var latest: Assessment?
    @Published private(set) var isRunning = false
    @Published private(set) var loaded: LoadedManifest?
    @Published private(set) var lastError: String?
    /// The rule being re-run on its own, if any.
    @Published private(set) var refreshing: String?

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

    @discardableResult
    func run(trigger: Trigger) async -> Assessment? {
        guard !isRunning else { return nil }
        isRunning = true
        defer { isRunning = false }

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

    /// Runs one rule again and re-scores with the latest results of the others (manual trigger).
    @discardableResult
    func refresh(checkID: String) async -> Assessment? {
        guard !isRunning else { return nil }
        reloadManifest()
        guard let loaded, let def = loaded.manifest.checks.first(where: { $0.id == checkID }),
              settings.isEnabled(def) else { return nil }
        isRunning = true
        refreshing = checkID
        defer { isRunning = false; refreshing = nil }

        let fresh = await ScriptRunner.run(def, in: loaded.directory)
        let previous = Dictionary((latest?.results ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let results = loaded.manifest.checks
            .filter { settings.isEnabled($0) }
            .compactMap { $0.id == checkID ? fresh : previous[$0.id] }
        let assessment = Scorer.assess(results, trigger: .manual,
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
