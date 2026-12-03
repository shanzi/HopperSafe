# HopperSafe

> **App:** this repo now contains a macOS menu bar app that checks this Mac for signals of a "risky" AI-tool
> environment (China time zone/locale/IME, relayed `ANTHROPIC_BASE_URL`, proxies, China DNS/mirrors, …), scores
> them 0–100 and warns with a popup. Checks run automatically on network change, wake, login, and every 30 min.
> When risky, it can offer to block AI services (Claude, ChatGPT/Codex, Gemini, …) Mac-wide via `/etc/hosts` and pf.
> Checks are shell scripts in `rules/`, bundled into the app (never downloaded on their own); the app updates as a whole, with signed and verified releases. Build: `scripts/build-app.sh`. Details, scoring and the check-script protocol: [docs/CHECKS.md](docs/CHECKS.md).
> Layout: `Sources/HopperSafe/` (Swift, AppKit + SwiftUI), `rules/` (bundled scripts, `manifest.json`, `blocklist.json`).

Notes on controlling which apps can run, and where they can connect, on macOS.
Goal: block certain apps from the network (or from running) under certain conditions,
and block specific target domains/IPs.

Compiled from a working session on 2026-11-25 – 11-28. Machine: MacBook Air (Apple Silicon),
free Apple developer account only.

---

## 1. The options at a glance

| Need | Tool | Per-app? | Before it happens? | Free / no signing? |
|---|---|---|---|---|
| Block destination IPs/ranges | `pf` (tables + anchors) | No | Yes | Yes (root) |
| Block domains | `/etc/hosts` | No | Yes (DNS only) | Yes (root) |
| Per-app network allow/deny | LuLu (free) / Little Snitch (paid) | Yes | Yes | Yes (already signed) |
| Per-app network, custom logic | Own Network Extension (`NEFilterDataProvider`) | Yes | Yes, can pause flows | **No** – needs paid Developer Program |
| Stop an app/CLI from running | Santa (`santactl`) | Yes | Yes | Yes (signed, open source) |
| Soft block on a schedule | Screen Time App Limits / Downtime | Yes | Yes | Built in, not scriptable |
| Watch connections | `lsof`, `nettop`, Netiquette, `tcpdump -k` | Yes | No (observe only) | Yes |

Recommended combination: **Santa** for "can't run", **pf tables** for "can't reach these IPs",
**LuLu / Little Snitch** for per-app network rules, switched by one root script.

---

## 2. Built-in macOS pieces

- **Application Firewall** (`socketfilterfw`, System Settings → Network → Firewall): incoming only. Useless for outbound control.
- **pf**: good for IP/range blocking; does not know which app owns a packet; macOS updates may reset `/etc/pf.conf`, so keep rules in your own anchor.

```sh
# /etc/pf.anchors/myblock
table <badhosts> persist file "/etc/pf.blocklist"
block drop out quick to <badhosts>

sudo pfctl -a myblock -f /etc/pf.anchors/myblock -e
sudo pfctl -a myblock -t badhosts -T add 1.2.3.4      # add at runtime
sudo pfctl -k 1.2.3.4                                  # kill existing states to that host
```

- **/etc/hosts**: owned by `root:wheel`, mode 644 → needs `sudo`. Not protected by SIP.
  - Respected by anything using the system resolver (curl, ssh, git, Python, Node, Go, most apps).
  - Bypassed by: `dig`/`nslookup`/`host`, apps with their own DoH (e.g. Firefox TRR), apps connecting to raw IPs, Docker containers.
  - No wildcards; add both `0.0.0.0` and `::` entries.
  - Flush after edits: `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder`
  - Scripted edits: write to a temp file then `mv`; keep your lines between `# BEGIN myblock` / `# END myblock`.

### DNS caching & why DNS blocking leaks
- Not every connection does a DNS lookup: direct IPs, keep-alive / HTTP/2 connection reuse, cached answers.
- Caches: mDNSResponder (TTL-based), per-app caches (Chrome ~1 min, Java), open long-lived connections.
- Editing hosts does **not** affect connections that are already open → restart the app or `pfctl -k`.

---

## 3. Network Extensions (own per-app firewall)

- Language: **Swift** (or Obj-C), Xcode, frameworks `NetworkExtension` + `SystemExtensions`.
- Structure: container app (in `/Applications`) + system extension with an `NEFilterDataProvider`.
- Entitlement `content-filter-provider-systemextension` is **restricted**: requires the paid Apple Developer Program ($99/yr). Free accounts cannot sign it.
  - Workaround (not recommended): disable SIP + AMFI (`amfi_get_out_of_my_way=1`) + `systemextensionsctl developer on`. Lowers whole-system security.
