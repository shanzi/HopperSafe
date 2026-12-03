import AppKit
import Foundation

/// One AI service that can be blocked: hostnames for /etc/hosts and, only where the service owns
/// them outright, IP ranges for pf. Shipped as `blocklist.json` next to the check manifest and
/// updated with the detection rules.
struct BlockService: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var description: String?
    /// Checked in the menu until the user changes it.
    var defaultSelected: Bool?
    var domains: [String]
    /// CIDR ranges owned exclusively by the service. Never shared CDN ranges (Cloudflare, Google).
    var ipRanges: [String]?
}

struct Blocklist: Codable {
    var version: Int?
    var updated: String?
    /// Points taken off the displayed risk score while services are blocked (default 30).
    var riskReduction: Int?
    var services: [BlockService]
}

enum BlockError: LocalizedError {
    case noBlocklist
    case nothingSelected
    case invalidEntry(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noBlocklist: "No blocklist found (blocklist.json)."
        case .nothingSelected: "No services are checked."
        case .invalidEntry(let e): "The blocklist has an invalid entry: \(e)"
        case .failed(let m): m
        }
    }
}

/// What HopperSafe last applied, kept so pf rules and the pf enable token can be released later.
private struct BlockState: Codable {
    var services: [String]
    var ipRanges: [String]
    var pfToken: String?
    /// pf rules are lost on restart; compare with the current boot time to know if they still apply.
    var bootTime: Int
    var appliedAt: Date
}

/// Blocks or unblocks AI services for the whole Mac:
/// - `/etc/hosts`: `0.0.0.0` and `::` entries between `# BEGIN HopperSafe` / `# END HopperSafe`.
///   Survives restarts. Readable without root, so it is the source of truth for what is blocked.
/// - pf: a table of owned IP ranges in the `com.apple/hoppersafe` anchor, which the stock
///   /etc/pf.conf already evaluates (`anchor "com.apple/*"`), so pf.conf itself is not edited.
///   Rules are cleared by a restart. Open connections to those ranges are killed.
/// Root changes go through one `do shell script … with administrator privileges` call (password
/// or Touch ID prompt). Only validated hostnames and CIDRs reach the shell.
@MainActor
final class Blocker: ObservableObject {
    static let shared = Blocker()

    static let hostsPath = "/etc/hosts"
    static let beginMarker = "# BEGIN HopperSafe"
    static let endMarker = "# END HopperSafe"
    static let anchor = "com.apple/hoppersafe"

    @Published private(set) var blocklist: Blocklist?
    /// Service ids blocked in /etc/hosts right now.
    @Published private(set) var blockedServices: Set<String> = []
    @Published private(set) var blockedDomainCount = 0
    /// IP ranges HopperSafe loaded into pf during this boot.
    @Published private(set) var activeIPRanges: [String] = []
    @Published private(set) var isWorking = false

    var isBlocking: Bool { simulateBlocking || !blockedServices.isEmpty || !activeIPRanges.isEmpty }
    /// Debug (`--simulate-warning --blocked`): pretend the blocker is on without touching the system.
    var simulateBlocking = false

    static let defaultRiskReduction = 30

    /// Points taken off the environment score right now (0 when nothing is blocked).
    var riskReduction: Int { isBlocking ? max(0, blocklist?.riskReduction ?? Self.defaultRiskReduction) : 0 }

    /// The risk shown to the user: the environment score minus `riskReduction` while the blocker is on.
    /// Decisions about whether the environment itself is still risky (the unblock offer) use the raw score.
    func effective(_ a: Assessment) -> (score: Int, level: RiskLevel, reduction: Int) {
        let r = min(riskReduction, a.score)
        let score = a.score - r
        return (score, RiskLevel(score: score), r)
    }
    var services: [BlockService] { blocklist?.services ?? [] }

    private static var stateURL: URL { CheckStore.appSupport.appendingPathComponent("block-state.json") }

    private init() {
        reload()
    }

