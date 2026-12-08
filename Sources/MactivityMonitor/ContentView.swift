import SwiftUI
import ServiceManagement
import MactivityCore

enum AppTheme: String, CaseIterable, Identifiable {
    case blue = "Blue", mint = "Mint", purple = "Purple", orange = "Orange", pink = "Pink", green = "Green"
    var id: String { self.rawValue }
    var color: Color {
        switch self {
        case .blue: return .blue
        case .mint: return .mint
        case .purple: return .purple
        case .orange: return .orange
        case .pink: return .pink
        case .green: return .green
        }
    }
}

/// Settings used to be seven cards in one scroll. Splitting them means each
/// group fits without scrolling, and the popover stops changing height by
/// several hundred points as sections open and close.
enum SettingsTab: String, CaseIterable, Identifiable {
    case panel = "Panel", menuBar = "Menu Bar", alerts = "Alerts", general = "General"
    var id: String { rawValue }
}

/// Measured height of the header, which sits outside the scroll view.
private struct HeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Measured height of the scrollable content. Together with the header this
/// gives the height the popover or panel needs, so it can follow content that
/// grows or shrinks (compact mode, the settings pane) instead of only being
/// sized when it opens.
private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

final class FloatingWindowManager: NSObject, NSWindowDelegate {
    static let shared = FloatingWindowManager()
    private(set) var window: NSWindow?

    func toggle(monitor: ActivityMonitor, isFloating: Bool) {
        if isFloating {
            if window == nil {
                let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Metrics.panelWidth, height: 700),
                                    styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless, .hudWindow],
                                    backing: .buffered, defer: false)
                panel.isFloatingPanel = true
                panel.level = .floating
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                panel.isMovableByWindowBackground = true
                panel.backgroundColor = .clear
                panel.hasShadow = true
                panel.isReleasedWhenClosed = false
                panel.delegate = self

                // A borderless NSPanel does not derive its height from the
                // hosting controller's intrinsic size, so drive the size from
                // the hosting view's fittingSize and cap it to the screen.
                let view = NSHostingView(rootView: StandaloneContentView(monitor: monitor))
                panel.contentView = view
                let maxHeight = (NSScreen.main?.visibleFrame.height ?? 900) - 40
                let natural = ContentView.naturalHeight(monitor: monitor)
                panel.setContentSize(NSSize(width: Metrics.panelWidth, height: min(natural, maxHeight)))
                panel.center()
                self.window = panel
            }
            window?.orderFrontRegardless()
        } else {
            // orderOut alone leaves the panel and its hosting view alive.
            window?.delegate = nil
            window?.close()
            window?.contentView = nil
            window = nil
        }
    }

    /// Follows the content height, keeping the panel's top edge where the user
    /// put it rather than growing downward from the bottom-left origin.
    func resize(toContentHeight height: CGFloat) {
        guard let window, height > 0 else { return }
        let maxHeight = ((window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900) - 40
        let target = min(max(height, 100), maxHeight)
        var frame = window.frame
        let sized = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Metrics.panelWidth, height: target))
        guard abs(frame.height - sized.height) > 1 else { return }
        frame.origin.y += frame.height - sized.height
        frame.size = sized.size
        window.setFrame(frame, display: true)
    }

    /// Called if the panel is ever closed by something other than `toggle`,
    /// so the persisted preference does not drift out of sync.
    func windowWillClose(_ notification: Notification) {
        window = nil
        UserDefaults.standard.set(false, forKey: "isFloatingWidget")
    }
}

