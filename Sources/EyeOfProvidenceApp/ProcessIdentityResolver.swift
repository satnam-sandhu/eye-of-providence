import AppKit
import EyeOfProvidenceCore
import SwiftUI

/// Maps processes to culprit groups using LaunchServices: processes belonging
/// to an app bundle (including helper processes such as `*.helper` variants of
/// a running app) fold into that app; everything else groups by cleaned name.
@MainActor
final class ProcessIdentityResolver {
    func identities(for processes: [ProcessSample]) -> [Int32: ProcessIdentity] {
        // Only processes that could plausibly matter cost a LaunchServices lookup.
        let interesting = processes.filter {
            $0.cpuPercent >= 0.1 || $0.residentBytes >= 50 * 1_048_576
        }
        guard !interesting.isEmpty else { return [:] }

        let running = NSWorkspace.shared.runningApplications
        var mainByBundle: [String: NSRunningApplication] = [:]
        for app in running {
            guard let bundleID = app.bundleIdentifier else { continue }
            if let existing = mainByBundle[bundleID] {
                if existing.activationPolicy != .regular, app.activationPolicy == .regular {
                    mainByBundle[bundleID] = app
                }
            } else {
                mainByBundle[bundleID] = app
            }
        }

        var result: [Int32: ProcessIdentity] = [:]
        for process in interesting {
            guard let app = NSRunningApplication(processIdentifier: process.pid),
                  let bundleID = app.bundleIdentifier
            else {
                // XPC services and system daemons have no app bundle identity.
                let name = Self.cleanName(process.name)
                result[process.pid] = ProcessIdentity(groupID: "name:" + name, displayName: name)
                continue
            }

            var target = app
            let lowered = bundleID.lowercased()
            if let helperRange = lowered.range(of: ".helper") {
                let parentBundleID = String(bundleID[..<helperRange.lowerBound])
                if let parent = mainByBundle[parentBundleID] {
                    target = parent
                }
            }

            let rawName = target.localizedName ?? app.localizedName ?? process.name
            let name = Self.cleanName(rawName)
            result[process.pid] = ProcessIdentity(
                groupID: target.bundleIdentifier ?? "name:" + name,
                displayName: name,
                bundlePath: target.bundleURL?.path
            )
        }
        return result
    }

    static func cleanName(_ raw: String) -> String {
        var name = raw
        let lowered = name.lowercased()
        if let helperRange = lowered.range(of: " helper") {
            name = String(name[..<helperRange.lowerBound])
        }
        // XPC services often localize as "<Service> for com.apple.<...>".
        if let forRange = name.range(of: " for com.") {
            name = String(name[..<forRange.lowerBound])
        }
        if name.lowercased().hasPrefix("com.apple.") {
            name = String(name.dropFirst("com.apple.".count))
        }
        return name.trimmingCharacters(in: .whitespaces)
    }
}

/// Caches app icons by bundle path; falls back to a neutral SF Symbol.
@MainActor
final class IconProvider {
    static let shared = IconProvider()
    private var cache: [String: NSImage] = [:]

    func icon(for culprit: RankedCulprit) -> NSImage {
        if let path = culprit.bundlePath {
            if let cached = cache[path] { return cached }
            let icon = NSWorkspace.shared.icon(forFile: path)
            icon.size = NSSize(width: 16, height: 16)
            cache[path] = icon
            return icon
        }
        return placeholderSymbol()
    }

    private var cachedSymbol: NSImage?
    private func placeholderSymbol() -> NSImage {
        if let cachedSymbol { return cachedSymbol }
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        let image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) ?? NSImage(size: NSSize(width: 16, height: 16))
        cachedSymbol = image
        return image
    }
}
