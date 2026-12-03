import AppKit
import CryptoKit
import Foundation

enum UpdateError: LocalizedError {
    case notInstallable(String)
    case verification(String)
    case install(String)

    var errorDescription: String? {
        switch self {
        case .notInstallable(let m), .verification(let m), .install(let m): m
        }
    }
}

/// Installs a whole new app bundle (code and detection rules together) with these safeguards:
///
/// 1. The zip must carry a valid Ed25519 signature from the release key embedded in this app
///    (`UpdateKey`), so a corrupted or tampered download is rejected before it is even unpacked.
/// 2. The unpacked app must have this app's bundle id, exactly the release's version (which must be
///    newer, so an old signed zip can't be replayed as a downgrade) and a valid code signature.
/// 3. The new app's own `--self-test` must pass (rules load, every script hash matches, blocklist is
///    valid, update key is present) before anything is replaced.
/// 4. The current app is copied to Application Support/HopperSafe/Previous for a manual revert.
/// 5. A helper swaps the bundles after this app quits and waits for the new version to report a
///    successful launch. If it doesn't within 30 seconds, the helper restores the old app and reopens it.
@MainActor
enum AppUpdater {
    static let maxDownloadBytes = 60 * 1024 * 1024

    static var backupURL: URL {
        CheckStore.appSupport.appendingPathComponent("Previous", isDirectory: true)
            .appendingPathComponent("HopperSafe.app", isDirectory: true)
    }
    /// The new app writes its version here once it has started properly.
    static var launchMarker: URL { CheckStore.appSupport.appendingPathComponent("launched-version") }

