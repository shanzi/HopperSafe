# HopperSafe checks

HopperSafe is a menu bar app. It runs small shell scripts that look for signs that AI services
(Claude, ChatGPT, …) may treat this Mac as an unsupported region or a relayed connection.
It combines their results into a 0–100 risk score and shows a popup when the score is risky.
The approach follows claudeflag.com: everything runs locally and only reads settings.

## Build and run

```sh
scripts/build-app.sh             # -> build/HopperSafe.app (ad-hoc signed)
scripts/build-app.sh --install   # also copies it to /Applications and starts it
swift run HopperSafe --check --all            # one-shot report in the terminal
swift run HopperSafe --check-updates          # compare the app version with the latest GitHub release
build/HopperSafe.app/Contents/MacOS/HopperSafe --self-test   # verify a built bundle (rules, hashes, blocklist, key)
python3 scripts/update-manifest.py            # refresh sha256 + bump version after editing a check
scripts/make-icon.sh                          # rebuild Resources/AppIcon.icns after editing Resources/AppIcon.svg
swift run HopperSafe --check --html out.html  # also write the report page as HTML
open build/HopperSafe.app --args --show-report  # start with the report window open
```

## Menu and report window

```
HopperSafe
● Risk: Low (18/100)  ▸               Refresh All                        ⌘R
                                      Show Report…
                                      ──
                                      Preferred Languages        ⚠︎   (all rules, sorted by score; click one to
                                      System Time Zone           ○    run it again, hover for details; "Off" if
                                      …                                turned off in Settings)
                                      ──
                                      Last Checked: Today at 16:50 (Network Change)
                                      Next Check: Today at 17:20     (when periodic checks are on)
11 Checks · 7 Passed · 4 Risks
Blocking 2 Services · 39 Domains · 3 IP Ranges     (or "No AI Services Blocked")
Automatic Checks ▸
AI Service Blocker ▸                 ✓ Anthropic (Claude)       Blocked   (checked = included in Block All…)
                                      ✓ OpenAI (ChatGPT, Codex)  Blocked
                                        xAI (Grok)
                                      Block All…
                                      Unblock All…
                                      ✓ Offer to Block When at Risk
Settings…                        ⌘,
Check for Updates…
Install Version 0.3.1            (only when a newer release was found)
Quit HopperSafe                  ⌘Q
```

