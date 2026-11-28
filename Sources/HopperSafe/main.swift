import AppKit

// CLI:
//   HopperSafe --check [--all] [--remote] [--html out.html]   run once, print a report, exit 0 low / 1 medium / 2 high
//   HopperSafe --update-remote <url>        download + verify a remote manifest, then exit
// Without arguments it starts the menu bar app.
let args = CommandLine.arguments

if let i = args.firstIndex(of: "--update-remote") {
    let url = i + 1 < args.count ? args[i + 1] : ""
    Task {
        do {
            let m = try await CheckStore.updateRemote(from: url)
            print("Downloaded \(m.checks.count) checks to \(CheckStore.remoteDirectory.path)")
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
        if args.contains("--remote") { CheckEngine.shared.sourceOverride = .remote }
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
