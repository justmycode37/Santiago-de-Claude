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
    /// The vehicle before the label.
    let hasIcon: Bool

    init(_ line: ShownLine, size: Size, hasIcon: Bool = false) { (self.line, self.size, self.hasIcon) = (line, size, hasIcon || line.label.isEmpty) }
    init(_ line: ShownLine, compact: Bool = false) { self.init(line, size: compact ? .small : .route) }
    init(_ line: Kante_V1_Line, headsign: String = "", compact: Bool = false) { self.init(ShownLine(line, to: headsign), compact: compact) }

    var body: some View {
        let color = LineColors.color(for: line), look = size.look, shape = RoundedRectangle(cornerRadius: look.corner)
        HStack(spacing: 3) {
            if hasIcon { Icon(line.mode.icon, size: size == .board || size == .large ? 16 : 13) }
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

extension LineMode {
    /// The vehicle, as `MODE_K` of src/app/sheet.ts has it.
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
