import Foundation

/// Display formatting shared by the popover, window and verdicts.
public enum Formatters {
    public static func cpuPercent(_ value: Double) -> String {
        if value >= 10 { return String(format: "%.0f%%", value) }
        return String(format: "%.1f%%", value)
    }

    public static func temperature(_ celsius: Double) -> String {
        String(format: "%.0f°", celsius)
    }

    /// Memory and swap are binary GiB rendered with a "GB" label (as macOS does).
    public static func memoryGB(_ bytes: UInt64) -> String {
        let gib = Double(bytes) / 1_073_741_824.0
        if gib >= 100 { return String(format: "%.0f GB", gib) }
        return String(format: "%.1f GB", gib)
    }

    public static func memoryGBValue(_ bytes: UInt64) -> Double {
        Double(bytes) / 1_073_741_824.0
    }

    /// Disk capacity uses decimal GB to match Finder and System Settings.
    public static func diskGB(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 100 { return String(format: "%.0f GB", gb) }
        return String(format: "%.1f GB", gb)
    }

    public static func diskGBValue(_ bytes: UInt64) -> Double {
        Double(bytes) / 1_000_000_000.0
    }

    public static func megabytes(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024.0) }
        if mb >= 100 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f MB", mb)
    }

    public static func durationShort(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }
}
