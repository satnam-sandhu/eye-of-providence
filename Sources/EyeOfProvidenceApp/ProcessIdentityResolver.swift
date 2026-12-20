import AppKit
import EyeOfProvidenceCore
import SwiftUI

/// Maps processes to culprit groups using LaunchServices and Docker engine
/// detection: engine processes (VM + helpers) fold into one Docker group,
/// other app-bundle processes (including `.helper` variants) fold into their
/// app, and everything else groups by cleaned process name.
///
/// LaunchServices lookups (`NSRunningApplication`, `NSWorkspace.runningApplications`)
/// cost tens of milliseconds per batch, so identities are resolved once per
/// process and cached until the pid disappears or its name/path changes. After
/// warm-up a tick only does dictionary lookups (a fraction of a millisecond).
@MainActor
final class ProcessIdentityResolver {
    private struct Cached {
        let name: String
        let path: String?
        let directEngine: DockerProcessMatcher.EngineMatch?
        let isGenericVM: Bool
        let normalIdentity: ProcessIdentity
    }

    private var cache: [Int32: Cached] = [:]
    private var runningAppsCache: (fetchedAt: TimeInterval, mainByBundle: [String: NSRunningApplication])?

    func identities(for processes: [ProcessSample]) -> [Int32: ProcessIdentity] {
        // Drop entries for processes that no longer exist (also guards against pid reuse).
        if cache.count > processes.count + 16 {
            let live = Set(processes.map(\.pid))
            cache = cache.filter { live.contains($0.key) }
        }

        // 1. Resolve only unknown or changed processes (LaunchServices lives here).
        for process in processes {
            if let cached = cache[process.pid],
               cached.name == process.name,
               cached.path == process.executablePath {
                continue
            }
            let direct = DockerProcessMatcher.directMatch(
                name: process.name,
                executablePath: process.executablePath
            )
            let genericVM = DockerProcessMatcher.isGenericVirtualizationVM(
                name: process.name,
                executablePath: process.executablePath
            )
            cache[process.pid] = Cached(
                name: process.name,
                path: process.executablePath,
                directEngine: direct,
                isGenericVM: genericVM,
                normalIdentity: resolveNormalIdentity(for: process)
            )
        }

        // 2. Engine detection from cached direct matches (cheap dictionary lookups).
        var engine: DockerProcessMatcher.EngineMatch?
        for process in processes {
            if let direct = cache[process.pid]?.directEngine {
                engine = direct
                break
            }
        }

        // 3. Build identities for engine processes and UI-relevant processes.
        var result: [Int32: ProcessIdentity] = [:]
        for process in processes {
            guard let cached = cache[process.pid] else { continue }
            if let direct = cached.directEngine {
                result[process.pid] = ProcessIdentity(
                    groupID: DockerProcessMatcher.groupID,
                    displayName: direct.label,
                    bundlePath: direct.bundlePath
                )
                continue
            }
            // Docker Desktop's VM is the generic Virtualization.framework service;
            // attribute it to whichever engine is running right now.
            if cached.isGenericVM, let engine {
                result[process.pid] = ProcessIdentity(
                    groupID: DockerProcessMatcher.groupID,
                    displayName: engine.label,
                    bundlePath: engine.bundlePath
                )
                continue
            }
            guard process.cpuPercent >= 0.1 || process.residentBytes >= 50 * 1_048_576 else { continue }
            result[process.pid] = cached.normalIdentity
        }
        return result
    }

    private func resolveNormalIdentity(for process: ProcessSample) -> ProcessIdentity {
        guard let app = NSRunningApplication(processIdentifier: process.pid),
              let bundleID = app.bundleIdentifier
        else {
            // XPC services and system daemons have no app bundle identity.
            let name = Self.cleanName(process.name)
            return ProcessIdentity(groupID: "name:" + name, displayName: name)
        }

        var target = app
        let lowered = bundleID.lowercased()
        if let helperRange = lowered.range(of: ".helper") {
            let parentBundleID = String(bundleID[..<helperRange.lowerBound])
            if let parent = mainRunningApps()[parentBundleID] {
                target = parent
            }
        }

        let rawName = target.localizedName ?? app.localizedName ?? process.name
        let name = Self.cleanName(rawName)
        return ProcessIdentity(
            groupID: target.bundleIdentifier ?? "name:" + name,
            displayName: name,
            bundlePath: target.bundleURL?.path
        )
    }

    /// Bundle-id → main running app map, cached briefly (helpers only need it on first sight).
    private func mainRunningApps() -> [String: NSRunningApplication] {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = runningAppsCache, now - cached.fetchedAt < 15 {
            return cached.mainByBundle
        }
        var map: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier else { continue }
            if let existing = map[bundleID] {
                if existing.activationPolicy != .regular, app.activationPolicy == .regular {
                    map[bundleID] = app
                }
            } else {
                map[bundleID] = app
            }
        }
        runningAppsCache = (now, map)
        return map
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