struct StandaloneContentView: View {
    @ObservedObject var monitor: ActivityMonitor
    var body: some View {
        ContentView(monitor: monitor, isStandalone: true, onHeightChange: { height in
            FloatingWindowManager.shared.resize(toContentHeight: height)
        })
        .background(VisualEffectView().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
    }
}

struct VisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = .hudWindow
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct InfoRow: View {
    let icon: String
    let title: String
    let value: String
    let color: Color

    var body: some View {
        HStack {
            Image(systemName: icon).foregroundColor(color).frame(width: 20)
            Text(title).font(Typography.body).foregroundColor(.secondary)
            Spacer()
            Text(value).font(Typography.readout)
        }
        .accessibilityElement(children: .combine)
        .hoverHighlight()
    }
}

/// A secondary reading under an `InfoRow` — battery health and cycles, where
/// the number matters but does not deserve a row of its own.
struct SubInfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Spacer().frame(width: 20)
            Text(title).font(Typography.caption).foregroundColor(.secondary)
            Spacer()
            Text(value).font(Typography.footnote).monospacedDigit().foregroundColor(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct MiniGraphView: View {
    let title: String
    let icon: String
    let color: Color
    let history: MetricHistory
    let range: HistoryRange
    let dynamicScale: Bool

    init(title: String, icon: String, color: Color, history: MetricHistory,
         range: HistoryRange, dynamicScale: Bool = false) {
        self.title = title
        self.icon = icon
        self.color = color
        self.history = history
        self.range = range
        self.dynamicScale = dynamicScale
    }

    /// Pointer position as a fraction of the graph's width. Holding a position
    /// rather than a sample means the readout follows the cursor as the window
    /// scrolls, instead of freezing on a sample that has aged out.
    @State private var hoverFraction: Double?

    private var runs: [[HistoryPosition]] {
        HistoryLayout.segments(of: history.points(for: range), in: range)
    }

    /// Percentage graphs are pinned to 0-100 so the shape is comparable over
    /// time; the network graph has no ceiling, so it tracks its own peak.
    private func upperBound(_ runs: [[HistoryPosition]]) -> Double {
        guard dynamicScale else { return 100 }
        let peak = runs.joined().map(\.value).max() ?? 0
        return peak > 1 ? peak * 1.15 : 1
    }

    /// The point nearest the pointer, if the pointer is over the graph.
    private func hovered(in runs: [[HistoryPosition]]) -> HistoryPosition? {
        guard let hoverFraction else { return nil }
        return runs.joined().min { abs($0.fraction - hoverFraction) < abs($1.fraction - hoverFraction) }
    }

    var body: some View {
        let runs = self.runs
        let hoveredPoint = hovered(in: runs)
        // With no pointer the card shows the current reading, not the open
        // bucket's average, so the number agrees with the meters above.
        let displayed = hoveredPoint?.value ?? history.latest?.value

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(title).font(Font.system(size: 10, weight: .semibold))
                Spacer(minLength: 2)
                if let hoveredPoint, hoveredPoint.fraction < 0.999 {
                    Text(Self.ago((1 - hoveredPoint.fraction) * range.span))
                        .font(Typography.caption)
                        .foregroundColor(.secondary)
                }
                if let displayed {
                    Text(String(format: dynamicScale ? "%.1f" : "%.0f%%", displayed))
                        .font(Typography.readoutSmall)
                        .opacity(hoveredPoint == nil ? 0.65 : 1)
                }
            }
            .foregroundColor(color)

            graph(runs: runs, hoveredPoint: hoveredPoint).frame(height: 40)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), last \(range.rawValue)")
        .accessibilityValue(String(format: dynamicScale ? "%.1f" : "%.0f percent",
                                   history.latest?.value ?? 0))
    }

    /// "12m ago" for a hover readout. Seconds only matter in the one-minute view.
    private static func ago(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole)s ago" }
        return "\(whole / 60)m ago"
    }

    /// Drawn straight into a Canvas rather than with SwiftUI Charts. Four of
    /// these refresh every second, and Charts builds a view per data point --
    /// together they cost about a third of a core with the panel open. Canvas
    /// rasterises one layer imperatively for a small fraction of that.
    private func graph(runs: [[HistoryPosition]], hoveredPoint: HistoryPosition?) -> some View {
        GeometryReader { proxy in
            Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let bound = upperBound(runs)

                func position(_ point: HistoryPosition) -> CGPoint {
                    let level = min(max(point.value / bound, 0), 1)
                    return CGPoint(x: CGFloat(point.fraction) * size.width,
                                   y: size.height - CGFloat(level) * size.height)
                }

                let gradient = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [color.opacity(0.3), color.opacity(0)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height))

                // Each run is drawn on its own so a gap (sleep) stays empty.
                for run in runs {
                    guard let first = run.first else { continue }
                    if run.count == 1 {
                        let point = position(first)
                        context.fill(Path(ellipseIn: CGRect(x: point.x - 1.5, y: point.y - 1.5,
                                                            width: 3, height: 3)),
                                     with: .color(color))
                        continue
                    }
                    var line = Path()
                    line.move(to: position(first))
                    for point in run.dropFirst() { line.addLine(to: position(point)) }

                    var area = line
                    area.addLine(to: CGPoint(x: position(run[run.count - 1]).x, y: size.height))
                    area.addLine(to: CGPoint(x: position(first).x, y: size.height))
                    area.closeSubpath()

                    context.fill(area, with: gradient)
                    context.stroke(line, with: .color(color),
                                   style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }

                if let hoveredPoint {
                    let point = position(hoveredPoint)
                    var rule = Path()
                    rule.move(to: CGPoint(x: point.x, y: 0))
                    rule.addLine(to: CGPoint(x: point.x, y: size.height))
                    context.stroke(rule, with: .color(.gray.opacity(0.5)), lineWidth: 1)
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5,
                                                        width: 5, height: 5)),
                                 with: .color(color))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let width = proxy.size.width
                    hoverFraction = width > 0 ? min(max(Double(location.x / width), 0), 1) : nil
                case .ended:
                    hoverFraction = nil
                }
            }
        }
    }
}

struct CoreEqualizerView: View {
    var coreUsages: [Double]
    var accentColor: Color

    /// Drawn as a single Canvas. Previously each core was its own animated
    /// view, so SwiftUI re-ran layout for every bar on every display frame --
    /// with the panel visible that alone accounted for most of the app's CPU.
    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard !coreUsages.isEmpty, size.height > 0 else { return }

            // Fill the row, but only up to a point. A fixed 4pt bar left two
            // thirds of a 12-core row empty; dividing the full width instead
            // gave 22pt bars 14pt tall, which read as dashes — and would have
            // been 70pt wide on a four-core Mac. Cap the width and centre what
            // is left.
            let count = CGFloat(coreUsages.count)
            let spacing: CGFloat = 2
            let available = size.width - spacing * (count - 1)
            let barWidth = min(max(available / count, 1), 14)
            let inset = max((size.width - (barWidth * count + spacing * (count - 1))) / 2, 0)