- What a filter sees per flow: source app (`sourceAppIdentifier`, audit token → PID/path/signature), remote endpoint IP:port, `remoteHostname` when available, direction/protocol. Content bytes on request (`filterDataVerdict` → `handleOutboundData`), but HTTPS is ciphertext (only TLS SNI is readable).
- Can **pause** a flow (`.pause()`) and later `resumeFlow(_:with:)` allow/drop — this is how LuLu/Little Snitch prompts work. Keep holds short (app timeouts).
- A filter can only allow / drop / delay. Modifying or decrypting needs a transparent proxy (`NETransparentProxyProvider`) or MITM proxy.
- VPN-type extensions (`packet-tunnel-provider`, `personal-vpn`) also need entitlements.
  Without entitlements: a root process can create a `utun` interface directly (how wireguard-go, OpenVPN, tun2socks work) — but sees only packets, no app identity.
- Reference code: LuLu (GPL) on GitHub `objective-see/LuLu`; Apple sample "Filtering Network Traffic".

### Distributing apps signed with a free account
- Other Macs: Gatekeeper blocks quarantined downloads (no Developer ID / notarization). Users can "Open Anyway" in Privacy & Security, or `xattr -dr com.apple.quarantine App.app`.
- Files without quarantine (scp, built from source, curl) run fine. Restricted entitlements never work.
- Wider distribution needs the paid program.

---

## 4. LuLu

- Free, open source (GPLv3), by Objective-See. Signed and notarized. Install: `brew install --cask lulu` or objective-see.org.
- Per-app rules (whole process or specific endpoint), `*` wildcard, regex for address/domain, rule expiry (permanent / process lifetime / timed), import/export.
- **Profiles** (v4.0+), switched manually from Settings or the menu bar. No CLI, no automatic switching.
- Block/allow lists from local files (reload on change) or URLs (reload daily). Hostname blocking only works for Network.framework / NSURLSession apps — Chrome is IP-only.
- Passive mode and Block mode.
- Workaround for conditional rules: a script rewrites a local block-list file.
- Keeps **rules**, not a connection history. Netiquette (its network monitor) shows live connections only.

Little Snitch (paid) adds automatic profile switching by network — better if per-app conditional switching is needed.

---

## 5. Observing connections without a Network Extension

```sh
sudo lsof -i -P | grep -Ei 'codex|claude'        # sockets per process (root for all processes)
nettop -m tcp -p Claude                          # live per-process bytes, no sudo
nettop -L 1 -m route                             # one CSV snapshot, good for logging
netstat -anv                                     # includes process name/PID
sudo tcpdump -i pktap,all -k -n -Q "pid=1556" udp   # packets tagged with process
```

- Netiquette ≈ `nettop` (NetworkStatistics): bytes per connection, interface, grouped by app, no root.
- `lsof`: file-descriptor view, needs root for others' processes, shows listening/UNIX sockets, scriptable.
- Programmatic: `libproc` (`proc_pidfdinfo` with `PROC_PIDFDSOCKETINFO`).
- Watch-and-react is possible (poll → add IP to pf table or kill app) but racy.

### UDP rows with no remote address
Unconnected UDP sockets (`sendto` per packet): QUIC/HTTP3 on 443, WebRTC/voice (STUN 3478/19302), app DNS (53), mDNS (5353). Use `tcpdump -k` to see real destinations.

### Seeing URLs / hostnames
- Plain HTTP: everything visible (`tcpdump -A`).
- HTTPS: only the hostname via TLS SNI (unless ECH), plus DNS (unless DoH):
  ```sh
  brew install wireshark
  sudo tshark -i en0 -Y 'tls.handshake.extensions_server_name' \
       -T fields -e frame.time -e ip.dst -e tls.handshake.extensions_server_name
  ```
- Full URLs need a decrypting proxy (Proxyman, Charles, mitmproxy) with a trusted root cert. Breaks with certificate pinning; Node tools need `NODE_EXTRA_CA_CERTS`. Remove the cert afterwards.

---

## 6. Observed traffic: Claude vs Codex (Netiquette snapshot, 2026-11-27 ~00:15 JST)

| App | Destination | Likely service | Owner |
|---|---|---|---|
| Claude (Claude Helper) | 160.79.104.10:443 | anthropic.com / claude.ai / Anthropic API (shared anycast IP) | Anthropic AS399358 |
| Claude | UDP, no remote shown | QUIC or real-time audio (unconfirmed) | ? |
| Codex CLI (`ChatGPT.app/.../CodexCLI.app/.../codex`) | 172.64.155.209:443, 104.18.32.47:443 | chatgpt.com, codex-cloud-backend.chatgpt.com | Cloudflare AS13335 |
| Codex app (`Codex (Aperitif)`) | 104.18.32.47:443 (most traffic) | Codex backend (chatgpt.com) | Cloudflare |
| Codex app | 172.64.148.235:443 ×4 | ws.chatgpt.com (WebSocket) | Cloudflare |
| Codex app | 104.18.37.228:443 | chat.openai.com | Cloudflare |
| Codex app | 104.18.39.21:443 | unknown | Cloudflare |
| Codex app | 35.190.80.1:443 | unknown, Google Cloud | Google AS396982 |
| Codex app | rl-in-f95.1e100.net:443 | Google API (googleapis-type) | Google AS15169 |

