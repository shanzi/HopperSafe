import CryptoKit
import Foundation

/// Runs one check script with /bin/sh and parses its `key=value` output.
///
/// Script protocol (stdout, one per line):
///   score=<0..1>     required unless error= is given
///   detail=<text>    optional, may repeat (joined with "; ")
///   error=<text>     the check could not run; it is excluded from the score
enum ScriptRunner {
    static func run(_ def: CheckDefinition, in directory: URL) async -> CheckResult {
        let start = Date()
        var result = CheckResult(id: def.id, name: def.name, weight: def.weight,
                                 score: 0, detail: "", error: nil, duration: 0)
        let url = directory.appendingPathComponent(def.script)

        guard FileManager.default.fileExists(atPath: url.path) else {
            result.error = "Script not found: \(def.script)"
            return result
        }
        if let expected = def.sha256?.lowercased() {
            guard let data = try? Data(contentsOf: url), sha256Hex(data) == expected else {
                result.error = "Checksum mismatch, refusing to run"
                return result
            }
        }

        let (output, status, timedOut) = await execute(url, timeout: def.timeout ?? 8)
        result.duration = Date().timeIntervalSince(start)
        if timedOut {
            result.error = "Timed out"
            return result
        }

        var details: [String] = []
        var gotScore = false
        for line in output.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "score":
                if let v = Double(value) { result.score = min(max(v, 0), 1); gotScore = true }
            case "detail": details.append(value)
            case "error": result.error = value
            default: break
            }
        }
        result.detail = details.joined(separator: "; ")
        if result.error == nil && !gotScore {
            result.error = status == 0 ? "No score reported" : "Exited with status \(status)"
        }
        return result
    }

    private static func execute(_ script: URL, timeout: TimeInterval) async -> (String, Int32, Bool) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = [script.path]
                p.currentDirectoryURL = script.deletingLastPathComponent()
                var env = ProcessInfo.processInfo.environment
                // GUI apps get a minimal PATH; add the usual tool locations.
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                    + (env["PATH"].map { ":" + $0 } ?? "")
                env["HOPPERSAFE"] = "1"
                p.environment = env
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice

                do { try p.run() } catch {
                    cont.resume(returning: ("error=\(error.localizedDescription)", -1, false))
                    return
                }
                let timedOut = Flag()
                let killer = DispatchWorkItem {
                    if p.isRunning { timedOut.set(); p.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                killer.cancel()
                cont.resume(returning: (String(decoding: data, as: UTF8.self), p.terminationStatus, timedOut.value))
            }
        }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _v = false
    func set() { lock.lock(); _v = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return _v }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
