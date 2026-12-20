import AppKit
import EyeOfProvidenceCore
import SwiftUI

@main
struct EyeOfProvidenceApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The agent lives in the menu bar with AppKit-managed windows/dashboard.
        // The SwiftUI Settings scene hosts the real SettingsView so that opening
        // Settings through macOS (⌘, or the app menu) shows content instead of
        // an empty placeholder window.
        Settings {
            SettingsView(model: appDelegate.model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    let model = MonitorModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var dashboardWindow: NSWindow?
    private var lastMenuBarTitle: String?
    private var lastMenuBarLevel: StatusLevel?
    private var lastMenuBarDisplay: MonitorModel.MenuBarDisplay?
    private var lastStatusUpdateAt: TimeInterval = 0
    private var popoverIsVisible = false
    private var dotImages: [StatusLevel: NSImage] = [:]

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Accessory policy: no Dock icon, even when launched as a bare binary.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        configurePopover()
        model.onMenuBarUpdate = { [weak self] title, level, display in
            self?.updateStatusItem(title: title, level: level, display: display)
        }
        model.onOpenSettings = { [weak self] in
            self?.popover.performClose(nil)
            self?.openSettings()
        }
        model.onOpenPopover = { [weak self] in
            self?.openPopover()
        }
        model.onOpenDashboard = { [weak self] section in
            self?.openDashboard(section: section)
        }

        // Development hook: `EOP_AUTO_OPEN_POPOVER=1` opens the popover shortly
        // after launch so screenshots and smoke tests do not need a click.
        let environment = ProcessInfo.processInfo.environment
        let isDevHook = environment["EOP_RENDER_POPOVER"] != nil
            || environment["EOP_RENDER_DASHBOARD"] != nil
            || environment["EOP_AUTO_OPEN_POPOVER"] == "1"
            || environment["EOP_AUTO_OPEN_DASHBOARD"] == "1"
        if !isDevHook, Bundle.main.bundleIdentifier != nil, !UserDefaults.standard.bool(forKey: "didCompleteOnboarding") {
            UserDefaults.standard.set(true, forKey: "didCompleteOnboarding")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                self?.showOnboarding()
            }
        }
        if environment["EOP_AUTO_OPEN_POPOVER"] == "1" {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.togglePopover()
            }
        }
        // Development hook: `EOP_AUTO_OPEN_DASHBOARD=1` opens the dashboard shortly after launch.
        if environment["EOP_AUTO_OPEN_DASHBOARD"] == "1" {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.openDashboard()
            }
        }
        // Development hook: `EOP_RENDER_POPOVER=/path/prefix` samples for a few
        // seconds, renders the popover off-screen in light and dark mode to
        // `<prefix>-light.png` / `<prefix>-dark.png`, then exits.
        if let prefix = environment["EOP_RENDER_POPOVER"], !prefix.isEmpty {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.model.setPopoverVisible(true)
                try? await Task.sleep(for: .seconds(4))
                if environment["EOP_RENDER_ALERT"] == "1" {
                    self.model.sendTestAlert()
                    try? await Task.sleep(for: .milliseconds(400))
                }
                Self.renderPreview(model: self.model, prefix: prefix)
                NSApp.terminate(nil)
            }
        }
        // Development hook: `EOP_RENDER_DASHBOARD=/path/prefix` renders every
        // dashboard section off-screen to `<prefix>-<section>.png`, then exits.
        if let prefix = environment["EOP_RENDER_DASHBOARD"], !prefix.isEmpty {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.model.setPopoverVisible(true)
                try? await Task.sleep(for: .seconds(4))
                for section in DashboardSection.allCases {
                    let content = DashboardDetail(
                        model: self.model,
                        section: section,
                        range: .constant(.fiveMinutes),
                        hoverDate: .constant(nil),
                        scrollable: false,
                        isStaticRender: true
                    )
                    .frame(width: 980, height: section == .overview ? 640 : 900, alignment: .topLeading)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: content)
                    renderer.scale = 1.0
                    guard let image = renderer.nsImage,
                          let tiff = image.tiffRepresentation,
                          let bitmap = NSBitmapImageRep(data: tiff),
                          let png = bitmap.representation(using: .png, properties: [:])
                    else { continue }
                    try? png.write(to: URL(fileURLWithPath: "\(prefix)-\(section.rawValue).png"))
                }
                NSApp.terminate(nil)
            }
        }
    }

    @MainActor
    private static func renderPreview(model: MonitorModel, prefix: String) {
        for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let content = PopoverRootView(model: model)
                .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            guard let image = renderer.nsImage,
                  let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:])
            else { continue }
            try? png.write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Status item

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.title = "CPU  —"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            button.image = Self.dotImage(color: Theme.statusNSColor(.normal))
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.toolTip = "Eye of Providence"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func updateStatusItem(title: String, level: StatusLevel, display: MonitorModel.MenuBarDisplay) {
        guard let button = statusItem?.button else { return }
        // Skip redundant AppKit status-item updates: re-assigning the title or
        // image forces a status-bar layout + WindowServer redraw (~0.3% CPU if
        // done every tick). Dot/colour changes and display-mode changes apply
        // immediately; text-only changes are throttled (10 s hidden, 2 s with
        // the popover open) and the latest reading is applied next time.
        let now = ProcessInfo.processInfo.systemUptime
        let levelOrDisplayChanged = level != lastMenuBarLevel || display != lastMenuBarDisplay
        let titleChanged = title != lastMenuBarTitle
        guard levelOrDisplayChanged || titleChanged else { return }
        if !levelOrDisplayChanged, titleChanged {
            let minimumInterval: TimeInterval = popoverIsVisible ? 2.0 : 10.0
            if now - lastStatusUpdateAt < minimumInterval { return }
        }
        lastStatusUpdateAt = now
        lastMenuBarTitle = title
        lastMenuBarLevel = level
        lastMenuBarDisplay = display

        if display == .sparklineAndTemperature {
            button.image = sparklineImage(for: level) ?? dotImage(for: level)
        } else {
            button.image = dotImage(for: level)
        }
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.title = title
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        switch level {
        case .normal:
            button.toolTip = "Eye of Providence"
        case .elevated:
            button.toolTip = "Eye of Providence — elevated"
        case .high:
            button.toolTip = "Eye of Providence — high"
        }
    }

    private func dotImage(for level: StatusLevel) -> NSImage {
        if let cached = dotImages[level] { return cached }
        let image = Self.dotImage(color: Theme.statusNSColor(level))
        dotImages[level] = image
        return image
    }

    /// Mini CPU trend (last 30 samples, fixed 0–100% scale) for the
    /// "CPU sparkline + temperature" menu bar display. Healthy = neutral
    /// label colour so it adapts to light/dark menu bars; coloured when elevated.
    private func sparklineImage(for level: StatusLevel) -> NSImage? {
        let values = Array(model.sparklines.cpu.suffix(30)).map { min(max($0, 0), 100) }
        guard values.count >= 2 else { return nil }
        let size = NSSize(width: 34, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath()
            for (index, value) in values.enumerated() {
                let x = 1 + CGFloat(index) / CGFloat(values.count - 1) * (rect.width - 2)
                let y = 1 + CGFloat(value / 100.0) * (rect.height - 2)
                if index == 0 {
                    path.move(to: NSPoint(x: x, y: y))
                } else {
                    path.line(to: NSPoint(x: x, y: y))
                }
            }
            path.lineWidth = 1.6
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            (level == .normal ? NSColor.labelColor : Theme.statusNSColor(level)).setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Small anti-aliased status dot. Neutral grey when healthy, orange/red otherwise.
    private static func dotImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 10, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            let dotRect = NSRect(x: 1.5, y: 1.5, width: 7, height: 7)
            color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    // MARK: - Popover

    private func configurePopover() {
        popover.contentSize = NSSize(width: Theme.popoverWidth, height: 440)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    /// The popover's SwiftUI tree is created when the popover is first opened
    /// and released when it closes, so an unused popover costs nothing.
    private func ensurePopoverContent() {
        guard popover.contentViewController == nil else { return }
        let hosting = NSHostingController(rootView: PopoverRootView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        openPopover()
    }

    /// Shows the popover (idempotent), e.g. when a notification is clicked.
    private func openPopover() {
        guard !popover.isShown, let button = statusItem?.button else {
            NSApp.activate()
            return
        }
        ensurePopoverContent()
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidShow(_ notification: Notification) {
        popoverIsVisible = true
        model.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        popoverIsVisible = false
        model.setPopoverVisible(false)
        // Release the SwiftUI popover tree so it stops observing the model
        // while closed; it is rebuilt in ~ms the next time it opens.
        popover.contentViewController = nil
    }

    // MARK: - Context menu

    private func showContextMenu() {
        let menu = NSMenu()

        let pauseItem = NSMenuItem(
            title: model.paused ? "Resume sampling" : "Pause sampling",
            action: #selector(togglePause),
            keyEquivalent: ""
        )
        pauseItem.target = self
        menu.addItem(pauseItem)

        let alertTitle = model.alertsMuted ? "Resume alerts" : "Pause alerts for 1 hour"
        let alertsItem = NSMenuItem(title: alertTitle, action: #selector(toggleAlertsMute), keyEquivalent: "")
        alertsItem.target = self
        menu.addItem(alertsItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Eye of Providence",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quitItem)

        if let button = statusItem?.button {
            menu.popUp(
                positioning: nil,
                at: NSPoint(x: 0, y: button.bounds.height + 4),
                in: button
            )
        }
    }

    @objc private func togglePause() {
        model.togglePause()
    }

    @objc private func toggleAlertsMute() {
        model.toggleAlertsMute()
    }

    // MARK: - Dashboard window

    @objc private func openDashboard() {
        openDashboard(section: .overview)
    }

    /// Opens the dashboard on a specific section (clicking a popover tile lands
    /// on that section; an already-open window is re-hosted on the new section).
    private func openDashboard(section: DashboardSection) {
        popover.performClose(nil)
        if let window = dashboardWindow {
            window.contentViewController = NSHostingController(
                rootView: DashboardView(model: model, initialSection: section)
            )
        } else {
            let hosting = NSHostingController(rootView: DashboardView(model: model, initialSection: section))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Eye of Providence"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 960, height: 660))
            window.minSize = NSSize(width: 900, height: 600)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("DashboardWindow")
            dashboardWindow = window
        }
        NSApp.activate()
        dashboardWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Settings window

    @objc private func openSettings() {
        if settingsWindow == nil {
            let root = SettingsView(model: model)
            let hosting = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Eye of Providence Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("SettingsWindow")
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - First-run onboarding

    /// Shown once on first launch of the app bundle: explains the menu bar
    /// readout, popover, notification prompt/fallback, and quit/pause menu.
    private func showOnboarding() {
        let alert = NSAlert()
        alert.messageText = "Welcome to Eye of Providence"
        alert.informativeText = """
        • The ● in the menu bar is the live readout. Grey = calm, orange = elevated, red = high.
        • Click it for the popover: verdict, CPU / Memory / Thermal / Disk tiles, Top Consumers (Docker containers nested under the VM) and battery.
        • macOS will ask for notification permission. Allow it for system alerts; if you decline, alerts appear as an in-app banner and turn the dot amber.
        • Right-click the menu bar item to pause sampling or alerts, open Settings, or quit. Click any popover tile to open the Dashboard on that section.

        Settings → About shows this app's own CPU and memory against its budget.
        """
        alert.addButton(withTitle: "Got it")
        NSApp.activate()
        alert.runModal()
    }

    // MARK: - Window teardown

    /// Closed windows release their SwiftUI hosting tree so they stop observing
    /// the model and don't keep Charts/SwiftUI memory alive in the background.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === dashboardWindow {
            window.contentViewController = nil
            dashboardWindow = nil
        } else if window === settingsWindow {
            window.contentViewController = nil
            settingsWindow = nil
        }
    }
}
