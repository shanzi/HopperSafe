import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let engine = CheckEngine.shared
    private let settings = AppSettings.shared
    private var statusItem: NSStatusItem!
    private var triggers: TriggerManager!
    private var settingsWindow: NSWindow?
    private var alertShowing = false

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
        triggers = TriggerManager { [weak self] t in self?.runCheck(t) }
        triggers.start()

        if settings.onLaunch { triggers.schedule(.launch, after: 3) }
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
        if a.trigger == .manual { showReport(a, warning: a.level >= settings.alertThreshold); return }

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
            showReport(a, warning: true)
        }
    }

    // MARK: - Popup

    private func showReport(_ a: Assessment, warning: Bool) {
        guard !alertShowing else { return }
        alertShowing = true
        defer { alertShowing = false }

        let alert = NSAlert()
        alert.alertStyle = a.level == .high ? .critical : (warning ? .warning : .informational)
        if warning {
            alert.messageText = "\(a.level.label) environment — \(a.score)/100"
            alert.informativeText = """
            This Mac shows signals that AI services (Claude, ChatGPT, …) may treat as an unsupported \
            region or a relayed connection. Using them from this environment may get the account flagged.

            \(a.report(includeAll: false))

            Checked \(a.date.formatted(date: .omitted, time: .shortened)) · trigger: \(a.trigger.label)
            """
        } else {
            alert.messageText = "\(a.level.label) — \(a.score)/100"
            alert.informativeText = a.report(includeAll: true)
        }
        alert.addButton(withTitle: "OK")
        if warning { alert.addButton(withTitle: "Snooze 4 Hours") }
        alert.addButton(withTitle: "Settings…")

        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        let response = alert.runModal()
        switch response {
        case .alertSecondButtonReturn where warning:
            settings.snoozedUntil = Date().addingTimeInterval(4 * 3600)
        case .alertSecondButtonReturn, .alertThirdButtonReturn:
            openSettings()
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
            menu.addItem(disabled("\(a.level.label) — \(a.score)/100", bold: true))
            menu.addItem(disabled("Last check \(a.date.formatted(date: .abbreviated, time: .shortened)) · \(a.trigger.label)"))
            if settings.isSnoozed, let until = settings.snoozedUntil {
                menu.addItem(disabled("Warnings snoozed until \(until.formatted(date: .omitted, time: .shortened))"))
            }
            menu.addItem(.separator())
            for r in a.results.sorted(by: { $0.contribution > $1.contribution }) {
                let text: String
                if let e = r.error { text = "\(r.name): \(e)" }
                else { text = "\(r.name) +\(Int(r.contribution.rounded())): \(r.detail)" }
                let item = disabled(String(text.prefix(90)))
                let sym = r.error != nil ? "questionmark.circle" : (r.isHit ? "exclamationmark.triangle.fill" : "checkmark.circle")
                item.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
                item.toolTip = r.error ?? r.detail
                menu.addItem(item)
            }
        } else {
            menu.addItem(disabled("Not checked yet"))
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

        if settings.isSnoozed {
            let item = NSMenuItem(title: "Resume Warnings", action: #selector(unsnooze), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if settings.source == .remote {
            let item = NSMenuItem(title: "Update Remote Checks", action: #selector(updateRemote), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let prefs = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit HopperSafe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func disabled(_ title: String, bold: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if bold {
            item.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        }
        return item
    }

    private func toggle(_ title: String, _ on: Bool, _ sel: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    // MARK: - Actions

    @objc private func checkNow() { runCheck(.manual) }
    @objc private func toggleNetwork() { settings.onNetworkChange.toggle() }
    @objc private func toggleWake() { settings.onWake.toggle() }
    @objc private func toggleUnlock() { settings.onUnlock.toggle() }
    @objc private func toggleLaunch() { settings.onLaunch.toggle() }
    @objc private func toggleLogin() { settings.launchAtLogin.toggle() }
    @objc private func togglePeriodic() { settings.periodic.toggle() }
    @objc private func unsnooze() { settings.snoozedUntil = nil }

    @objc private func updateRemote() {
        Task { @MainActor in
            do {
                try await engine.updateRemote()
                runCheck(.manual)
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
