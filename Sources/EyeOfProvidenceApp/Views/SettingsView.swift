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
            aboutTab
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 440, height: 250)
    }

    private var generalTab: some View {
        Form {
            Section {
                Picker("Menu bar shows:", selection: $model.menuBarDisplay) {
                    ForEach(MonitorModel.MenuBarDisplay.allCases) { display in
                        Text(display.title).tag(display)
                    }
                }
                .pickerStyle(.menu)
            }
            Section {
                Text("Sampling runs at 1 s while the popover is open and every 5 s when only the menu bar is visible. It pauses while the display sleeps.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    private var aboutTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "eye")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Eye of Providence")
                        .font(.headline)
                    Text("Version \(Self.version) · milestone M2")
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
                    Text(String(
                        format: "%.2f%% of one core · %.1f MB footprint",
                        usage.cpuPercent,
                        Double(usage.footprintBytes) / 1_048_576.0
                    ))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                } else {
                    Text("Waiting for first sample…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Text("Budget: under 0.5% average CPU and 60 MB physical memory footprint.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
