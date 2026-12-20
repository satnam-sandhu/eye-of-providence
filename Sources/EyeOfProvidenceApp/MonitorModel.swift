import AppKit
import Combine
import EyeOfProvidenceCore
import ServiceManagement
import SwiftUI

/// App-side state owner. Runs the sampler engine on the main run loop (each
/// tick costs a few milliseconds), publishes popover state, evaluates alerts
/// and drives the menu bar label.
@MainActor
final class MonitorModel: ObservableObject {
    enum MenuBarDisplay: String, CaseIterable, Identifiable {
        case cpuAndTemperature
        case sparklineAndTemperature
        case cpuOnly
        case temperatureOnly
        case dotOnly

        var id: String { rawValue }

        var title: String {
            switch self {
            case .cpuAndTemperature: return "CPU + temperature"
            case .sparklineAndTemperature: return "CPU sparkline + temperature"
            case .cpuOnly: return "CPU only"
            case .temperatureOnly: return "Temperature only"
            case .dotOnly: return "Dot only"
            }
        }
    }

    /// Manual override for the thermal threshold profile (calibration aid).
    enum ThermalProfileOverride: String, CaseIterable, Identifiable {
        case automatic
        case fanless
        case fanned

        var id: String { rawValue }

        var title: String {
            switch self {
            case .automatic: return "Automatic (SMC fan count)"
            case .fanless: return "Fanless (82/100 °C)"
            case .fanned: return "Fanned (90/104 °C)"
            }
        }
    }

    enum SamplingCadence: String, CaseIterable, Identifiable {
        case efficiency
        case responsive

        var id: String { rawValue }

        var title: String {
            switch self {
            case .efficiency: return "Efficiency (recommended)"
            case .responsive: return "Responsive"
            }
        }

        /// Menu-bar-only cadence.
        var hiddenInterval: TimeInterval {
            self == .efficiency ? 5.0 : 3.0
        }

        /// Popover-open cadence.
        var visibleInterval: TimeInterval {
            self == .efficiency ? 1.0 : 0.5
        }
    }

    struct Sparklines: Equatable {
        var cpu: [Double] = []
        var memoryUsedGiB: [Double] = []
        var thermalC: [Double] = []
        var diskFreeGB: [Double] = []
    }

    // MARK: - Published state

    @Published private(set) var snapshot: MetricsSnapshot?
    @Published private(set) var statuses: StatusSet = .allNormal
    @Published private(set) var verdict = Verdict(text: "Starting…", level: .normal)
    @Published private(set) var culprits: [RankedCulprit] = []
    @Published private(set) var sparklines = Sparklines()
    @Published private(set) var paused = false
    @Published private(set) var alertsMutedUntil: Date?
    @Published private(set) var events: [AlertEvent] = []
    /// Fallback alert shown in the popover when a system notification could not be delivered.
    @Published private(set) var bannerAlert: AlertNotification?
    @Published private(set) var isLowPowerMode = false
    @Published private(set) var launchAtLoginEnabled = false
    @Published private(set) var launchAtLoginError: String?
    @Published private(set) var notificationsAuthorized = false
    @Published private(set) var dockerAvailable = false
    @Published private(set) var dockerEngineLabel = "Docker Desktop VM"
    @Published private(set) var dockerSocketPath: String?
    @Published private(set) var dockerContainerCount = 0
    /// Top memory holders grouped by app, ranked by physical footprint.
    @Published private(set) var memoryLeaders: [RankedCulprit] = []
    /// Docker VM reserved memory limit vs in-VM container usage.
    @Published private(set) var dockerMemorySummary: DockerMemorySummary?
    /// Processes with the highest current disk read+write throughput.
    @Published private(set) var diskWriters: [ProcessSample] = []
    /// Last resolved process identities (used by the process explorer's group-by-app mode).
    @Published private(set) var processIdentities: [Int32: ProcessIdentity] = [:]
    /// Rolling per-process CPU averages for the process explorer.
    struct ProcessAverage: Equatable {
        let oneMinute: Double
        let fiveMinute: Double
    }
    @Published private(set) var processAverages: [Int32: ProcessAverage] = [:]
    private var processCPUSamples: [Int32: (name: String, samples: [(time: TimeInterval, cpu: Double)])] = [:]

