# Releasing HopperSafe

Every release is the whole app: code and detection rules (`rules/`) together. Apps install it from
**Check for Updates…** only after verifying it (see [CHECKS.md → App updates](CHECKS.md#app-updates-and-releases)).

## The release signing key

Release zips are signed with an Ed25519 key. The app embeds the public key in
`Sources/HopperSafe/UpdateKey.swift` and refuses updates that aren't signed with the matching private key.

- Private key: `~/.config/hoppersafe/release-signing.key` (mode 600, never committed). Override with
  `HOPPERSAFE_SIGNING_KEY=/path/to/key`.
- **Back it up** somewhere safe (a password manager or an encrypted volume). If it's lost, installed apps can't verify
  new releases and every user has to download the next version by hand.
- If it leaks, someone could sign a fake update, but they would still need to publish it as a release of this repo.
  Generate a new key, put the new public key in `UpdateKey.swift`, and release. Apps on the old key then need one
  manual download.

Tool: `swift scripts/release-key.swift generate|public|sign|verify …` (CryptoKit, no dependencies).

## Publishing

From a clean `main` that is in sync with GitHub:

```sh
scripts/release.sh 0.3.0 --notes "What changed"     # or without --notes to use GitHub's generated notes
```

Nothing reaches users until every step passes:

1. **Preflight:** on `main`, clean, in sync, the tag and release don't exist, and the signing key matches `UpdateKey.swift`.
2. **Build:** sets the version in `Resources/Info.plist`, builds `build/HopperSafe.app`, verifies its code signature and
   runs its `--self-test`. A failure here undoes the version bump.
3. **Package:** zips the app, signs the zip, verifies the signature, then unzips a copy and runs `--self-test` on it.
4. **Commit** "Release vX" and push.
5. **Draft:** creates the GitHub release as a draft, pinned to that commit, with `HopperSafe-X.zip` and
   `HopperSafe-X.zip.sig`. Apps never see drafts.
6. **Verify the upload:** downloads both assets from the draft and checks they are byte-identical to the local files and
   correctly signed.
7. **Publish** the draft as the latest release.

If step 6 or 7 fails, the draft stays unpublished. Check it on GitHub, then publish it with
`gh release edit vX --draft=false --latest`, or delete it with `gh release delete vX` and release again.

## If a bad release gets out anyway

- An update that doesn't start is rolled back on each Mac automatically.
- One that starts but misbehaves can't be undone from the app (reverting is deliberately not offered).
  Publish a fixed, higher version; apps see it on their next check and show **Install Version X** in the menu.
  Don't reuse version numbers: apps only install versions newer than their own.
