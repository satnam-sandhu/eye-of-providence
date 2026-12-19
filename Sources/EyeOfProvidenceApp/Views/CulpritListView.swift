import EyeOfProvidenceCore
import SwiftUI

/// Top consumers list. Shows up to four groups ranked by sustained (1-minute
/// average) CPU, or one calm line when nothing is above 2%.
struct CulpritListView: View {
    let culprits: [RankedCulprit]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("TOP CONSUMERS")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("1 min average")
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
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(culprits) { culprit in
                        CulpritRow(culprit: culprit)
                    }
                }
            }
        }
    }
}

struct CulpritRow: View {
    let culprit: RankedCulprit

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
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(culprit.name): \(Formatters.cpuPercent(culprit.cpuPercent)) CPU, \(Formatters.megabytes(culprit.memoryBytes)) memory"
        )
    }
}