    @Published var menuBarDisplay: MenuBarDisplay {
        didSet {
            guard oldValue != menuBarDisplay else { return }
            defaults.set(menuBarDisplay.rawValue, forKey: Self.menuBarDisplayKey)
            publishMenuBar()
        }
    }

    @Published var cadence: SamplingCadence {
        didSet {
            guard oldValue != cadence else { return }
            defaults.set(cadence.rawValue, forKey: Self.cadenceKey)
            rescheduleTimer()
        }
    }

    @Published var alerts: AlertConfiguration {
        didSet {
            guard oldValue != alerts else { return }
            persistAlerts()
            alertEngine.configuration = alerts
        }
    }

    @Published var lowPowerModePauseEnabled: Bool {
        didSet {
            guard oldValue != lowPowerModePauseEnabled else { return }
            defaults.set(lowPowerModePauseEnabled, forKey: Self.lowPowerKey)
            updateLowPowerMode()
        }
    }

    @Published var showDockerContainers: Bool {
        didSet {
            guard oldValue != showDockerContainers else { return }
            defaults.set(showDockerContainers, forKey: Self.showDockerKey)
            if !showDockerContainers {
                docker.stop()
            } else if popoverVisible {
                docker.start()
            }
            refreshDockerChildren()
        }
    }

    @Published var thermalProfileOverride: ThermalProfileOverride {
        didSet {
            guard oldValue != thermalProfileOverride else { return }
            defaults.set(thermalProfileOverride.rawValue, forKey: Self.thermalProfileKey)
        }
    }

    /// Custom pinned group: process names matching `pinnedGroupProcesses`
    /// (comma-separated, case-insensitive exact names) fold into one culprit row.
    /// Optional numeric override for the "thermal high" die threshold (°C).
    /// Blank/invalid = use the active profile's default (fanless 100 / fanned 104).
    @Published var thermalHighOverrideText: String {
        didSet {
            guard oldValue != thermalHighOverrideText else { return }
            defaults.set(thermalHighOverrideText, forKey: Self.thermalHighOverrideKey)
            applyThermalOverride()
        }
    }

    @Published var pinnedGroupName: String {
        didSet {
            guard oldValue != pinnedGroupName else { return }
            defaults.set(pinnedGroupName, forKey: Self.pinnedGroupNameKey)
        }
    }

    @Published var pinnedGroupProcesses: String {
        didSet {
            guard oldValue != pinnedGroupProcesses else { return }
            defaults.set(pinnedGroupProcesses, forKey: Self.pinnedGroupProcessesKey)
        }
    }

    /// Called whenever the menu bar item should update.
    var onMenuBarUpdate: ((_ title: String, _ level: StatusLevel, _ display: MenuBarDisplay) -> Void)?
    /// Called when the popover gear button is pressed.
    var onOpenSettings: (() -> Void)?
    /// Called when a delivered notification is clicked.
    var onOpenPopover: (() -> Void)?
    /// Called by the popover's "Open Dashboard" link or by clicking a tile.
    var onOpenDashboard: ((DashboardSection) -> Void)?

    // MARK: - Keys

    private static let menuBarDisplayKey = "menuBarDisplay"
    private static let cadenceKey = "cadence"
    private static let lowPowerKey = "lowPowerModePauseEnabled"
    private static let showDockerKey = "showDockerContainers"
    private static let thermalProfileKey = "thermalProfileOverride"
    private static let thermalHighOverrideKey = "thermalHighOverrideText"
    private static let pinnedGroupNameKey = "pinnedGroupName"
    private static let pinnedGroupProcessesKey = "pinnedGroupProcesses"
    private static let alertKeyPrefix = "alert."

    // MARK: - Dependencies

