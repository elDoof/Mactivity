import SwiftUI
import AppKit
import MactivityCore

/// Default values for every `@AppStorage` key in ContentView. Registering them
/// keeps `UserDefaults.standard.bool(forKey:)` in AppDelegate in agreement with
/// the SwiftUI defaults — without this, the menu bar label reads `false` for
/// every toggle until the user flips one.
enum Defaults {
    static let registry: [String: Any] = [
        "showTopProcesses": true,
        "appTheme": AppTheme.blue.rawValue,
        "isFloatingWidget": false,
        "isCompactMode": false,
        "menuBarShowCPU": true,
        "menuBarShowRAM": false,
        "menuBarShowNetwork": false,
        "menuBarShowBattery": false,
        "menuBarStyle": MenuBarStyle.both.rawValue,
        "settingsTab": SettingsTab.panel.rawValue,
        "processSort": ProcessSort.cpu.rawValue,
        "processListExpanded": false,
        "historyRange": HistoryRange.minute.rawValue,
        "automaticUpdateChecks": true,
        "cleaningDuration": KeyboardLock.defaultDuration,

        // Alerts are off until asked for: a monitor that starts notifying on
        // first launch is a monitor people turn off on first launch.
        "alertsEnabled": false,
        "alertCPUThreshold": 90.0,
        "alertCPUSustainSeconds": 60,
        "alertMemoryEnabled": true,
        "alertDiskThreshold": 10.0,
        "alertBatteryThreshold": 15.0,
    ]
}

