import Foundation
import SwiftUI
import UserNotifications

/// Threshold alerts. A monitor that can only be read while you are looking at
/// it is a dashboard; this is the part that speaks up on its own.
///
/// Every rule is deliberately conservative: a threshold has to hold for a
/// sustained window before it fires, and each kind of alert then goes quiet
/// for a cooldown. Anything noisier gets muted by the user within a day and
/// the feature may as well not exist.
@MainActor
final class AlertManager: ObservableObject {
    static let shared = AlertManager()

    enum Kind: String, CaseIterable {
        case cpu, memory, disk, battery

        var title: String {
            switch self {
            case .cpu: return "CPU under sustained load"
            case .memory: return "Memory pressure is high"
            case .disk: return "Running low on disk space"
            case .battery: return "Battery is low"
            }
        }
    }

    /// Notifications need a bundle identifier; `swift run` has none, and
    /// touching the notification centre without one raises rather than fails.
    let isAvailable: Bool = Bundle.main.bundleIdentifier != nil

    @Published private(set) var permissionDenied = false

    /// How long a breach has to persist before the first notification.
    private var sustainedSince: [Kind: Date] = [:]
    private var lastFired: [Kind: Date] = [:]
    private var didRequestAuthorization = false

    private let cooldown: TimeInterval = 15 * 60

    private init() {}

    private var enabled: Bool {
        isAvailable && UserDefaults.standard.bool(forKey: "alertsEnabled")
    }

    /// Asks for permission the first time alerts are switched on, rather than
    /// at launch: a system monitor that opens with a permission prompt before
    /// showing anything has not earned the ask yet.
    func requestAuthorizationIfNeeded() {
        guard isAvailable, !didRequestAuthorization else { return }
        didRequestAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in self.permissionDenied = !granted }
        }
    }

    /// Called once a second from the menu bar tick, which runs whether or not
    /// the panel is open — alerts that only fire while you are watching would
    /// be pointless.
    func evaluate(_ monitor: ActivityMonitor) {
        guard enabled else {
            sustainedSince.removeAll()
            return
        }
        let defaults = UserDefaults.standard
        let now = Date()

        let cpuThreshold = defaults.double(forKey: "alertCPUThreshold")
        let sustain = TimeInterval(defaults.integer(forKey: "alertCPUSustainSeconds"))
        consider(.cpu,
                 breached: monitor.cpuUsage >= cpuThreshold,
                 sustain: sustain,
                 now: now,
                 body: String(format: "CPU has been above %.0f%% for %@.",
                              cpuThreshold, Self.durationText(sustain)))

        if defaults.bool(forKey: "alertMemoryEnabled") {
            // The kernel's own pressure level, not a percentage of RAM in use:
            // macOS keeps memory full on purpose, so "used" says little.
            consider(.memory,
                     breached: monitor.memoryPressure == "Critical",
                     sustain: 30,
                     now: now,
                     body: "The system reports critical memory pressure. Closing an app or two will help.")
        }

        let diskFree = 100 - monitor.diskUsagePercent
        let diskThreshold = defaults.double(forKey: "alertDiskThreshold")
        consider(.disk,
                 breached: monitor.diskUsagePercent > 0 && diskFree <= diskThreshold,
                 sustain: 0,
                 now: now,
                 body: String(format: "Only %.0f%% of the startup disk is free.", diskFree))

        let batteryThreshold = defaults.double(forKey: "alertBatteryThreshold")
        consider(.battery,
                 breached: monitor.hasBattery && !monitor.batteryIsCharging
                     && monitor.batteryPercent <= batteryThreshold,
                 sustain: 0,
                 now: now,
                 body: String(format: "Battery is at %.0f%% and not charging.", monitor.batteryPercent))
    }

    private func consider(_ kind: Kind, breached: Bool, sustain: TimeInterval,
                          now: Date, body: String) {
        guard breached else {
            // Clearing the start time is what makes the window *sustained*
            // rather than cumulative: a spike that drops back resets it.
            sustainedSince[kind] = nil
            return
        }

        let since = sustainedSince[kind] ?? now
        sustainedSince[kind] = since
        guard now.timeIntervalSince(since) >= sustain else { return }

        if let last = lastFired[kind], now.timeIntervalSince(last) < cooldown { return }
        lastFired[kind] = now
        post(title: kind.title, body: body, identifier: kind.rawValue)
    }

    private func post(title: String, body: String, identifier: String) {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil

        // No trigger: deliver now. Reusing the identifier per kind means a
        // repeat replaces the previous one instead of stacking up.
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        if whole < 60 { return "\(whole) seconds" }
        let minutes = whole / 60
        return minutes == 1 ? "a minute" : "\(minutes) minutes"
    }
}
