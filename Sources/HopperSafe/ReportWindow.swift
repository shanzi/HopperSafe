import AppKit
import Combine
import WebKit

/// Window with a web view listing every check: result, points, what it means and how to lower it.
/// Re-renders whenever a new assessment arrives or a check run starts/finishes.
@MainActor
final class ReportWindowController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private let engine = CheckEngine.shared
    private let settings = AppSettings.shared
    private var window: NSWindow?
    private var webView: WKWebView!
    private var cancellables: Set<AnyCancellable> = []

    var onRunCheck: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    func show() {
        if window == nil { makeWindow() }
        render()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakHandler(self), name: "hs")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 720), configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")

        let w = NSWindow(contentRect: webView.frame,
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "HopperSafe Report"
        w.contentView = webView
        w.minSize = NSSize(width: 480, height: 400)
        w.isReleasedWhenClosed = false
        w.center()
        w.setFrameAutosaveName("HopperSafeReport")
        window = w

        // Any engine or settings change (new results, updated check set, toggled checks).
        engine.objectWillChange.merge(with: settings.objectWillChange, Blocker.shared.objectWillChange)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.window?.isVisible == true else { return }
                self.render()
            }
            .store(in: &cancellables)
    }

    private func render() {
        webView.loadHTMLString(ReportHTML.page(engine: engine, settings: settings), baseURL: nil)
    }

    // MARK: - JS bridge

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.body as? String {
        case "run": onRunCheck?()
        case "settings": onOpenSettings?()
        default: break
        }
    }

    /// Open links in the default browser instead of inside the report.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                             decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}

/// Avoids the retain cycle WKUserContentController creates with its handlers.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}

// MARK: - HTML

@MainActor
enum ReportHTML {
    static func page(engine: CheckEngine, settings: AppSettings) -> String {
        let checks = engine.loaded?.manifest.checks ?? []
        let a = engine.latest
        let resultsByID = Dictionary((a?.results ?? []).map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })

        // Ran checks by contribution, then checks without a result (disabled or not run yet).
        func rank(_ r: CheckResult) -> Double { r.error == nil ? r.contribution : -1 }
        var ran: [(CheckDefinition, CheckResult)] = []
        var notRun: [CheckDefinition] = []
        for c in checks {
            if let r = resultsByID[c.id] { ran.append((c, r)) } else { notRun.append(c) }
        }
        ran.sort { rank($0.1) > rank($1.1) }
        var totalWeight = 0.0
        for (_, r) in ran where r.error == nil { totalWeight += r.weight }

        var rows: [String] = []
        for (c, r) in ran { rows.append(row(def: c, result: r, enabled: settings.isEnabled(c), totalWeight: totalWeight)) }
        for c in notRun { rows.append(row(def: c, result: nil, enabled: settings.isEnabled(c), totalWeight: totalWeight)) }

