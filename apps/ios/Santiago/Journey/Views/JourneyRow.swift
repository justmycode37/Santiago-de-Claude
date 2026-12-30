import SwiftUI

/// One journey of the list (`optionRow` of apps/web/src/app/sheet-content.ts), a tile of its own and the same on the timetable's page and in the sheet over the map: when to
/// leave and how long, from when to when, its lines and the platform, and in grey what else is worth knowing.
struct JourneyRow: View {
    let row: JourneyRowModel
    var comparison = ""
    /// It is the one on the map above the list: the map's symbol says so, and nothing else.
    var isOnMap = false
    /// The time scale of the ways to meet, shared by the rows.
    var scale: JoinScale?
    @Environment(\.dynamicTypeSize) private var size
    private var pale: Double { row.gone ? JourneyRowModel.pale : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // (where nothing is to be said of when to leave, the duration stands beside the times)
            if row.cancelled || row.state != nil {
                VStack(alignment: .leading, spacing: 3) {
                    top { when } trailing: { duration }
                    times
                }
            } else {
                top { times } trailing: { duration }
            }
            JourneyRowPair {
                JourneyChainView(chain: row.chain)
            } trailing: {
                if let b = row.board,
                   !b.platform.label.isEmpty { PlatformSign(platform: b.platform, full: true).font(.subheadline) }
            }
            .opacity(pale)
            WrapLayout(spacing: 10, lineSpacing: 4) {
                words
                if let b = row.board { DelayText(minutes: b.late) }
                JourneyRowFlags(row: row)
            }
            .font(.subheadline)
            .opacity(pale)
            Group {
                if let m = row.meeting { MeetingLine(meeting: m, scale: scale) }
                if !comparison.isEmpty { Text(verbatim: comparison).font(.subheadline).foregroundStyle(.secondary) }
                JourneyRowNotes(row: row)
            }
            .opacity(pale)
        }
        .journeyTile()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
        .accessibilityValue(isOnMap ? Text("Shown on the map") : Text(verbatim: ""))
        .accessibilityInputLabels([row.leave, row.title])
        .accessibilityAddTraits(isOnMap ? .isSelected : [])
    }

    /// Side by side, and below each other where large text needs the width.
    private func top(@ViewBuilder _ leading: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        let (a, b) = (leading(), trailing())
        return ViewThatFits(in: .horizontal) {
            JourneyRowPair { a } trailing: { b }
            VStack(alignment: .leading, spacing: 3) { a; b }
        }
    }

    /// "Leave in 5 min", "Left 3 min ago"; "Cancelled", the one word that must be read: never pale.
    private var when: some View {
        Text(verbatim: row.cancelled ? row.title : row.state ?? "")
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(row.cancelled ? AnyShapeStyle(Palette.alert) : row
                .gone ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.accentInk))
            .contentTransition(.numericText())
            .opacity(row.cancelled ? 1 : pale)
    }
    private var times: some View {
        Text(line: "\(row.leave) – \(row.arrive)" + (row.nights.map { " " + $0 } ?? ""))
            .font(.title3.weight(.semibold)).monospacedDigit()
            .strikethrough(row.cancelled)
            .foregroundStyle(row.cancelled ? .secondary : .primary)
            .contentTransition(.numericText())
            .opacity(pale)
    }
    private var duration: some View {
        HStack(spacing: 6) {
            if isOnMap { Image(systemName: "map").imageScale(.small) }
            Text(verbatim: row.duration).foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .opacity(pale)
    }

    /// "Direct · Board 19:07". A line breaks between the parts, not in one.
    private var words: some View {
        let parts = [row.changes, row.gap, row.boards.map { String(localized: "Board \($0)") }, row.guess]
            .compactMap(\.self)
        return PartsText(parts.map { size.isAccessibilitySize ? $0 : $0.replacingOccurrences(of: " ", with: "\u{A0}") }
            .joined(separator: "\u{A0}· "))
            .foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}

/// The ground of a journey in the list: a tile as those of Now (`LeaveCard`), neutral whatever is said in it.
struct JourneyTile: ViewModifier {
    /// Between two of them.
    static let gap: CGFloat = 10
    static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Palette.tile, in: Self.shape)
            .contentShape(Self.shape)
    }
}

extension View {
    func journeyTile() -> some View {
        modifier(JourneyTile())
    }
}

/// Side by side; the second under the first with very large text, or where the first needs the width.
struct JourneyRowPair<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size
            .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(
                alignment: .firstTextBaseline,
                spacing: 10
            ))
        layout {
            leading().frame(maxWidth: size.isAccessibilitySize ? nil : .infinity, alignment: .leading)
            trailing().fixedSize(horizontal: !size.isAccessibilitySize, vertical: true)
        }
    }
}

/// "No longer stops at Olten", "Tight connection", and how full it is expected to be.
struct JourneyRowFlags: View {
    let row: JourneyRowModel