- The Risk submenu lists every rule from the bundled manifest with its result. Click a rule to run just that rule again (the score is recomputed with the other rules' last results); hover to see its description and what was found. Rules are turned on and off in Settings.
- The report window is a web view. It lists every check, including ones that are off, with what was found,
  what the check means (`description`), how to lower it (`advice`, shown for flagged checks only), points, weight and run time.
  It updates while checks run and has **Check Again** and **Settings…** buttons. **Refresh All** (⌘R) re-runs all checks without opening it.
- Automatic checks that cross the warning threshold warn with the top risks: as a notification (buttons
  **Block AI Services…**, **Show Report**, **Snooze 4 Hours**) or, if notifications are off or not allowed, as a popup.
- **Notifications** (Settings → Notifications, each on by default; allow HopperSafe in System Settings → Notifications):
  - the result of **Refresh All** or a single-rule refresh;
  - what changed after an automatic check (risk level, rules newly flagged or cleared), unless it also warned;
  - warnings, and the offer to unblock once the risk is gone;
  - a newly found HopperSafe release (once per version), with **Install and Relaunch**.
  Clicking a notification opens the report (or installs, for a release).
  If notifications only collect in Notification Center without a banner, macOS is holding banners back for every app
  (a Focus mode, or screen sharing/mirroring with "Allow notifications when mirroring or sharing the display" off).
  `HopperSafe --notification-status` shows the permission HopperSafe has; `--test-notification` posts a test.
- Menu bar icon: outline shield with a check when low; orange shield with a white ! at medium; red warning
  triangle with a white ! at high. While the blocker is on, medium and high show a quieter outline shield with ✕
  (orange or red).
- The AI Service Blocker submenu is built from `blocklist.json`; see below.
- `HopperSafe --dump-menu` prints the menu as text (for debugging).

`--check` exits with 0 (low), 1 (medium) or 2 (high).

## AI service blocking

When the environment looks risky, HopperSafe can stop this Mac from reaching AI services at all, so a
stray request from an unsupported region never reaches the account. It is a Mac-wide switch, not a per-app rule.

- **Services** come from `rules/blocklist.json` (Anthropic, OpenAI, Google Gemini, xAI, GitHub Copilot, Cursor,
  Perplexity). It ships inside the app with the detection rules and is listed in `manifest.json` with a sha256.
  Anthropic, OpenAI and Gemini are checked by default.
- **Block All…** blocks every checked service. It asks for an administrator password (system prompt) and then:
  - adds `0.0.0.0` / `::` entries for each domain to `/etc/hosts` between `# BEGIN HopperSafe` and `# END HopperSafe`
    (the first time, the original is saved as `/etc/hosts.hoppersafe-backup`);
  - for services that own their IP ranges (only Anthropic: 160.79.104.0/23, 153.61.224.0/22, 2607:6bc0::/48), loads a
    pf table into the `com.apple/hoppersafe` anchor, which the stock `/etc/pf.conf` already evaluates, enables pf with a
    reference token and kills open connections to those ranges. Services behind shared Cloudflare/Google/Azure
    addresses are blocked by domain only, because blocking those IPs would break unrelated sites;
  - flushes the DNS cache.
- **Unblock All…** removes the hosts block and the pf anchor and releases the pf token.
- **Offer to Block When at Risk**: the warning popup gets a **Block AI Services…** button for checked services that
  aren't blocked yet. When a later automatic check finds the environment safe again, HopperSafe offers **Unblock All…**.
- Limits: the hosts block survives restarts but the pf rules don't (the menu then counts domains only; choose
  Block All… again). Apps that are already connected keep their connection until they reconnect or restart.
  Browsers with their own DNS-over-HTTPS and apps that connect to raw IPs bypass `/etc/hosts`. Wildcard subdomains
  (`*.claudeusercontent.com`, `*.oaistatsig.com`) can't be listed in a hosts file.
- **Risk while blocked:** the shown risk (menu, menu bar score, report, warnings) is the environment score minus
  `riskReduction` points from `blocklist.json` (default 30), e.g. 72 → 42 (Medium). The Risk submenu shows the
  environment score and the reduction. Whether the risk is really gone (the unblock offer) is always decided
  on the environment score, so blocking never triggers its own unblock offer.
- `HopperSafe --block-plan [service-id …]` prints the exact root script Block All… would run, without running it.

## Scoring

- Each script reports `score` between 0 and 1. The total is `round(100 × Σ weight·score / Σ weight)`,
  counted over the checks that ran. Checks that fail are left out.
- A signal counts as a **hit** at 0.25 or more.
- Levels: **Low 0–30**, **Medium 31–60**, **High 61–100**.

