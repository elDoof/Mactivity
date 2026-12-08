import SwiftUI

/// Layout constants shared by the popover, the floating panel and every card
/// inside them. Keeping the rhythm in one place means a change to the panel's
/// density does not have to be chased through a dozen sections.
enum Metrics {
    static let panelWidth: CGFloat = 340
    static let gutter: CGFloat = 16
    static let cardRadius: CGFloat = 12
    static let cardPadding: CGFloat = 12
    static let controlRadius: CGFloat = 7
}

/// The panel's type scale. Every size the interface uses is named here once,
/// so the hierarchy stays deliberate instead of drifting as sections are added
/// with whatever point size looked right at the time.
enum Typography {
    static let sectionHeader = Font.system(size: 9, weight: .bold)
    static let caption       = Font.system(size: 9)
    static let footnote      = Font.system(size: 10)
    static let body          = Font.system(size: 12)
    static let rowTitle      = Font.system(size: 11)
    static let cardTitle     = Font.system(size: 11, weight: .bold)
    static let readout       = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let readoutSmall  = Font.system(size: 10, weight: .bold, design: .monospaced)
    static let meterTitle    = Font.system(size: 10, weight: .semibold)
    static let meterValue    = Font.system(size: 12, weight: .semibold, design: .monospaced)
    static let meterSubtitle = Font.system(size: 9)
    static let control       = Font.system(size: 11, weight: .semibold)
    static let controlSmall  = Font.system(size: 10, weight: .semibold)
}

/// The single surface every section sits on. A hairline at 7% of the label
/// colour reads as a defined edge in both appearances, without the heavy grey a
/// fixed colour would give in dark mode.
private struct CardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
            .fill(Color(NSColor.controlBackgroundColor).opacity(0.55))
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
    }
}

extension View {
    /// The standard surface, applied on top of padding the caller supplies.
    func cardSurface() -> some View {
        background(CardBackground())
    }

    /// The standard surface plus the standard padding — what almost every
    /// section wants.
    func card(padding: CGFloat = Metrics.cardPadding,
              alignment: Alignment = .leading) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: alignment)
            .cardSurface()
    }

    func hoverHighlight(radius: CGFloat = Metrics.controlRadius) -> some View {
        modifier(HoverHighlight(radius: radius))
    }
}

/// Paints a highlight behind a row on hover. The background is inset by
/// negative padding so the highlight extends past the row's own bounds without
/// changing the layout the row participates in.
struct HoverHighlight: ViewModifier {
    var radius: CGFloat = Metrics.controlRadius
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.08 : 0))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            )
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Header affordances: a circular hover well and a press dip, so the gear and
/// close glyphs respond like controls rather than like static images.
struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
                .padding(4)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.1 : 0)))
                .scaleEffect(configuration.isPressed ? 0.88 : 1)
                .contentShape(Circle())
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// The full-width tinted buttons — cleaning mode, the update steps, quit.
/// Previously each one hand-rolled its own background, font and radius, and
/// they had drifted apart by a point here and a corner radius there.
struct ActionButtonStyle: ButtonStyle {
    var tint: Color
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, tint: tint, compact: compact)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        let compact: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(compact ? Typography.controlSmall : Typography.control)
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 4 : 6)
                .background(
                    RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                        .fill(tint.opacity(fill))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                        .strokeBorder(tint.opacity(isEnabled ? 0.35 : 0.12), lineWidth: 1)
                )
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }

        private var fill: Double {
            guard isEnabled else { return 0.08 }
            if configuration.isPressed { return 0.38 }
            return hovering ? 0.3 : 0.2
        }
    }
}

/// One rule for what a load colour means, shared by the meters and the
/// per-core bars. Before this the two disagreed — cores went yellow at 50%
/// while nothing else changed colour at all — so the same reading was drawn
/// two different ways in one panel.
enum LoadSeverity {
    static func color(for percent: Double, accent: Color) -> Color {
        switch percent {
        case 90...: return .red
        case 70..<90: return .yellow
        default: return accent
        }
    }
}

/// A labelled horizontal load meter.
///
/// This replaced a ring gauge. Four circles in a panel built entirely from
/// rectangles read as decoration, and the percentage had to sit inside the
/// ring, which left the subtitle crammed underneath at 8pt. A bar puts the
/// label, the detail and the value on one reading line and gives the fill the
/// full width of the card.
struct MeterView: View {
    var value: Double
    var title: String
    var subtitle: String = ""
    var accent: Color

    private var fraction: Double { min(max(value / 100, 0), 1) }
    private var fill: Color { LoadSeverity.color(for: value, accent: accent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(Typography.meterTitle)
                Spacer(minLength: 6)
                if !subtitle.isEmpty {
                    Text(subtitle).font(Typography.meterSubtitle).foregroundColor(.secondary)
                }
                // Fixed width so the percentages line up down the card rather
                // than drifting with the length of each subtitle.
                Text(String(format: "%.0f%%", value.isFinite ? value : 0))
                    .font(Typography.meterValue)
                    .frame(width: 40, alignment: .trailing)
            }
            track
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(String(format: "%.0f percent. %@", value, subtitle))
    }

    private var track: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(fill)
                    // A non-zero reading always shows something: a hairline of
                    // fill is the difference between "idle" and "not running".
                    .frame(width: fraction > 0 ? max(proxy.size.width * fraction, 3) : 0)
            }
        }
        .frame(height: 5)
        // Values arrive once a second, so the animation has to settle well
        // inside that second.
        .animation(.easeOut(duration: 0.25), value: value)
    }
}