            for (index, usage) in coreUsages.enumerated() {
                let x = inset + CGFloat(index) * (barWidth + spacing)
                let clamped = min(max(usage, 0), 100)
                let radius = min(2, barWidth / 2)

                // A track behind every core, the same one the meters use. Without
                // it an idle machine is a row of disconnected stubs; with it the
                // row reads as twelve slots that happen to be nearly empty.
                let slot = CGRect(x: x, y: 0, width: barWidth, height: size.height)
                context.fill(Path(roundedRect: slot, cornerRadius: radius),
                             with: .color(.primary.opacity(0.09)))

                let height = max(CGFloat(clamped / 100.0) * size.height, 2)
                let bar = CGRect(x: x, y: size.height - height, width: barWidth, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: radius),
                             with: .color(LoadSeverity.color(for: clamped, accent: accentColor)))
            }
        }
        .frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Per-core CPU usage")
        .accessibilityValue("\(coreUsages.count) cores")
    }
}

struct ContentView: View {
    @ObservedObject var monitor: ActivityMonitor
    var isStandalone: Bool = false
    /// When false the content is laid out without a scroll view, so its
    /// natural height can be measured. See `AppDelegate.sizePopover`.
    var scrolls: Bool = true
    /// Opens straight onto the settings pane — the route the status item's
    /// Settings menu item takes.
    var startsInSettings: Bool = false
    /// Reports the height the container needs whenever the content changes
    /// size, so the popover and the floating panel can follow it.
    var onHeightChange: ((CGFloat) -> Void)? = nil

    @AppStorage("visiblePanelElements") private var visiblePanelElements = PanelElement.allMask
    @AppStorage("showTopProcesses") private var showTopProcesses = true
    @AppStorage("processSort") private var processSort: ProcessSort = .cpu
    @AppStorage("processListExpanded") private var processListExpanded = false
    @AppStorage("historyRange") private var historyRange: HistoryRange = .minute
    @AppStorage("appTheme") private var appTheme: AppTheme = .blue
    @AppStorage("isFloatingWidget") private var isFloatingWidget = false
    @AppStorage("isCompactMode") private var isCompactMode = false

    @AppStorage("menuBarShowCPU") private var menuBarShowCPU = true
    @AppStorage("menuBarShowRAM") private var menuBarShowRAM = false
    @AppStorage("menuBarShowNetwork") private var menuBarShowNetwork = false
    @AppStorage("menuBarShowBattery") private var menuBarShowBattery = false
    @AppStorage("menuBarStyle") private var menuBarStyle: MenuBarStyle = .both
    @AppStorage("settingsTab") private var settingsTab: SettingsTab = .panel
    @AppStorage("automaticUpdateChecks") private var automaticUpdateChecks = true
    @AppStorage("cleaningDuration") private var cleaningDuration = KeyboardLock.defaultDuration

    @AppStorage("alertsEnabled") private var alertsEnabled = false
    @AppStorage("alertCPUThreshold") private var alertCPUThreshold = 90.0
    @AppStorage("alertCPUSustainSeconds") private var alertCPUSustainSeconds = 60
    @AppStorage("alertMemoryEnabled") private var alertMemoryEnabled = true
    @AppStorage("alertDiskThreshold") private var alertDiskThreshold = 10.0
    @AppStorage("alertBatteryThreshold") private var alertBatteryThreshold = 15.0

    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var keyboardLock = KeyboardLock.shared
    @ObservedObject private var alerts = AlertManager.shared

    @State private var showingSettings = false
    /// Drives the pane crossfade. The swap happens while this is 0, which also
    /// hides the container resize that follows it — see `switchPane`.
    @State private var paneOpacity: Double = 1
    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginError: String?
    @State private var processFilter = ""

    @ViewBuilder
    private var panelContent: some View {
        if showingSettings {
            settingsView
        } else {
            mainView
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header.background(measure(HeaderHeightKey.self))
            // The height comes from AppKit (the popover's contentSize, or the
            // panel's frame): SwiftUI's intrinsic size for a ScrollView is not
            // dependable, and asking for it produced a collapsed popover.
            // Measuring the two pieces separately matters — measuring the
            // whole stack would just report back the height AppKit imposed.
            if scrolls {
                ScrollView { panelContent.background(measure(ContentHeightKey.self)) }
                    .opacity(paneOpacity)
            } else {
                panelContent.background(measure(ContentHeightKey.self))
            }
        }
        .frame(width: Metrics.panelWidth)
        .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
        .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        .onChange(of: headerHeight + contentHeight) { _, total in
            if total > 0 { onHeightChange?(max(total, 100)) }
        }
        .onAppear {
            monitor.startMonitoring()
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            if startsInSettings { showingSettings = true }
        }
        .onChange(of: isFloatingWidget) {
            if !isStandalone {
                FloatingWindowManager.shared.toggle(monitor: monitor, isFloating: isFloatingWidget)
            }
        }
    }

    private func measure<K: PreferenceKey>(_ key: K.Type) -> some View where K.Value == CGFloat {
        GeometryReader { proxy in
            Color.clear.preference(key: key, value: proxy.size.height)
        }
    }

