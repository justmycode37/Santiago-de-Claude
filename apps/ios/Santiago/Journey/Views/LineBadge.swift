import SwiftUI

extension LineColor {
    /// The badge: the line's colour with its text colour; the same on both themes.
    var badgeBackground: Color { Color(hex: bg) }
    var badgeForeground: Color { Color(hex: fg) }
    /// A line or bar in the colour (a ride on the map, the bar beside it in the timeline), moved off the background
    /// where the two would run together.
    var stroke: Color { Color(light: line, dark: darkLine) }
}

/// The outline of a badge whose colour does not stand out from the page (`LineColors.edge`).
struct BadgeEdge: ViewModifier {
    let color: LineColor, radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let edge = LineColors.edge(color, dark: scheme == .dark, strong: contrast == .increased)
        content.overlay { if let edge { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(
            Color(hex: edge),
            lineWidth: 1
        ) } }
    }
}

/// A line's badge ("IC 8", "S7", "10") in the colour the line is known by (docs/line-colours.md); reusable by every
/// screen that names a line.
struct LineBadge: View {
    let line: ShownLine
    var compact = false
    /// Larger: on boards, where the badge leads the row.
    var icon = false

    init(_ line: ShownLine, compact: Bool = false, icon: Bool = false) {
        self.line = line
        self.compact = compact
        self.icon = icon
    }

    init(_ line: Kante_V1_Line, headsign: String = "", compact: Bool = false) {
        self.init(ShownLine(line, to: headsign), compact: compact)
    }

    var body: some View {
        let color = LineColors.color(for: line)
        Text(verbatim: line.label.isEmpty ? "?" : line.label)
            .font(.system(compact ? .caption : icon ? .callout : .subheadline, weight: .semibold))
            .foregroundStyle(color.badgeForeground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 1 : icon ? 5 : 2)
            .background(color.badgeBackground, in: .rect(cornerRadius: icon ? 8 : 6, style: .continuous))
            .modifier(BadgeEdge(color: color, radius: icon ? 8 : 6))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(line.mode.word) \(line.label)"))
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
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) :
            AnyLayout(HStackLayout(spacing: 4))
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
        .accessibilityLabel(Text(verbatim: [
            SwissTime.clock(optional: late > 0 ? expected : expected ?? aimed),
            late > 0 ? SheetTime.spoken(late: late) : nil
        ].compactMap { $0 }.joined(separator: ", ")))
    }
}
