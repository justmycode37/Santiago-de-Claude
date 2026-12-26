import SwiftUI

/// What runs down beside a row of the timeline (`.tl-rail`): a ride's bar in its colour, the dots of a walk, or the thin line of a way on skis or by bike.
enum Rail: Equatable {
    case line(Color)
    case walk
    case sport

    static func ink(_ line: ShownLine) -> Color { LineColors.color(for: line).stroke }

    static let width = 16.0
    /// How far a bar goes on past the mark it begins or ends at.
    static let end = 8.0
}

/// A row of the timeline (`.tl-row`): a time, a mark on the rail, and what there is to say. With very large text the time stands above the words.
/// A bar has round ends wherever it begins or ends.
struct RailRow<Time: View, Mark: View, Content: View>: View {
    var above: Rail?
    var below: Rail?
    var padding = 6.0
    /// A small word stands over the name: the time and the mark keep to the name, so much lower.
    var cue = 0.0
    var minHeight = 32.0
    /// What runs into it from above comes out of no other row: it begins at this one's upper edge.
    var begins = false
    @ViewBuilder var time: () -> Time
    @ViewBuilder var mark: () -> Mark
    @ViewBuilder var content: () -> Content

    @ScaledMetric(relativeTo: .body) private var unit = 1.0
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let big = size.isAccessibilitySize, lower = big ? 0 : cue * unit, line = 20 * unit
        HStack(alignment: .top, spacing: 0) {
            // (the clear views keep the columns where a row has no time or no mark: the frame of an empty view takes no room)
            if !big { ZStack(alignment: .topLeading) { Color.clear.frame(height: 0); time() }.frame(width: TimeColumn.width * unit, alignment: .leading).padding(.top, lower) }
            ZStack { Color.clear; mark() }.frame(width: Rail.width, height: line).padding(.top, lower)
            VStack(alignment: .leading, spacing: 0) {
                if big { time() }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 13)
        }
        .padding(.vertical, padding)
        .frame(minHeight: minHeight, alignment: .top)
        .background(alignment: .leading) {
            // (half a point over the row's edges: no seam where the next one goes on)
            RailLines(above: above, below: below, begins: begins, at: padding + lower + line / 2 + 0.5).padding(.vertical, -0.5).frame(width: Rail.width).padding(.leading, big ? 0 : TimeColumn.width * unit)
        }
    }
}

enum TimeColumn { static let width = 62.0 }

private struct RailLines: View {
    let above: Rail?
    let below: Rail?
    let begins: Bool
    let at: Double

    var body: some View {
        Canvas { context, size in
            if let above { draw(above, begins ? 0 : nil, below == above ? nil : below == nil ? at + Rail.end : at, size, context) }
            if let below, below != above { draw(below, above == nil ? at - Rail.end : at, nil, size, context) }
        }
        .accessibilityHidden(true)
    }

    /// - Parameter from: nil where it comes from the row before. `to`: nil where the next one goes on.
    private func draw(_ rail: Rail, _ from: Double?, _ to: Double?, _ size: CGSize, _ context: GraphicsContext) {
        let y0 = from ?? 0, y1 = min(size.height, to ?? size.height)
        switch rail {
        case .line(let color):
            let top = from == nil || (above != nil && !begins) ? 0 : Rail.end, foot = to == nil || below != nil ? 0 : Rail.end
            context.fill(UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: foot, bottomTrailingRadius: foot, topTrailingRadius: top, style: .circular)
                .path(in: CGRect(x: 0, y: y0, width: size.width, height: max(0, y1 - y0))), with: .color(color))
        case .sport:
            context.fill(Path(roundedRect: CGRect(x: 6, y: y0, width: 4, height: y1 - y0), cornerRadius: 2, style: .circular), with: .color(Palette.ink2))
        case .walk:
            for y in stride(from: 13.5, to: y1 + 4, by: 18) { context.fill(Path(ellipseIn: CGRect(x: size.width / 2 - 4, y: y - 4, width: 8, height: 8)), with: .color(Palette.dot)) }
        }
    }
}

/// Where a line is boarded (`.tl-node`), or goes on as another one: a white disc with the vehicle, ringed in the line's colour.
struct RailNode: View {
    let color: Color
    let icon: WebIcon
    var ring = 2.0

    var body: some View {
        Circle().fill(.white).frame(width: 24, height: 24)
            .overlay { Icon(icon, size: 15).foregroundStyle(Color(hex: 0x14161A)) }
            .background { Circle().fill(color).padding(-ring).shadow(color: .black.opacity(0.3), radius: 1.5, y: 1) }
            .accessibilityHidden(true)
    }
}

/// A stop on a ride's bar.
struct RailDot: View {
    var size = 6.0
    var color = Color.white
    var body: some View { Circle().fill(color).frame(width: size, height: size).accessibilityHidden(true) }
}

/// The time at a stop, and under it how late (`.tl-time`).
struct RailTime: View {
    var clock = ""
    var late = 0
    var strong = true
    /// The stop is the end of a ride: strong, and grey.
    var isQuiet = false

    init(_ time: SheetTime?, strong: Bool = true, isQuiet: Bool = false) { (clock, late, self.strong, self.isQuiet) = (time?.clock ?? "", time?.late ?? 0, strong, isQuiet) }
    init(clock: String, strong: Bool = false) { (self.clock, self.strong) = (clock, strong) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: clock).sheetType(strong ? 16 : 14, strong ? 700 : 400).monospacedDigit().foregroundStyle(strong && !isQuiet ? Palette.ink : Palette.ink2)
                .contentTransition(.numericText())
            DelayText(minutes: late).type(12, 700, line: 14.4)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
