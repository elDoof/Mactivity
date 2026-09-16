import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// Swallows keyboard input for a fixed stretch of time so the keys can be
/// wiped down without typing into whatever is in front -- "cleaning mode".
///
/// The block is a session event tap. Keystrokes are discarded before any app
/// sees them; nothing is inspected, recorded or written anywhere -- the
/// callback below is handed each event and simply drops it. The tap belongs to
/// this process, so it cannot outlive it: quitting, crashing, logging out or
/// pulling the power all restore the keyboard immediately. The normal ways out
/// are the countdown expiring and the Done button, which is a mouse click and
/// so is unaffected by the block.
@MainActor
final class KeyboardLock: ObservableObject {
    static let shared = KeyboardLock()

    /// Offered durations, in seconds. The longest is deliberately short: a
    /// wipe-down takes under a minute, and every second past that is a second
    /// the machine is unusable if the user walks away from it.
    nonisolated static let durations = [15, 30, 60, 120]
    nonisolated static let defaultDuration = 30

    @Published private(set) var isActive = false
    @Published private(set) var secondsRemaining = 0
    /// Set when the tap could not be created, which in practice always means
    /// the permission below has not been granted yet.
    @Published private(set) var permissionNeeded = false
    /// Why the last attempt did not start, when the reason was not permission.
    @Published private(set) var blockedReason: String?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var overlays: [NSWindow] = []
    private var ticker: Timer?
    /// The countdown runs against a wall-clock deadline rather than a tally of
    /// ticks, so a timer that misses a beat still ends on time.
    private var deadline = Date.distantPast

    /// Suppressing events (rather than only watching them) is an Accessibility
    /// capability, so the tap is refused until Mactivity is trusted.
    var hasPermission: Bool { AXIsProcessTrusted() }

    // MARK: - Start / stop

    /// Blocks the keyboard for `seconds`, clamped to the offered range.
    func start(seconds: Int) {
        guard !isActive else { return }

        // Secure keyboard entry -- what a focused password field turns on --
        // routes keystrokes past event taps entirely. The tap would still be
        // created and the overlay would still claim the keyboard was dead
        // while it quietly went on typing.
        guard !IsSecureEventInputEnabled() else {
            blockedReason = "Another app has secure keyboard entry on, usually a focused password field. Close or click away from it and try again."
            return
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(Self.eventMask),
            callback: keyboardLockCallback,
            userInfo: nil
        ) else {
            // tapCreate is the permission check that matters: AXIsProcessTrusted
            // can lag a grant, and a stale "yes" would leave the overlay up over
            // a keyboard that still types.
            permissionNeeded = true
            blockedReason = nil
            requestPermission()
            return
        }

        permissionNeeded = false
        blockedReason = nil
        self.tap = tap
        activeTap = tap

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)

        let clamped = min(max(seconds, Self.durations.first!), Self.durations.last!)
        deadline = Date().addingTimeInterval(TimeInterval(clamped))
        secondsRemaining = clamped
        isActive = true
        showOverlays()
        observeSleepAndLock()

        // .common so the countdown keeps running while a menu or the popover is
        // tracking -- a stalled countdown is a keyboard that never comes back.
        let ticker = Timer(timeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        secondsRemaining = 0
        deadline = .distantPast
        stopObservingSleepAndLock()

        ticker?.invalidate()
        ticker = nil

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        activeTap = nil
        runLoopSource = nil

        hideOverlays()
    }

    private func tick() {
        guard isActive else { return }
        let remaining = Int(deadline.timeIntervalSinceNow.rounded(.up))
        secondsRemaining = max(remaining, 0)
        if remaining <= 0 { stop() }
    }

    // MARK: - Sleep and lock

    /// Sleeping or locking with the block still up is the one way this could
    /// strand someone: the login window turns on secure input, which switches
    /// the tap off, and the callback would dutifully switch it back on over the
    /// password field. End cleaning mode instead -- the wipe is over anyway.
    private func observeSleepAndLock() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(interrupted), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(interrupted),
            name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
    }

    private func stopObservingSleepAndLock() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(
            self, name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
    }

    @objc private func interrupted() {
        stop()
    }

    /// Opens the Accessibility prompt, and -- because macOS only shows that
    /// prompt once per app -- the settings pane it points at as well.
    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Overlay

    /// One overlay per screen, above everything including full-screen apps, so
    /// the block is never invisible: an unexplained dead keyboard reads as a
    /// broken Mac.
    private func showOverlays() {
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.contentView = OverlayHostingView(rootView: CleaningOverlayView())
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            overlays.append(panel)
        }

        // Plugging in or waking a display while the block is up would otherwise
        // leave that screen uncovered.
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private func hideOverlays() {
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for panel in overlays {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        overlays.removeAll()
    }

    @objc private func screensChanged() {
        guard isActive else { return }
        // Cheaper to rebuild than to work out which screen came or went.
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for panel in overlays {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        overlays.removeAll()
        showOverlays()
    }

    // MARK: - Events

    private static let eventMask: UInt64 =
        (1 << CGEventType.keyDown.rawValue) |
        (1 << CGEventType.keyUp.rawValue) |
        (1 << CGEventType.flagsChanged.rawValue) |
        (1 << UInt64(NX_SYSDEFINED))
}

/// Held outside the main-actor class because the tap callback runs on the main
/// run loop but outside Swift concurrency, and re-arming the tap is the one
/// thing it has to reach back for.
private nonisolated(unsafe) var activeTap: CFMachPort?

private func keyboardLockCallback(proxy: CGEventTapProxy,
                                  type: CGEventType,
                                  event: CGEvent,
                                  refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    switch type {
    case .keyDown, .keyUp, .flagsChanged:
        return nil

    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        // The window server switches a tap off if it is slow to answer, and
        // again across a secure-input boundary such as the login window.
        // Doing nothing here would hand the keyboard back mid-wipe.
        if let activeTap { CGEvent.tapEnable(tap: activeTap, enable: true) }
        return nil

    default:
        // NX_SYSDEFINED carries the media and brightness keys on the function
        // row; subtype 8 is the one that does. Everything else of that type --
        // including what sits behind sleep and the power button -- passes
        // through untouched.
        if type.rawValue == UInt32(NX_SYSDEFINED),
           NSEvent(cgEvent: event)?.subtype.rawValue == 8 {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }
}

/// SwiftUI controls in a window that is not key ignore the first click, which
/// here would be the only click that matters.
private final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    required init(rootView: Content) { super.init(rootView: rootView) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

private struct CleaningOverlayView: View {
    @ObservedObject private var lock = KeyboardLock.shared
    @AppStorage("appTheme") private var appTheme: AppTheme = .blue

    var body: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "keyboard.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(appTheme.color.gradient)
                    .overlay(
                        Capsule()
                            .fill(.white)
                            .frame(width: 96, height: 5)
                            .rotationEffect(.degrees(-30))
                            .shadow(color: .black.opacity(0.6), radius: 1)
                    )

                Text("Keyboard disabled")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Text("Safe to wipe the keys. The trackpad and mouse still work.")
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.7))

                Text(timeString)
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .padding(.top, 4)

                Button {
                    lock.stop()
                } label: {
                    Text("Done")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 44)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(appTheme.color.opacity(0.85)))
                }
                .buttonStyle(.plain)
                .padding(.top, 8)

                Text("Ends on its own when the timer runs out.")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.45))
            }
            .padding(40)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cleaning mode. Keyboard disabled.")
    }

    private var timeString: String {
        let seconds = max(lock.secondsRemaining, 0)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
