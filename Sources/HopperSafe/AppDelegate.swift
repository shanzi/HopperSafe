import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let engine = CheckEngine.shared
    private let settings = AppSettings.shared
    private let blocker = Blocker.shared
    private var statusItem: NSStatusItem!
    private var triggers: TriggerManager!
    private var settingsWindow: NSWindow?
    private let report = ReportWindowController()
    private var alertShowing = false
    private var checkingUpdates = false
    private var installingUpdate = false
    private let notifier = Notifier.shared
    /// The assessment before the latest one, to describe what changed.
    private var lastSeen: Assessment?
    /// Set while a single rule is re-run from the menu, so its notification names the rule.
    private var refreshingRule: String?
    /// A newer release found by the last lookup (automatic or Check for Updates…).
    private var availableRelease: ReleaseInfo?
    /// How many risk signals the menu lists before "Show All Checks…".
    private let menuTopRisks = 3

    private let d = UserDefaults.standard
    private var lastAlertedLevel: RiskLevel? {
        get { d.object(forKey: "lastAlertedLevel").flatMap { RiskLevel(rawValue: $0 as? Int ?? -1) } }
        set { d.set(newValue?.rawValue, forKey: "lastAlertedLevel") }
    }
    private var lastAlertedScore: Int { get { d.integer(forKey: "lastAlertedScore") } set { d.set(newValue, forKey: "lastAlertedScore") } }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Notifier.shared.attachDelegate()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        CheckStore.removeLegacyDownloads()
        AppUpdater.markLaunched()          // tells a waiting update helper that this version started
        lastSeen = engine.latest
        notifier.onAction = { [weak self] action, category in self?.notificationAction(action, category) }
        notifier.setUp()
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
        if CommandLine.arguments.contains("--simulate-warning") { simulateWarning() }
        if let i = CommandLine.arguments.firstIndex(of: "--update-failed") {
            let v = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : "the new version"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Update Rolled Back"
                alert.informativeText = "HopperSafe \(v) didn’t start, so HopperSafe \(AppUpdates.currentVersion) was restored. Details are in ~/Library/Application Support/HopperSafe/update.log."
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    /// Debug: shows the warning (notification or popup) for made-up high-risk results (nothing is saved,
    /// buttons do nothing), then quits. `open -n HopperSafe.app --args --simulate-warning [--blocked]`
    private var simulating = false
    private var simulated: Assessment?
    private func simulateWarning() {
        simulating = true
        blocker.simulateBlocking = CommandLine.arguments.contains("--blocked")
        let fake: [String: (Double, String)] = [
            "timezone": (1, "Asia/Shanghai (+0800)"),
            "language": (1, "zh-Hans-CN first in AppleLanguages"),
            "ip_geo": (1, "Public IP in CN (AS4134 China Telecom)"),
            "input_methods": (1, "Sogou Pinyin enabled"),
            "base_url": (1, "ANTHROPIC_BASE_URL → api.example-relay.cn"),
            "region": (1, "AppleLocale zh_CN"),
        ]
        let results = (engine.loaded?.manifest.checks ?? []).map { c in
            let (score, detail) = fake[c.id] ?? (0, "Simulated: OK")
            return CheckResult(id: c.id, name: c.name, weight: c.weight, score: score, detail: detail, error: nil, duration: 0)
        }
        let a = Scorer.assess(results, trigger: .network, source: "simulation")
        simulated = a
        updateStatusItem()
        // Wait for the notification permission to be read, so the notification path can be shown too.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let viaNotification = self.settings.notifyWarnings && self.notifier.isAuthorized
            self.showWarning(a)
            // A posted notification needs a moment before the process exits; a popup has already been closed.
            DispatchQueue.main.asyncAfter(deadline: .now() + (viaNotification ? 3 : 0)) { NSApp.terminate(nil) }
        }
    }

    // MARK: - Running

    func runCheck(_ trigger: Trigger) {
        Task { @MainActor in
            if settings.checkReleaseBeforeCheck && !simulating { lookUpRelease() }   // background, never waited on
            await engine.run(trigger: trigger)
            updateStatusItem()
        }
    }

    /// Background release lookup: a newer version shows up as "Install Version X" in the menu.
    /// Failures leave the menu as it was and show nothing.
    private func lookUpRelease() {
        Task { @MainActor in await lookUpReleaseNow() }
    }

    func lookUpReleaseNow() async {
        let status = await UpdateStatus.fetch()
        guard !status.failed else { return }
        availableRelease = status.release
        // One notification per new version.
        if let r = status.release, settings.notifyUpdates, d.string(forKey: "notifiedRelease") != r.version {
            d.set(r.version, forKey: "notifiedRelease")
            notifier.post(.release, title: "HopperSafe \(r.version) Is Available",
                          body: "You have \(AppUpdates.currentVersion). Install it from the HopperSafe menu or here.",
                          id: "release")
        }
    }

    private func handle(_ a: Assessment) {
        updateStatusItem()
        let previous = lastSeen
        lastSeen = a
        notifier.refreshAuthorization()
        if a.trigger == .manual {             // no popup; a notification with the result instead
            if settings.notifyRefresh { notifyRefresh(a, previous: previous) }
            return
        }
        defer { if !warnedThisRun, settings.notifyChanges { notifyChange(a, previous: previous) } }
        warnedThisRun = false

        blocker.refreshState()
        // The raw environment score decides whether the risk is really gone (never the lowered one,
        // or blocking would trigger its own unblock offer).
        guard a.level >= settings.alertThreshold else {
            let wasRisky = lastAlertedLevel != nil
            lastAlertedLevel = nil          // back to safe: next rise warns again
            if wasRisky, settings.offerBlocking, blocker.isBlocking { offerUnblock(a) }
            return
        }
        // Warnings use the shown risk: with the blocker on, a lowered score below the threshold stays quiet.
        let shown = blocker.effective(a)
        guard shown.level >= settings.alertThreshold, !settings.isSnoozed else { return }
        let worse = lastAlertedLevel.map { shown.level > $0 } ?? true
        let jumped = shown.score >= lastAlertedScore + 10
        if settings.alertPolicy == .everyRun || worse || jumped {
            lastAlertedLevel = shown.level
            lastAlertedScore = shown.score
            warnedThisRun = true
            showWarning(a)
        }
    }

    private var warnedThisRun = false

    // MARK: - Notifications

    /// After Refresh All or a single-rule refresh.
    private func notifyRefresh(_ a: Assessment, previous: Assessment?) {
        let shown = blocker.effective(a)
        let risk = "Risk: \(shown.level.name) (\(shown.score)/100)"
        if let id = refreshingRule, let r = a.results.first(where: { $0.id == id }) {
            let status = r.error != nil ? "Error" : r.isHit ? "Flagged" : "OK"
            notifier.post(.refresh, title: "\(r.name): \(status)", body: "\(r.error ?? r.detail)\n\(risk)")
        } else {
            var body = resultSummary(a)
            if let change = changeLines(a, previous: previous) { body += "\n" + change }
            notifier.post(.refresh, title: risk, body: body)
        }
    }

    /// After an automatic check, when the shown risk level or the set of flagged rules changed.
    private func notifyChange(_ a: Assessment, previous: Assessment?) {
        guard let previous, let change = changeLines(a, previous: previous) else { return }
        let shown = blocker.effective(a)
        notifier.post(.change, title: "Risk: \(shown.level.name) (\(shown.score)/100)", body: change)
    }

    /// "Risk went from Low to Medium." / "Newly flagged: …" / "Cleared: …", or nil if nothing changed.
    private func changeLines(_ a: Assessment, previous: Assessment?) -> String? {
        guard let previous else { return nil }
        let before = blocker.effective(previous).level, after = blocker.effective(a).level
        let oldHits = Set(previous.hits.map(\.id)), newHits = Set(a.hits.map(\.id))
        let ran = Set(a.results.map(\.id))
        let flagged = a.hits.filter { !oldHits.contains($0.id) }.map(\.name)
        let cleared = previous.hits.filter { !newHits.contains($0.id) && ran.contains($0.id) }.map(\.name)
        var lines: [String] = []
        if before != after { lines.append("Risk went from \(before.name) to \(after.name).") }
        if !flagged.isEmpty { lines.append("Newly flagged: \(flagged.joined(separator: ", ")).") }
        if !cleared.isEmpty { lines.append("Cleared: \(cleared.joined(separator: ", ")).") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func notificationAction(_ action: Notifier.Action, _ category: Notifier.Category?) {
        guard !simulating else { return }
        switch action {
        case .showReport: report.show()
        case .open: category == .release ? installAvailableUpdate() : report.show()
        case .block: performBlock()
        case .unblock: performUnblock()
        case .snooze: settings.snoozedUntil = Date().addingTimeInterval(4 * 3600)
        case .install: installAvailableUpdate()
        }
    }

    // MARK: - Popup

    private func showWarning(_ a: Assessment) {
        if settings.notifyWarnings, notifier.isAuthorized {
            let shown = blocker.effective(a)
            blocker.refreshState()
            let toBlock = selectedServices.filter { !blocker.blockedServices.contains($0.id) }
            let offer = settings.offerBlocking && !toBlock.isEmpty
            let top = a.hits.prefix(menuTopRisks).map { "\($0.name): \($0.detail)" }.joined(separator: "\n")
            notifier.post(offer ? .warningBlock : .warning,
                          title: "\(shown.level.label) environment — \(shown.score)/100",
                          body: top + (offer ? "\nBlock \(Blocker.list(toBlock.map(\.name))) until it’s safe again?" : ""),
                          id: "warning", sound: true)
            return
        }
        guard !alertShowing else { return }
        alertShowing = true
        defer { alertShowing = false }

        let top = a.hits.prefix(menuTopRisks).map { "⚠︎  \($0.name): \($0.detail)" }.joined(separator: "\n")
        let more = a.hits.count > menuTopRisks ? "\n…and \(a.hits.count - menuTopRisks) more" : ""
        let alert = NSAlert()
        let shown = blocker.effective(a)
        alert.alertStyle = shown.level == .high ? .critical : .warning
        alert.messageText = "\(shown.level.label) environment — \(shown.score)/100"
            + (shown.reduction > 0 ? " (\(a.score) before blocking)" : "")
        alert.informativeText = """
        This Mac shows signals that AI services (Claude, ChatGPT, …) may treat as an unsupported \
        region or a relayed connection. Using them from this environment may get the account flagged.

        \(top)\(more)

        Checked \(a.date.formatted(date: .omitted, time: .shortened)) · trigger: \(a.trigger.label)
        """
        blocker.refreshState()
        let toBlock = selectedServices.filter { !blocker.blockedServices.contains($0.id) }
        let offer = settings.offerBlocking && !toBlock.isEmpty
        if offer {
            alert.informativeText += "\n\nHopperSafe can block \(Blocker.list(toBlock.map(\.name))) on this Mac until the environment is safe again, so nothing reaches them from here by accident."
        }
        var actions: [() -> Void] = []
        if offer {
            alert.addButton(withTitle: "Block AI Services…")
            actions.append { [weak self] in self?.performBlock() }
        }
        alert.addButton(withTitle: "Show Details…")
        actions.append { [weak self] in self?.report.show() }
        alert.addButton(withTitle: "OK")
        actions.append {}
        alert.addButton(withTitle: "Snooze 4 Hours")
        actions.append { [weak self] in self?.settings.snoozedUntil = Date().addingTimeInterval(4 * 3600) }

        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if actions.indices.contains(index), !simulating { actions[index]() }
    }

    /// After an automatic check finds the environment safe again while services are still blocked.
    private func offerUnblock(_ a: Assessment) {
        if settings.notifyWarnings, notifier.isAuthorized {
            notifier.post(.unblock, title: "\(a.level.label) environment — \(a.score)/100",
                          body: "The risk signals are gone, but AI services are still blocked on this Mac.", id: "warning")
            return
        }
        guard !alertShowing else { return }
        alertShowing = true
        defer { alertShowing = false }
        let names = blocker.services.filter { blocker.blockedServices.contains($0.id) }.map(\.name)
        let alert = NSAlert()
        alert.messageText = "\(a.level.label) environment — \(a.score)/100"
        alert.informativeText = "The risk signals are gone. \(names.isEmpty ? "AI services are" : Blocker.list(names) + (names.count == 1 ? " is" : " are")) still blocked on this Mac."
        alert.addButton(withTitle: "Unblock All…")
        alert.addButton(withTitle: "Keep Blocked")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        if alert.runModal() == .alertFirstButtonReturn { performUnblock() }
    }

    // MARK: - Status item

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let a = simulated ?? engine.latest
        let shown = a.map { blocker.effective($0) }
        // Fills (white mark on color) for states that need attention; outline once the risk is handled.
        // A one-color palette would paint the inner ! / ✕ the same color as the fill, so fills use two.
        let (symbol, palette): (String, [NSColor]?) = {
            if engine.isRunning { return ("shield.lefthalf.filled", nil) }
            guard let shown else { return ("shield", nil) }
            switch (shown.level, blocker.isBlocking) {
            case (.low, _): return ("checkmark.shield", nil)
            case (.medium, false): return ("exclamationmark.shield.fill", [.white, .systemOrange])
            case (.medium, true): return ("xmark.shield", [.systemOrange])        // blocked: quieter outline
            case (.high, true): return ("xmark.shield", [.systemRed])
            case (.high, false): return ("exclamationmark.triangle.fill", [.white, .systemRed])   // act now: loudest
            }
        }()
        var image = NSImage(systemSymbolName: symbol, accessibilityDescription: "HopperSafe")
        if let palette, let img = image?.withSymbolConfiguration(.init(paletteColors: palette)) {
            image = img
            image?.isTemplate = false
        } else {
            image?.isTemplate = true
        }
        button.image = image
        button.imagePosition = .imageLeading
        button.title = (settings.showScoreInMenuBar && shown != nil) ? " \(shown!.score)" : ""
        button.toolTip = shown.map {
            "HopperSafe: \($0.level.label) (\($0.score)/100)"
                + ($0.reduction > 0 ? " · AI services blocked (−\($0.reduction))" : "")
        } ?? "HopperSafe: not checked yet"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        blocker.reload()
        updateStatusItem()
        menu.addItem(disabled("HopperSafe", bold: true))
        menu.addItem(riskMenuItem())
        if let a = engine.latest { menu.addItem(disabled(resultSummary(a))) }
        menu.addItem(disabled(blockingSummary()))
        if settings.isSnoozed, let until = settings.snoozedUntil {
            menu.addItem(disabled("Warnings Snoozed Until \(until.formatted(date: .omitted, time: .shortened))"))
        }
        if let err = engine.lastError { menu.addItem(disabled("⚠︎ \(err)")) }
        menu.addItem(.separator())


        let auto = NSMenuItem(title: "Automatic Checks", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(toggle("When Network Changes", settings.onNetworkChange, #selector(toggleNetwork)))
        sub.addItem(toggle("On Wake from Sleep", settings.onWake, #selector(toggleWake)))
        sub.addItem(toggle("On Screen Unlock", settings.onUnlock, #selector(toggleUnlock)))
        sub.addItem(toggle("On Launch", settings.onLaunch, #selector(toggleLaunch)))
        sub.addItem(toggle("Launch at Login", settings.launchAtLogin, #selector(toggleLogin)))
        sub.addItem(.separator())
        sub.addItem(toggle("Every \(settings.intervalMinutes) Minutes", settings.periodic, #selector(togglePeriodic)))
        auto.submenu = sub
        menu.addItem(auto)
        menu.addItem(blockingMenuItem())

        if settings.isSnoozed {
            menu.addItem(action("Resume Warnings", #selector(unsnooze)))
        }
        menu.addItem(.separator())
        let prefs = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        if #available(macOS 27.0, *) { prefs.preferredImageVisibility = .hidden }   // no automatic gear icon
        menu.addItem(prefs)
        let updates = action(installingUpdate ? "Installing Update…" : checkingUpdates ? "Checking for Updates…" : "Check for Updates…",
                             #selector(checkForUpdates))
        if checkingUpdates || installingUpdate { updates.action = nil }
        if #available(macOS 27.0, *) { updates.preferredImageVisibility = .hidden }
        menu.addItem(updates)
        if let r = availableRelease, AppUpdates.isNewer(r.version, than: AppUpdates.currentVersion) {
            let install = action(installingUpdate ? "Installing Version \(r.version)…" : "Install Version \(r.version)",
                                 #selector(installAvailableUpdate))
            install.toolTip = r.isInstallable
                ? "Downloads, verifies and installs HopperSafe \(r.version), then relaunches."
                : "Opens the release page to download HopperSafe \(r.version)."
            if installingUpdate { install.action = nil }
            if #available(macOS 27.0, *) { install.preferredImageVisibility = .hidden }
            menu.addItem(install)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit HopperSafe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// "● Risk: Low (18/100)" with a submenu: Check Now…, Show Report…, last check time and next scheduled check.
    private func riskMenuItem() -> NSMenuItem {
        let a = engine.latest
        let shown = a.map { blocker.effective($0) }
        let item = NSMenuItem(title: shown.map { "Risk: \($0.level.name) (\($0.score)/100)" } ?? "Risk: Not Checked Yet",
                              action: nil, keyEquivalent: "")
        if let shown { item.image = levelDot(shown.level) }
        let sub = NSMenu()
        let run = NSMenuItem(title: engine.isRunning && engine.refreshing == nil ? "Refreshing…" : "Refresh All",
                             action: engine.isRunning ? nil : #selector(refreshAll), keyEquivalent: "r")
        run.target = self
        sub.addItem(run)
        sub.addItem(action("Show Report…", #selector(showReportWindow)))
        sub.addItem(.separator())
        for mi in ruleItems() { sub.addItem(mi) }
        sub.addItem(.separator())
        sub.addItem(disabled(a.map { "Last Checked: \(relative($0.date)) (\($0.trigger.title))" } ?? "Last Checked: Never"))
        if let a, let shown, shown.reduction > 0 {
            sub.addItem(disabled("Environment Score: \(a.score) · −\(shown.reduction) While Blocked"))
        }
        if let next = triggers?.nextScheduledCheck {
            sub.addItem(disabled("Next Check: \(relative(next))"))
        }
        item.submenu = sub
        return item
    }

    /// "11 Checks · 7 Passed · 4 Risks" (plus errors, if any).
    private func resultSummary(_ a: Assessment) -> String {
        let risks = a.results.filter(\.isHit).count
        let errors = a.results.filter { $0.error != nil }.count
        let passed = a.results.count - risks - errors
        var parts = ["\(a.results.count) \(a.results.count == 1 ? "Check" : "Checks")",
                     "\(passed) Passed",
                     "\(risks) \(risks == 1 ? "Risk" : "Risks")"]
        if errors > 0 { parts.append("\(errors) \(errors == 1 ? "Error" : "Errors")") }
        return parts.joined(separator: " · ")
    }

    /// The rules in the Risk submenu (click one to run it again): highest contribution first, then passed checks by weight,
    /// errors, and checks turned off in Settings, each with its status right-aligned. Hover for details.
    private func ruleItems() -> [NSMenuItem] {
        let checks = engine.loaded?.manifest.checks ?? []
        let results = Dictionary((engine.latest?.results ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        func rank(_ c: CheckDefinition) -> (Int, Double, Double) {
            guard settings.isEnabled(c) else { return (3, 0, c.weight) }
            guard let r = results[c.id] else { return (2, 0, c.weight) }
            if r.error != nil { return (2, 0, c.weight) }
            return (r.isHit ? 0 : 1, r.contribution, c.weight)
        }
        let ordered = checks.sorted { a, b in
            let (x, y) = (rank(a), rank(b))
            if x.0 != y.0 { return x.0 < y.0 }
            if x.1 != y.1 { return x.1 > y.1 }
            return x.2 > y.2
        }

        let font = NSFont.menuFont(ofSize: 0)
        let nameWidth = checks.map { ($0.name as NSString).size(withAttributes: [.font: font]).width }.max() ?? 120
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: ceil(nameWidth) + 64)]

        return ordered.map { c in
            let on = settings.isEnabled(c)
            let r = results[c.id]
            let (status, color): (String, NSColor) = {
                if engine.refreshing == c.id { return ("…", .secondaryLabelColor) }
                guard on, let r else { return (on ? "" : "Off", .tertiaryLabelColor) }
                if r.error != nil { return ("Error", .systemRed) }
                return r.isHit ? ("⚠︎", .systemOrange) : ("○", .systemGreen)
            }()
            // Click to run this rule again; rules turned off in Settings can't be run from here.
            let mi = action(c.name, #selector(refreshRule(_:)))
            mi.representedObject = c.id
            if !on || engine.isRunning { mi.action = nil }
            let title = NSMutableAttributedString(string: c.name, attributes: [.font: font, .paragraphStyle: para])
            if !status.isEmpty {
                title.append(NSAttributedString(string: "\t" + status, attributes: [
                    .font: font, .foregroundColor: color, .paragraphStyle: para,
                ]))
            }
            mi.attributedTitle = title
            mi.toolTip = [c.description, r.map { "Found: " + ($0.error ?? $0.detail) },
                          on ? "Click to check again." : "Turned off in Settings."]
                .compactMap { $0 }.joined(separator: "\n")
            return mi
        }
    }

    /// "AI Service Blocker" submenu: services to block (checked = included), Block All… / Unblock All…,
    /// the offer toggle and the current state. Status column shows which services are blocked now.
    private func blockingMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "AI Service Blocker", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let services = blocker.services

        let font = NSFont.menuFont(ofSize: 0)
        let nameWidth = services.map { ($0.name as NSString).size(withAttributes: [.font: font]).width }.max() ?? 120
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: ceil(nameWidth) + 72)]

        for s in services {
            let mi = toggle(s.name, settings.isSelected(s), #selector(toggleBlockService(_:)))
            let title = NSMutableAttributedString(string: s.name, attributes: [.font: font, .paragraphStyle: para])
            if blocker.blockedServices.contains(s.id) {
                title.append(NSAttributedString(string: "\tBlocked", attributes: [
                    .font: font, .foregroundColor: NSColor.systemRed, .paragraphStyle: para,
                ]))
            }
            mi.attributedTitle = title
            mi.representedObject = s.id
            var tip = [s.description ?? "", "\(s.domains.count) domains"]
            if let r = s.ipRanges, !r.isEmpty { tip.append("IP ranges: " + r.joined(separator: ", ")) }
            mi.toolTip = tip.filter { !$0.isEmpty }.joined(separator: "\n")
            sub.addItem(mi)
        }
        if services.isEmpty { sub.addItem(disabled("No Blocklist Available")) }

        sub.addItem(.separator())
        let busy = blocker.isWorking
        let blockAll = action("Block All…", #selector(blockAll))
        blockAll.toolTip = "Blocks every checked service (asks for your administrator password)."
        if busy || selectedServices.isEmpty { blockAll.action = nil }
        sub.addItem(blockAll)
        let unblockAll = action("Unblock All…", #selector(unblockAll))
        if busy || !blocker.isBlocking { unblockAll.action = nil }
        sub.addItem(unblockAll)
        sub.addItem(.separator())
        sub.addItem(toggle("Offer to Block When at Risk", settings.offerBlocking, #selector(toggleOfferBlocking)))
        if blocker.isBlocking, Set(selectedServices.map(\.id)) != blocker.blockedServices {
            sub.addItem(.separator())
            sub.addItem(disabled("Selection Changed: Choose Block All… to Apply"))
        }
        item.submenu = sub
        return item
    }

    private var selectedServices: [BlockService] { blocker.services.filter { settings.isSelected($0) } }

    /// "Blocking 3 Services · 49 Domains · 3 IP Ranges" or "No AI Services Blocked".
    private func blockingSummary() -> String {
        guard blocker.isBlocking else { return "No AI Services Blocked" }
        let n = blocker.blockedServices.count
        var parts = ["Blocking \(n) \(n == 1 ? "Service" : "Services")",
                     "\(blocker.blockedDomainCount) \(blocker.blockedDomainCount == 1 ? "Domain" : "Domains")"]
        let r = blocker.activeIPRanges.count
        if r > 0 { parts.append("\(r) IP \(r == 1 ? "Range" : "Ranges")") }
        return parts.joined(separator: " · ")
    }

    private func levelDot(_ level: RiskLevel) -> NSImage? {
        let color: NSColor = [.systemGreen, .systemOrange, .systemRed][level.rawValue]
        let img = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: level.name)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [color])))
        img?.isTemplate = false
        return img
    }

    /// "Today at 15:01", "Yesterday at 9:30", or "Nov 26 at 9:30".
    private func relative(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today at \(time)" }
        if cal.isDateInYesterday(date) { return "Yesterday at \(time)" }
        return "\(date.formatted(.dateTime.month(.abbreviated).day())) at \(time)"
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

    @objc private func refreshAll() { runCheck(.manual) }

    @objc private func refreshRule(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { @MainActor in
            refreshingRule = id
            await engine.refresh(checkID: id)
            refreshingRule = nil
            updateStatusItem()
        }
    }
    @objc private func showReportWindow() { report.show() }
    @objc private func toggleNetwork() { settings.onNetworkChange.toggle() }
    @objc private func toggleWake() { settings.onWake.toggle() }
    @objc private func toggleUnlock() { settings.onUnlock.toggle() }
    @objc private func toggleLaunch() { settings.onLaunch.toggle() }
    @objc private func toggleLogin() { settings.launchAtLogin.toggle() }
    @objc private func togglePeriodic() { settings.periodic.toggle() }
    @objc private func installAvailableUpdate() {
        guard let r = availableRelease else { return }
        if r.isInstallable { installUpdate(r) } else { NSWorkspace.shared.open(r.url) }
    }
    @objc private func unsnooze() { settings.snoozedUntil = nil }
    @objc private func toggleOfferBlocking() { settings.offerBlocking.toggle() }
    @objc private func blockAll() { performBlock() }
    @objc private func unblockAll() { performUnblock() }

    @objc private func toggleBlockService(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let s = blocker.services.first(where: { $0.id == id }) else { return }
        settings.setSelected(s, !settings.isSelected(s))
    }

    /// Blocks the checked services. The system shows its administrator prompt.
    private func performBlock() {
        let services = selectedServices
        guard !services.isEmpty else { return }
        do {
            try blocker.block(services)
            updateStatusItem()
            notifyDone("AI Services Blocked",
                       "\(Blocker.list(services.map(\.name))) can no longer be reached from this Mac. Apps that are already connected may keep working until you quit and reopen them.")
        } catch is CancellationError {
        } catch {
            showError("Couldn’t Block AI Services", error)
        }
    }

    private func performUnblock() {
        do {
            try blocker.unblock()
            updateStatusItem()
            notifyDone("AI Services Unblocked", "HopperSafe removed its entries from /etc/hosts and its firewall rules.")
        } catch is CancellationError {
        } catch {
            showError("Couldn’t Unblock AI Services", error)
        }
    }

    private func notifyDone(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Checks GitHub for a newer release and offers to install it (verified, with automatic rollback;
    /// see AppUpdater).
    @objc private func checkForUpdates() {
        checkingUpdates = true
        Task { @MainActor in
            let status = await UpdateStatus.fetch()
            checkingUpdates = false
            if !status.failed { availableRelease = status.release }
            presentUpdateAlert(status)
        }
    }

    /// "Update Available" (install, release notes, later), "You're Up to Date", or the lookup error.
    private func presentUpdateAlert(_ status: UpdateStatus) {
        let alert = NSAlert()
        alert.informativeText = status.message
        var actions: [() -> Void] = []
        if let r = status.release {
            alert.messageText = "Update Available"
            if r.isInstallable {
                alert.informativeText += "\n\nThe update is checked against the HopperSafe release key and tested before it replaces this app. If it doesn’t start, this version is restored."
                alert.addButton(withTitle: "Install and Relaunch")
                actions.append { [weak self] in self?.installUpdate(r) }
                alert.addButton(withTitle: "Release Notes…")
                actions.append { NSWorkspace.shared.open(r.url) }
            } else {
                alert.informativeText += "\n\nThis release can’t be installed from the app. Download it from the release page."
                alert.addButton(withTitle: "Download…")
                actions.append { NSWorkspace.shared.open(r.url) }
            }
            alert.addButton(withTitle: "Later")
        } else if status.failed {
            alert.messageText = "Couldn’t Check for Updates"
            alert.addButton(withTitle: "OK")
        } else {
            alert.messageText = "You’re Up to Date"
            alert.addButton(withTitle: "OK")
            actions.append {}
        }
        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if actions.indices.contains(index) { actions[index]() }
    }

    private func installUpdate(_ release: ReleaseInfo) {
        installingUpdate = true
        updateStatusItem()
        Task { @MainActor in
            do {
                try await AppUpdater.install(release)      // quits the app on success
            } catch {
                installingUpdate = false
                showError("Couldn’t Install HopperSafe \(release.version)", error)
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
