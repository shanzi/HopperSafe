import Foundation
import ServiceManagement

enum AlertPolicy: String, CaseIterable {
    case onWorsen, everyRun
    var label: String { self == .onWorsen ? "When risk appears or gets worse" : "After every automatic check" }
}

/// UserDefaults-backed preferences. Changes publish through `objectWillChange`.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var onNetworkChange: Bool { didSet { d.set(onNetworkChange, forKey: "onNetworkChange") } }
    @Published var onWake: Bool { didSet { d.set(onWake, forKey: "onWake") } }
    @Published var onUnlock: Bool { didSet { d.set(onUnlock, forKey: "onUnlock") } }
    @Published var onLaunch: Bool { didSet { d.set(onLaunch, forKey: "onLaunch") } }
    @Published var periodic: Bool { didSet { d.set(periodic, forKey: "periodic") } }
    @Published var intervalMinutes: Int { didSet { d.set(intervalMinutes, forKey: "intervalMinutes") } }

    @Published var alertThreshold: RiskLevel { didSet { d.set(alertThreshold.rawValue, forKey: "alertThreshold") } }
    @Published var alertPolicy: AlertPolicy { didSet { d.set(alertPolicy.rawValue, forKey: "alertPolicy") } }
    @Published var showScoreInMenuBar: Bool { didSet { d.set(showScoreInMenuBar, forKey: "showScoreInMenuBar") } }


    /// Per-check enable overrides, keyed by check id.
    @Published private var checkOverrides: [String: Bool] { didSet { d.set(checkOverrides, forKey: "checkOverrides") } }

    /// Per-service blocking selection overrides, keyed by blocklist service id.
    @Published private var blockSelection: [String: Bool] { didSet { d.set(blockSelection, forKey: "blockSelection") } }
    /// Offer to block the selected AI services when a warning shows, and to unblock once the risk is gone.
    @Published var offerBlocking: Bool { didSet { d.set(offerBlocking, forKey: "offerBlocking") } }

    /// Look for a newer app release on GitHub in the background whenever a check runs (failures are ignored).
    @Published var checkReleaseBeforeCheck: Bool { didSet { d.set(checkReleaseBeforeCheck, forKey: "checkReleaseBeforeCheck") } }

    /// System notifications for: manual refresh results, changes found by automatic checks,
    /// warnings (instead of the popup) and newly found app releases.
    @Published var notifyRefresh: Bool { didSet { d.set(notifyRefresh, forKey: "notifyRefresh") } }
    @Published var notifyChanges: Bool { didSet { d.set(notifyChanges, forKey: "notifyChanges") } }
    @Published var notifyWarnings: Bool { didSet { d.set(notifyWarnings, forKey: "notifyWarnings") } }
    @Published var notifyUpdates: Bool { didSet { d.set(notifyUpdates, forKey: "notifyUpdates") } }

    @Published var snoozedUntil: Date? { didSet { d.set(snoozedUntil, forKey: "snoozedUntil") } }

    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue, !syncingLoginItem else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("HopperSafe: login item change failed: \(error)")
                syncingLoginItem = true
                launchAtLogin = SMAppService.mainApp.status == .enabled
                syncingLoginItem = false
            }
        }
    }
    private var syncingLoginItem = false

    private init() {
        d.register(defaults: [
            "onNetworkChange": true, "onWake": true, "onUnlock": false, "onLaunch": true,
            "periodic": true, "intervalMinutes": 30,
            "alertThreshold": RiskLevel.medium.rawValue, "alertPolicy": AlertPolicy.onWorsen.rawValue,
            "showScoreInMenuBar": true, "offerBlocking": true, "checkReleaseBeforeCheck": true,
            "notifyRefresh": true, "notifyChanges": true, "notifyWarnings": true, "notifyUpdates": true,
        ])
        onNetworkChange = d.bool(forKey: "onNetworkChange")
        onWake = d.bool(forKey: "onWake")
        onUnlock = d.bool(forKey: "onUnlock")
        onLaunch = d.bool(forKey: "onLaunch")
        periodic = d.bool(forKey: "periodic")
        intervalMinutes = max(1, d.integer(forKey: "intervalMinutes"))
        alertThreshold = RiskLevel(rawValue: d.integer(forKey: "alertThreshold")) ?? .medium
        alertPolicy = AlertPolicy(rawValue: d.string(forKey: "alertPolicy") ?? "") ?? .onWorsen
        showScoreInMenuBar = d.bool(forKey: "showScoreInMenuBar")
        checkOverrides = (d.dictionary(forKey: "checkOverrides") as? [String: Bool]) ?? [:]
        blockSelection = (d.dictionary(forKey: "blockSelection") as? [String: Bool]) ?? [:]
        offerBlocking = d.bool(forKey: "offerBlocking")
        checkReleaseBeforeCheck = d.bool(forKey: "checkReleaseBeforeCheck")
        notifyRefresh = d.bool(forKey: "notifyRefresh")
        notifyChanges = d.bool(forKey: "notifyChanges")
        notifyWarnings = d.bool(forKey: "notifyWarnings")
        notifyUpdates = d.bool(forKey: "notifyUpdates")
        snoozedUntil = d.object(forKey: "snoozedUntil") as? Date
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func isEnabled(_ check: CheckDefinition) -> Bool {
        checkOverrides[check.id] ?? (check.enabledByDefault ?? true)
    }

    func setEnabled(_ check: CheckDefinition, _ on: Bool) {
        checkOverrides[check.id] = on
    }

    func isSelected(_ service: BlockService) -> Bool {
        blockSelection[service.id] ?? (service.defaultSelected ?? false)
    }

    func setSelected(_ service: BlockService, _ on: Bool) {
        blockSelection[service.id] = on
    }

    var isSnoozed: Bool { (snoozedUntil ?? .distantPast) > Date() }
}
