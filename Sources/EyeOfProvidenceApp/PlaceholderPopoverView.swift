import SwiftUI

/// M0 placeholder. Replaced by the verdict line, tiles, culprit tree and
/// battery strip in M2/M3.
struct PlaceholderPopoverView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(nsColor: .tertiaryLabelColor))
                    .frame(width: 7, height: 7)
                Text("Eye of Providence")
                    .font(.headline)
                Spacer()
                Text("M0")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text("Scaffold is running. Samplers and the real popover arrive in M1–M3.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Text("Right-click the menu bar item to quit.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