    var body: some View {
        if let skipped = row.skipped { flag(skipped, Palette.alert) }
        if let text = row.flagText, let level = row.flag { flag(text, level.color ?? Palette.warn) }
        if let crowd = row.crowd { CrowdWord(level: crowd).foregroundStyle(.secondary) }
    }

    private func flag(_ text: String, _ color: Color) -> some View {
        Label { Text(verbatim: text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .labelStyle(TightLabel()).fontWeight(.semibold).foregroundStyle(color)
    }
}

/// A notice about the journey, and how long it is outside when that is asked for.
struct JourneyRowNotes: View {
    let row: JourneyRowModel
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if let alert = row.alert {
            let layout = size
                .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) :
                AnyLayout(HStackLayout(
                    alignment: .firstTextBaseline,
                    spacing: 8
                ))
            layout {
                Label { Text(verbatim: alert.text).lineLimit(size.isAccessibilitySize ? 3 : 1) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .labelStyle(TightLabel())
                .font(.subheadline)
                .foregroundStyle(alert.severity == .severe ? Palette.alert : Palette.warn)
                if row.isAlertTranslated { Text("Translated").font(.footnote).foregroundStyle(.secondary).fixedSize() }
            }
        }
        ForEach(row.warnings, id: \.self) { warning in
            Label { Text(verbatim: warning).fixedSize(horizontal: false, vertical: true) } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .labelStyle(TightLabel()).font(.subheadline).foregroundStyle(Palette.warn)
        }
        if let notice = row.boardingNotice {
            Label { Text(verbatim: notice.text).fixedSize(horizontal: false, vertical: true) } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .labelStyle(TightLabel()).font(.subheadline).foregroundStyle(notice.severe ? Palette.alert : Palette.warn)
        }
        if let stairs = row.stairs {
            Label { Text(verbatim: stairs).fixedSize(horizontal: false, vertical: true) } icon: {
                Image(systemName: "stairs")
            }
            .labelStyle(TightLabel()).font(.subheadline).foregroundStyle(.secondary)
        }
        if let outside = row.outside {
            Label { Text(verbatim: outside) } icon: { Image(systemName: "thermometer.medium") }
                .labelStyle(TightLabel()).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// Where a friend is met: their trip dashed above, yours joining it, and the words.
struct MeetingLine: View {
    let meeting: Meeting
    let scale: JoinScale?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let scale { JoinArt(scale: scale).frame(height: 26) }
            WrapLayout(spacing: 8, lineSpacing: 2) {
                Text(
                    "\(Text(verbatim: meeting.stop).fontWeight(.semibold)) \(SwissTime.clock(UInt32(max(0, meeting.at))))"
                )
                Text(verbatim: meeting.text).foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
    }
}

private struct JoinArt: View {
    let scale: JoinScale

    var body: some View {
        Canvas { context, size in
            let w = size.width - 8, x = { (v: Double) in 4 + v * w }
            let end = x(scale.end), meet = x(scale.meet), start = x(scale.mineStart), bend = min(
                meet,
                start + max(0, meet - start) - 14
            )
            var theirs = Path()
            theirs.move(to: CGPoint(x: x(scale.theirsStart), y: 6))
            theirs.addLine(to: CGPoint(x: end, y: 6))
            context.stroke(
                theirs,
                with: .color(.secondary),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [5, 5])
            )
            var mine = Path()
            mine.move(to: CGPoint(x: start, y: 21))
            if bend > start {
                mine.addLine(to: CGPoint(x: bend, y: 21))
                mine.addCurve(
                    to: CGPoint(x: meet, y: 11),
                    control1: CGPoint(x: bend + 8, y: 21),
                    control2: CGPoint(x: meet - 8, y: 11)
                )
            } else {
                mine.addCurve(
                    to: CGPoint(x: meet, y: 11),
                    control1: CGPoint(x: start, y: 13),
                    control2: CGPoint(x: start, y: 11)
                )
            }
            mine.addLine(to: CGPoint(x: end, y: 11))
            context.stroke(mine, with: .color(Palette.accentInk), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            let node = Path(ellipseIn: CGRect(x: meet - 5, y: 4, width: 10, height: 10))
            context.fill(node, with: .style(.background))
            context.stroke(node, with: .color(Palette.accent), lineWidth: 2.5)
        }
        .flipsForRightToLeftLayoutDirection(true)
        .accessibilityHidden(true)
    }
}

/// While the journeys are being looked for.
struct JourneySkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: JourneyTile.gap) {
            ForEach(0 ..< 4, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    HStack { bar(130, 20); Spacer(); bar(90, 18) }
                    HStack(spacing: 6) { bar(44, 22); bar(44, 22); Spacer(); bar(96, 12) }
                }
                .journeyTile()
            }
        }
        .opacity(dim ? 0.45 : 1)
        .onAppear { if !still { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { dim = true } } }
        .accessibilityHidden(true)
    }

    private func bar(_ width: CGFloat, _ height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.fill.tertiary).frame(width: width, height: height)
    }
}
