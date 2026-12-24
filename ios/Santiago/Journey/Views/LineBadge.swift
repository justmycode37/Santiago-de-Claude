import SwiftUI

extension LineColor {
    /// The badge: the line's colour with its text colour; the same on both themes.
    var badgeBackground: Color { Color(hex: bg) }
    var badgeForeground: Color { Color(hex: fg) }
    /// A line or bar in the colour (a ride on the map, the bar beside it in the timeline), moved off the background
    /// where the two would run together.
    var stroke: Color { Color(light: line, dark: darkLine) }
    /// An outline for a badge whose colour is the page's, on the theme where it is (black on dark, white on light).
    var outline: Color? {
        guard edge != nil || darkEdge != nil else { return nil }
        return Color(light: edge ?? bg, dark: darkEdge ?? bg)
    }
}

/// A line's badge ("IC 8", "S7", "10") in the colour the line is known by (docs/line-colours.md); reusable by every
/// screen that names a line. The web's `.badge`, in the sizes it has there.
struct LineBadge: View {
    enum Size {
        /// `.badge`: in a line of small words
        case small
        /// Along a journey's way in the list and in its title
        case route
        /// `.badge.lg`: leads a row
        case large
        /// Leads a departure in the home sheet
        case board

        fileprivate var look: (type: CGFloat, width: CGFloat, height: CGFloat, side: CGFloat, corner: CGFloat, tracking: CGFloat) {
            switch self {
            case .small: (12, 24, 20, 5, 4, 0)
            case .route: (14, 24, 25, 6, 6, 0)
            case .large: (16, 36, 28, 7, 6, 0)
            case .board: (18, 62, 36, 7, 9, -0.35)
            }
        }
    }
    let line: ShownLine
    let size: Size
    /// With the vehicle's icon before the number.
    let icon: Bool

    init(_ line: ShownLine, size: Size, icon: Bool = false) { (self.line, self.size, self.icon) = (line, size, icon) }
    init(_ line: ShownLine, compact: Bool = false, icon: Bool = false) { self.init(line, size: compact ? .small : icon ? .large : .route) }
    init(_ line: Kante_V1_Line, headsign: String = "", compact: Bool = false) { self.init(ShownLine(line, to: headsign), compact: compact) }

    var body: some View {
        let color = LineColors.color(for: line), look = size.look, shape = RoundedRectangle(cornerRadius: look.corner)
        HStack(spacing: 3) {
            if icon || line.label.isEmpty { Icon(line.mode.icon, size: size == .board || size == .large ? 16 : 13) }
            if !line.label.isEmpty { Text(verbatim: line.label) }
        }
            .type(look.type, 700, tracking: look.tracking)
            .monospacedDigit()
            .foregroundStyle(color.badgeForeground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, look.side)
            .frame(minWidth: look.width, minHeight: look.height)
            .background(color.badgeBackground, in: shape)
            .overlay { if let edge = color.outline { shape.strokeBorder(edge, lineWidth: 1) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(line.mode.word) \(line.label)"))
    }
}

extension ShownLine {
    /// Its badge has the vehicle's icon where there is room: "IC 8" says by itself that it is a train (`chainIcon` in src/app/sheet.ts).
    var showsVehicle: Bool { !(mode == .train && label.contains(where: \.isLetter)) }
}

extension LineMode {
    /// (`MODE_K`)
    var icon: WebIcon {
        switch self {
        case .train: WebIcon.K.rail
        case .tram: WebIcon.K.tram
        case .bus: WebIcon.K.bus
        case .boat: WebIcon.K.boat
        case .cable: WebIcon.K.cable
        }
    }
}

/// The times of a stop: the expected one, and the timetable's struck through where it is late. `stacked` puts the
/// timetable's under it, for a narrow column.
struct StopTimeView: View {
    let expected: UInt32?
    let aimed: UInt32?
    let late: Int
    var bold = true
    var stacked = false

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            Text(SwissTime.clock(optional: expected ?? aimed))
                .font(.subheadline.monospacedDigit().weight(bold ? .semibold : .regular))
                .foregroundStyle(late > 0 ? Palette.alert : .primary)
            if late > 0, let aimed {
                Text(SwissTime.clock(aimed))
                    .font(.caption.monospacedDigit())
                    .strikethrough()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: [SwissTime.clock(optional: late > 0 ? expected : expected ?? aimed), late > 0 ? SheetTime.spoken(late: late) : nil].compactMap { $0 }.joined(separator: ", ")))
    }
}
