import SwiftUI

/// Axis-free 5-minute sparkline drawn in a single Canvas pass.
struct SparklineView: View {
    let values: [Double]
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard size.width > 1, size.height > 1 else { return }
            guard values.count >= 2, let minimum = values.min(), let maximum = values.max() else {
                // Not enough data yet: subtle baseline instead of a fake line.
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: size.height - 1))
                baseline.addLine(to: CGPoint(x: size.width, y: size.height - 1))
                context.stroke(
                    baseline,
                    with: .color(Color(nsColor: .quaternaryLabelColor)),
                    style: StrokeStyle(lineWidth: 1, dash: [2, 3])
                )
                return
            }

            let range = maximum - minimum
            let low = range > 0 ? minimum : minimum - 1
            let high = range > 0 ? maximum : maximum + 1
            let span = high - low
            let stepX = size.width / CGFloat(values.count - 1)
            let insetY: CGFloat = 1.5

            func point(at index: Int) -> CGPoint {
                let x = CGFloat(index) * stepX
                let normalized = (values[index] - low) / span
                let y = (size.height - insetY) - CGFloat(normalized) * (size.height - insetY * 2)
                return CGPoint(x: x, y: y)
            }

            var line = Path()
            line.move(to: point(at: 0))
            for index in 1..<values.count {
                line.addLine(to: point(at: index))
            }

            var fill = Path()
            fill.move(to: CGPoint(x: 0, y: size.height))
            fill.addLine(to: point(at: 0))
            for index in 1..<values.count {
                fill.addLine(to: point(at: index))
            }
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.closeSubpath()

            context.fill(fill, with: .color(color.opacity(0.10)))
            context.stroke(
                line,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            )
        }
        .accessibilityHidden(true)
    }
}