| Check | Weight | Looks at |
|---|---|---|
| timezone | 25 | `/etc/localtime`, `TZ`; China zones = 1, HK/Macau = 0.6, other UTC+8 = 0.3 |
| language | 20 | `AppleLanguages` order, `LANG`/`LC_ALL` (also in shell rc files) |
| base_url | 15 | `ANTHROPIC_BASE_URL` in env, launchd, `~/.claude/settings*.json`, rc files (host only) |
| region | 10 | `AppleLocale` `*_CN` |
| input_methods | 10 | Enabled Pinyin/Wubi/Sogou/WeType/… input sources |
| proxy | 5 | `scutil --proxy`, `*_proxy` env, git proxy, running Clash/V2Ray/Surge/… |
| dns | 5 | China public resolvers, Clash fake-IP DNS (198.18.x) |
| registries | 5 | npm/yarn/pip/uv/conda/cargo/go/Homebrew China mirrors |
| fonts | 3 | User-installed Simplified Chinese fonts (macOS's own fonts are ignored) |
| apps | 2 | WeChat, QQ, DingTalk, Feishu, … |
| ip_geo | 20 | Public IP country/ASN/time zone via ipinfo.io. **This is the only check that sends a network request**; turn it off under Checks if you don't want that |

## Automatic triggers (Settings or the menu's Automatic Checks submenu)

- Network change (`NWPathMonitor`; waits 5 s for DHCP/VPN to settle)
- Wake from sleep (15 s delay) and, optionally, screen unlock
- App launch, plus **Launch at login** (`SMAppService`; works best from /Applications)
- Every N minutes (default 30)

Events that arrive close together are merged into one run. Automatic runs only show a popup when the level
reaches the threshold (Medium by default) and is new, worse, or 10 or more points higher than the last warning.
You can switch this to "every run", or snooze warnings for 4 hours.
A manual refresh (Refresh All or a single rule) never shows a popup: the result appears in the menu (and in the report window, if open).

## Script protocol

A check is a POSIX `sh` script. It prints lines like these to stdout:

```
score=0.8              # required, 0..1
detail=Asia/Shanghai   # optional, may repeat
error=why it failed    # optional; the check is then left out of the score
```

The default timeout is 8 s and can be changed per check with `timeout`. `PATH` includes Homebrew,
and `HOPPERSAFE=1` is set.

## Detection rules ship with the app

The check scripts, `manifest.json` and `blocklist.json` in [`rules/`](../rules) are copied into the app bundle
(`Contents/Resources/rules`) at build time. **The app never downloads or runs rules from the network.** Rules change
only when the whole app is updated, together with the code that runs them, so a compromised repo, CDN or update URL
can't inject a script on its own. The sha256 of every script is still checked before each run.

- The Risk submenu, Settings and the report page are built from the bundled manifest.
  New checks are on unless they set `"enabledByDefault": false`.
- Versions 0.1.x and 0.2.0 downloaded rules from `checks/manifest.json` on GitHub. That file is now frozen at rules
  version 5 (which they already have), so they report "up to date" and never fetch another script.
  Newer versions delete any rules those versions downloaded into `~/Library/Application Support/HopperSafe/checks`.
  Do not edit `checks/`.

### Changing a check

1. Edit or add a script in `rules/` and its entry in `rules/manifest.json` (`id`, `name`, `weight`, `script`,
   `description`, `advice`, and optionally `network`, `timeout`, `enabledByDefault`).
2. `python3 scripts/update-manifest.py` refreshes the sha256 hashes (scripts and blocklist) and bumps `version`.
3. Commit, then ship it in the next app release.

`scripts/build-app.sh` refuses to build if the hashes in the manifest are stale.

Manifest entry example:

```json
{ "id": "timezone", "name": "System time zone", "weight": 25,
  "script": "timezone.sh",
  "sha256": "<filled in by update-manifest.py>",
  "description": "What the check looks at (shown in the report and Settings)",
  "advice": "How to lower this signal (shown when flagged)" }
```

## App updates and releases

**Check for Updates…** compares the app version with the latest **GitHub Release**
(`api.github.com/repos/shanzi/HopperSafe/releases/latest`; drafts and pre-releases are ignored).
For a newer, signed release it offers **Install and Relaunch**:

1. Downloads `HopperSafe-X.zip` and `HopperSafe-X.zip.sig` and checks the **Ed25519 signature** against the public key
   built into the app (`Sources/HopperSafe/UpdateKey.swift`). A corrupted or tampered zip is rejected before unpacking.
2. Unpacks it and checks the bundle id, that its version equals the release's and is newer than the running one
   (no downgrade by replaying an old signed zip), and its code signature (`codesign --verify --deep --strict`).
3. Runs the new app's `--self-test` (rules load, every script and blocklist hash matches, blocklist valid, update key present).
4. Quits, and a helper swaps the bundles and opens the new version. If it doesn't report a successful launch within 30 seconds,
   the helper restores the old app and reopens it with an "Update Rolled Back" notice (log: `.../HopperSafe/update.log`).

**Automatically check for app updates** (Settings → Automatic checks, on by default): before each check, HopperSafe
asks GitHub for the latest release in the background; the check never waits for it. A newer version adds
**Install Version X** below Check for Updates… in the menu (it verifies, installs and relaunches as above). If the
lookup fails (offline, GitHub down, rate limit), nothing is shown and the menu stays as it was.

There is no way to go back to an older version from the app: only newer, signed releases install. A version that
doesn't start is rolled back automatically during the update; anything else is fixed by releasing a newer version.
Releases without a `.sig` (0.2.0 and earlier) can only be downloaded from the release page.

Releasing is described in [RELEASING.md](RELEASING.md).
