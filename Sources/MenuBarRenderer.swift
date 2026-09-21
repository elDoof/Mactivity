import AppKit

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case values = "Values"
    case graphs = "Graphs"
    case both = "Both"

    var id: String { rawValue }
}

/// One metric's worth of menu bar space: a glyph, up to two lines of readout,
/// and the recent history behind it.
struct MenuBarSegment {
    let symbol: String
    let lines: [String]
    /// Samples normalised to 0...1, oldest first. Empty draws no sparkline.
    let samples: [Double]
    let color: NSColor
}

/// Draws the status item's contents into an image.
///
/// The label used to be an attributed string — `C:41% R:63%` — which is
/// legible but reads as a terminal readout rather than a Mac utility. Drawing
/// the item ourselves buys glyphs, per-metric colour and a live sparkline, at
/// the cost of having to lay it out by hand.
enum MenuBarRenderer {
    private static let graphWidth: CGFloat = 24
    private static let symbolWidth: CGFloat = 12
    private static let segmentSpacing: CGFloat = 9
    private static let innerSpacing: CGFloat = 4

    /// Laid out up front so the image can be sized exactly. The menu bar is
    /// shared real estate, and a few slack points per metric add up to a gap
    /// the user notices next to their other status items.
    private struct LaidOutSegment {
        let segment: MenuBarSegment
        let lines: [NSAttributedString]
        let textWidth: CGFloat
        let drawsGraph: Bool
        let width: CGFloat
    }

    static func image(for segments: [MenuBarSegment], style: MenuBarStyle) -> NSImage? {
        guard !segments.isEmpty else { return nil }

        let height = max(NSStatusBar.system.thickness, 22)
        let drawsText = style != .graphs
        let drawsGraphs = style != .values

        var laidOut: [LaidOutSegment] = []
        var total: CGFloat = 0

        for segment in segments {
            let twoLine = segment.lines.count > 1
            let lines: [NSAttributedString] = drawsText
                ? segment.lines.map { text(for: $0, twoLine: twoLine, color: segment.color) }
                : []
            let textWidth = ceil(lines.map { $0.size().width }.max() ?? 0)
            let drawsGraph = drawsGraphs && segment.samples.count > 1

            var width = symbolWidth
            if drawsGraph { width += innerSpacing + graphWidth }
            if textWidth > 0 { width += innerSpacing + textWidth }

            laidOut.append(LaidOutSegment(segment: segment, lines: lines, textWidth: textWidth,
                                          drawsGraph: drawsGraph, width: width))
            total += width
        }
        total += segmentSpacing * CGFloat(laidOut.count - 1)

        // A leading inset only; AppKit already pads the trailing edge of a
        // status item, and adding our own leaves the last metric looking
        // detached from the items beside it.
        let leading: CGFloat = 3
        let size = NSSize(width: total + leading, height: height)

        let image = NSImage(size: size, flipped: false) { _ in
            var x = leading
            for item in laidOut {
                draw(item, at: x, height: height)
                x += item.width + segmentSpacing
            }
            return true
        }
        // The metrics are colour-coded, so the image cannot be a template —
        // AppKit would flatten every colour to the menu bar's foreground.
        image.isTemplate = false
        return image
    }

    private static func draw(_ item: LaidOutSegment, at originX: CGFloat, height: CGFloat) {
        var x = originX
        let color = item.segment.color

        if let glyph = symbolImage(item.segment.symbol, color: color) {
            let glyphSize = glyph.size
            glyph.draw(in: NSRect(x: x,
                                  y: (height - glyphSize.height) / 2,
                                  width: glyphSize.width,
                                  height: glyphSize.height))
        }
        x += symbolWidth

        if item.drawsGraph {
            x += innerSpacing
            sparkline(item.segment.samples, color: color,
                      in: NSRect(x: x, y: 5, width: graphWidth, height: height - 10))
            x += graphWidth
        }

        guard !item.lines.isEmpty else { return }
        x += innerSpacing

        // One line centres on the bar; two stack around the centre, which is
        // how a download and an upload rate stay readable at this size.
        if item.lines.count == 1 {
            let line = item.lines[0]
            let lineSize = line.size()
            line.draw(at: NSPoint(x: x, y: (height - lineSize.height) / 2))
        } else {
            let lineHeight = item.lines[0].size().height
            let block = lineHeight * CGFloat(item.lines.count)
            var y = (height + block) / 2 - lineHeight
            for line in item.lines {
                line.draw(at: NSPoint(x: x, y: y))
                y -= lineHeight
            }
        }
    }

    private static func text(for string: String, twoLine: Bool, color: NSColor) -> NSAttributedString {
        // Monospaced digits stop the label shivering as the numbers change,
        // which at a glance is the difference between a gauge and a flicker.
        let font = NSFont.monospacedDigitSystemFont(ofSize: twoLine ? 9 : 11,
                                                   weight: twoLine ? .medium : .regular)
        return NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: NSColor.labelColor,
        ])
    }

    private static func symbolImage(_ name: String, color: NSColor) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return base.withSymbolConfiguration(configuration)
    }

    /// The same shape as the panel's history graphs — a filled area under a
    /// stroked line — so the menu bar reads as a miniature of the panel rather
    /// than as a second, unrelated chart style.
    private static func sparkline(_ samples: [Double], color: NSColor, in rect: NSRect) {
        guard samples.count > 1, rect.width > 0, rect.height > 0 else { return }

        let stepX = rect.width / CGFloat(samples.count - 1)
        func point(_ index: Int) -> NSPoint {
            let fraction = min(max(samples[index], 0), 1)
            return NSPoint(x: rect.minX + CGFloat(index) * stepX,
                           y: rect.minY + CGFloat(fraction) * rect.height)
        }

        let line = NSBezierPath()
        line.move(to: point(0))
        for index in 1..<samples.count { line.line(to: point(index)) }

        let area = line.copy() as! NSBezierPath
        area.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        area.line(to: NSPoint(x: rect.minX, y: rect.minY))
        area.close()

        color.withAlphaComponent(0.16).setFill()
        area.fill()

        color.setStroke()
        line.lineWidth = 1.2
        line.lineJoinStyle = .round
        line.stroke()
    }
}
