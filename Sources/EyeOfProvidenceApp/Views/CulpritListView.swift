import EyeOfProvidenceCore
import SwiftUI

/// Top consumers list. Shows up to four groups ranked by sustained (1-minute
/// average) CPU, or one calm line when nothing is above 2%. The Docker VM is
/// one row with container children nested inline.
struct CulpritListView: View {
    let culprits: [RankedCulprit]
    /// Logical core count, used only for the "100% = one core" tooltip.
    var logicalCores: Int = 0
    /// Opt-in actions (always confirmed by the model before anything happens).
    var onStopContainer: ((CulpritChild) -> Void)? = nil
    var onTogglePauseContainer: ((CulpritChild) -> Void)? = nil
    var onQuitApp: ((RankedCulprit) -> Void)? = nil

    /// nil = automatic (expanded when Docker is the top consumer).
    @State private var dockerExpanded: Bool?

    private var unitHelp: String {
        let base = "CPU percentages use one fully busy core = 100%, the same convention as Docker stats and Activity Monitor's per-process column."
        let maxText = logicalCores > 0 ? " This Mac has \(logicalCores) cores, so a process or container tops out at \(logicalCores * 100)%." : ""
        return base + maxText + " Rows show a trailing 1-minute average. The CPU tile above is normalized to 0–100% across all cores."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("TOP CONSUMERS")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("1 min avg · 100% = 1 core")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            if culprits.isEmpty {
                Text("Sampling processes…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else if let first = culprits.first, first.cpuPercent < 2.0 {
                Text("Everything quiet — heaviest is \(first.name) (\(Formatters.megabytes(first.memoryBytes)))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(culprits) { culprit in
                        if culprit.isDockerGroup {
                            DockerGroupRows(
                                culprit: culprit,
                                expanded: isDockerExpanded(culprit),
                                onToggle: { dockerExpanded = !isDockerExpanded(culprit) },
                                onStopContainer: onStopContainer,
                                onTogglePauseContainer: onTogglePauseContainer
                            )
                        } else if let onQuitApp, !culprit.id.hasPrefix("name:com.apple.") {
                            CulpritRow(culprit: culprit)
                                .contextMenu {
                                    Button("Quit \(culprit.name)…", role: .destructive) {
                                        onQuitApp(culprit)
                                    }
                                }
                        } else {
                            CulpritRow(culprit: culprit)
                        }
                    }
                }
            }
        }
        .help(unitHelp)
    }

    private func isDockerExpanded(_ culprit: RankedCulprit) -> Bool {
        if let dockerExpanded { return dockerExpanded }
        return culprit.id == culprits.first?.id
    }
}

/// Docker VM row plus its container children (capped at three visible + "+N").
private struct DockerGroupRows: View {
    let culprit: RankedCulprit
    let expanded: Bool
    let onToggle: () -> Void
    var onStopContainer: ((CulpritChild) -> Void)? = nil
    var onTogglePauseContainer: ((CulpritChild) -> Void)? = nil

    var body: some View {
        let hasChildren = !culprit.children.isEmpty
        VStack(alignment: .leading, spacing: 2) {
            Button(action: onToggle) {
                CulpritRow(culprit: culprit, expandable: hasChildren, expanded: expanded)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasChildren)
            .help(hasChildren ? (expanded ? "Hide containers" : "Show containers") : "No running containers")

            if expanded, hasChildren {
                let visible = Array(culprit.children.prefix(3))
                ForEach(visible) { child in
                    CulpritChildRow(
                        child: child,
                        onStop: onStopContainer.map { action in { action(child) } },
                        onTogglePause: onTogglePauseContainer.map { action in { action(child) } }
                    )
                }
                if culprit.children.count > visible.count {
                    Text("+\(culprit.children.count - visible.count) more")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 42)
                        .frame(height: 16, alignment: .leading)
                        .accessibilityLabel("\(culprit.children.count - visible.count) more containers")
                }
            }
        }
    }
}

struct CulpritRow: View {
    let culprit: RankedCulprit
    var expandable: Bool = false
    var expanded: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            // Icons are cached by bundle path, so this lookup is synchronous
            // and the row renders complete on the first frame.
            Image(nsImage: IconProvider.shared.icon(for: culprit))
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)

            Text(culprit.name)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 6)

            Text(Formatters.cpuPercent(culprit.cpuPercent))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 42, alignment: .trailing)

            Text(Formatters.megabytes(culprit.memoryBytes))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .trailing)

            ZStack {
                if expandable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .frame(width: 10, height: 14)
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(culprit.name): \(Formatters.cpuPercent(culprit.cpuPercent)) CPU, \(Formatters.megabytes(culprit.memoryBytes)) memory"
        )
        .accessibilityValue(expandable ? (expanded ? "expanded" : "collapsed") : "")
    }
}

struct CulpritChildRow: View {
    let child: CulpritChild
    var onStop: (() -> Void)? = nil
    var onTogglePause: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: child.isPaused ? "pause.circle" : "shippingbox")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14, height: 14)
                .padding(.leading, 20)

            Text(child.isPaused ? "\(child.name) · paused" : child.name)
                .font(.system(size: 12))
                .foregroundStyle(child.isPaused ? .tertiary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 6)

            Text(Formatters.cpuPercent(child.cpuPercent))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 42, alignment: .trailing)

            Text(Formatters.megabytes(child.memoryBytes))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .trailing)

            Color.clear.frame(width: 10, height: 1)
        }
        .frame(height: 20)
        .contextMenu {
            if let onTogglePause {
                Button(child.isPaused ? "Resume Container “\(child.name)”…" : "Pause Container “\(child.name)”…") {
                    onTogglePause()
                }
            }
            if let onStop {
                Button("Stop Container “\(child.name)”…", role: .destructive, action: onStop)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(child.name): \(Formatters.cpuPercent(child.cpuPercent)) CPU, \(Formatters.megabytes(child.memoryBytes)) memory"
        )
    }
}
