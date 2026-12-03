// Ed25519 signing for HopperSafe releases (CryptoKit, no dependencies).
//
//   swift scripts/release-key.swift generate <private-key-file>     create a key, print the public key
//   swift scripts/release-key.swift public   <private-key-file>     print the public key of a key file
//   swift scripts/release-key.swift sign     <private-key-file> <file>          print a base64 signature
//   swift scripts/release-key.swift verify   <public-key-b64> <file> <sig-file>  exit 0 if valid
//
// The private key file holds the base64 raw key and must stay private (mode 600, never committed).
// The app embeds the public key (Sources/HopperSafe/UpdateKey.swift) and only installs updates whose
// zip carries a valid signature from it.
import CryptoKit
import Foundation

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(1)
}

func readKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("Cannot read private key at \(path)") }
    return key
}

let a = CommandLine.arguments
guard a.count >= 3 else { fail("usage: release-key.swift generate|public|sign|verify …") }

switch a[1] {
case "generate":
    let path = a[2]
    if FileManager.default.fileExists(atPath: path) { fail("\(path) already exists; refusing to overwrite a signing key") }
    let key = Curve25519.Signing.PrivateKey()
    let dir = (path as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard FileManager.default.createFile(atPath: path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                         attributes: [.posixPermissions: 0o600]) else { fail("Cannot write \(path)") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public":
    print(readKey(a[2]).publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard a.count >= 4, let data = FileManager.default.contents(atPath: a[3]) else { fail("Cannot read \(a.count >= 4 ? a[3] : "file")") }
    print(try readKey(a[2]).signature(for: data).base64EncodedString())
case "verify":
    guard a.count >= 5,
          let pub = Data(base64Encoded: a[2]).flatMap({ try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }),
          let data = FileManager.default.contents(atPath: a[3]),
          let sigText = try? String(contentsOfFile: a[4], encoding: .utf8),
          let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)) else { fail("Bad arguments") }
    guard pub.isValidSignature(sig, for: data) else { fail("INVALID signature for \(a[3])") }
    print("Signature OK")
default:
    fail("Unknown command \(a[1])")
}
