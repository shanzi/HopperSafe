import AppKit
import UserNotifications

// CLI:
//   HopperSafe --check [--all] [--html out.html]   run once, print a report, exit 0 low / 1 medium / 2 high
//   HopperSafe --check-updates                     compare the app version with the latest GitHub release
//   HopperSafe --refresh-rule <id>                 re-run one rule and re-score (like clicking it in the menu)
//   HopperSafe --notification-status | --test-notification   notification permission / delivered list, or post a test
//   HopperSafe --self-test                         verify this bundle's rules, hashes, blocklist and update key
//   HopperSafe --block-plan [service-id …]          print the root script Block All… would run (runs nothing)
// Without arguments it starts the menu bar app.
let args = CommandLine.arguments

if args.contains("--self-test") {          // run by the updater and release script on a new build
    let problems = SelfTest.run()
    if problems.isEmpty {
        print("Self-test passed: HopperSafe \(AppUpdates.currentVersion)")
        exit(0)
    }
    FileHandle.standardError.write(Data(("Self-test failed:\n" + problems.map { "  - " + $0 }.joined(separator: "\n") + "\n").utf8))
    exit(1)
}

if let i = args.firstIndex(of: "--install-local-update"), i + 3 < args.count {   // testing: <zip> <sig> <version>
    MainActor.assumeIsolated {
        do {
            let zip = try Data(contentsOf: URL(fileURLWithPath: args[i + 1]))
            let sig = try String(contentsOfFile: args[i + 2], encoding: .utf8)
            try AppUpdater.installVerified(zipData: zip, signature: sig, version: args[i + 3])
            print("Verified and staged; the swap helper takes over when this process exits.")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Not installed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}

if args.contains("--check-updates") {      // same check as the "Check for Updates…" menu item
    Task { @MainActor in
        let s = await UpdateStatus.fetch()
        print(s.message)
        if let r = s.release {
            print("Release: \(r.url)")
            print(r.isInstallable ? "Signed package: \(r.zipURL!)" : "No signed package (install from the release page)")
        }
        exit(s.release != nil ? 1 : 0)
    }
    dispatchMain()
}

if let i = args.firstIndex(of: "--block-plan") {
    MainActor.assumeIsolated {
        let blocker = Blocker.shared
        let ids = Set(args[(i + 1)...].filter { !$0.hasPrefix("--") })
        let services = blocker.services.filter { ids.isEmpty ? AppSettings.shared.isSelected($0) : ids.contains($0.id) }
        do {
            try Blocker.validate(blocker.services)
            print("# Blocklist: \(blocker.services.count) services, all entries valid")
            print("# Currently blocked: \(blocker.blockedServices.sorted().joined(separator: ", ").isEmpty ? "nothing" : blocker.blockedServices.sorted().joined(separator: ", "))")
            print("# Selected: \(services.map(\.id).joined(separator: ", "))\n")
            let ranges = Array(Set(services.flatMap { $0.ipRanges ?? [] })).sorted()
            print(Blocker.blockScript(services, ranges: ranges, oldToken: nil))
        } catch {
            print("Invalid blocklist: \(error.localizedDescription)")
            exit(1)
        }
    }
    exit(0)
}

if args.contains("--notification-status") || args.contains("--test-notification") {   // debug
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { st in
        let status = ["notDetermined", "denied", "authorized", "provisional", "ephemeral"]
        print("authorization: \(st.authorizationStatus.rawValue < status.count ? status[st.authorizationStatus.rawValue] : "\(st.authorizationStatus.rawValue)")")
        print("alert style: \(st.alertStyle.rawValue) (0 none, 1 banner, 2 alert)  alerts: \(st.alertSetting.rawValue)  notification center: \(st.notificationCenterSetting.rawValue)")
        print("sound: \(st.soundSetting.rawValue)  lock screen: \(st.lockScreenSetting.rawValue)  time-sensitive: \(st.timeSensitiveSetting.rawValue)")
        guard args.contains("--test-notification") else {
            center.getDeliveredNotifications { list in
                print("delivered (in Notification Center): \(list.count)")
                for n in list.suffix(8) { print("  \(n.date) \(n.request.content.categoryIdentifier): \(n.request.content.title)") }
                exit(0)
            }
            return
        }
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            print("requestAuthorization: granted=\(granted) error=\(error.map { "\($0)" } ?? "none")")
            let c = UNMutableNotificationContent()
            c.title = "HopperSafe Test"
            c.body = "If you can see this, notifications work."
            center.add(UNNotificationRequest(identifier: "test", content: c, trigger: nil)) { err in
                print("add: \(err.map { "\($0)" } ?? "ok")")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
            }
        }
    }
    dispatchMain()
}

if args.contains("--dump-menu") {          // debug: print the status menu as text (after the release lookup)
    Task { @MainActor in
        func dump(_ menu: NSMenu, _ indent: String) {
            for item in menu.items {
                if item.isSeparatorItem { print(indent + "────────"); continue }
                let title = (item.attributedTitle?.string ?? item.title).replacingOccurrences(of: "\t", with: "  →  ")
                let mark = item.state == .on ? "✓ " : "  "
                let key = item.keyEquivalent.isEmpty ? "" : "   ⌘" + item.keyEquivalent.uppercased()
                let off = item.isEnabled && (item.action != nil || item.hasSubmenu) ? "" : "   (disabled)"
                print(indent + mark + title + (item.hasSubmenu ? "  ▸" : "") + key + off)
                if let sub = item.submenu { dump(sub, indent + "      ") }
            }
        }
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        if AppSettings.shared.checkReleaseBeforeCheck { await delegate.lookUpReleaseNow() }
        let menu = NSMenu()
        delegate.menuNeedsUpdate(menu)
        dump(menu, "")
        exit(0)
    }
    dispatchMain()
}

if let i = args.firstIndex(of: "--refresh-rule"), i + 1 < args.count {   // same as clicking a rule in the menu
    Task { @MainActor in
        let engine = CheckEngine.shared
        let before = engine.latest
        guard let a = await engine.refresh(checkID: args[i + 1]) else {
            FileHandle.standardError.write(Data("Unknown or disabled rule \(args[i + 1])\n".utf8))
            exit(3)
        }
        let r = a.results.first { $0.id == args[i + 1] }!
        print("\(r.name): \(r.error ?? r.detail) (score \(String(format: "%.2f", r.score)))")
        print("Risk \(before.map { "\($0.score)" } ?? "–") → \(a.score)/100, \(a.results.count) results kept")
        exit(0)
    }
    dispatchMain()
}

if args.contains("--check") {
    Task { @MainActor in
        let result = await CheckEngine.shared.run(trigger: .manual)
        if let err = CheckEngine.shared.lastError { FileHandle.standardError.write(Data("\(err)\n".utf8)) }
        guard let a = result else {
            FileHandle.standardError.write(Data("No checks could be loaded\n".utf8))
            exit(3)
        }
        print("\(a.level.label): \(a.score)/100  (\(a.source))")
        print(a.report(includeAll: args.contains("--all")))
        if let h = args.firstIndex(of: "--html"), h + 1 < args.count {
            try? ReportHTML.page(engine: CheckEngine.shared, settings: AppSettings.shared)
                .write(toFile: args[h + 1], atomically: true, encoding: .utf8)
        }
        exit(Int32(a.level.rawValue))
    }
    dispatchMain()
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
    app.run()
}
