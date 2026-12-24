import SwiftUI

/// One journey of the list (`optionRow` of src/app/sheet-content.ts), the same on the timetable's page and in the sheet over the map: from when to
/// when and how long, its lines and the platform, and in grey what else is worth knowing.
struct JourneyRow: View {
    let row: JourneyRowModel
    /// It is the one on the map above the list: the map's symbol says so, and nothing else.
    var isOnMap = false
    /// The time scale of the ways to meet, shared by the rows.
    var scale: JoinScale?
    private var pale: Double { row.gone ? JourneyRowModel.pale : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                JourneyRowPair {
                    Text(line: "\(row.leave) – \(row.arrive)")
                        .font(.title3.bold()).monospacedDigit()
                        .strikethrough(row.cancelled)
                        .foregroundStyle(row.cancelled ? .secondary : .primary)
                        .contentTransition(.numericText())
                } trailing: {
                    HStack(spacing: 6) {
                        if isOnMap { Image(systemName: "map").imageScale(.small) }
                        Text(verbatim: row.duration).foregroundStyle(.secondary)
                    }
                }
                JourneyRowPair {
                    JourneyChainView(chain: row.chain)
                } trailing: {
                    if let b = row.board, !b.platform.label.isEmpty { PlatformSign(platform: b.platform, full: true).font(.subheadline) }
                }
            }
            .opacity(pale)
            WrapLayout(spacing: 10, lineSpacing: 4) {
                // (the one word that must be read: never pale)
                if row.cancelled { Text(verbatim: row.title).fontWeight(.semibold).foregroundStyle(Palette.alert) }
                Group {
                    words
                    if let b = row.board { DelayText(minutes: b.late) }
                    JourneyRowFlags(row: row)
                }
                .opacity(pale)
            }
            .font(.subheadline)
            Group {
                if let m = row.meeting { MeetingLine(meeting: m, scale: scale) }
                JourneyRowNotes(row: row)
            }
            .opacity(pale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
        .accessibilityValue(isOnMap ? Text("Shown on the map") : Text(verbatim: ""))
        .accessibilityInputLabels([row.leave, row.title])
        .accessibilityAddTraits(isOnMap ? .isSelected : [])
    }

    /// "Leave in 5 min · Direct · Board 19:07": what is to be done first, strong once it is time.
    private var words: some View {
        var rest = [row.changes]
        if let clock = row.boards { rest.append(String(localized: "Board \(clock)")) }
        let grey = Text(line: (row.state == nil ? "" : " · ") + rest.joined(separator: " · ")).foregroundStyle(.secondary)
        let state = Text(verbatim: row.state ?? "").fontWeight(row.soon ? .semibold : .regular).foregroundStyle(row.soon ? .primary : .secondary)
        return Text("\(state)\(grey)").monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}

/// Side by side; the second under the first with very large text, or where the first needs the width.
struct JourneyRowPair<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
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
        Label { Text(verbatim: text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .labelStyle(TightLabel()).fontWeight(.semibold).foregroundStyle(color)
    }
}

/// A notice about the journey, and how long it is outside when that is asked for.
struct JourneyRowNotes: View {
    let row: JourneyRowModel
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if let alert = row.alert {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Label { Text(verbatim: alert.text).lineLimit(size.isAccessibilitySize ? 3 : 1) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .labelStyle(TightLabel())
                    .font(.subheadline)
                    .foregroundStyle(alert.severity == .severe ? Palette.alert : Palette.warn)
                if row.isAlertTranslated { Text("Translated").font(.footnote).foregroundStyle(.secondary).fixedSize() }
            }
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
                Text("\(Text(verbatim: meeting.stop).fontWeight(.semibold)) \(SwissTime.clock(UInt32(max(0, meeting.at))))")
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
            let end = x(scale.end), meet = x(scale.meet), start = x(scale.mineStart), bend = min(meet, start + max(0, meet - start) - 14)
            var theirs = Path()
            theirs.move(to: CGPoint(x: x(scale.theirsStart), y: 6))
            theirs.addLine(to: CGPoint(x: end, y: 6))
            context.stroke(theirs, with: .color(.secondary), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [5, 5]))
            var mine = Path()
            mine.move(to: CGPoint(x: start, y: 21))
            if bend > start {
                mine.addLine(to: CGPoint(x: bend, y: 21))
                mine.addCurve(to: CGPoint(x: meet, y: 11), control1: CGPoint(x: bend + 8, y: 21), control2: CGPoint(x: meet - 8, y: 11))
            } else {
                mine.addCurve(to: CGPoint(x: meet, y: 11), control1: CGPoint(x: start, y: 13), control2: CGPoint(x: start, y: 11))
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
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<4, id: \.self) { n in
                VStack(alignment: .leading, spacing: 10) {
                    HStack { bar(130, 20); Spacer(); bar(90, 18) }
                    HStack(spacing: 6) { bar(44, 22); bar(44, 22); Spacer(); bar(96, 12) }
                }
                .padding(.vertical, 16)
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