    /// Fades the current pane out, swaps, then fades the new one in.
    ///
    /// A SwiftUI transition would keep both panes alive for the length of the
    /// crossfade, and the container measures whichever is taller — so the
    /// popover would jump to the combined height and settle back. Swapping at
    /// zero opacity avoids that and hides the resize inside the fade.
    private func switchPane(to settings: Bool) {
        withAnimation(.easeIn(duration: 0.09)) { paneOpacity = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            showingSettings = settings
            withAnimation(.easeOut(duration: 0.16)) { paneOpacity = 1 }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.headline)
                .foregroundStyle(appTheme.color.gradient)
            Text("Mactivity")
                .font(.system(.headline, design: .rounded))
                .fontWeight(.bold)
            Spacer()

            if isStandalone {
                // The floating panel is borderless, so it needs its own dismiss.
                Button {
                    isFloatingWidget = false
                    FloatingWindowManager.shared.toggle(monitor: monitor, isFloating: false)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(IconButtonStyle())
                .help("Close widget")
            }
            Button {
                switchPane(to: !showingSettings)
            } label: {
                Image(systemName: showingSettings ? "chevron.left.circle.fill" : "gearshape.fill")
                    .rotationEffect(.degrees(showingSettings ? 0 : 90))
                    .animation(.easeOut(duration: 0.2), value: showingSettings)
            }
            .buttonStyle(IconButtonStyle())
            .help(showingSettings ? "Back" : "Settings")
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }

    /// Lays the content out without a scroll view to learn its natural height.
    /// A ScrollView reports no dependable ideal height, so the size that the
    /// popover and the floating panel need has to be measured this way.
    static func naturalHeight(monitor: ActivityMonitor, startsInSettings: Bool = false) -> CGFloat {
        let probe = NSHostingView(rootView: ContentView(monitor: monitor, scrolls: false,
                                                        startsInSettings: startsInSettings))
        probe.layoutSubtreeIfNeeded()
        let height = probe.fittingSize.height
        return height > 0 ? max(height, 100) : 700
    }

    // MARK: - Settings

    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $settingsTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch settingsTab {
            case .panel: panelTab
            case .menuBar: menuBarTab
            case .alerts: alertsTab
            case .general: generalTab
            }

            Spacer(minLength: 4)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 10)
    }

    // MARK: Panel tab

    private var panelTab: some View {
        Group {
            settingsSection("WHAT TO SHOW") {
                HStack(spacing: 8) {
                    Button("Essentials") {
                        visiblePanelElements = PanelElement.essentialsMask
                        showTopProcesses = false
                        isCompactMode = true
                    }
                    Button("Show all") {
                        visiblePanelElements = PanelElement.allMask
                        showTopProcesses = true
                        isCompactMode = false
                    }
                }
                .buttonStyle(ActionButtonStyle(tint: appTheme.color, compact: true))

                ForEach(PanelElement.Group.allCases, id: \.self) { group in
                    DisclosureGroup(group.rawValue) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(PanelElement.allCases.filter { $0.group == group }) { element in
                                settingsToggle(element.title, isOn: visibilityBinding(element))
                                    .disabled(element == .battery && !monitor.hasBattery)
                            }
                            if group == .details {
                                settingsToggle("Top processes", isOn: $showTopProcesses)
                            }
                        }
                        .padding(.top, 6)
                    }
                }
            }

            settingsSection("APPEARANCE") {
                settingsToggle("Dense layout", isOn: $isCompactMode)
                settingsToggle("Floating widget", isOn: $isFloatingWidget)
                settingsPicker("Accent", selection: $appTheme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.rawValue).tag(theme)
                    }
                }
            }
        }
    }

    // MARK: Menu bar tab

    private var menuBarTab: some View {
        settingsSection("SHOW BESIDE THE CLOCK") {
            settingsToggle("CPU", isOn: $menuBarShowCPU)
            settingsToggle("Memory", isOn: $menuBarShowRAM)
            settingsToggle("Network", isOn: $menuBarShowNetwork)
            settingsToggle("Battery", isOn: $menuBarShowBattery)
                .disabled(!monitor.hasBattery)
            Divider()
            settingsPicker("Display as", selection: $menuBarStyle) {
                ForEach(MenuBarStyle.allCases) { style in
                    Text(style.rawValue).tag(style)
                }
            }
            settingsNote("With nothing selected the menu bar shows just the Mactivity icon.")
        }
    }

    // MARK: Alerts tab

    /// Thresholds are pickers rather than steppers or a text field: every one
    /// of them is a judgement call with a handful of sensible answers, and a
    /// free number in a 340pt panel invites fiddling for no benefit.
    private var alertsTab: some View {
        settingsSection("NOTIFY ME WHEN") {
            if !alerts.isAvailable {
                settingsNote("Alerts are only available in an installed copy of Mactivity.")
            } else {
                settingsToggle("Something needs attention", isOn: Binding(
                    get: { alertsEnabled },
                    set: { enabled in
                        alertsEnabled = enabled
                        if enabled { alerts.requestAuthorizationIfNeeded() }
                    }
                ))

                if alertsEnabled {
                    Divider()
                    settingsPicker("CPU above", selection: $alertCPUThreshold) {
                        ForEach([70.0, 80.0, 90.0, 95.0], id: \.self) { value in
                            Text(String(format: "%.0f%%", value)).tag(value)
                        }
                    }
                    settingsPicker("Sustained for", selection: $alertCPUSustainSeconds) {
                        ForEach([30, 60, 120, 300], id: \.self) { value in
                            Text(value < 60 ? "\(value) sec" : "\(value / 60) min").tag(value)
                        }
                    }
                    settingsToggle("Critical memory pressure", isOn: $alertMemoryEnabled)
                    settingsPicker("Disk free below", selection: $alertDiskThreshold) {
                        ForEach([5.0, 10.0, 15.0, 20.0], id: \.self) { value in
                            Text(String(format: "%.0f%%", value)).tag(value)
                        }
                    }
                    if monitor.hasBattery {
                        settingsPicker("Battery below", selection: $alertBatteryThreshold) {
                            ForEach([10.0, 15.0, 20.0, 25.0], id: \.self) { value in
                                Text(String(format: "%.0f%%", value)).tag(value)
                            }
                        }
                    }

                    if alerts.permissionDenied {
                        settingsNote("Notifications are turned off for Mactivity in System Settings.",
                                     tone: .orange)
                    } else {
                        settingsNote("Each alert waits for the reading to hold, then stays quiet for 15 minutes.")
                    }
                }
            }
        }
    }

    // MARK: General tab

    private var generalTab: some View {
        Group {
            settingsSection("CLEANING MODE") {
                cleaningModeControls
            }

            settingsSection("STARTUP") {
                settingsToggle("Launch at login", isOn: Binding(
                    get: { launchAtLoginEnabled },
                    set: { setLaunchAtLogin($0) }
                ))
                if let error = launchAtLoginError {
                    settingsNote(error, tone: .orange)
                }
            }

            settingsSection("UPDATES") {
                HStack {
                    Text("Version").font(Typography.body)
                    Spacer(minLength: 8)
                    Text(updater.currentVersion)
                        .font(Typography.readout)
                        .foregroundColor(.secondary)
                }
                settingsToggle("Check automatically", isOn: $automaticUpdateChecks)
                updateControls
            }

            // An LSUIElement app has no menu bar of its own, so without this
            // there is no way to quit short of force-killing it.
            Button("Quit Mactivity") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(ActionButtonStyle(tint: .red))
            .keyboardShortcut("q")
            .padding(.top, 2)
        }
    }

    // MARK: Shared pieces

    private func shows(_ element: PanelElement) -> Bool {
        visiblePanelElements & element.mask != 0
    }

    private func visibilityBinding(_ element: PanelElement) -> Binding<Bool> {
        Binding(get: { shows(element) }, set: { enabled in
            if enabled { visiblePanelElements |= element.mask }
            else { visiblePanelElements &= ~element.mask }
        })
    }

    /// Blocks the keyboard so it can be wiped down. The way back out is a mouse
    /// click or the countdown, both spelled out on the overlay itself before
    /// anything is blocked.
    @ViewBuilder
    private var cleaningModeControls: some View {
        settingsPicker("Duration", selection: $cleaningDuration) {
            ForEach(KeyboardLock.durations, id: \.self) { seconds in
                Text(seconds < 60 ? "\(seconds) sec" : "\(seconds / 60) min").tag(seconds)
            }
        }

        Button {
            (NSApp.delegate as? AppDelegate)?.closePopover()
            keyboardLock.start(seconds: cleaningDuration)
        } label: {
            Label("Disable Keyboard", systemImage: "keyboard.fill")
        }
        .buttonStyle(ActionButtonStyle(tint: appTheme.color))
        .disabled(keyboardLock.isActive)

        if keyboardLock.permissionNeeded {
            settingsNote("Mactivity needs Accessibility access to block keys. Turn it on for Mactivity, then try again.",
                         tone: .orange)
            Button("Open Accessibility Settings") { keyboardLock.openAccessibilitySettings() }
                .font(Typography.footnote)
                .buttonStyle(.link)
        } else if let reason = keyboardLock.blockedReason {
            settingsNote(reason, tone: .orange)
        } else {
            settingsNote("Blocks every key, including the function row, until the timer ends or you click Done. The trackpad, mouse and power button keep working.")
        }
    }

    /// The update pane never installs anything on its own: each step past
    /// "an update exists" is a separate, explicit click.
    @ViewBuilder
    private var updateControls: some View {
        if !updater.canUpdate {
            settingsNote("Updates are only available in an installed copy of Mactivity.")
        } else {
            switch updater.status {
            case .idle:
                updateButton("Check for Updates") { updater.checkNow() }
            case .checking:
                settingsNote("Checking...")
            case .upToDate:
                settingsNote("Mactivity is up to date.")
                updateButton("Check Again") { updater.checkNow() }
            case .available(let version):
                settingsNote("Version \(version) is available.")
                updateButton("Download \(version)") { updater.downloadUpdate() }
            case .downloading:
                settingsNote("Downloading...")
            case .verifying:
                settingsNote("Verifying signature...")
            case .readyToInstall(let version):
                settingsNote("Version \(version) is ready to install.")
                updateButton("Install and Relaunch") { updater.installAndRelaunch() }
            case .failed(let message):
                settingsNote(message, tone: .orange)
                updateButton("Try Again") { updater.checkNow() }
            }
        }
    }

    private func settingsNote(_ text: String, tone: Color = .secondary) -> some View {
        Text(text)
            .font(tone == .secondary ? Typography.footnote : Typography.caption)
            .foregroundColor(tone)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A label on the left and the control hard against the right edge.
    ///
    /// A bare `Toggle("CPU", isOn:)` sizes itself to its own label, so a column
    /// of them puts every switch at a different x — which was most of what made
    /// the old pane look unkempt. Hiding the label and placing it ourselves
    /// lines the controls up.
    private func settingsToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(Typography.body)
            Spacer(minLength: 8)
            Toggle("", isOn: isOn).labelsHidden()
        }
    }

    private func settingsPicker<Value: Hashable, Content: View>(
        _ title: String,
        selection: Binding<Value>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack {
            Text(title).font(Typography.body)
            Spacer(minLength: 8)
            Picker("", selection: selection) { content() }
                .labelsHidden()
                .frame(width: 110)
        }
    }

    private func updateButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(ActionButtonStyle(tint: appTheme.color, compact: true))
            .disabled(updater.isBusy)
    }

    /// The header sits above the card rather than inside it, so the eye can
    /// skim the group names down the left edge without wading through each
    /// card's contents.
    private func settingsSection<Content: View>(_ title: String,
                                                @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(Typography.sectionHeader)
                .foregroundColor(.secondary)
                .padding(.leading, 2)
            VStack(alignment: .leading, spacing: 8) { content() }
                .font(Typography.body)
                .card()
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            // Registration needs a signed bundle in /Applications; surface the
            // failure instead of silently leaving the switch in a false state.
            launchAtLoginError = "Could not update: \(error.localizedDescription)"
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Main

    private var mainView: some View {
        VStack(spacing: isCompactMode ? 6 : 10) {
            if shows(.hardware) { hardwareCard }
            if PanelElement.allCases.contains(where: { $0.group == .gauges && shows($0) }) { gaugesCard }
            if shows(.memoryDetail) { memoryCard }
            if shows(.cores) { coresCard }
            if shows(.sensors) { sensorsCard }
            if showTopProcesses { processesCard }
            if shows(.network) || shows(.diskActivity) || shows(.uptime) || (shows(.battery) && monitor.hasBattery) {
                detailsCard
            }
            if PanelElement.allCases.contains(where: { $0.group == .history && shows($0) }) { historyGrid }

            if visiblePanelElements & PanelElement.allMask == 0 && !showTopProcesses {
                Text("No elements selected. Choose what to show in Settings.")
                    .font(Typography.body)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 16)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var hardwareCard: some View {
        VStack(spacing: 4) {
            Text(monitor.macModel.isEmpty ? "Loading Hardware..." : monitor.macModel)
                .font(Typography.cardTitle)
            HStack {
                Text(monitor.gpuName).font(Typography.caption).foregroundColor(.secondary).lineLimit(1)
                Spacer()
                Text("IP: \(monitor.localIP)").font(Typography.caption).foregroundColor(.secondary)
            }
        }
        .card(padding: 10, alignment: .center)
    }

    private var gaugesCard: some View {
        VStack(spacing: isCompactMode ? 8 : 12) {
            // "Load" was the old subtitle for CPU and GPU. Beside a meter it
            // says nothing the bar has not already said, so it is gone.
            if shows(.cpu) {
                MeterView(value: monitor.cpuUsage, title: "CPU", accent: appTheme.color)
            }
            if shows(.gpu) {
                MeterView(value: monitor.gpuUsage, title: "GPU", accent: appTheme.color)
            }
            if shows(.memory) {
                MeterView(value: monitor.memoryUsage, title: "MEMORY",
                          subtitle: monitor.usedMemoryCompact, accent: appTheme.color)
            }
            if shows(.disk) {
                MeterView(value: monitor.diskUsagePercent, title: "DISK",
                          subtitle: monitor.usedDiskCompact, accent: appTheme.color)
            }
        }
        .padding(.vertical, isCompactMode ? 10 : 12)
        .padding(.horizontal, 12)
        .cardSurface()
    }

    private var memoryCard: some View {
        VStack(spacing: 8) {
            HStack {
                Text("MEMORY PRESSURE").font(Typography.sectionHeader).foregroundColor(.secondary)
                Spacer()
                Text(monitor.memoryPressure)
                    .font(Font.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(monitor.memoryPressureColor)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("App").font(Typography.caption).foregroundColor(.secondary)
                    Text(monitor.appMemoryString).font(Typography.readout)
                }
                Spacer()
                VStack(alignment: .center, spacing: 2) {
                    Text("Wired").font(Typography.caption).foregroundColor(.secondary)
                    Text(monitor.wiredMemoryString).font(Typography.readout)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Compressed").font(Typography.caption).foregroundColor(.secondary)
                    Text(monitor.compressedMemoryString).font(Typography.readout)
                }
            }
        }
        .card()
    }

    private var coresCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("CORES").font(Typography.sectionHeader).foregroundColor(.secondary)
            if !monitor.coreUsages.isEmpty {
                CoreEqualizerView(coreUsages: monitor.coreUsages, accentColor: appTheme.color)
            } else {
                Text("Loading...").font(Typography.footnote).foregroundColor(.secondary)
            }
        }
        .card()
    }

    // MARK: Processes

    /// Rows shown at once. The panel is a glance, not a process manager, so
    /// the default stays short; expanding is one click and is remembered.
    private var processRowLimit: Int { processListExpanded ? 15 : 5 }

    private var rankedProcesses: [ProcessUsage] {
        var list = processSort == .cpu ? monitor.processesByCPU : monitor.processesByMemory
        // A process seen only once has no CPU reading yet. Listing it with a
        // dash would push measured ones off a five-row list.
        if processSort == .cpu { list.removeAll { $0.cpu == nil } }
        return ProcessRanking.filter(list, matching: processFilter)
    }

    @ViewBuilder
    private var processesCard: some View {
        let ranked = rankedProcesses
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PROCESSES").font(Typography.sectionHeader).foregroundColor(.secondary)
                Spacer()
                // Segmented, because the two orderings are one choice with two
                // answers and both belong on screen at once.
                Picker("", selection: $processSort) {
                    ForEach(ProcessSort.allCases) { sort in
                        Text(sort.rawValue).tag(sort)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 120)
            }

            // The floating widget is a non-activating panel that never takes
            // key status, so a text field there could not receive typing.
            if !isStandalone {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("Filter by name or PID", text: $processFilter)
                        .textFieldStyle(.plain)
                        .font(Typography.rowTitle)
                    if !processFilter.isEmpty {
                        Button { processFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear filter")
                    }
                }
                .font(Typography.caption)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            }

            if monitor.processesByMemory.isEmpty {
                Text("Sampling...").font(Typography.footnote).foregroundColor(.secondary)
            } else if ranked.isEmpty {
                Text(processFilter.isEmpty ? "Measuring CPU..." : "No process matches \u{201C}\(processFilter)\u{201D}.")
                    .font(Typography.footnote).foregroundColor(.secondary)
            } else {
                ForEach(ranked.prefix(processRowLimit)) { process in
                    processRow(process)
                }
            }

            if let message = monitor.processActionMessage {
                HStack(alignment: .top, spacing: 4) {
                    Text(message)
                        .font(Typography.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { monitor.clearProcessActionMessage() } label: {
                        Image(systemName: "xmark").font(Typography.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .help("Dismiss")
                }
            }

            HStack {
                if ranked.count > 5 {
                    Button(processListExpanded ? "Show fewer" : "Show more") {
                        processListExpanded.toggle()
                    }
                }
                Spacer()
                Button("Open Activity Monitor") {
                    NSWorkspace.shared.open(URL(fileURLWithPath:
                        "/System/Applications/Utilities/Activity Monitor.app"))
                }
            }
            .font(Typography.caption)
            .buttonStyle(.link)
            .padding(.top, 2)
        }
        .card()
        // Listing processes forks `ps`; the monitor only does it while a list
        // is on screen. The measuring probe (`scrolls == false`) is never on
        // screen and would never report disappearing, so it does not count.
        .onAppear { if scrolls { monitor.beginObservingProcesses() } }
        .onDisappear { if scrolls { monitor.endObservingProcesses() } }
    }

    private func processRow(_ process: ProcessUsage) -> some View {
        HStack(spacing: 6) {
            Text(process.name).font(Typography.rowTitle).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            // The column not being sorted on, quieter, so both questions — how
            // busy, how big — are answered without switching.
            Text(processSort == .cpu ? Self.megabytes(process.memoryMegabytes) : Self.cpuText(process.cpu))
                .font(Typography.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .frame(width: 50, alignment: .trailing)
            Text(processSort == .cpu ? Self.cpuText(process.cpu) : Self.megabytes(process.memoryMegabytes))
                .font(Typography.readout)
                .foregroundColor(processSort == .cpu && (process.cpu ?? 0) > 50 ? .red : .primary)
                .frame(width: 58, alignment: .trailing)

            Button {
                // A plain click asks the process to quit; only Option-click
                // forces it, so a mis-click cannot throw away unsaved work.
                monitor.terminateProcess(process, force: NSEvent.modifierFlags.contains(.option))
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundColor(.red)
            }
            .buttonStyle(.plain)
            .help("Quit \(process.name) (pid \(process.pid)) — hold Option to force quit")
        }
        .hoverHighlight()
        .contextMenu { processMenu(process) }
    }

    @ViewBuilder
    private func processMenu(_ process: ProcessUsage) -> some View {
        Text("\(process.name) — pid \(process.pid)")
        Divider()
        Button("Quit") { monitor.terminateProcess(process) }
        Button("Force Quit") { monitor.terminateProcess(process, force: true) }
        Divider()
        Button("Reveal in Finder") {
            if let path = process.revealPath {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
        .disabled(process.revealPath == nil)
        Button("Copy Name") { Self.copy(process.name) }
        Button("Copy PID") { Self.copy(String(process.pid)) }
        if let path = process.path {
            Button("Copy Path") { Self.copy(path) }
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func cpuText(_ cpu: Double?) -> String {
        guard let cpu else { return "\u{2014}" }
        return String(format: "%.1f%%", cpu)
    }

    private static func megabytes(_ value: Double) -> String {
        value >= 1024 ? String(format: "%.1f GB", value / 1024) : String(format: "%.0f MB", value)
    }

    // MARK: Sensors

    private var sensorsCard: some View {
        let temps = monitor.temperatures
        let readings: [(String, Double)] = [("CPU", temps.cpu), ("GPU", temps.gpu),
                                            ("SSD", temps.ssd), ("Battery", temps.battery)]
            .compactMap { label, value in value.map { (label, $0) } }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SENSORS").font(Typography.sectionHeader).foregroundColor(.secondary)
                Spacer()
                Text(Self.thermalText(monitor.thermalState))
                    .font(Font.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(Self.thermalColor(monitor.thermalState))
                    .help("How hard macOS is working to keep the Mac cool. Above Fair, it slows the processor to shed heat.")
            }

            if !readings.isEmpty {
                HStack(spacing: 0) {
                    ForEach(readings, id: \.0) { label, celsius in
                        VStack(spacing: 2) {
                            Text(label).font(Typography.caption).foregroundColor(.secondary)
                            Text(String(format: "%.0f\u{00B0}", celsius))
                                .font(Typography.readout)
                                .foregroundColor(Self.temperatureColor(celsius))
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            if !monitor.fanSpeeds.isEmpty {
                HStack {
                    Image(systemName: "fanblades.fill").foregroundColor(.secondary)
                    Text(monitor.fanSpeeds.count == 1 ? "Fan" : "Fans")
                        .font(Typography.body).foregroundColor(.secondary)
                    Spacer()
                    Text(monitor.fanSpeeds.map { String(format: "%.0f", $0) }.joined(separator: " \u{00B7} ") + " rpm")
                        .font(Typography.readout)
                }
                .accessibilityElement(children: .combine)
            }

            if readings.isEmpty && monitor.fanSpeeds.isEmpty && monitor.hasReadSensors {
                Text("This Mac does not report temperatures or fan speeds to apps.")
                    .font(Typography.footnote).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
        .onAppear { if scrolls { monitor.beginObservingSensors() } }
        .onDisappear { if scrolls { monitor.endObservingSensors() } }
    }

    private static func thermalText(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    private static func thermalColor(_ state: ProcessInfo.ThermalState) -> Color {
        switch state {
        case .nominal: return .green
        case .fair: return .yellow
        case .serious: return .orange
        case .critical: return .red
        @unknown default: return .secondary
        }
    }

    /// Apple Silicon throttles from about 100 °C; 80 is where it is working
    /// hard enough to be worth noticing.
    private static func temperatureColor(_ celsius: Double) -> Color {
        switch celsius {
        case 95...: return .red
        case 80..<95: return .yellow
        default: return .primary
        }
    }

    private var detailsCard: some View {
        VStack(spacing: 8) {
            if shows(.network) {
                InfoRow(icon: "arrow.down.circle.fill", title: "Download", value: monitor.networkDownloadRate, color: .cyan)
                InfoRow(icon: "arrow.up.circle.fill", title: "Upload", value: monitor.networkUploadRate, color: .pink)
            }
            if shows(.diskActivity) {
                if shows(.network) { Divider() }
                InfoRow(icon: "internaldrive.fill", title: "Disk Read", value: monitor.diskReadRate, color: .orange)
                InfoRow(icon: "internaldrive.fill", title: "Disk Write", value: monitor.diskWriteRate, color: .orange)
            }
            if shows(.uptime) {
                InfoRow(icon: "clock.fill", title: "Uptime", value: monitor.upTime, color: .yellow)
            }
            if shows(.battery) && monitor.hasBattery { batteryRows }
        }
        .card()
    }

    /// The headline percentage, then the readings people actually open a
    /// monitor to check: how long it will last, and how the pack is ageing.
    @ViewBuilder
    private var batteryRows: some View {
        InfoRow(icon: monitor.batteryIsCharging ? "battery.100.bolt" : "battery.50",
                title: "Battery",
                value: String(format: "%.0f%%%@", monitor.batteryPercent,
                              monitor.batteryIsCharging ? " charging" : ""),
                color: monitor.batteryPercent < 20 ? .red : .green)

        if !monitor.batteryTimeRemaining.isEmpty {
            SubInfoRow(title: monitor.batteryIsCharging ? "Until full" : "Time remaining",
                       value: monitor.batteryTimeRemaining)
        }
        if monitor.batteryHealthPercent > 0 {
            SubInfoRow(title: "Maximum capacity",
                       value: String(format: "%.0f%%", monitor.batteryHealthPercent))
        }
        if monitor.batteryCycleCount > 0 {
            SubInfoRow(title: "Cycles", value: "\(monitor.batteryCycleCount)")
        }
        if !monitor.batteryCondition.isEmpty && monitor.batteryCondition != "Good" {
            SubInfoRow(title: "Condition", value: monitor.batteryCondition)
        }
    }

    private var historyGrid: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("HISTORY").font(Typography.sectionHeader).foregroundColor(.secondary)
                Spacer()
                Picker("", selection: $historyRange) {
                    ForEach(HistoryRange.allCases) { range in
                        Text(range.rawValue).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 120)
                .help("How far back the graphs reach")
            }
            .padding(.horizontal, 2)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                if shows(.cpuHistory) { MiniGraphView(title: "CPU", icon: "cpu", color: appTheme.color, history: monitor.cpuHistory, range: historyRange) }
                if shows(.gpuHistory) { MiniGraphView(title: "GPU", icon: "sparkles.tv", color: .mint, history: monitor.gpuHistory, range: historyRange) }
                if shows(.memoryHistory) { MiniGraphView(title: "Memory", icon: "memorychip", color: .purple, history: monitor.memoryHistory, range: historyRange) }
                if shows(.networkHistory) { MiniGraphView(title: "Net KB/s", icon: "network", color: .cyan, history: monitor.networkHistory, range: historyRange, dynamicScale: true) }
            }
        }
    }
}