    private let defaults: UserDefaults
    private let engine: SamplerEngine
    private let docker = DockerService()
    private let alertEngine: AlertEngine
    private let notifications = NotificationService.shared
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
    private var bannerAlertExpiresAt: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []
    private var recentSelfCPU: [Double] = []
    private var historyDB: HistoryDatabase?
    private var lastSavedBuckets: [String: TimeInterval] = [:]
    private var lastPersistAt: TimeInterval = 0
    private var lastPersistedEventsKey = ""

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedDisplay = defaults.string(forKey: Self.menuBarDisplayKey) ?? ""
        self.menuBarDisplay = MenuBarDisplay(rawValue: savedDisplay) ?? .cpuAndTemperature
        self.cadence = SamplingCadence(rawValue: defaults.string(forKey: Self.cadenceKey) ?? "") ?? .efficiency
        let loadedAlerts = Self.loadAlerts(from: defaults)
        self.alerts = loadedAlerts
        self.lowPowerModePauseEnabled = defaults.object(forKey: Self.lowPowerKey) as? Bool ?? true
        self.showDockerContainers = defaults.object(forKey: Self.showDockerKey) as? Bool ?? true
        self.thermalProfileOverride = ThermalProfileOverride(rawValue: defaults.string(forKey: Self.thermalProfileKey) ?? "") ?? .automatic
        self.thermalHighOverrideText = defaults.string(forKey: Self.thermalHighOverrideKey) ?? ""
        self.pinnedGroupName = defaults.string(forKey: Self.pinnedGroupNameKey) ?? "Helix stack"
        self.pinnedGroupProcesses = defaults.string(forKey: Self.pinnedGroupProcessesKey) ?? "helix, rust-analyzer, cargo, rustc, rustc_driver"
        self.alertEngine = AlertEngine(configuration: loadedAlerts, timings: Self.loadAlertTimings())
        self.engine = SamplerEngine()
        self.lastSlowRefresh = ProcessInfo.processInfo.systemUptime
        self.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        self.launchAtLoginEnabled = SMAppService.mainApp.status == .enabled

        self.historyDB = HistoryDatabase(path: HistoryDatabase.defaultURL().path)
        restorePersistedHistory()
        applyThermalOverride()

