import AppKit
import Combine
import Network

/// Fires automatic checks on network changes, wake, screen unlock and a repeating timer.
/// Bursts of events are coalesced into one run.
@MainActor
final class TriggerManager {
    private let settings = AppSettings.shared
    private let fire: (Trigger) -> Void

    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var timer: Timer?
    private var timerInterval: Int = 0
    private var wakeObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    private var cancellable: AnyCancellable?

    init(fire: @escaping (Trigger) -> Void) { self.fire = fire }

    /// When the periodic timer fires next, if periodic checks are on.
    var nextScheduledCheck: Date? {
        guard let timer, timer.isValid else { return nil }
        return timer.fireDate
    }

    func start() {
        reconfigure()
        cancellable = settings.objectWillChange.sink { [weak self] in
            // objectWillChange fires before the new value is stored.
            DispatchQueue.main.async { self?.reconfigure() }
        }
    }

    func reconfigure() {
        configureNetwork()
        configureWake()
        configureUnlock()
        configureTimer()
    }

    /// Debounced: a new event within `delay` replaces the pending one.
    func schedule(_ trigger: Trigger, after delay: TimeInterval) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fire(trigger) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Network

    private func configureNetwork() {
        if settings.onNetworkChange {
            guard pathMonitor == nil else { return }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let sig = Self.signature(of: path)
                DispatchQueue.main.async { self?.pathChanged(sig) }
            }
            monitor.start(queue: DispatchQueue(label: "HopperSafe.path"))
            pathMonitor = monitor
        } else {
            pathMonitor?.cancel()
            pathMonitor = nil
            lastPathSignature = nil
        }
    }

    private nonisolated static func signature(of path: NWPath) -> String {
        let ifaces = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
        return "\(path.status)|\(ifaces)|v4:\(path.supportsIPv4)|v6:\(path.supportsIPv6)|dns:\(path.supportsDNS)"
    }

    private func pathChanged(_ sig: String) {
        defer { lastPathSignature = sig }
        // The first callback reports the current state, not a change.
        guard let last = lastPathSignature, last != sig else { return }
        guard sig.hasPrefix("satisfied") else { return }   // wait until we are online again
        schedule(.network, after: 5)                        // let DHCP/DNS/VPN settle
    }

    // MARK: - Wake / unlock

    private func configureWake() {
        if settings.onWake, wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedule(.wake, after: 15) }
            }
        } else if !settings.onWake, let o = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            wakeObserver = nil
        }
    }

    private func configureUnlock() {
        let center = DistributedNotificationCenter.default()
        if settings.onUnlock, unlockObserver == nil {
            unlockObserver = center.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedule(.unlock, after: 3) }
            }
        } else if !settings.onUnlock, let o = unlockObserver {
            center.removeObserver(o)
            unlockObserver = nil
        }
    }

    // MARK: - Timer

    private func configureTimer() {
        let wanted = settings.periodic ? settings.intervalMinutes : 0
        guard wanted != timerInterval else { return }
        timer?.invalidate()
        timer = nil
        timerInterval = wanted
        guard wanted > 0 else { return }
        let interval = TimeInterval(wanted * 60)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire(.timer) }
        }
        t.tolerance = min(60, interval * 0.1)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
