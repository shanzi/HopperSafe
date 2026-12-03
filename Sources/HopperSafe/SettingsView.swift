import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var engine = CheckEngine.shared
    @ObservedObject private var blocker = Blocker.shared

    var body: some View {
        Form {
            Section("Automatic checks") {
                Toggle("Launch HopperSafe at login", isOn: $settings.launchAtLogin)
                Toggle("Check when HopperSafe starts (incl. at login)", isOn: $settings.onLaunch)
                Toggle("Check when the network changes (Wi-Fi, VPN, cable)", isOn: $settings.onNetworkChange)
                Toggle("Check when the Mac wakes from sleep", isOn: $settings.onWake)
                Toggle("Check when the screen is unlocked", isOn: $settings.onUnlock)
                Toggle("Check periodically", isOn: $settings.periodic)
                Picker("Interval", selection: $settings.intervalMinutes) {
                    ForEach([5, 15, 30, 60, 120, 240], id: \.self) { Text("Every \($0) minutes").tag($0) }
                }
                .disabled(!settings.periodic)
            }

            Section("Warnings") {
                Picker("Warn at", selection: $settings.alertThreshold) {
                    Text("Medium risk (31+)").tag(RiskLevel.medium)
                    Text("High risk (61+)").tag(RiskLevel.high)
                }
                Picker("Show popup", selection: $settings.alertPolicy) {
                    ForEach(AlertPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Show score in the menu bar", isOn: $settings.showScoreInMenuBar)
            }

            Section("AI service blocking") {
                Toggle("Offer to block these services when a warning appears", isOn: $settings.offerBlocking)
                ForEach(blocker.services) { service in
                    Toggle(isOn: Binding(get: { settings.isSelected(service) },
                                         set: { settings.setSelected(service, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(service.name + (blocker.blockedServices.contains(service.id) ? "  ·  blocked" : ""))
                            Text((service.description ?? "") + "  \(service.domains.count) domains"
                                 + ((service.ipRanges ?? []).isEmpty ? "" : ", \(service.ipRanges!.count) IP ranges") + ".")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Blocking adds the services' domains to /etc/hosts and, where a service owns its addresses, firewall (pf) rules. It asks for your administrator password. Use Block All… and Unblock All… in the menu bar. Browsers with their own secure DNS can bypass /etc/hosts.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Detection rules") {
                Picker("Fetch latest rules", selection: $settings.updatePolicy) {
                    ForEach(UpdatePolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Update URL", text: $settings.updateURL)
                    .font(.system(.caption, design: .monospaced))
                HStack {
                    Button("Update Rules Now") { update() }
                        .disabled(engine.isUpdating || settings.updateURL.isEmpty)
                    if settings.updateURL != CheckStore.defaultUpdateURL {
                        Button("Use Default URL") { settings.updateURL = CheckStore.defaultUpdateURL }
                    }
                    if engine.isUpdating { ProgressView().controlSize(.small) }
                }
                if let status = engine.updateStatus {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                if let l = engine.loaded {
                    LabeledContent("Active rules") {
                        Text("\(l.manifest.name ?? "Checks") · version \(l.manifest.version) · \(l.origin.label)")
                    }
                }
                if let last = CheckStore.lastUpdateCheck {
                    LabeledContent("Last updated") { Text(last.formatted(date: .abbreviated, time: .shortened)) }
                }
                if let err = engine.lastError {
                    Text(err).font(.caption).foregroundStyle(.orange)
                }
                Text("Rules are downloaded from the URL above; each script's sha256 from the manifest is verified on download and before every run. Scripts run with your user's permissions.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Show Scripts in Finder") {
                    if let dir = engine.loaded?.directory {
                        NSWorkspace.shared.activateFileViewerSelecting([dir.appendingPathComponent("manifest.json")])
                    }
                }
            }

            Section("Checks (\(engine.loaded?.manifest.checks.count ?? 0) in the active set)") {
                ForEach(engine.loaded?.manifest.checks ?? []) { check in
                    Toggle(isOn: Binding(get: { settings.isEnabled(check) },
                                         set: { settings.setEnabled(check, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(check.name)  ·  weight \(Int(check.weight))\(check.network == true ? "  ·  network" : "")")
                            if let desc = check.description {
                                Text(desc).font(.caption).foregroundStyle(.secondary)
                            }
                            if let r = engine.latest?.results.first(where: { $0.id == check.id }) {
                                Text("Last result: " + (r.error ?? r.detail))
                                    .font(.caption).foregroundStyle(r.isHit ? .orange : .secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 640)
    }

    private func update() {
        Task { @MainActor in try? await engine.updateChecks() }
    }
}