    /// Version of the backup kept from the last update, if any.
    static var previousVersion: String? {
        Bundle(url: backupURL)?.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// Called by every launch of the app: tells a waiting update helper that this version started.
    static func markLaunched() {
        try? Data((AppUpdates.currentVersion + "\n").utf8).write(to: launchMarker, options: .atomic)
    }

    // MARK: - Install

    /// Downloads, verifies and stages `release`, then hands over to the swap helper and quits.
    static func install(_ release: ReleaseInfo) async throws {
        guard let zipURL = release.zipURL, let sigURL = release.signatureURL else {
            throw UpdateError.notInstallable("This release has no signed package. Download it from the release page instead.")
        }
        let zipData = try await download(zipURL)
        let sigText = String(decoding: try await download(sigURL), as: UTF8.self)
        try installVerified(zipData: zipData, signature: sigText, version: release.version)
        NSApp.terminate(nil)
    }

    /// Everything after the download (also used by `--install-local-update` for testing).
    /// On success the swap helper is waiting for this process to exit.
    static func installVerified(zipData: Data, signature sigText: String, version: String) throws {
        let current = Bundle.main.bundleURL
        guard current.pathExtension == "app" else {
            throw UpdateError.install("Updates can only be installed into a built HopperSafe.app.")
        }
        guard FileManager.default.isWritableFile(atPath: current.deletingLastPathComponent().path) else {
            throw UpdateError.install("HopperSafe can’t write to \(current.deletingLastPathComponent().path). Download the update and replace the app yourself.")
        }
        let staging = CheckStore.appSupport.appendingPathComponent("Update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var handedOver = false
        defer { if !handedOver { try? FileManager.default.removeItem(at: staging) } }

        // 1. Signature over the exact zip bytes.
        try verifySignature(zipData, signatureBase64: sigText)

        // 2. Unpack and inspect.
        let zipFile = staging.appendingPathComponent("update.zip")
        try zipData.write(to: zipFile)
        try run("/usr/bin/ditto", ["-x", "-k", zipFile.path, staging.path])
        let newApp = staging.appendingPathComponent("HopperSafe.app", isDirectory: true)
        try verifyBundle(newApp, expectedVersion: version)

        // 3. The new app checks itself.
        try run(newApp.appendingPathComponent("Contents/MacOS/HopperSafe").path, ["--self-test"], timeout: 30)

        // 4. Keep the current app for a manual revert.
        try backUpCurrent(current)

        // 5. Swap after quitting; roll back if the new version doesn't start.
        try startSwapHelper(current: current, replacement: newApp, version: version, staging: staging)
        handedOver = true
    }

    /// Puts the backup from the last update back in place (same helper, same launch check).
    static func revertToPrevious() throws {
        let current = Bundle.main.bundleURL
        guard current.pathExtension == "app", let version = previousVersion else {
            throw UpdateError.install("There is no previous version to revert to.")
        }
        let staging = CheckStore.appSupport.appendingPathComponent("Revert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let copy = staging.appendingPathComponent("HopperSafe.app", isDirectory: true)
        try run("/usr/bin/ditto", [backupURL.path, copy.path])
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", copy.path])
        try startSwapHelper(current: current, replacement: copy, version: version, staging: staging)
        NSApp.terminate(nil)
    }

    // MARK: - Checks

    static func verifySignature(_ data: Data, signatureBase64: String) throws {
        guard let keyData = Data(base64Encoded: UpdateKey.publicKeyBase64),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            throw UpdateError.verification("This copy of HopperSafe has no valid update key.")
        }
        guard let sig = Data(base64Encoded: signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.isValidSignature(sig, for: data) else {
            throw UpdateError.verification("The downloaded update is not signed by the HopperSafe release key. It may be corrupted or tampered with, so it was not installed.")
        }
    }

    static func verifyBundle(_ app: URL, expectedVersion: String) throws {
        guard let info = Bundle(url: app)?.infoDictionary else {
            throw UpdateError.verification("The update doesn’t contain HopperSafe.app.")
        }
        let id = info["CFBundleIdentifier"] as? String
        guard id == Bundle.main.bundleIdentifier else {
            throw UpdateError.verification("The update has the wrong bundle identifier (\(id ?? "none")).")
        }
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        guard version == expectedVersion else {
            throw UpdateError.verification("The update’s version (\(version)) doesn’t match the release (\(expectedVersion)).")
        }
        guard AppUpdates.isNewer(version, than: AppUpdates.currentVersion) else {
            throw UpdateError.verification("The update (\(version)) is not newer than this version (\(AppUpdates.currentVersion)).")
        }
        do {
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        } catch {
            throw UpdateError.verification("The update’s code signature is invalid: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private static func download(_ url: URL) async throws -> Data {
        guard url.scheme == "https" else { throw UpdateError.install("Refusing non-https download \(url)") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.setValue("HopperSafe", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw StoreError.http(http.statusCode, url.absoluteString)
        }
        guard data.count <= maxDownloadBytes else { throw UpdateError.install("The download is unexpectedly large.") }
        return data
    }

    private static func backUpCurrent(_ current: URL) throws {
        let fm = FileManager.default
        let dir = backupURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent("HopperSafe-\(UUID().uuidString).app")
        try run("/usr/bin/ditto", [current.path, tmp.path])
        if fm.fileExists(atPath: backupURL.path) { try fm.removeItem(at: backupURL) }
        try fm.moveItem(at: tmp, to: backupURL)
    }

    /// Writes the swap script into `staging` and starts it detached, so it outlives this process.
    private static func startSwapHelper(current: URL, replacement: URL, version: String, staging: URL) throws {
        let script = staging.appendingPathComponent("swap.sh")
        try swapScript.write(to: script, atomically: true, encoding: .utf8)
        let log = CheckStore.appSupport.appendingPathComponent("update.log")
        try? FileManager.default.removeItem(at: launchMarker)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "nohup /bin/sh \"$0\" \"$@\" >>\"$LOG\" 2>&1 &",
                       script.path, String(getpid()), current.path, replacement.path, launchMarker.path,
                       version, AppUpdates.currentVersion, staging.path]
        p.environment = ["LOG": log.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        try p.run()
        p.waitUntilExit()
    }

    /// $1 pid  $2 current app  $3 replacement app  $4 launch marker  $5 new version  $6 old version  $7 staging dir
    private static let swapScript = """
    #!/bin/sh
    PID=$1; CUR=$2; NEW=$3; MARK=$4; NEWV=$5; OLDV=$6; STAGE=$7
    OLD="$CUR.previous-$$"
    echo "$(date) update $OLDV -> $NEWV"
    i=0; while kill -0 "$PID" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done
    if ! mv "$CUR" "$OLD"; then echo "cannot move current app"; open "$CUR"; exit 1; fi
    if ! mv "$NEW" "$CUR"; then echo "cannot move new app, restoring"; mv "$OLD" "$CUR"; open "$CUR"; exit 1; fi
    open "$CUR"
    i=0
    while [ $i -lt 60 ]; do
      if [ "$(cat "$MARK" 2>/dev/null)" = "$NEWV" ]; then
        echo "$(date) $NEWV started; done"; rm -rf "$OLD" "$STAGE"; exit 0
      fi
      sleep 0.5; i=$((i+1))
    done
    echo "$(date) $NEWV did not start; rolling back to $OLDV"
    pkill -f "$CUR/Contents/MacOS/HopperSafe"; sleep 1
    rm -rf "$CUR"; mv "$OLD" "$CUR"; rm -rf "$STAGE"
    open "$CUR" --args --update-failed "$NEWV"
    exit 1
    """

    /// Runs a tool and throws its output if it fails or doesn't finish within `timeout` seconds.
    @discardableResult
    static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 120) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning {
            p.terminate()
            throw UpdateError.verification("\((tool as NSString).lastPathComponent) timed out")
        }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw UpdateError.verification("\((tool as NSString).lastPathComponent) failed: \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return out
    }
}

/// `HopperSafe --self-test`: run by the updater on a freshly unpacked app (and by the release script)
/// before it is installed. Uses only the bundle it runs from; changes nothing.
enum SelfTest {
    static func run() -> [String] {
        var problems: [String] = []
        do {
            let loaded = try CheckStore.loadActive()
            if loaded.manifest.checks.isEmpty { problems.append("manifest has no checks") }
            for c in loaded.manifest.checks {
                let file = loaded.directory.appendingPathComponent(c.script)
                guard let data = FileManager.default.contents(atPath: file.path) else {
                    problems.append("missing script \(c.script)"); continue
                }
                guard let sha = c.sha256 else { problems.append("\(c.id) has no sha256"); continue }
                if sha256Hex(data) != sha.lowercased() { problems.append("\(c.id) script hash mismatch") }
            }
            let blFile = loaded.directory.appendingPathComponent("blocklist.json")
            if let ref = loaded.manifest.blocklist {
                guard let data = FileManager.default.contents(atPath: blFile.path) else {
                    problems.append("missing blocklist.json"); return problems
                }
                if sha256Hex(data) != ref.sha256.lowercased() { problems.append("blocklist hash mismatch") }
                do {
                    let list = try JSONDecoder().decode(Blocklist.self, from: data)
                    try MainActor.assumeIsolated { try Blocker.validate(list.services) }
                } catch { problems.append("blocklist invalid: \(error.localizedDescription)") }
            }
        } catch {
            problems.append(error.localizedDescription)
        }
        if Data(base64Encoded: UpdateKey.publicKeyBase64).flatMap({ try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }) == nil {
            problems.append("update key missing or invalid")
        }
        return problems
    }
}
