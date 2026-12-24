import SwiftUI

/// What runs down beside a row of the timeline: a line in its colour, the dots of a walk, or two lines beside each other where a
/// change works at several stops.
enum Rail: Equatable {
    case line(Color)
    case walk
    /// The ride left and the ride boarded; one of them may not be there yet, or any more.
    case lanes(from: Color?, to: Color?)
    /// The boarded one swings back to the middle, to go on as the next ride.
    case swing(from: Color?, to: Color)

    /// A ride's line in its colour; grey where it does not run.
    static func ink(_ line: ShownLine, isCancelled: Bool) -> Color { isCancelled ? cancelled : LineColors.color(for: line).stroke }
    private static let cancelled = Color(light: 0x8C8C8C, dark: 0x8E8E8E, strong: (0x5C5C5C, 0xB4B4B4))

    static let width = 40.0
    static let middle = 14.0, second = 29.0
    /// How thick a line is, half of it.
    static let half = 5.0
}

/// A row of the timeline: a time, a mark on the rail, and what there is to say. With very large text the time stands above the words. A line has
/// round ends wherever it begins or ends.
struct RailRow<Time: View, Mark: View, Content: View>: View {
    var above: Rail?
    var below: Rail?
    var padding = 9.0
    /// What runs into it from above comes out of no other row: it begins at this one's upper edge.
    var begins = false
    @ViewBuilder var time: () -> Time
    @ViewBuilder var mark: () -> Mark
    @ViewBuilder var content: () -> Content

    @ScaledMetric(relativeTo: .subheadline) private var timeWidth = 54.0
    @ScaledMetric(relativeTo: .body) private var line = 22.0
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let big = size.isAccessibilitySize
        HStack(alignment: .top, spacing: 0) {
            // (the clear views keep the columns where a row has no time or no mark: the frame of an empty view takes no room)
            if !big { ZStack { Color.clear.frame(height: 0); time() }.frame(width: timeWidth, alignment: .leading).frame(minHeight: line) }
            ZStack { Color.clear; mark() }.frame(width: Rail.middle * 2, height: line).frame(width: Rail.width, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                if big { time() }
                content()
            }
            .frame(maxWidth: .infinity, minHeight: line, alignment: .leading)
            .padding(.leading, 6)
        }
        .padding(.vertical, padding)
        .background(alignment: .leading) {
            // (half a point over the row's edges: no seam where the next one goes on)
            RailLines(above: above, below: below, begins: begins, at: padding + line / 2 + 0.5).padding(.vertical, -0.5).frame(width: Rail.width).padding(.leading, big ? 0 : timeWidth)
        }
    }
}

private struct RailLines: View {
    let above: Rail?
    let below: Rail?
    let begins: Bool
    let at: Double

    var body: some View {
        Canvas { context, size in
            if let above { draw(above, 0, below == above ? size.height : at, beside: below, context) }
            if let below, below != above { draw(below, at, size.height, beside: above, context) }
        }
        .flipsForRightToLeftLayoutDirection(true)
        .accessibilityHidden(true)
    }

    /// - Parameter other: what is on the mark's other side
    private func draw(_ rail: Rail, _ y0: Double, _ y1: Double, beside other: Rail?, _ context: GraphicsContext) {
        let r = Rail.half
        /// (at the row's edges the next one goes on, and past the mark the same line)
        func bar(_ x: Double, _ color: Color, _ a: Double, _ b: Double, goesOn: Bool = false) {
            let top = a > 0 ? !goesOn : begins, foot = b <= at && !goesOn, rect = CGRect(x: x - r, y: a, width: r * 2, height: max(0, b - a))
            context.fill(UnevenRoundedRectangle(topLeadingRadius: top ? r : 0, bottomLeadingRadius: foot ? r : 0, bottomTrailingRadius: foot ? r : 0, topTrailingRadius: top ? r : 0,
                                                style: .circular).path(in: rect), with: .color(color))
        }
        switch rail {
        case .line(let color): bar(Rail.middle, color, y0, y1)
        case .walk:
            // (none under the mark: it stands on whatever the sheet is made of)
            var y = (y0 / 12).rounded(.up) * 12 + 3
            while y + 5 <= y1 {
                if abs(y + 2.5 - at) > 15 { context.fill(Path(ellipseIn: CGRect(x: Rail.middle - 2.5, y: y, width: 5, height: 5)), with: .color(Palette.walk.opacity(0.45))) }
                y += 12
            }
        case .lanes(let from, let to):
            var left: Color?, right: Color?
            if case .lanes(let a, let b)? = other { (left, right) = (a, b) }
            if let from { bar(Rail.middle, from, y0, y1, goesOn: left == from) }
            if let to { bar(Rail.second, to, y0, y1, goesOn: right == to) }
        case .swing(let from, let to):
            if let from {
                let rect = CGRect(x: Rail.middle - r, y: y0, width: r * 2, height: max(r, (y1 - y0) / 2 - 4))
                context.fill(UnevenRoundedRectangle(bottomLeadingRadius: r, bottomTrailingRadius: r, style: .circular).path(in: rect), with: .color(from))
            }
            var p = Path()
            p.move(to: CGPoint(x: Rail.second, y: y0))
            p.addCurve(to: CGPoint(x: Rail.middle, y: y1), control1: CGPoint(x: Rail.second, y: y1), control2: CGPoint(x: Rail.middle, y: y0 + (y1 - y0) / 3))
            context.stroke(p, with: .color(to), lineWidth: r * 2)
        }
    }
}

/// Where a line is boarded or left: a white ring in its colour, where it is boarded with the vehicle in it.
struct RailRing: View {
    let color: Color
    var symbol: String?

    var body: some View {
        let size: CGFloat = symbol == nil ? 18 : 28
        Circle().fill(.white).overlay { Circle().strokeBorder(color, lineWidth: 3) }.frame(width: size, height: size)
            .overlay { if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(hex: 0x212121)) } }
            .accessibilityHidden(true)
    }
}

/// The time at a stop, and under it how late.
struct RailTime: View {
    var clock = ""
    var late = 0
    var strong = true

    init(_ time: SheetTime?, strong: Bool = true) { (clock, late, self.strong) = (time?.clock ?? "", time?.late ?? 0, strong) }
    init(clock: String, strong: Bool = false) { (self.clock, self.strong) = (clock, strong) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: clock).font(.subheadline.weight(strong ? .semibold : .regular).monospacedDigit()).foregroundStyle(strong ? .primary : .secondary)
                .contentTransition(.numericText())
            DelayText(minutes: late).font(.caption)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