        self.docker.onUpdate = { [weak self] in self?.refreshDockerChildren() }
        syncDockerState()
        observeSleepWake()
        observePowerState()
        notifications.onTap = { [weak self] in self?.onOpenPopover?() }
        Task { @MainActor [weak self] in
            await NotificationService.shared.configure()
            self?.notificationsAuthorized = NotificationService.shared.canDeliver
        }
        startInitialSample()
    }

    // MARK: - Derived flags

    var alertsMuted: Bool {
        guard let until = alertsMutedUntil else { return false }
        return until > Date()
    }

    /// True while sampling is paused because Low Power Mode is on and the
    /// user left that behaviour enabled.
    var lowPowerPaused: Bool {
        lowPowerModePauseEnabled && isLowPowerMode
    }

    var effectivelyPaused: Bool {
        paused || lowPowerPaused
    }

    /// Thermal threshold profile actually in use: automatic (from SMC fan
    /// count) or a manual calibration override.
    var effectiveIsFanless: Bool {
        switch thermalProfileOverride {
        case .automatic: return engine.isFanless
        case .fanless: return true
        case .fanned: return false
        }
    }

    /// Parsed numeric high-die-threshold override (valid range 70–115 °C).
    var parsedThermalHighOverride: Double? {
        let trimmed = thermalHighOverrideText.trimmingCharacters(in: .whitespaces)
        guard let value = Double(trimmed), value >= 70, value <= 115 else { return nil }
        return value
    }

    /// Applies the optional high-die override to status and alert engines.
    /// Without an override the profile defaults (fanless 100 / fanned 104) apply;
    /// an override shifts the fanned threshold by the same 4 °C delta.
    private func applyThermalOverride() {
        let override = parsedThermalHighOverride
        let fanless = override ?? 100.0
        let fanned = override.map { $0 + 4.0 } ?? 104.0
        statusEngine.thresholds.thermalHighDieFanless = fanless
        statusEngine.thresholds.thermalHighDieFanned = fanned
        alertEngine.timings.thermalHighDieFanless = fanless
        alertEngine.timings.thermalHighDieFanned = fanned
    }

    /// Human description of what the SMC reported for this Mac.
    var detectedCoolingLabel: String {
        engine.isFanless ? "detected fanless (SMC FNum = 0)" : "detected \(engine.fanCount) fan(s) (SMC FNum = \(engine.fanCount))"
    }

    // MARK: - Lifecycle

    private func startInitialSample() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !self.effectivelyPaused, !self.sleeping else { return }
            self.sampleNow(includeProcesses: true)
            self.rescheduleTimer()
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard popoverVisible != visible else { return }
        popoverVisible = visible
        if visible {
            // Expensive disk fields refresh when the popover opens, not every tick.
            engine.refreshSlowFields()
            lastSlowRefresh = ProcessInfo.processInfo.systemUptime
            // Container list + stats streams start only while the popover is open.
            if showDockerContainers { docker.start() }
            if !effectivelyPaused, !sleeping {
                sampleNow(includeProcesses: true)
                rescheduleTimer()
            }
        } else {
            if showDockerContainers { docker.stop() }
            rescheduleTimer()
        }
    }

    func togglePause() {
        paused.toggle()
        if paused {
            stopTimer()
        } else if !lowPowerPaused, !sleeping {
            if popoverVisible {
                engine.refreshSlowFields()
                lastSlowRefresh = ProcessInfo.processInfo.systemUptime
            }
            sampleNow(includeProcesses: true)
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

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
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

    private func observePowerState() {
        let token = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateLowPowerMode() }
        }
        observers.append(token)
    }

    private func updateLowPowerMode() {
        let newValue = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard newValue != isLowPowerMode else { return }
        isLowPowerMode = newValue
        if newValue && lowPowerModePauseEnabled {
            stopTimer()
        } else if !newValue && !effectivelyPaused && !sleeping {
            sampleNow(includeProcesses: true)
            rescheduleTimer()
        }
    }

    private func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        if value {
            stopTimer()
        } else if !effectivelyPaused {
            sampleNow(includeProcesses: true)
            rescheduleTimer()
        }
    }

    // MARK: - Sampling

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func rescheduleTimer() {
        stopTimer()
        guard !effectivelyPaused, !sleeping else { return }
        let interval = popoverVisible ? cadence.visibleInterval : cadence.hiddenInterval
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
        // Processes are sampled even while the popover is closed (at the slower
        // menu-bar cadence) so culprit alerts fire while you are working.
        sampleNow(includeProcesses: true)
    }

    private func sampleNow(includeProcesses: Bool) {
        let profiling = ProcessInfo.processInfo.environment["EOP_PROFILE"] != nil
        let tickStart = MonotonicClock.nowNs()
        let uptimeBefore = ProcessInfo.processInfo.systemUptime
        if uptimeBefore - lastSlowRefresh >= 60 {
            engine.refreshSlowFields()
            if showDockerContainers { docker.refreshIfUnavailable() }
            lastSlowRefresh = uptimeBefore
        }
        if includeProcesses {
            docker.tick()
        }

        let snap = engine.takeSnapshot(includeProcesses: includeProcesses)
        let engineNs = MonotonicClock.nowNs() - tickStart
        let now = snap.uptime

        let heatAverage = engine.history.heatTierLoad.average(lastSeconds: 60, endingAt: now)
        let newStatuses = statusEngine.step(
            at: now,
            snapshot: snap,
            heatTierAverage1m: heatAverage,
            isFanless: effectiveIsFanless
        )

        if includeProcesses {
            // Never list the monitor itself as a culprit; its overhead lives
            // in Settings → About against the budget instead.
            let ownPID = getpid()
            let observed = snap.processes.filter { $0.pid != ownPID }
            let resolverStart = MonotonicClock.nowNs()
            var identities = resolver.identities(for: observed)
            // Pinned group: fold matching process names into one custom culprit row.
            let pinnedName = pinnedGroupName.trimmingCharacters(in: .whitespaces)
            let pinnedTokens = Set(
                pinnedGroupProcesses
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    .filter { !$0.isEmpty }
            )
            if !pinnedName.isEmpty, !pinnedTokens.isEmpty {
                for process in observed where pinnedTokens.contains(process.name.lowercased()) {
                    identities[process.pid] = ProcessIdentity(groupID: "pinned-group", displayName: pinnedName)
                }
            }
            let resolverNs = MonotonicClock.nowNs() - resolverStart
            processIdentities = identities
            // Rolling CPU samples per pid (last 5 minutes) → 1 m / 5 m averages.
            var nextSamples: [Int32: (name: String, samples: [(time: TimeInterval, cpu: Double)])] = [:]
            nextSamples.reserveCapacity(observed.count)
            var averages: [Int32: ProcessAverage] = [:]
            for process in observed {
                var entry: (name: String, samples: [(time: TimeInterval, cpu: Double)]) =
                    processCPUSamples[process.pid].flatMap { $0.name == process.name ? $0 : nil }
                    ?? (name: process.name, samples: [])
                entry.samples.append((now, process.cpuPercent))
                while let first = entry.samples.first, first.time < now - 300 { entry.samples.removeFirst() }
                nextSamples[process.pid] = entry
                let recent1 = entry.samples.filter { $0.time >= now - 60 }
                let avg1 = recent1.isEmpty ? 0 : recent1.reduce(0.0) { $0 + $1.cpu } / Double(recent1.count)
                let avg5 = entry.samples.isEmpty ? 0 : entry.samples.reduce(0.0) { $0 + $1.cpu } / Double(entry.samples.count)
                if avg1 >= 0.1 || avg5 >= 0.1 {
                    averages[process.pid] = ProcessAverage(oneMinute: avg1, fiveMinute: avg5)
                }
            }
            processCPUSamples = nextSamples
            processAverages = averages
            let trackerStart = MonotonicClock.nowNs()
            lastRanked = tracker.update(at: now, processes: observed, identities: identities)
            let trackerNs = MonotonicClock.nowNs() - trackerStart
            memoryLeaders = CulpritTracker.memoryLeaders(processes: observed, identities: identities, limit: 5)
            diskWriters = observed
                .filter { $0.diskReadBytesPerSecond + $0.diskWriteBytesPerSecond >= 100_000 }
                .sorted {
                    ($0.diskReadBytesPerSecond + $0.diskWriteBytesPerSecond)
                        > ($1.diskReadBytesPerSecond + $1.diskWriteBytesPerSecond)
                }
                .prefix(5)
                .map { $0 }
            refreshDockerChildren()
            if profiling {
                let toMs: (UInt64) -> String = { String(format: "%.2f", Double($0) / 1_000_000.0) }
                let line = "EOP_TICK visible=\(popoverVisible) engine=\(toMs(engineNs))ms resolver=\(toMs(resolverNs))ms tracker=\(toMs(trackerNs))ms processes=\(observed.count)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
        }

        let newVerdict = verdictBuilder.make(
            at: now,
            snapshot: snap,
            statuses: newStatuses,
            heatTierPercent: heatAverage ?? snap.cpu?.heatTierPercent ?? 0,
            topCulprit: lastTopCulprit,
            isFanless: effectiveIsFanless,
            topMemoryCulprit: memoryLeaders.first,
            dockerMemory: dockerMemorySummary
        )

        // Alerts: evaluated on every tick (also while the popover is closed).
        if let alert = alertEngine.step(
            at: now,
            snapshot: snap,
            topCulprit: lastTopCulprit,
            heatTierCapacityPercent: engine.topology.heatTierCapacityPercent,
            isFanless: effectiveIsFanless,
            muted: alertsMuted,
            topMemoryCulprit: memoryLeaders.first
        ) {
            handleAlert(alert, at: now)
        }
        events = alertEngine.recentEvents(limit: 8)
        if bannerAlert != nil, now >= bannerAlertExpiresAt {
            bannerAlert = nil
        }
        let wallNow = snap.timestamp.timeIntervalSince1970
        if now - lastPersistAt >= 60 {
            lastPersistAt = now
            historyDB?.saveNewRollups(store: engine.history, uptimeNow: now, wallNow: wallNow, lastSaved: &lastSavedBuckets)
        }
        persistEventsIfNeeded(uptimeNow: now, wallNow: wallNow)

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
        if let usage = snap.selfUsage {
            recentSelfCPU.append(usage.cpuPercent)
            if recentSelfCPU.count > 12 { recentSelfCPU.removeFirst(recentSelfCPU.count - 12) }
        }
        sensorDiagnostics = engine.sensorDiagnostics(from: snap)
        snapshot = snap
        publishMenuBar()
        if profiling {
            let totalMs = Double(MonotonicClock.nowNs() - tickStart) / 1_000_000.0
            let line = String(
                format: "EOP_TICK_TOTAL %.2fms self=%.2f%% footprint=%.1fMB\n",
                totalMs,
                snap.selfUsage?.cpuPercent ?? 0,
                Double(snap.selfUsage?.footprintBytes ?? 0) / 1_048_576.0
            )
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    // MARK: - Opt-in actions (always behind an explicit confirmation dialog)

    /// Asks for confirmation, then gracefully stops a Docker container.
    func confirmAndStopContainer(id: String, name: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Stop container “\(name)”?"
        alert.informativeText = "Docker will send SIGTERM and wait up to 20 seconds. Only stop containers you own or started yourself."
        alert.addButton(withTitle: "Stop Container")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error = await self.docker.stopContainer(id: id) {
                let failure = NSAlert()
                failure.alertStyle = .warning
                failure.messageText = "Could not stop “\(name)”"
                failure.informativeText = error
                failure.addButton(withTitle: "OK")
                failure.runModal()
            }
        }
    }

    /// Asks for confirmation, then pauses or resumes a Docker container.
    func confirmAndSetContainerPaused(id: String, name: String, paused: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = paused ? "Pause container “\(name)”?" : "Resume container “\(name)”?"
        alert.informativeText = paused
            ? "Docker freezes all processes in the container. Network connections stay open and may time out; resume it from the same menu."
            : "Docker resumes the container's frozen processes."
        alert.addButton(withTitle: paused ? "Pause Container" : "Resume Container")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error = await self.docker.setContainerPaused(id: id, paused: paused) {
                let failure = NSAlert()
                failure.alertStyle = .warning
                failure.messageText = paused ? "Could not pause “\(name)”" : "Could not resume “\(name)”"
                failure.informativeText = error
                failure.addButton(withTitle: "OK")
                failure.runModal()
            }
        }
    }

    /// Asks for confirmation, then quits the app behind a top-consumer row.
    func confirmAndQuitApp(culprit: RankedCulprit) {
        let application: NSRunningApplication?
        if !culprit.id.hasPrefix("name:"), !culprit.id.hasPrefix("docker"), culprit.id.contains(".") {
            application = NSRunningApplication.runningApplications(withBundleIdentifier: culprit.id).first
        } else {
            application = nil
        }
        let target = application ?? NSWorkspace.shared.runningApplications.first { $0.localizedName == culprit.name || $0.bundleIdentifier == culprit.id }
        guard let target else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit “\(culprit.name)”?"
        alert.informativeText = "This asks the app to quit normally, like ⌘Q. Unsaved work may prompt you in that app."
        alert.addButton(withTitle: "Quit App")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        target.terminate()
    }

    // MARK: - Alerts

    private func handleAlert(_ alert: AlertNotification, at uptime: TimeInterval) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let delivered = await self.notifications.deliver(alert)
            self.notificationsAuthorized = self.notifications.canDeliver
            if delivered {
                self.bannerAlert = nil
            } else {
                // Fallback path: amber menu bar dot + in-app banner for 10 minutes.
                self.bannerAlert = alert
                self.bannerAlertExpiresAt = uptime + 600
                self.publishMenuBar()
            }
            if ProcessInfo.processInfo.environment["EOP_DEBUG_LOG"] == "1" {
                let line = "EOP_ALERT rule=\(alert.rule.rawValue) delivered=\(delivered) title=\(alert.title)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
    }

    /// QA hook: `EOP_ALERT_FAST=1` shortens dwells and cooldowns so the alert
    /// path can be exercised in seconds instead of minutes.
    private static func loadAlertTimings() -> AlertTimings {
        var timings = AlertTimings()
        guard ProcessInfo.processInfo.environment["EOP_ALERT_FAST"] == "1" else { return timings }
        timings.cpuDwell = 5
        timings.thermalDwell = 5
        timings.memoryWarningDwell = 4
        timings.diskDwell = 5
        timings.chargingWarmDwell = 5
        timings.cpuCooldown = 30
        timings.thermalCooldown = 30
        timings.memoryCooldown = 30
        timings.diskCooldown = 300
        timings.chargingWarmCooldown = 30
        timings.globalRateLimit = 8
        timings.cpuRearmAfterClear = 5
        return timings
    }

    func dismissAlertBanner() {
        bannerAlert = nil
        publishMenuBar()
    }

    /// Sends a harmless notification through the same path real alerts use,
    /// so the user can verify delivery (or the fallback banner).
    func sendTestAlert() {
        let now = snapshot?.uptime ?? ProcessInfo.processInfo.systemUptime
        let alert = AlertNotification(
            id: "test-\(Int(now))",
            rule: .thermalHigh,
            title: "Test alert",
            body: "This is how Eye of Providence will tap you on the shoulder. No action needed.",
            level: .elevated,
            firedAt: now
        )
        handleAlert(alert, at: now)
    }

    // MARK: - Docker grouping

    /// Rebuilds the visible culprit rows, attaching container children to the
    /// Docker VM group from the latest Docker stats. Called after each process
    /// sample and whenever Docker delivers a container update.
    private func refreshDockerChildren() {
        syncDockerState()
        guard !lastRanked.isEmpty else {
            culprits = []
            return
        }
        let children = showDockerContainers ? docker.culpritChildren() : []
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

    private func syncDockerState() {
        dockerAvailable = docker.available
        dockerEngineLabel = docker.engineLabel
        dockerSocketPath = docker.socketPath
        dockerContainerCount = docker.containers.count
        dockerMemorySummary = docker.memorySummary()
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
        case .cpuAndTemperature, .sparklineAndTemperature:
            title = "CPU \(cpuPart) · \(tempPart)"
        case .cpuOnly:
            title = "CPU \(cpuPart)"
        case .temperatureOnly:
            title = tempPart.trimmingCharacters(in: .whitespaces)
        case .dotOnly:
            title = ""
        }
        // A fallback alert (no system notification available) turns the dot amber.
        let level = max(statuses.worst, bannerAlert != nil ? StatusLevel.elevated : StatusLevel.normal)
        onMenuBarUpdate?(title, level, menuBarDisplay)
    }

    // MARK: - Persistence helpers

    private static func loadAlerts(from defaults: UserDefaults) -> AlertConfiguration {
        var config = AlertConfiguration()
        for rule in AlertRule.allCases {
            let key = alertKeyPrefix + rule.rawValue
            if defaults.object(forKey: key) != nil {
                config.setEnabled(rule, defaults.bool(forKey: key))
            }
        }
        return config
    }

    private func persistAlerts() {
        for rule in AlertRule.allCases {
            defaults.set(alerts.isEnabled(rule), forKey: Self.alertKeyPrefix + rule.rawValue)
        }
    }

    // MARK: - Formatting for the UI

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    /// Wall-clock string (e.g. "14:32") for an event timestamp expressed on the
    /// monotonic uptime clock.
    func clockString(forUptime uptime: TimeInterval) -> String {
        let referenceDate = snapshot?.timestamp ?? Date()
        let referenceUptime = snapshot?.uptime ?? uptime
        let date = referenceDate.addingTimeInterval(uptime - referenceUptime)
        return Self.clockFormatter.string(from: date)
    }

    // MARK: - History persistence (SQLite: 7-day 5-minute rollups + events)

    private func restorePersistedHistory() {
        guard let db = historyDB else { return }
        let wallNow = Date().timeIntervalSince1970
        let uptimeNow = ProcessInfo.processInfo.systemUptime
        let loaded = db.loadRollups(since: wallNow - ChartRange.sevenDays.seconds)
        for (name, rollups) in loaded {
            let converted = rollups.map { rollup in
                RollupSample(
                    bucketStart: rollup.bucketStart - wallNow + uptimeNow,
                    mean: rollup.mean,
                    peak: rollup.peak,
                    count: rollup.count
                )
            }
            engine.history.restoreFiveMinuteRollups(named: name, converted)
            if let last = rollups.last { lastSavedBuckets[name] = last.bucketStart }
        }
        let restored = db.loadEvents()
            .filter { $0.firedAt >= wallNow - 86_400 }
            .map { event in
                AlertEvent(
                    id: event.id,
                    rule: event.rule,
                    title: event.title,
                    body: event.body,
                    level: event.level,
                    firedAt: event.firedAt - wallNow + uptimeNow,
                    clearedAt: event.clearedAt.map { $0 - wallNow + uptimeNow }
                )
            }
        alertEngine.restoreEvents(restored)
    }

    private func persistEventsIfNeeded(uptimeNow: TimeInterval, wallNow: TimeInterval) {
        guard let db = historyDB else { return }
        let all = alertEngine.events
        let key = all.map { "\($0.id):\($0.clearedAt.map { String(Int($0)) } ?? "-")" }.joined(separator: "|")
        guard key != lastPersistedEventsKey else { return }
        lastPersistedEventsKey = key
        let converted = all.map { event in
            AlertEvent(
                id: event.id,
                rule: event.rule,
                title: event.title,
                body: event.body,
                level: event.level,
                firedAt: event.firedAt - uptimeNow + wallNow,
                clearedAt: event.clearedAt.map { $0 - uptimeNow + wallNow }
            )
        }
        db.replaceEvents(converted)
    }

    // MARK: - Dashboard data access

    var topology: ChipInfo { engine.topology }

    /// History values in display units for a metric and range.
    func historyValues(for metric: HistoryMetric, range: ChartRange) -> [TimedValue] {
        let now = snapshot?.uptime ?? ProcessInfo.processInfo.systemUptime
        return engine.history.chartValues(for: metric, range: range, endingAt: now)
    }

    /// Converts a monotonic (uptime) timestamp from history into a wall-clock Date.
    func date(forUptime uptime: TimeInterval) -> Date {
        let referenceDate = snapshot?.timestamp ?? Date()
        let referenceUptime = snapshot?.uptime ?? uptime
        return referenceDate.addingTimeInterval(uptime - referenceUptime)
    }

    func containerNetworkRows() -> [ContainerNetworkRow] {
        guard showDockerContainers else { return [] }
        return docker.containers.map { info in
            let stats = docker.statsByContainerID[info.id]
            return ContainerNetworkRow(
                id: info.id,
                name: info.displayName,
                rxBytes: stats?.networkRxBytes ?? 0,
                txBytes: stats?.networkTxBytes ?? 0
            )
        }
        .sorted { ($0.rxBytes &+ $0.txBytes) > ($1.rxBytes &+ $1.txBytes) }
    }

    // MARK: - Diagnostics

    /// Session report for a time window from the in-memory history.
    func sessionReportText(for range: ChartRange = .oneHour) -> String {
        let now = snapshot?.uptime ?? ProcessInfo.processInfo.systemUptime
        return SessionReportBuilder.build(
            range: range,
            history: engine.history,
            now: now,
            events: alertEngine.events,
            verdict: verdict.text,
            topology: engine.topology
        )
    }

    /// Median CPU% of the last (up to) 12 ticks — a steadier estimate than the
    /// single last interval, which is inflated whenever a window or the popover
    /// was just opened.
    var typicalSelfCPUPercent: Double? {
        guard !recentSelfCPU.isEmpty else { return snapshot?.selfUsage?.cpuPercent }
        let sorted = recentSelfCPU.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[middle - 1] + sorted[middle]) / 2.0
        }
        return sorted[middle]
    }

    func diagnosticsText() -> String {
        guard let snapshot else { return "Eye of Providence — no sample yet." }
        let usage = snapshot.selfUsage
        let typicalCPU = typicalSelfCPUPercent ?? usage?.cpuPercent ?? 0
        let footprintMB = Double(usage?.footprintBytes ?? 0) / 1_048_576.0
        var notes = [
            "Copied from Eye of Providence (Settings → About).",
            "Verdict: \(verdict.text)",
            "Self-overhead: \(String(format: "%.2f", typicalCPU))% typical CPU (median of recent ticks) · \(String(format: "%.2f", usage?.cpuPercent ?? 0))% last tick (includes opening the popover/Settings) · \(String(format: "%.1f", footprintMB)) MB footprint (higher while windows are open)",
            "Docker: \(dockerAvailable ? "\(dockerEngineLabel) · \(dockerContainerCount) containers" : "not detected")",
        ]
        if !docker.cpuSamples.isEmpty {
            let names = docker.culpritChildren().prefix(4).map { "\($0.name) \(Formatters.cpuPercent($0.cpuPercent))" }
            notes.append("Containers (1 min avg CPU): \(names.joined(separator: ", "))")
        }
        let report = ProbeReport(
            tool: "Eye of Providence",
            milestone: "v\(Self.shortVersion) diagnostics",
            topology: engine.topology,
            privateSensorCapabilities: PrivateSensors.capabilities,
            notes: notes,
            sensors: sensorDiagnostics,
            sample: SampleReport(snapshot: snapshot, excludingPID: getpid()),
            watch: nil
        )
        return report.textDescription()
    }

    private static var shortVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    }
}
