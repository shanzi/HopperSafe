import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var engine = CheckEngine.shared
    @State private var updating = false
    @State private var updateMessage: String?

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

            Section("Check scripts") {
                Picker("Source", selection: $settings.source) {
                    ForEach(ScriptSource.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .onChange(of: settings.source) { engine.reloadManifest() }
                if settings.source == .remote {
                    TextField("Manifest URL (https://…/manifest.json)", text: $settings.remoteManifestURL)
                    Toggle("Update remote checks daily", isOn: $settings.autoUpdateRemote)
                    HStack {
                        Button("Download Now") { download() }
                            .disabled(updating || settings.remoteManifestURL.isEmpty)
                        if updating { ProgressView().controlSize(.small) }
                        if let updateMessage { Text(updateMessage).font(.caption).foregroundStyle(.secondary) }
                    }
                    Text("Remote scripts run on this Mac with your user's permissions. Every script must have a sha256 in the manifest; it is verified on download and before each run.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let err = engine.lastError {
                    Text(err).font(.caption).foregroundStyle(.orange)
                }
                Button("Show Scripts in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([CheckStore.directory(for: settings.source)])
                }
            }

            Section("Checks") {
                ForEach(engine.loaded?.manifest.checks ?? []) { check in
                    Toggle(isOn: Binding(get: { settings.isEnabled(check) },
                                         set: { settings.setEnabled(check, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(check.name)  ·  weight \(Int(check.weight))\(check.network == true ? "  ·  network" : "")")
                            if let desc = check.description {
                                Text(desc).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 640)
    }

    private func download() {
        updating = true
        updateMessage = nil
        Task { @MainActor in
            do {
                try await engine.updateRemote()
                updateMessage = "Downloaded \(engine.loaded?.manifest.checks.count ?? 0) checks"
            } catch {
                updateMessage = error.localizedDescription
            }
            updating = false
        }
    }
}
