import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let engine = CheckEngine.shared
    private let settings = AppSettings.shared
    private var statusItem: NSStatusItem!
    private var triggers: TriggerManager!
    private var settingsWindow: NSWindow?
    private let report = ReportWindowController()
    private var alertShowing = false
    /// How many risk signals the menu lists before "Show All Checks…".
    private let menuTopRisks = 3

    private let d = UserDefaults.standard
    private var lastAlertedLevel: RiskLevel? {
        get { d.object(forKey: "lastAlertedLevel").flatMap { RiskLevel(rawValue: $0 as? Int ?? -1) } }
        set { d.set(newValue?.rawValue, forKey: "lastAlertedLevel") }
    }
    private var lastAlertedScore: Int { get { d.integer(forKey: "lastAlertedScore") } set { d.set(newValue, forKey: "lastAlertedScore") } }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusItem()

        engine.onAssessment = { [weak self] a in self?.handle(a) }
        report.onRunCheck = { [weak self] in self?.runCheck(.manual) }
        report.onOpenSettings = { [weak self] in self?.openSettings() }
        triggers = TriggerManager { [weak self] t in self?.runCheck(t) }
        triggers.start()

        if settings.onLaunch { triggers.schedule(.launch, after: 3) }
        if CommandLine.arguments.contains("--show-report") { report.show() }
    }

    // MARK: - Running

    func runCheck(_ trigger: Trigger) {
        Task { @MainActor in
            await engine.run(trigger: trigger)
            updateStatusItem()
        }
    }

    private func handle(_ a: Assessment) {
        updateStatusItem()
        if a.trigger == .manual { return }   // the report window shows manual results live

        guard a.level >= settings.alertThreshold else {
            lastAlertedLevel = nil          // back to safe: next rise warns again
            return
        }
        guard !settings.isSnoozed else { return }
        let worse = lastAlertedLevel.map { a.level > $0 } ?? true
        let jumped = a.score >= lastAlertedScore + 10
        if settings.alertPolicy == .everyRun || worse || jumped {
            lastAlertedLevel = a.level
            lastAlertedScore = a.score
            showWarning(a)
        }
    }

    // MARK: - Popup

    private func showWarning(_ a: Assessment) {
        guard !alertShowing else { return }
        alertShowing = true
        defer { alertShowing = false }

        let top = a.hits.prefix(menuTopRisks).map { "⚠︎  \($0.name): \($0.detail)" }.joined(separator: "\n")
        let more = a.hits.count > menuTopRisks ? "\n…and \(a.hits.count - menuTopRisks) more" : ""
        let alert = NSAlert()
        alert.alertStyle = a.level == .high ? .critical : .warning
        alert.messageText = "\(a.level.label) environment — \(a.score)/100"
        alert.informativeText = """
        This Mac shows signals that AI services (Claude, ChatGPT, …) may treat as an unsupported \
        region or a relayed connection. Using them from this environment may get the account flagged.

        \(top)\(more)

        Checked \(a.date.formatted(date: .omitted, time: .shortened)) · trigger: \(a.trigger.label)
        """
        alert.addButton(withTitle: "Show Details…")
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Snooze 4 Hours")

        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        switch alert.runModal() {
        case .alertFirstButtonReturn: report.show()
        case .alertThirdButtonReturn: settings.snoozedUntil = Date().addingTimeInterval(4 * 3600)
        default: break
        }
    }

    // MARK: - Status item

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let a = engine.latest
        let (symbol, color): (String, NSColor?) = {
            guard let a else { return ("shield", nil) }
            switch a.level {
            case .low: return ("checkmark.shield", nil)
            case .medium: return ("exclamationmark.shield.fill", .systemOrange)
            case .high: return ("xmark.shield.fill", .systemRed)
            }
        }()
        var image = NSImage(systemSymbolName: engine.isRunning ? "shield.lefthalf.filled" : symbol,
                            accessibilityDescription: "HopperSafe")
        if let color, let img = image?.withSymbolConfiguration(.init(paletteColors: [color])) {
            image = img
            image?.isTemplate = false
        } else {
            image?.isTemplate = true
        }
        button.image = image
        button.imagePosition = .imageLeading
        button.title = (settings.showScoreInMenuBar && a != nil) ? " \(a!.score)" : ""
        button.toolTip = a.map { "HopperSafe: \($0.level.label) (\($0.score)/100)" } ?? "HopperSafe: not checked yet"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let a = engine.latest {
            let header = action("\(a.level.label) — \(a.score)/100", #selector(showReportWindow))
            header.attributedTitle = NSAttributedString(string: header.title, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
            header.toolTip = "Show all checks and what they mean"
            menu.addItem(header)
            menu.addItem(disabled("Last check \(a.date.formatted(date: .abbreviated, time: .shortened)) · \(a.trigger.label)"))
            if settings.isSnoozed, let until = settings.snoozedUntil {
                menu.addItem(disabled("Warnings snoozed until \(until.formatted(date: .omitted, time: .shortened))"))
            }
            menu.addItem(.separator())

            let hits = a.hits
            if hits.isEmpty {
                let item = disabled("No risk signals found")
                item.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)
                menu.addItem(item)
            }
            for r in hits.prefix(menuTopRisks) {
                let item = action(String("\(r.name) +\(Int(r.contribution.rounded())): \(r.detail)".prefix(80)),
                                  #selector(showReportWindow))
                item.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                item.toolTip = r.detail
                menu.addItem(item)
            }
            let extra = hits.count > menuTopRisks ? " (\(hits.count - menuTopRisks) more risks)" : ""
            menu.addItem(action("Show All Checks…\(extra)", #selector(showReportWindow)))
        } else {
            menu.addItem(disabled("Not checked yet"))
            menu.addItem(action("Show All Checks…", #selector(showReportWindow)))
        }
        if let err = engine.lastError { menu.addItem(disabled("⚠︎ \(err)")) }
        menu.addItem(.separator())

        let run = NSMenuItem(title: engine.isRunning ? "Checking…" : "Check Now",
                             action: engine.isRunning ? nil : #selector(checkNow), keyEquivalent: "r")
        run.target = self
        menu.addItem(run)

        let auto = NSMenuItem(title: "Automatic Checks", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(toggle("When network changes", settings.onNetworkChange, #selector(toggleNetwork)))
        sub.addItem(toggle("On wake from sleep", settings.onWake, #selector(toggleWake)))
        sub.addItem(toggle("On screen unlock", settings.onUnlock, #selector(toggleUnlock)))
        sub.addItem(toggle("On launch", settings.onLaunch, #selector(toggleLaunch)))
        sub.addItem(toggle("Launch at login", settings.launchAtLogin, #selector(toggleLogin)))
        sub.addItem(.separator())
        sub.addItem(toggle("Every \(settings.intervalMinutes) minutes", settings.periodic, #selector(togglePeriodic)))
        auto.submenu = sub
        menu.addItem(auto)
        menu.addItem(checksMenuItem())

        if settings.isSnoozed {
            let item = NSMenuItem(title: "Resume Warnings", action: #selector(unsnooze), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let prefs = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit HopperSafe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// "Checks" submenu built from the active manifest: toggle each check, see its last result.
    private func checksMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Checks", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let checks = engine.loaded?.manifest.checks ?? []
        let results = Dictionary((engine.latest?.results ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let enabledCount = checks.filter { settings.isEnabled($0) }.count
        sub.addItem(disabled("\(enabledCount) of \(checks.count) checks enabled"))
        for c in checks {
            let on = settings.isEnabled(c)
            var title = "\(c.name)  ·  \(Int(c.weight))"
            if on, let r = results[c.id] {
                title += r.error != nil ? "  ·  error" : (r.isHit ? "  ·  +\(Int(r.contribution.rounded()))" : "  ·  OK")
            }
            let mi = toggle(title, on, #selector(toggleCheck(_:)))
            mi.representedObject = c.id
            mi.toolTip = [c.description, results[c.id].map { "Last result: " + ($0.error ?? $0.detail) }]
                .compactMap { $0 }.joined(separator: "\n")
            if on, let r = results[c.id], r.isHit {
                mi.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "risk")
            }
            sub.addItem(mi)
        }
        sub.addItem(.separator())
        let update = action(engine.isUpdating ? "Checking for Updates…" : "Check for Updates",
                            #selector(updateChecks))
        if engine.isUpdating { update.action = nil }
        sub.addItem(update)
        if let l = engine.loaded {
            sub.addItem(disabled("Version \(l.manifest.version) · \(l.origin.label)"))
        }
        if let status = engine.updateStatus { sub.addItem(disabled(status)) }
        item.submenu = sub
        return item
    }

    private func disabled(_ title: String, bold: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if bold {
            item.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        }
        return item
    }

    private func action(_ title: String, _ sel: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        return item
    }

    private func toggle(_ title: String, _ on: Bool, _ sel: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    // MARK: - Actions

    @objc private func checkNow() { report.show(); runCheck(.manual) }
    @objc private func showReportWindow() { report.show() }
    @objc private func toggleNetwork() { settings.onNetworkChange.toggle() }
    @objc private func toggleWake() { settings.onWake.toggle() }
    @objc private func toggleUnlock() { settings.onUnlock.toggle() }
    @objc private func toggleLaunch() { settings.onLaunch.toggle() }
    @objc private func toggleLogin() { settings.launchAtLogin.toggle() }
    @objc private func togglePeriodic() { settings.periodic.toggle() }
    @objc private func unsnooze() { settings.snoozedUntil = nil }

    @objc private func toggleCheck(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let check = engine.loaded?.manifest.checks.first(where: { $0.id == id }) else { return }
        settings.setEnabled(check, !settings.isEnabled(check))
    }

    @objc private func updateChecks() {
        Task { @MainActor in
            do {
                if case .updated = try await engine.updateChecks() { checkNow() }
            } catch {
                let alert = NSAlert(error: error)
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "HopperSafe Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
