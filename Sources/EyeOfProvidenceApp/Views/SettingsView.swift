import AppKit
import EyeOfProvidenceCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: MonitorModel
    @State private var copied = false

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            alertsTab
                .tabItem { Label("Alerts", systemImage: "bell") }
            dockerTab
                .tabItem { Label("Docker", systemImage: "shippingbox") }
            aboutTab
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 480, height: 450)
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section("Menu bar") {
                Picker("Show:", selection: $model.menuBarDisplay) {
                    ForEach(MonitorModel.MenuBarDisplay.allCases) { display in
                        Text(display.title).tag(display)
                    }
                }
                .pickerStyle(.menu)
            }
            Section("Sampling") {
                Picker("Cadence:", selection: $model.cadence) {
                    ForEach(MonitorModel.SamplingCadence.allCases) { cadence in
                        Text(cadence.title).tag(cadence)
                    }
                }
                .pickerStyle(.menu)
                Toggle("Pause sampling in Low Power Mode", isOn: $model.lowPowerModePauseEnabled)
                Text("Efficiency samples at 1 s while the popover is open and every 5 s otherwise (Responsive: 0.5 s / 3 s). Sampling pauses while the display sleeps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Thermal profile:", selection: $model.thermalProfileOverride) {
                    ForEach(MonitorModel.ThermalProfileOverride.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
                Text("Automatic uses the SMC fan count (this Mac: \(model.detectedCoolingLabel)). Override only for calibration — it selects which die-temperature thresholds thermal status, verdicts and alerts use.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Advanced thermal override") {
                TextField("Thermal high die threshold override (°C)", text: $model.thermalHighOverrideText)
                Text("Blank or invalid = profile default (fanless 100 °C, fanned 104 °C). A number 70–115 °C overrides the typical-CPU-die threshold used for thermal high status and the thermal high alert (fanned profile stays 4 °C higher). \(model.parsedThermalHighOverride == nil ? "Currently: profile default." : String(format: "Currently: %.0f °C.", model.parsedThermalHighOverride ?? 0))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Pinned group") {
                TextField("Group name", text: $model.pinnedGroupName)
                TextField("Process names (comma-separated)", text: $model.pinnedGroupProcesses)
                Text("Matching processes fold into one row in Top Consumers (and in the verdict/CPU alerts), e.g. the editor, language servers and test runners of one project. Case-insensitive exact process names. Leave empty to disable.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Startup") {
                Toggle(
                    "Launch at login",
                    isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )
                if let error = model.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    // MARK: - Alerts

    private var alertsTab: some View {
        Form {
            Section("Notify me when") {
                ForEach(AlertRule.allCases) { rule in
                    Toggle(isOn: alertBinding(rule)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.title)
                                .font(.system(size: 13))
                            Text(rule.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Section {
                HStack(alignment: .top) {
                    Text(
                        model.notificationsAuthorized
                            ? "System notifications are enabled. At most one alert every 15 minutes."
                            : "System notifications are not available (permission not granted or not running as an app bundle). Alerts appear as an in-app banner and turn the menu bar dot amber."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Send test alert") {
                        model.sendTestAlert()
                    }
                }
                if model.events.isEmpty {
                    Text("No alerts yet. They fire only for sustained conditions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.events.prefix(4)) { event in
                        EventRow(event: event, clock: model.clockString(forUptime: event.firedAt), clearedClock: event.clearedAt.map { model.clockString(forUptime: $0) })
                    }
                }
            } header: {
                Text("Recent alerts (in memory · 24 h)")
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private func alertBinding(_ rule: AlertRule) -> Binding<Bool> {
        Binding(
            get: { model.alerts.isEnabled(rule) },
            set: { newValue in
                var updated = model.alerts
                updated.setEnabled(rule, newValue)
                model.alerts = updated
            }
        )
    }

    // MARK: - Docker

    private var dockerTab: some View {
        Form {
            Section("Engine") {
                LabeledContent("Status") {
                    Text(model.dockerAvailable ? "Connected" : "Not detected")
                }
                LabeledContent("Engine") {
                    Text(model.dockerEngineLabel)
                }
                LabeledContent("Socket") {
                    Text(model.dockerSocketPath ?? "—")
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent("Running containers") {
                    Text("\(model.dockerContainerCount)")
                        .monospacedDigit()
                }
            }
            Section("Containers") {
                Toggle("Show containers inside the Docker VM row", isOn: $model.showDockerContainers)
                Text("Per-container stats stream only while the popover is open. With this off, Docker processes still fold into one row using host data only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    // MARK: - About

    private var aboutTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Eye of Providence")
                        .font(.headline)
                    Text("Version \(Self.version) · milestone M5")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("Self-overhead")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let usage = model.snapshot?.selfUsage {
                    let typical = model.typicalSelfCPUPercent ?? usage.cpuPercent
                    Text(String(
                        format: "%.2f%% typical CPU · %.1f MB footprint",
                        typical,
                        Double(usage.footprintBytes) / 1_048_576.0
                    ))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    Text(String(
                        format: "Last tick: %.2f%% · typical is the median of recent ticks; the last tick includes any window or popover you just opened. Footprint is higher while windows are open.",
                        usage.cpuPercent
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Waiting for first sample…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Text("Steady-state budget: under 0.5% CPU in the menu bar and under 30 MB footprint with windows closed. Interactive surfaces (popover, dashboard, Settings) peak higher while open.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack {
                Button(copied ? "Copied" : "Copy diagnostics") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(model.diagnosticsText(), forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                }
                Button("Copy 1 h report") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(model.sessionReportText(for: .oneHour), forType: .string)
                }
                .help("Plain-text summary of the last hour (in-memory history): CPU, heat tier, memory, swap, die temp, disk, network, alerts")
                Spacer()
                Text("No telemetry · no network access")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
    }

    private static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }
}

private struct EventRow: View {
    let event: AlertEvent
    let clock: String
    let clearedClock: String?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(clock)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.system(size: 12, weight: .medium))
                Text(clearedClock.map { "cleared \($0)" } ?? "ongoing")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}
