import EyeOfProvidenceCore
import SwiftUI

/// One of the four popover tiles: label, optional state chip, value, detail
/// line and a 5-minute sparkline. Values stay label-coloured; state is carried
/// by the dot and word.
struct TileCard: View {
    let title: String
    let value: String
    let detail: String
    let level: StatusLevel
    let statusWord: String?
    let sparkline: [Double]
    let accessibilitySummary: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                if level != .normal, let statusWord {
                    Circle()
                        .fill(Theme.statusColor(level))
                        .frame(width: 6, height: 6)
                    Text(statusWord)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.statusColor(level))
                        .lineLimit(1)
                }
            }

            Text(value)
                .font(.system(size: 22, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(.primary)

            Text(detail)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            SparklineView(
                values: sparkline,
                color: level == .normal ? Color(nsColor: .secondaryLabelColor) : Theme.statusColor(level)
            )
            .frame(height: 22)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.tileCornerRadius, style: .continuous)
                .fill(Theme.tileFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.tileCornerRadius, style: .continuous)
                .strokeBorder(Theme.tileStroke, lineWidth: 0.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(accessibilitySummary)")
    }
}