    /// Loads blocklist.json from the active rules directory, falling back to the bundled one
    /// (a downloaded rule set from before blocklists existed has none).
    func reload(rulesDirectory: URL? = nil) {
        let dirs = [rulesDirectory ?? CheckEngine.shared.loaded?.directory, CheckStore.bundledDirectory].compactMap { $0 }
        blocklist = nil
        for dir in dirs {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("blocklist.json")),
               let list = try? JSONDecoder().decode(Blocklist.self, from: data) {
                blocklist = list
                break
            }
        }
        refreshState()
    }

    /// Re-reads /etc/hosts and the saved pf state.
    func refreshState() {
        let hosts = (try? String(contentsOfFile: Self.hostsPath, encoding: .utf8)) ?? ""
        let parsed = Self.parseHostsBlock(hosts)
        blockedServices = parsed.services
        blockedDomainCount = parsed.domains
        if let state = loadState(), state.bootTime == Self.bootTime() {
            activeIPRanges = state.ipRanges
        } else {
            activeIPRanges = []
        }
    }

    // MARK: - Block / unblock

    func block(_ selected: [BlockService]) throws {
        guard !selected.isEmpty else { throw BlockError.nothingSelected }
        try Self.validate(selected)
        let previous = loadState()
        let ranges = Array(Set(selected.flatMap { $0.ipRanges ?? [] })).sorted()
        let script = Self.blockScript(selected, ranges: ranges, oldToken: previous.flatMap { tokenIfCurrent($0) })

        isWorking = true
        defer { isWorking = false; refreshState() }
        let out = try Self.runAsAdmin(script, prompt: "HopperSafe wants to block \(Self.list(selected.map(\.name))) on this Mac.")
        let token = out.split(separator: "\n").first { $0.hasPrefix("TOKEN=") }.map { String($0.dropFirst(6)) }
        saveState(BlockState(services: selected.map(\.id), ipRanges: ranges,
                             pfToken: token?.isEmpty == false ? token : nil,
                             bootTime: Self.bootTime(), appliedAt: Date()))
    }

    func unblock() throws {
        let token = loadState().flatMap { tokenIfCurrent($0) }
        isWorking = true
        defer { isWorking = false; refreshState() }
        _ = try Self.runAsAdmin(Self.unblockScript(oldToken: token),
                                prompt: "HopperSafe wants to remove its AI service blocks.")
        try? FileManager.default.removeItem(at: Self.stateURL)
    }

    private func tokenIfCurrent(_ s: BlockState) -> String? {
        s.bootTime == Self.bootTime() ? s.pfToken : nil
    }

    private func loadState() -> BlockState? {
        guard let data = try? Data(contentsOf: Self.stateURL) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(BlockState.self, from: data)
    }

    private func saveState(_ s: BlockState) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? enc.encode(s).write(to: Self.stateURL, options: .atomic)
    }

    // MARK: - Pure helpers (also used by `--block-plan`)

    static func validate(_ services: [BlockService]) throws {
        let host = try! NSRegularExpression(pattern: "^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$")
        let cidr = try! NSRegularExpression(pattern: "^([0-9]{1,3}(\\.[0-9]{1,3}){3}|[0-9a-f:]{2,39})/[0-9]{1,3}$")
        func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
            re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
        for s in services {
            guard s.id.range(of: "^[a-z0-9_-]+$", options: .regularExpression) != nil else { throw BlockError.invalidEntry(s.id) }
            for d in s.domains where !matches(host, d) { throw BlockError.invalidEntry(d) }
            for r in s.ipRanges ?? [] where !matches(cidr, r) { throw BlockError.invalidEntry(r) }
        }
    }

    /// The lines HopperSafe puts in /etc/hosts.
    static func hostsBlock(_ services: [BlockService]) -> String {
        var lines = [beginMarker + " (added by HopperSafe.app; remove with Unblock All… or delete this block)"]
        for s in services {
            lines.append("# service: \(s.id)")
            for d in s.domains {
                lines.append("0.0.0.0 \(d)")
                lines.append(":: \(d)")
            }
        }
        lines.append(endMarker)
        return lines.joined(separator: "\n") + "\n"
    }

    /// Rules loaded into the pf anchor. `block return` fails connections at once instead of timing out.
    static func pfRules(_ ranges: [String]) -> String {
        guard !ranges.isEmpty else { return "" }
        return """
        table <hoppersafe> persist { \(ranges.joined(separator: ", ")) }
        block return out quick to <hoppersafe>

        """
    }

    static func parseHostsBlock(_ hosts: String) -> (services: Set<String>, domains: Int) {
        var inside = false, services = Set<String>(), domains = Set<String>()
        for line in hosts.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(beginMarker) { inside = true; continue }
            if line.hasPrefix(endMarker) { inside = false; continue }
            guard inside else { continue }
            if line.hasPrefix("# service: ") {
                services.insert(String(line.dropFirst("# service: ".count)))
            } else if !line.hasPrefix("#"), let name = line.split(separator: " ").last {
                domains.insert(String(name))
            }
        }
        return (services, domains.count)
    }

    /// Removes HopperSafe's hosts block only when both markers are present (never deletes to EOF).
    private static let removeHostsBlock = """
    if grep -q '^\(beginMarker)' /etc/hosts && grep -q '^\(endMarker)' /etc/hosts; then
      sed -i '' '/^\(beginMarker)/,/^\(endMarker)/d' /etc/hosts
    fi
    """

    private static let flushDNS = "dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null || true"

    static func blockScript(_ services: [BlockService], ranges: [String], oldToken: String?) -> String {
        var s = """
        set -e
        [ -f /etc/hosts.hoppersafe-backup ] || cp -p /etc/hosts /etc/hosts.hoppersafe-backup
        \(removeHostsBlock)
        [ -z "$(tail -c1 /etc/hosts)" ] || echo >> /etc/hosts
        cat >> /etc/hosts <<'HOPPERSAFE_EOF'
        \(hostsBlock(services))HOPPERSAFE_EOF
        chown root:wheel /etc/hosts; chmod 644 /etc/hosts
        pfctl -a '\(anchor)' -F all 2>/dev/null || true

        """
        if let oldToken { s += "pfctl -X '\(oldToken)' >/dev/null 2>&1 || true\n" }
        if !ranges.isEmpty {
            s += """
            printf '%s' '\(pfRules(ranges))' | pfctl -a '\(anchor)' -f -
            echo "TOKEN=$(pfctl -E 2>&1 | awk '/Token/ {print $NF}')"
            \(ranges.map { "pfctl -k \($0.contains(":") ? "::/0" : "0.0.0.0/0") -k \($0) >/dev/null 2>&1 || true" }.joined(separator: "\n"))

            """
        }
        s += flushDNS + "\n"
        return s
    }

    static func unblockScript(oldToken: String?) -> String {
        var s = """
        \(removeHostsBlock)
        chown root:wheel /etc/hosts; chmod 644 /etc/hosts
        pfctl -a '\(anchor)' -F all 2>/dev/null || true

        """
        if let oldToken { s += "pfctl -X '\(oldToken)' >/dev/null 2>&1 || true\n" }
        s += flushDNS + "\n"
        return s
    }

    /// Runs a shell script as root after the system's administrator prompt.
    private static func runAsAdmin(_ script: String, prompt: String) throws -> String {
        func quoted(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        let source = "do shell script \(quoted(script)) with prompt \(quoted(prompt)) with administrator privileges"
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error) else {
            let code = error?[NSAppleScript.errorNumber] as? Int
            if code == -128 { throw CancellationError() }      // user cancelled the password prompt
            throw BlockError.failed(error?[NSAppleScript.errorMessage] as? String ?? "The command failed.")
        }
        return result.stringValue ?? ""
    }

    static func bootTime() -> Int {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
        return tv.tv_sec
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: names.dropLast().joined(separator: ", ") + ", and " + names.last!
        }
    }
}
