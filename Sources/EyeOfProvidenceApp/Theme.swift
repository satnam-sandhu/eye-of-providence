import AppKit
import EyeOfProvidenceCore
import SwiftUI

/// Quiet-native visual tokens. Colour is a signal, not decoration: normal is
/// neutral, elevated is orange, high is red.
enum Theme {
    static let popoverWidth: CGFloat = 360
    static let padding: CGFloat = 14
    static let tileGutter: CGFloat = 10
    static let tileCornerRadius: CGFloat = 10

    static func statusColor(_ level: StatusLevel) -> Color {
        switch level {
        case .normal: return Color(nsColor: .secondaryLabelColor)
        case .elevated: return Color(nsColor: .systemOrange)
        case .high: return Color(nsColor: .systemRed)
        }
    }

    static func statusNSColor(_ level: StatusLevel) -> NSColor {
        switch level {
        case .normal: return .tertiaryLabelColor
        case .elevated: return .systemOrange
        case .high: return .systemRed
        }
    }

    static var tileFill: Color { Color.primary.opacity(0.055) }
    static var tileStroke: Color { Color.primary.opacity(0.07) }
}
