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
swift run HopperSafe --update-remote <url>    # download + verify a remote manifest
swift run HopperSafe --check --remote         # run the downloaded remote set
swift run HopperSafe --check --html out.html  # also write the report page as HTML
open build/HopperSafe.app --args --show-report  # start with the report window open
```

## Menu and report window

- The menu shows the score, the time of the last check, and the **top 3 risk signals**. The score line, each risk line and
  **Show All Checks…** open the report window.
- The report window is a web view. It lists every check, including ones that are switched off, with what was found,
  what the check means (`description`), how to lower it (`advice`, shown for flagged checks only), points, weight and run time.
  It updates while checks run and has **Check Again** and **Settings…** buttons. **Check Now** in the menu opens it too.
- Automatic checks that cross the warning threshold still show a popup with the top risks. The popup's **Show Details…** button opens the report window.

`--check` exits with 0 (low), 1 (medium) or 2 (high).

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
| ip_geo | 20 | **Off by default.** Public IP country/ASN via ipinfo.io (sends a network request) |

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

## Remote checks

Settings → Check scripts → Source: **Remote manifest**. Enter an `https://` URL that points to a manifest.json:

```json
{
  "version": 1,
  "name": "My team checks",
  "checks": [
    { "id": "timezone", "name": "Time zone", "weight": 25,
      "script": "timezone.sh",
      "sha256": "<shasum -a 256 timezone.sh>",
      "description": "What the check looks at (shown in the report)",
      "advice": "How to lower this signal (shown when flagged)" }
  ]
}
```

- `script` is resolved relative to the manifest URL (or is an absolute https URL).
- **Every script must have a `sha256`.** It is checked when the script is downloaded and again before each run.
  A script that does not match is refused.
- Downloads go to `~/Library/Application Support/HopperSafe/remote-checks`; a new download replaces the old set in one step.
  When automatic updates are on, the set is refreshed once a day.
- Remote scripts run as your user. Only use manifests you control.