class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    var statusItem: NSStatusItem!
    var popover: NSPopover!
    var monitor = ActivityMonitor()
    private var labelTimer: Timer?
    private var updateTimer: Timer?

    /// Set just before the popover's content is built, so the gear menu item
    /// can open straight onto the settings pane.
    private var opensInSettings = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        PanelElement.migrateVisibility(in: .standard)
        UserDefaults.standard.register(defaults: Defaults.registry)

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true

        popover.delegate = self
        // The content view controller is created on demand in togglePopover and
        // discarded in popoverDidClose -- see that method for why.

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Mactivity Monitor")
            button.imagePosition = .imageOnly
            // Without an explicit target the action falls back to the responder
            // chain, which is fragile for a status item.
            button.target = self
            button.action = #selector(statusItemClicked)
            // A status item only reports left clicks by default, so the
            // secondary menu would never be reachable.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateButton()

        // Update menu bar label every second, in .common so it keeps ticking
        // while a menu or the popover is tracking.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.updateButton()
            AlertManager.shared.evaluate(self.monitor)
        }
        RunLoop.main.add(timer, forMode: .common)
        labelTimer = timer

        // The menu bar has to keep reading whether or not the panel is open, so
        // the monitor runs for the life of the app rather than only while a
        // view is on screen.
        monitor.startMonitoring()

        if UserDefaults.standard.bool(forKey: "alertsEnabled") {
            AlertManager.shared.requestAuthorizationIfNeeded()
        }

        // Check for updates shortly after launch rather than during it, so a
        // slow network cannot hold up the menu bar appearing. The updater
        // itself only actually contacts the network once a day.
        Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { _ in
            Task { @MainActor in Updater.shared.checkInBackground() }
        }
        let updateTimer = Timer(timeInterval: 60 * 60 * 6, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkInBackground() }
        }
        RunLoop.main.add(updateTimer, forMode: .common)
        self.updateTimer = updateTimer

        // Restore the floating widget if it was left enabled.
        if UserDefaults.standard.bool(forKey: "isFloatingWidget") {
            FloatingWindowManager.shared.toggle(monitor: monitor, isFloating: true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The event tap dies with the process either way; this just takes the
        // overlay down in the same frame rather than leaving it on screen for
        // the moment it takes to exit.
        KeyboardLock.shared.stop()
        labelTimer?.invalidate()
        updateTimer?.invalidate()
        monitor.stopMonitoring()
    }

    /// Finder/Dock reopen: with no windows and no Settings scene there is
    /// nothing for macOS to show, so show the popover explicitly.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { togglePopover() }
        return true
    }

    /// Cleaning mode covers the screen, so the popover it was started from has
    /// to get out of the way first.
    func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    // MARK: - Status item

    @MainActor
    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
        } else {
            togglePopover()
        }
    }

    /// The quick menu. An LSUIElement app has no menu bar of its own, so
    /// without this the only route to quitting or to cleaning mode is through
    /// the panel — three clicks deep for things people reach for often.
    @MainActor
    private func showStatusMenu() {
        let menu = NSMenu()

        let panelItem = NSMenuItem(title: popover.isShown ? "Hide Mactivity" : "Show Mactivity",
                                   action: #selector(togglePopover), keyEquivalent: "")
        panelItem.target = self
        menu.addItem(panelItem)

        let cleaning = NSMenuItem(title: "Start Cleaning Mode",
                                  action: #selector(startCleaningMode), keyEquivalent: "")
        cleaning.target = self
        cleaning.isEnabled = !KeyboardLock.shared.isActive
        menu.addItem(cleaning)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let updates = NSMenuItem(title: "Check for Updates…",
                                 action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        updates.isEnabled = Updater.shared.canUpdate
        menu.addItem(updates)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Mactivity", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        // Assigning the menu and clicking the button is what gets the menu
        // drawn attached to the status item, with the item highlighted, rather
        // than floating loose at the pointer. It has to be cleared again or the
        // menu would swallow the next left click.
        closePopover()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @MainActor
    @objc private func startCleaningMode() {
        closePopover()
        KeyboardLock.shared.start(seconds: UserDefaults.standard.integer(forKey: "cleaningDuration"))
    }

    @MainActor
    @objc private func checkForUpdates() {
        Updater.shared.checkNow()
        openSettings()
    }

    @MainActor
    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    /// Opens the panel on its settings pane. The content is rebuilt on every
    /// open, so a popover that is already up is closed first rather than being
    /// reached into.
    @MainActor
    @objc func openSettings() {
        if popover.isShown { popover.performClose(nil) }
        opensInSettings = true
        togglePopover()
    }

    @objc func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if popover.contentViewController == nil {
                let root = ContentView(monitor: monitor,
                                       startsInSettings: opensInSettings,
                                       onHeightChange: { [weak self] height in
                    self?.resizePopover(toContentHeight: height)
                })
                popover.contentViewController = NSHostingController(rootView: root)
            }
            opensInSettings = false
            sizePopover(on: button.window?.screen)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            // A transient popover needs the app active to reliably take key,
            // otherwise controls inside it swallow the first click.
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// NSPopover retains its content view controller, so a SwiftUI hierarchy
    /// left in place keeps re-rendering its four graphs every second even
    /// while hidden -- roughly 23% CPU indefinitely after the first open.
    /// Dropping it on close returns the app to idle; rebuilding on the next
    /// open is cheap.
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
    }

    /// The popover is anchored under the menu bar, so anything taller than the
    /// screen is clipped rather than scrolled. Size it to the content's
    /// natural height, capped to what the screen can actually show. This is
    /// the size it opens at; `resizePopover` then follows the content.
    private func sizePopover(on screen: NSScreen?) {
        let natural = ContentView.naturalHeight(monitor: monitor, startsInSettings: opensInSettings)
        popover.contentSize = NSSize(width: Metrics.panelWidth, height: cappedHeight(natural, on: screen))
    }

    /// Follows content that changes height while the popover is open — opening
    /// the settings pane, or toggling compact mode — which would otherwise
    /// leave the popover at whatever size it opened at until it was reopened.
    private func resizePopover(toContentHeight height: CGFloat) {
        guard popover.contentViewController != nil else { return }
        let target = cappedHeight(height, on: statusItem.button?.window?.screen)
        guard abs(popover.contentSize.height - target) > 1 else { return }
        popover.contentSize = NSSize(width: Metrics.panelWidth, height: target)
    }

    private func cappedHeight(_ height: CGFloat, on screen: NSScreen?) -> CGFloat {
        let available = (screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        return min(height, available - 24)
    }

    // MARK: - Menu bar contents

    func updateButton() {
        guard let button = statusItem.button else { return }

        let defaults = UserDefaults.standard
        let style = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .both
        let segments = menuBarSegments()

        if let image = MenuBarRenderer.image(for: segments, style: style) {
            button.image = image
            button.toolTip = "Mactivity — click for details, right-click for the menu"
        } else {
            // Nothing selected: fall back to the app glyph, as a template so it
            // picks up the menu bar's own foreground colour.
            let icon = NSImage(systemSymbolName: "waveform.path.ecg",
                               accessibilityDescription: "Mactivity Monitor")
            icon?.isTemplate = true
            button.image = icon
            button.toolTip = "Mactivity"
        }
        button.imagePosition = .imageOnly
        // The image carries the reading, so the accessible name has to as well.
        button.setAccessibilityTitle(accessibilityTitle(for: segments))
    }

    /// The last 30 one-second samples, scaled to 0...1 for the sparkline.
    private func normalised(_ history: MetricHistory, ceiling: Double?) -> [Double] {
        let recent = history.points(for: .minute).suffix(30).map(\.value)
        guard !recent.isEmpty else { return [] }
        // A percentage is pinned to 0-100 so its shape stays comparable; the
        // network graph has no ceiling and tracks its own peak instead.
        let bound = ceiling ?? max(recent.max() ?? 1, 1)
        guard bound > 0 else { return [] }
        return recent.map { min(max($0 / bound, 0), 1) }
    }

    private func menuBarSegments() -> [MenuBarSegment] {
        let defaults = UserDefaults.standard
        let theme = AppTheme(rawValue: defaults.string(forKey: "appTheme") ?? "") ?? .blue
        var segments: [MenuBarSegment] = []

        if defaults.bool(forKey: "menuBarShowCPU") {
            segments.append(MenuBarSegment(
                symbol: "cpu",
                lines: [String(format: "%.0f%%", monitor.cpuUsage)],
                samples: normalised(monitor.cpuHistory, ceiling: 100),
                color: NSColor(theme.color)))
        }
        if defaults.bool(forKey: "menuBarShowRAM") {
            segments.append(MenuBarSegment(
                symbol: "memorychip",
                lines: [String(format: "%.0f%%", monitor.memoryUsage)],
                samples: normalised(monitor.memoryHistory, ceiling: 100),
                color: .systemPurple))
        }
        if defaults.bool(forKey: "menuBarShowNetwork") {
            // Two rates on two rows: side by side they push every item to the
            // right of Mactivity off a 13-inch menu bar.
            segments.append(MenuBarSegment(
                symbol: "network",
                lines: ["\u{2193} " + compactRate(monitor.networkDownloadRate),
                        "\u{2191} " + compactRate(monitor.networkUploadRate)],
                samples: normalised(monitor.networkHistory, ceiling: nil),
                color: .systemTeal))
        }
        if defaults.bool(forKey: "menuBarShowBattery"), monitor.hasBattery {
            let low = monitor.batteryPercent < 20 && !monitor.batteryIsCharging
            segments.append(MenuBarSegment(
                symbol: monitor.batteryIsCharging ? "battery.100.bolt" : batterySymbol(monitor.batteryPercent),
                lines: [String(format: "%.0f%%", monitor.batteryPercent)],
                samples: [],
                color: low ? .systemRed : .systemGreen))
        }
        return segments
    }

    private func batterySymbol(_ percent: Double) -> String {
        switch percent {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    private func compactRate(_ rate: String) -> String {
        rate.replacingOccurrences(of: "/s", with: "")
    }

    private func accessibilityTitle(for segments: [MenuBarSegment]) -> String {
        guard !segments.isEmpty else { return "Mactivity" }
        let readings = segments.map { segment in
            ([segment.symbol] + segment.lines).joined(separator: " ")
        }
        return "Mactivity. " + readings.joined(separator: ", ")
    }
}
