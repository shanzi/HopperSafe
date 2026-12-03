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
swift run HopperSafe --update [manifest-url]  # fetch the latest checks now (a given URL is used once, not saved)
swift run HopperSafe --check-updates          # compare app + rules versions with GitHub
python3 scripts/update-manifest.py            # refresh sha256 + bump version after editing a check
swift run HopperSafe --check --html out.html  # also write the report page as HTML
open build/HopperSafe.app --args --show-report  # start with the report window open
```

## Menu and report window

```
HopperSafe
● Risk: Low (18/100)  ▸               Check Now…                         ⌘R
                                      Show Report…
                                      Last Checked: Today at 16:50 (Network Change)
                                      Next Check: Today at 17:20     (when periodic checks are on)
11 Checks · 7 Passed · 4 Risks
Blocking 2 Services · 39 Domains · 3 IP Ranges     (or "No AI Services Blocked")
Detection Rules  ▸                    ✓ Preferred Languages      ⚠︎
                                      ✓ System Time Zone         ○    (sorted by score; click to turn on/off)
                                      Refresh and Check Now…
                                      Version 4 (Bundled)
                                      Last Updated: Today at 16:31
Automatic Checks ▸
AI Service Blocker ▸                 ✓ Anthropic (Claude)       Blocked   (checked = included in Block All…)
                                      ✓ OpenAI (ChatGPT, Codex)  Blocked
                                        xAI (Grok)
                                      Block All…
                                      Unblock All…
                                      ✓ Offer to Block When at Risk
Settings…                        ⌘,
Check for Updates…
Quit HopperSafe                  ⌘Q
```

- The Detection Rules submenu is built from the active manifest. Hover a check to see its description and what was found.
- The report window is a web view. It lists every check, including ones that are off, with what was found,
  what the check means (`description`), how to lower it (`advice`, shown for flagged checks only), points, weight and run time.
  It updates while checks run and has **Check Again** and **Settings…** buttons. **Check Now** opens it too.
- Automatic checks that cross the warning threshold show a popup with the top risks. Its **Show Details…** button opens the report window.
- Menu bar icon: outline shield with a check when low; orange shield with a white ! at medium; red warning
  triangle with a white ! at high. While the blocker is on, medium and high show a quieter outline shield with ✕
  (orange or red).
- The AI Service Blocker submenu is built from `blocklist.json`; see below.
- `HopperSafe --dump-menu` prints the menu as text (for debugging).

`--check` exits with 0 (low), 1 (medium) or 2 (high).

## AI service blocking

When the environment looks risky, HopperSafe can stop this Mac from reaching AI services at all, so a
stray request from an unsupported region never reaches the account. It is a Mac-wide switch, not a per-app rule.

- **Services** come from `checks/blocklist.json` (Anthropic, OpenAI, Google Gemini, xAI, GitHub Copilot, Cursor,
  Perplexity). It ships with the detection rules, is listed in `manifest.json` with a sha256 and updates with them.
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
A manual **Check Now** always shows the full report.

## Script protocol

A check is a POSIX `sh` script. It prints lines like these to stdout:

```
score=0.8              # required, 0..1
detail=Asia/Shanghai   # optional, may repeat
error=why it failed    # optional; the check is then left out of the score
```

The default timeout is 8 s and can be changed per check with `timeout`. `PATH` includes Homebrew,
and `HOPPERSAFE=1` is set.

## Updating the detection rules

The check scripts in this repo (`checks/`) are the single source. The app ships with a copy and updates
itself from GitHub:

- Update URL (default): `https://raw.githubusercontent.com/shanzi/HopperSafe/main/checks/manifest.json`.
  You can change it in Settings → Detection rules.
- **Fetch latest rules:** before every check, once a day (the default), once a week, once a month, or only when asked
  (Settings → Detection rules, **Detection Rules ▸ Refresh and Check Now…** in the menu, which also re-runs the checks, or `--update`).
- If the remote manifest has a higher `version` than the active set, its scripts are downloaded into
  `~/Library/Application Support/HopperSafe/checks`. Scripts whose sha256 has not changed are reused, not downloaded again.
  The whole set is replaced in one step. When a newer app ships with a higher bundled version, the bundled set wins.
- Every script must have a `sha256` in the manifest. It is checked on download and again before each run.
  This catches corrupted or swapped files, but it doesn't prove who published them: the hashes come from the
  same place as the scripts. Only point the update URL at a repo you trust.
- The Settings list, the Checks submenu and the report page are built from the active manifest. Added, removed or
  reworded checks show up after an update with no app change. New checks are on unless they set `"enabledByDefault": false`.

### Publishing a change

1. Edit or add a script in `checks/` and its entry in `checks/manifest.json` (`id`, `name`, `weight`, `script`,
   `description`, `advice`, and optionally `network`, `timeout`, `enabledByDefault`).
2. `python3 scripts/update-manifest.py` refreshes the sha256 hashes and bumps `version`.
3. Commit and push to `main`. Apps pick it up on their next update check (GitHub's raw CDN can lag a few minutes).

`scripts/build-app.sh` refuses to build if the hashes in the manifest are stale.

Manifest entry example:

```json
{ "id": "timezone", "name": "System time zone", "weight": 25,
  "script": "timezone.sh",
  "sha256": "<filled in by update-manifest.py>",
  "description": "What the check looks at (shown in the report and Settings)",
  "advice": "How to lower this signal (shown when flagged)" }
```

## App releases

**Check for Updates…** (under Settings… in the menu) compares:

- the app's `CFBundleShortVersionString` with the latest **GitHub Release**
  (`api.github.com/repos/shanzi/HopperSafe/releases/latest`; drafts and pre-releases are ignored). If a newer one exists,
  **Download…** opens the release page.
- the active detection rules version with the manifest at the update URL. If it's newer, **Refresh Rules and Check**
  downloads the rules and runs a check.

Releases are used instead of plain tags because they carry the zipped app and release notes.

To publish a version (from a clean, pushed `main`):

```sh
scripts/release.sh 0.2.0                 # or: scripts/release.sh 0.2.0 --notes "What changed"
```

The script sets the version in `Resources/Info.plist`, builds and zips the app, commits "Release v0.2.0", pushes,
and runs `gh release create v0.2.0` with the zip attached. The app is ad-hoc signed and not notarized, so on another Mac
the first launch needs **Open Anyway** in System Settings → Privacy & Security.

