import AppKit
import Combine
import EyeOfProvidenceCore
import SwiftUI

/// App-side state owner. Runs the sampler engine on the main run loop (each
/// tick costs ~5 ms), publishes popover state, and drives the menu bar label.
@MainActor
final class MonitorModel: ObservableObject {
    enum MenuBarDisplay: String, CaseIterable, Identifiable {
        case cpuAndTemperature
        case cpuOnly
        case temperatureOnly
        case dotOnly

        var id: String { rawValue }

        var title: String {
            switch self {
            case .cpuAndTemperature: return "CPU + temperature"
            case .cpuOnly: return "CPU only"
            case .temperatureOnly: return "Temperature only"
            case .dotOnly: return "Dot only"
            }
        }
    }

    struct Sparklines: Equatable {
        var cpu: [Double] = []
        var memoryUsedGiB: [Double] = []
        var thermalC: [Double] = []
        var diskFreeGB: [Double] = []
    }

    @Published private(set) var snapshot: MetricsSnapshot?
    @Published private(set) var statuses: StatusSet = .allNormal
    @Published private(set) var verdict = Verdict(text: "Starting…", level: .normal)
    @Published private(set) var culprits: [RankedCulprit] = []
    @Published private(set) var sparklines = Sparklines()
    @Published private(set) var paused = false
    @Published private(set) var alertsMutedUntil: Date?
    @Published var menuBarDisplay: MenuBarDisplay {
        didSet {
            guard oldValue != menuBarDisplay else { return }
            defaults.set(menuBarDisplay.rawValue, forKey: Self.menuBarDisplayKey)
            publishMenuBar()
        }
    }

    /// Called whenever the menu bar item should update.
    var onMenuBarUpdate: ((_ title: String, _ level: StatusLevel, _ display: MenuBarDisplay) -> Void)?
    /// Called when the popover gear button is pressed.
    var onOpenSettings: (() -> Void)?

    private static let menuBarDisplayKey = "menuBarDisplay"

    private let defaults: UserDefaults
    private let engine: SamplerEngine
    private let docker = DockerService()
    private let statusEngine = StatusEngine()
    private let verdictBuilder = VerdictBuilder()
    private let tracker = CulpritTracker()
    private let resolver = ProcessIdentityResolver()

