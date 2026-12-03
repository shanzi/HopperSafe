import Foundation

/// A set of check scripts plus their weights. Shipped in the app bundle or downloaded.
struct CheckManifest: Codable {
    var version: Int
    var name: String?
    var checks: [CheckDefinition]
    /// Optional AI-service blocklist shipped with the rules (see Blocker).
    var blocklist: ManifestFile?
}

/// A data file referenced by the manifest, verified like the scripts.
struct ManifestFile: Codable, Hashable {
    var file: String
    var sha256: String
}

struct CheckDefinition: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// Relative importance. Scores are normalised over the weights of checks that ran.
    var weight: Double
    /// Script path relative to the manifest (or an absolute https URL).
    var script: String
    /// Required for updates; verified on download and again before every run.
    var sha256: String?
    var description: String?
    /// What to change to lower this signal (shown in the report window).
    var advice: String?
    var enabledByDefault: Bool?
    /// True when the script makes network requests (shown in Settings).
    var network: Bool?
    var timeout: Double?
}

struct CheckResult: Identifiable, Codable {
    var id: String
    var name: String
    var weight: Double
    /// 0...1 as reported by the script.
    var score: Double
    var detail: String
    var error: String?
    var duration: TimeInterval

    /// A signal counts as a "hit" at 0.25 or more (same rule as claudeflag.com).
    var isHit: Bool { error == nil && score >= 0.25 }
    var contribution: Double { error == nil ? weight * score : 0 }
}

enum RiskLevel: Int, Codable, Comparable, CaseIterable, Hashable {
    case low, medium, high

    init(score: Int) {
        switch score {
        case 61...: self = .high
        case 31...: self = .medium
        default: self = .low
        }
    }

    static func < (a: RiskLevel, b: RiskLevel) -> Bool { a.rawValue < b.rawValue }

    /// "Low" / "Medium" / "High", for "Risk: Low (21/100)".
    var name: String { ["Low", "Medium", "High"][rawValue] }

    var label: String {
        switch self {
        case .low: "Low risk"
        case .medium: "Medium risk"
        case .high: "High risk"
        }
    }
}

enum Trigger: String, Codable {
    case manual, launch, network, wake, unlock, timer

    var label: String {
        switch self {
        case .manual: "manual"
        case .launch: "launch / login"
        case .network: "network change"
        case .wake: "wake from sleep"
        case .unlock: "screen unlock"
        case .timer: "scheduled"
        }
    }

    /// Title Case form for menu items.
    var title: String {
        switch self {
        case .manual: "Manual"
        case .launch: "At Launch"
        case .network: "Network Change"
        case .wake: "Wake from Sleep"
        case .unlock: "Screen Unlock"
        case .timer: "Scheduled"
        }
    }
}

struct Assessment: Codable {
    var date: Date
    var trigger: Trigger
    var source: String
    var score: Int
    var level: RiskLevel
    var results: [CheckResult]

    var hits: [CheckResult] {
        results.filter(\.isHit).sorted { $0.contribution > $1.contribution }
    }
}

enum Scorer {
    /// Weighted average of check scores, 0...100. Failed checks are left out of the denominator.
    static func assess(_ results: [CheckResult], trigger: Trigger, source: String) -> Assessment {
        let ok = results.filter { $0.error == nil }
        let total = ok.reduce(0) { $0 + $1.weight }
        let sum = ok.reduce(0) { $0 + $1.contribution }
        let score = total > 0 ? Int((sum / total * 100).rounded()) : 0
        return Assessment(date: Date(), trigger: trigger, source: source,
                          score: score, level: RiskLevel(score: score), results: results)
    }
}
