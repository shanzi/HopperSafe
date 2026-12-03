/// Ed25519 public key for verifying release zips (see scripts/release-key.swift and docs/RELEASING.md).
/// The private key lives outside the repo at ~/.config/hoppersafe/release-signing.key.
/// Changing this key means older installs can no longer verify new releases.
enum UpdateKey {
    static let publicKeyBase64 = "jJFHNXLdakIl8qSQpU24H6QeahR2gr+dmWy1VE2hGPk="
}
