import AppKit
import EyeOfProvidenceCore
import SwiftUI

@main
struct EyeOfProvidenceApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The agent lives in the menu bar with AppKit-managed windows; an empty
        // Settings scene keeps the SwiftUI scene graph valid.
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = MonitorModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var dashboardWindow: NSWindow?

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
        model.onOpenDashboard = { [weak self] in
            self?.openDashboard()
        }

        // Development hook: `EOP_AUTO_OPEN_POPOVER=1` opens the popover shortly
        // after launch so screenshots and smoke tests do not need a click.
        let environment = ProcessInfo.processInfo.environment
        if environment["EOP_AUTO_OPEN_POPOVER"] == "1" {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.togglePopover()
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
        button.image = Self.dotImage(color: Theme.statusNSColor(level))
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
        let hosting = NSHostingController(rootView: PopoverRootView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.contentSize = NSSize(width: Theme.popoverWidth, height: 440)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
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
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidShow(_ notification: Notification) {
        model.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        model.setPopoverVisible(false)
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
        popover.performClose(nil)
        if dashboardWindow == nil {
            let root = DashboardView(model: model)
            let hosting = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Eye of Providence"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 960, height: 660))
            window.minSize = NSSize(width: 900, height: 600)
            window.isReleasedWhenClosed = false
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
            window.center()
            window.setFrameAutosaveName("SettingsWindow")
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