Notes:
- Anthropic serves from its own range (160.79.104.0/23 inbound, 160.79.104.0/21 outbound per Anthropic docs), so Claude looks like one destination.
- OpenAI is behind Cloudflare; IPs are shared with unrelated sites — confirm with the SNI capture.
- OpenAI's own allowlist (help article 9247338) lists `*.chatgpt.com`, `*.openai.com`, `*.oaistatic.com`, Statsig, Sentry, Datadog, WorkOS, Cloudflare challenges; WebSockets `wss://ws.chatgpt.com` (ChatGPT) and `wss://chatgpt.com/` (Codex).
- Independent CLI analysis (Chaser Systems, Nov 2025, old versions): Codex CLI → only `api.openai.com`; Claude Code → `api.anthropic.com`, `console.anthropic.com` + telemetry `statsig.anthropic.com`, Sentry.
- A single snapshot misses short-lived telemetry connections. Do a 10–15 min SNI capture per app for a fair comparison.

---

## 7. Blocking apps from running

- **Screen Time** App Limits (1 min, "Block at End of Limit") or Downtime: built in, toggleable, soft (passcode helps), not scriptable.
- **Kill script** via LaunchAgent, toggled with `launchctl load/unload`:
  ```sh
  APP="Codex"; while true; do pkill -x "$APP" 2>/dev/null; sleep 1; done
  ```
  Cleaner: Swift `NSWorkspace.didLaunchApplicationNotification` → `terminate()`.
- Own pre-launch blocker needs the Endpoint Security entitlement (special Apple approval) → use Santa instead.
- Commercial: Cold Turkey and similar.

### Santa (northpolesec/santa)
- Binary authorization via Endpoint Security; blocks GUI apps **and CLI binaries** before exec.
- Rule types, first match wins: CDHASH (hardened runtime only) → BINARY (SHA-256) → SIGNINGID (`TeamID:id`, survives updates) → CERTIFICATE → TEAMID.
- Modes: Monitor (unknown allowed), Lockdown (unknown blocked), Standalone (approve with Touch ID). Block rules apply in every mode.
- Scripts are **not** covered (block the interpreter instead). Avoid path-regex rules (easy bypass).
- Codex CLI and Claude Code are native binaries → blockable by signing ID. Homebrew/cargo tools are ad-hoc signed → use `--sha256`.

```sh
santactl fileinfo "$(which codex)"
sudo santactl rule --block  --signingid --identifier <TeamID>:<signing id>
sudo santactl rule --remove --signingid --identifier <TeamID>:<signing id>
sudo santactl rule --block --sha256 <hash>
santactl rule --check <path>; santactl status
```

Install: `.pkg` from github.com/northpolesec/santa/releases/latest (Homebrew cask exists but is unofficial and outdated) →
`sudo installer -pkg santa-<ver>.pkg -tgt /` → approve the Endpoint Security extension (System Settings → General → Login Items & Extensions) → grant Full Disk Access → `santactl version`, `santactl status` (Monitor).
Uninstall with the script from the release `.tar.gz`, not by deleting the app.

---

## 8. Permissions cheat sheet

| Action | Permission |
|---|---|
| Edit `/etc/hosts`, pf, Santa rules | root (`sudo`, or a root LaunchDaemon in `/Library/LaunchDaemons`) |
| GUI app needing root ops | `SMAppService.daemon` helper (macOS 13+) + XPC, or `osascript ... with administrator privileges` |
| List processes | none (`ps`, `pgrep`, `NSWorkspace.runningApplications`) |
| Inspect other users'/system processes' sockets | root |
| Kill own apps | none (`kill`, `pkill`, `NSRunningApplication.terminate()`) |
| Quit an app politely via AppleScript | Automation (TCC prompt) |
| Kill other users'/root processes | root |

---

## 9. Mac setup notes

- Xcode: install from App Store → `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` → `sudo xcodebuild -license accept` → `xcodebuild -runFirstLaunch` → sign in (Settings → Accounts) for a free Personal Team.
- Touch ID for sudo (Sonoma+): `/etc/pam.d/sudo_local` with `auth sufficient pam_tid.so`.
  - Don't edit `/etc/pam.d/sudo` directly; don't load PAM modules from user-writable paths (e.g. `~/.homebrew`).
  - If sudo breaks ("unable to initialize PAM"), fix without sudo:
    `osascript -e 'do shell script "mv /etc/pam.d/sudo_local /private/tmp/sudo_local.bak" with administrator privileges'`

---

## 10. Next steps (open)

- [ ] Install Santa, confirm `santactl status`.
- [ ] Run a 10–15 min `tshark` SNI capture per app (Claude, Codex app, Codex CLI) and map IP → hostname.
- [ ] Decide conditions (time / network / app running) and write one root toggle script: Santa rules + pf table + optional hosts block.
- [ ] Decide whether the paid Developer Program is worth it for a custom Network Extension.