        let shown = a.map { Blocker.shared.effective($0) }
        let level = shown?.level
        let levelClass = level.map { ["low", "medium", "high"][$0.rawValue] } ?? "none"
        let scoreText = shown.map { "\($0.score)" } ?? "–"
        let headline = level?.label ?? "Not checked yet"
        let meta: String = {
            guard let a else { return "Run a check to see results." }
            let hits = a.hits.count
            return "\(hits) risk signal\(hits == 1 ? "" : "s") · checked \(a.date.formatted(date: .abbreviated, time: .shortened)) · trigger: \(a.trigger.label) · \(a.source)"
        }()
        let summary: String = {
            switch level {
            case .high?: return "This Mac shows strong signals that AI services may treat as an unsupported region or a relayed connection. Using Claude, ChatGPT and similar tools from here may get the account flagged."
            case .medium?: return "Some signals point to an unsupported region or a relayed connection. Review the flagged checks below."
            case .low?: return (a?.hits.isEmpty ?? true)
                ? "No risk signals were found."
                : "Overall risk is low. The flagged checks below are minor but worth a look."
            case nil: return ""
            }
        }() + {
            guard let a, let shown, shown.reduction > 0 else { return "" }
            return " AI services are blocked on this Mac, so the risk is lowered by \(shown.reduction) points from the environment score of \(a.score)."
        }()
        let runLabel = engine.isRunning ? "Checking…" : "Check Again"
        let errorBanner = engine.lastError.map { "<div class=\"banner\">\(esc($0))</div>" } ?? ""

        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>\(css)</style></head>
        <body>
        <header class="\(levelClass)">
          <div class="gauge"><span>\(scoreText)</span><small>/100</small></div>
          <div class="head">
            <h1>\(esc(headline))</h1>
            <p class="meta">\(esc(meta))</p>
            <p class="summary">\(esc(summary))</p>
            <div class="buttons">
              <button onclick="post('run')" \(engine.isRunning ? "disabled" : "")>\(runLabel)</button>
              <button class="secondary" onclick="post('settings')">Settings…</button>
            </div>
          </div>
        </header>
        \(errorBanner)
        <main>\(rows.joined())</main>
        <footer>
          <h2>How the score works</h2>
          <p>Each check reports a value from 0 to 1. The score is the weighted average of the checks that ran,
          scaled to 0–100: <code>Σ weight × value ÷ Σ weight × 100</code>. A check counts as a risk signal
          at 0.25 or above. <b>Low</b> 0–30 · <b>Medium</b> 31–60 · <b>High</b> 61–100.</p>
          <p>Checks run locally and only read settings; only checks marked <span class="tag net">network</span>
          send a request. Signals are heuristics, not a verdict.</p>
          \(setInfo(engine))
        </footer>
        <script>function post(a){window.webkit.messageHandlers.hs.postMessage(a)}</script>
        </body></html>
        """
    }

    private static func setInfo(_ engine: CheckEngine) -> String {
        guard let l = engine.loaded else { return "" }
        var text = "Detection rules: \(esc(l.manifest.name ?? "Checks")) · version \(l.manifest.version) · \(l.origin.label)"
        if let last = CheckStore.lastUpdateCheck {
            text += " · last updated \(last.formatted(date: .abbreviated, time: .shortened))"
        }
        if let status = engine.updateStatus { text += " · \(esc(status))" }
        return "<p class=\"small\">\(text)</p>"
    }

    private static func row(def: CheckDefinition, result r: CheckResult?, enabled: Bool, totalWeight: Double) -> String {
        let state: String
        let badge: String
        if let r, r.error != nil {
            state = "err"; badge = "Error"
        } else if let r {
            state = r.isHit ? (r.score >= 0.75 ? "hit-high" : "hit") : "ok"
            badge = r.isHit ? "Risk" : "OK"
        } else {
            state = "off"; badge = enabled ? "Not run" : "Off"
        }

        let points: String = {
            guard let r, r.error == nil, totalWeight > 0 else { return "" }
            let pts = r.contribution / totalWeight * 100
            return "+\(String(format: pts < 10 && pts > 0 ? "%.1f" : "%.0f", pts))"
        }()
        let bar: String = {
            guard let r, r.error == nil else { return "" }
            return "<div class=\"bar\"><i style=\"width:\(Int(r.score * 100))%\"></i></div>"
        }()
        let found: String = {
            guard let r else { return "" }
            let text = r.error ?? (r.detail.isEmpty ? "—" : r.detail)
            return "<p class=\"found\"><b>Found:</b> \(esc(text))</p>"
        }()
        let meaning = def.description.map { "<p><b>What it checks:</b> \(esc($0))</p>" } ?? ""
        let advice: String = {
            guard let adv = def.advice, let r, r.isHit else { return "" }
            return "<p class=\"advice\"><b>To lower it:</b> \(esc(adv))</p>"
        }()
        let tags = def.network == true ? "<span class=\"tag net\">network</span>" : ""

        return """
        <section class="check \(state)">
          <div class="row">
            <span class="badge">\(badge)</span>
            <h3>\(esc(def.name))</h3>
            \(tags)
            <span class="pts">\(points)</span>
          </div>
          \(bar)
          \(found)
          \(meaning)
          \(advice)
          <p class="small">id <code>\(esc(def.id))</code> · weight \(Int(def.weight))\(r.map { $0.error == nil ? " · value \(String(format: "%.2f", $0.score))" : "" } ?? "")\(r.map { String(format: " · %.2fs", $0.duration) } ?? "")</p>
        </section>
        """
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let css = """
    :root{--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--line:#e3e3e8;--ok:#2f9e44;--med:#e8590c;--high:#d6336c;--accent:#0a66ff;--track:#ececf0}
    @media (prefers-color-scheme:dark){:root{--bg:#1c1c1e;--card:#2c2c2e;--fg:#f5f5f7;--muted:#a1a1a6;--line:#3a3a3c;--track:#3a3a3c;--accent:#4c8dff}}
    *{box-sizing:border-box}
    body{margin:0;background:var(--bg);color:var(--fg);font:13px/1.45 -apple-system,BlinkMacSystemFont,sans-serif}
    header{display:flex;gap:20px;align-items:center;padding:22px 24px;background:var(--card);border-bottom:1px solid var(--line)}
    .gauge{flex:none;width:96px;height:96px;border-radius:50%;display:flex;align-items:baseline;justify-content:center;padding-top:28px;border:6px solid var(--line)}
    .gauge span{font-size:32px;font-weight:700}.gauge small{color:var(--muted);margin-left:2px}
    header.low .gauge{border-color:var(--ok)}header.medium .gauge{border-color:var(--med)}header.high .gauge{border-color:var(--high)}
    header.medium h1{color:var(--med)}header.high h1{color:var(--high)}
    h1{margin:0;font-size:20px}.meta{margin:2px 0 6px;color:var(--muted);font-size:12px}.summary{margin:0 0 10px}
    button{font:inherit;padding:5px 14px;border-radius:6px;border:0;background:var(--accent);color:#fff;cursor:pointer}
    button.secondary{background:transparent;color:var(--fg);border:1px solid var(--line)}button:disabled{opacity:.5}
    .buttons{display:flex;gap:8px}
    .banner{margin:12px 24px 0;padding:8px 12px;border-radius:8px;background:rgba(232,89,12,.12);color:var(--med)}
    main{padding:12px 24px;display:flex;flex-direction:column;gap:10px}
    .check{background:var(--card);border:1px solid var(--line);border-left:4px solid var(--line);border-radius:10px;padding:12px 14px}
    .check.ok{border-left-color:var(--ok)}.check.hit{border-left-color:var(--med)}.check.hit-high{border-left-color:var(--high)}.check.off,.check.err{opacity:.7}
    .row{display:flex;align-items:center;gap:8px}
    h3{margin:0;font-size:14px;flex:1}
    .badge{font-size:11px;font-weight:600;padding:1px 7px;border-radius:10px;background:var(--track);color:var(--muted)}
    .ok .badge{background:rgba(47,158,68,.15);color:var(--ok)}.hit .badge{background:rgba(232,89,12,.15);color:var(--med)}.hit-high .badge{background:rgba(214,51,108,.15);color:var(--high)}
    .pts{font-weight:700;font-variant-numeric:tabular-nums}.hit .pts{color:var(--med)}.hit-high .pts{color:var(--high)}
    .bar{height:4px;background:var(--track);border-radius:2px;margin:8px 0 4px;overflow:hidden}.bar i{display:block;height:100%;background:var(--muted)}
    .ok .bar i{background:var(--ok)}.hit .bar i{background:var(--med)}.hit-high .bar i{background:var(--high)}
    .check p{margin:6px 0 0}.found{word-break:break-word}.advice{padding:6px 10px;border-radius:6px;background:var(--bg)}
    .small{color:var(--muted);font-size:11px}
    .tag{font-size:10px;padding:1px 6px;border-radius:4px;border:1px solid var(--line);color:var(--muted)}.tag.net{border-color:var(--accent);color:var(--accent)}
    code{font:11px ui-monospace,Menlo,monospace}
    footer{padding:4px 24px 24px;color:var(--muted)}footer h2{font-size:13px;color:var(--fg);margin:8px 0 4px}footer p{margin:4px 0}
    """
}
