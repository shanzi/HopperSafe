import AppKit

// CLI:
//   HopperSafe --check [--all] [--html out.html]   run once, print a report, exit 0 low / 1 medium / 2 high
//   HopperSafe --update [manifest-url]             fetch the latest checks (default: saved update URL)
// Without arguments it starts the menu bar app.
let args = CommandLine.arguments

if let i = args.firstIndex(of: "--update") {
    Task { @MainActor in
        if i + 1 < args.count, !args[i + 1].hasPrefix("--") { AppSettings.shared.updateURL = args[i + 1] }
        do {
            try await CheckEngine.shared.updateChecks()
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