    private var timer: Timer?
    private var popoverVisible = false
    private var sleeping = false
    private var lastSlowRefresh: TimeInterval = 0
    private var lastTopCulprit: RankedCulprit?
    private var lastRanked: [RankedCulprit] = []
    private var sensorDiagnostics: SensorDiagnostics?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.string(forKey: Self.menuBarDisplayKey) ?? ""
        self.menuBarDisplay = MenuBarDisplay(rawValue: saved) ?? .cpuAndTemperature
        self.engine = SamplerEngine()
        self.lastSlowRefresh = ProcessInfo.processInfo.systemUptime
        self.docker.onUpdate = { [weak self] in
            self?.refreshDockerChildren()
        }
        observeSleepWake()
        startInitialSample()
    }

    var alertsMuted: Bool {
        guard let until = alertsMutedUntil else { return false }
        return until > Date()
    }

    // MARK: - Lifecycle

    private func startInitialSample() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !self.paused, !self.sleeping else { return }
            self.sampleNow(includeProcesses: self.popoverVisible)
            self.rescheduleTimer()
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard popoverVisible != visible else { return }
        popoverVisible = visible
        if visible {
            // Expensive disk fields (Finder-style available capacity, Docker
            // image size) refresh when the popover opens, not every tick.
            engine.refreshSlowFields()
            lastSlowRefresh = ProcessInfo.processInfo.systemUptime
            // Container list + stats streams start only while the popover is open.
            docker.start()
            if !paused, !sleeping {
                sampleNow(includeProcesses: true)
                rescheduleTimer()
            }
        } else {
            docker.stop()
            if !paused, !sleeping {
                rescheduleTimer()
            }
        }
    }

    func togglePause() {
        paused.toggle()
        if paused {
            timer?.invalidate()
            timer = nil
        } else {
            if popoverVisible {
                engine.refreshSlowFields()
                lastSlowRefresh = ProcessInfo.processInfo.systemUptime
            }
            sampleNow(includeProcesses: popoverVisible)
            rescheduleTimer()
        }
    }

    func toggleAlertsMute() {
        if alertsMuted {
            alertsMutedUntil = nil
        } else {
            alertsMutedUntil = Date().addingTimeInterval(3600)
        }
    }

    private func observeSleepWake() {
        let center = NSWorkspace.shared.notificationCenter
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
        ]
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification,
        ]
        for name in sleepNames {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.setSleeping(true) }
            }
        }
        for name in wakeNames {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.setSleeping(false) }
            }
        }
    }

    private func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        if value {
            timer?.invalidate()
            timer = nil
        } else {
            sampleNow(includeProcesses: popoverVisible)
            rescheduleTimer()
        }
    }

    // MARK: - Sampling

    private func rescheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard !paused, !sleeping else { return }
        // 1 Hz while the popover is open, 5 s when only the menu bar is visible.
        let interval: TimeInterval = popoverVisible ? 1.0 : 5.0
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleTimerFire()
            }
        }
        newTimer.tolerance = interval * 0.1
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func handleTimerFire() {
        sampleNow(includeProcesses: popoverVisible)
    }

    private func sampleNow(includeProcesses: Bool) {
        let uptimeBefore = ProcessInfo.processInfo.systemUptime
        if uptimeBefore - lastSlowRefresh >= 60 {
            engine.refreshSlowFields()
            docker.refreshIfUnavailable()
            lastSlowRefresh = uptimeBefore
        }
        if includeProcesses {
            docker.tick()
        }

        let snap = engine.takeSnapshot(includeProcesses: includeProcesses)
        let now = snap.uptime

        let heatAverage = engine.history.heatTierLoad.average(lastSeconds: 60, endingAt: now)
        let newStatuses = statusEngine.step(
            at: now,
            snapshot: snap,
            heatTierAverage1m: heatAverage
        )

        if includeProcesses {
            // Never list the monitor itself as a culprit; its overhead lives
            // in Settings → About against the budget instead.
            let ownPID = getpid()
            let observed = snap.processes.filter { $0.pid != ownPID }
            let identities = resolver.identities(for: observed)
            lastRanked = tracker.update(at: now, processes: observed, identities: identities)
            refreshDockerChildren()
        }

        let newVerdict = verdictBuilder.make(
            at: now,
            snapshot: snap,
            statuses: newStatuses,
            heatTierPercent: heatAverage ?? snap.cpu?.heatTierPercent ?? 0,
            topCulprit: lastTopCulprit
        )

        let cpuValues = engine.history.cpuTotal
            .fineValues(lastSeconds: 300, endingAt: now).map(\.value)
        let memoryValues = engine.history.memoryUsed
            .fineValues(lastSeconds: 300, endingAt: now).map { $0.value / 1_073_741_824.0 }
        let thermalValues = engine.history.hottestDie
            .fineValues(lastSeconds: 300, endingAt: now).map(\.value)
        let diskValues = engine.history.diskAvailable
            .fineValues(lastSeconds: 300, endingAt: now).map { $0.value / 1_000_000_000.0 }

        statuses = newStatuses
        verdict = newVerdict
        sparklines = Sparklines(
            cpu: cpuValues,
            memoryUsedGiB: memoryValues,
            thermalC: thermalValues,
            diskFreeGB: diskValues
        )
        sensorDiagnostics = engine.sensorDiagnostics(from: snap)
        snapshot = snap
        publishMenuBar()
    }

    /// Rebuilds the visible culprit rows, attaching container children to the
    /// Docker VM group from the latest Docker stats. Called after each process
    /// sample and whenever Docker delivers a container update.
    private func refreshDockerChildren() {
        guard !lastRanked.isEmpty else {
            culprits = []
            return
        }
        let children = docker.culpritChildren()
        let enriched = lastRanked.map { item -> RankedCulprit in
            guard item.id == DockerProcessMatcher.groupID else { return item }
            return RankedCulprit(
                id: item.id,
                name: item.name,
                bundlePath: item.bundlePath,
                cpuPercent: item.cpuPercent,
                memoryBytes: item.memoryBytes,
                processCount: item.processCount,
                children: children,
                isDockerGroup: true
            )
        }
        culprits = Array(enriched.prefix(4))
        lastTopCulprit = enriched.first
    }

    // MARK: - Menu bar

    private func publishMenuBar() {
        guard let snapshot else {
            onMenuBarUpdate?("", .normal, menuBarDisplay)
            return
        }
        let cpuPart: String
        if let cpu = snapshot.cpu {
            cpuPart = String(format: "%3.0f%%", cpu.totalPercent)
        } else {
            cpuPart = "  —"
        }
        let tempPart: String
        if let temperature = snapshot.thermal.temperature?.hottestDieC {
            tempPart = String(format: "%2.0f°", temperature)
        } else {
            tempPart = " —"
        }
        let title: String
        switch menuBarDisplay {
        case .cpuAndTemperature:
            title = "CPU \(cpuPart) · \(tempPart)"
        case .cpuOnly:
            title = "CPU \(cpuPart)"
        case .temperatureOnly:
            title = tempPart.trimmingCharacters(in: .whitespaces)
        case .dotOnly:
            title = ""
        }
        onMenuBarUpdate?(title, statuses.worst, menuBarDisplay)
    }

    // MARK: - Diagnostics

    func diagnosticsText() -> String {
        guard let snapshot else { return "Eye of Providence — no sample yet." }
        let report = ProbeReport(
            milestone: "M2",
            topology: engine.topology,
            privateSensorCapabilities: PrivateSensors.capabilities,
            notes: [
                "Copied from Eye of Providence (Settings → About).",
                "Verdict: \(verdict.text)",
            ],
            sensors: sensorDiagnostics,
            sample: SampleReport(snapshot: snapshot),
            watch: nil
        )
        return report.textDescription()
    }
}
