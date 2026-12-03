import AppKit

// CLI:
//   HopperSafe --check [--all] [--html out.html]   run once, print a report, exit 0 low / 1 medium / 2 high
//   HopperSafe --update [manifest-url]             fetch the latest checks once from a URL (default: saved update URL; a given URL is not saved)
//   HopperSafe --check-updates                     compare app + rules versions with GitHub
//   HopperSafe --block-plan [service-id …]          print the root script Block All… would run (runs nothing)
// Without arguments it starts the menu bar app.
let args = CommandLine.arguments

if let i = args.firstIndex(of: "--update") {
    Task { @MainActor in
        let url = (i + 1 < args.count && !args[i + 1].hasPrefix("--")) ? args[i + 1] : nil   // one-off, not saved
        do {
            try await CheckEngine.shared.updateChecks(from: url)
            print(CheckEngine.shared.updateStatus ?? "")
            if let l = CheckEngine.shared.loaded { print("Active: \(l.origin.label) at \(l.directory.path)") }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Update failed: \(error.localizedDescription)\n".utf8))
            exit(3)
        }
    }
    dispatchMain()
}

if args.contains("--check-updates") {      // same check as the "Check for Updates…" menu item
    Task { @MainActor in
        let s = await UpdateStatus.fetch(updateURL: AppSettings.shared.updateURL,
                                         localRules: CheckEngine.shared.loaded?.manifest.version ?? 0)
        print(s.lines.joined(separator: "\n"))
        if let url = s.releaseURL { print("Release: \(url)") }
        exit(s.hasUpdates ? 1 : 0)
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

if args.contains("--dump-menu") {          // debug: print the status menu as text
    MainActor.assumeIsolated {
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
        let menu = NSMenu()
        delegate.menuNeedsUpdate(menu)
        dump(menu, "")
    }
    exit(0)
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
