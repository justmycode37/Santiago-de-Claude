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

    static let width = 30.0
    static let middle = 11.0, second = 23.0
}

/// A row of the timeline: a time, a mark on the rail, and what there is to say. With very large text the time stands above the words.
struct RailRow<Time: View, Mark: View, Content: View>: View {
    var above: Rail?
    var below: Rail?
    var padding = 7.0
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
            RailLines(above: above, below: below, at: padding + line / 2).frame(width: Rail.width).padding(.leading, big ? 0 : timeWidth)
        }
    }
}

private struct RailLines: View {
    let above: Rail?
    let below: Rail?
    let at: Double

    var body: some View {
        Canvas { context, size in
            if let above { draw(above, 0, below == above ? size.height : at, context) }
            if let below, below != above { draw(below, at, size.height, context) }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ rail: Rail, _ y0: Double, _ y1: Double, _ context: GraphicsContext) {
        func bar(_ x: Double, _ color: Color, _ a: Double, _ b: Double) { context.fill(Path(CGRect(x: x - 2, y: a, width: 4, height: max(0, b - a))), with: .color(color)) }
        switch rail {
        case .line(let color): bar(Rail.middle, color, y0, y1)
        case .walk:
            var y = (y0 / 7).rounded(.up) * 7 + 1
            while y + 3 <= y1 {
                let dot = Path(ellipseIn: CGRect(x: Rail.middle - 1.5, y: y, width: 3, height: 3))
                context.fill(dot, with: .color(Palette.walk))
                y += 7
            }
        case .lanes(let from, let to):
            if let from { bar(Rail.middle, from, y0, y1) }
            if let to { bar(Rail.second, to, y0, y1) }
        case .swing(let from, let to):
            if let from { bar(Rail.middle, from, y0, y0 + max(0, (y1 - y0) / 2 - 4)) }
            var p = Path()
            p.move(to: CGPoint(x: Rail.second, y: y0))
            p.addCurve(to: CGPoint(x: Rail.middle, y: y1), control1: CGPoint(x: Rail.second, y: y1), control2: CGPoint(x: Rail.middle, y: y0 + (y1 - y0) / 3))
            context.stroke(p, with: .color(to), lineWidth: 4)
        }
    }
}

/// Where a line is boarded or left: a ring in its colour.
struct RailRing: View {
    let color: Color

    var body: some View {
        Circle().fill(.background).overlay { Circle().strokeBorder(color, lineWidth: 3) }.frame(width: 14, height: 14).accessibilityHidden(true)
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
