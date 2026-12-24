import SwiftUI

/// One journey of the list (`optionRow` of src/app/sheet-content.ts): when to leave and when it arrives, its lines and how long it
/// takes, where the first ride is boarded, and what is worth knowing at a glance.
struct JourneyRow: View {
    let row: JourneyRowModel
    var isSelected = false
    /// Where the mark of the chosen one slides.
    var marks: Namespace.ID?
    /// The time scale of the ways to meet, shared by the rows.
    var scale: JoinScale?

    @Environment(\.dynamicTypeSize) private var size
    private var pale: Double { row.gone ? JourneyRowModel.pale : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            JourneyRowPair {
                Text(verbatim: row.title)
                    .font(.title3.bold())
                    .foregroundStyle(row.cancelled ? AnyShapeStyle(Palette.alert) : AnyShapeStyle(.primary))
                    .contentTransition(.numericText())
                    .opacity(row.cancelled ? 1 : pale) // (the one word that must be read)
            } trailing: {
                Text("\(Text("Arrive").font(.subheadline).foregroundStyle(.secondary)) \(Text(verbatim: row.arrive).font(.title3.bold()).monospacedDigit())")
                    .opacity(pale)
            }
            Group {
                JourneyRowPair {
                    JourneyChainView(chain: row.chain)
                } trailing: {
                    Text(line: "\(row.duration) · \(row.changes)").font(.subheadline).foregroundStyle(.secondary).lineLimit(size.isAccessibilitySize ? 3 : 1)
                }
                if let m = row.meeting { MeetingLine(meeting: m, scale: scale) }
                if row.board != nil || row.flag != nil || row.skipped != nil || row.crowd != nil {
                    WrapLayout(spacing: 12, lineSpacing: 4) {
                        if let b = row.board {
                            HStack(spacing: 5) {
                                Text("Board \(b.clock)").monospacedDigit().foregroundStyle(.secondary)
                                DelayText(minutes: b.late)
                                PlatformSign(platform: b.platform)
                            }
                        }
                        JourneyRowFlags(row: row)
                    }
                    .font(.subheadline)
                }
                JourneyRowNotes(row: row)
            }
            .opacity(pale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .background { if isSelected { ChosenMark(marks: marks) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
        .accessibilityInputLabels([row.leave, row.title])
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Behind the chosen journey of a list, which is the recommended one until another is chosen: a quiet grey, with the accent at its leading edge.
struct ChosenMark: View {
    /// Where it slides from one row to the other.
    var marks: Namespace.ID?

    var body: some View { drawn.padding(.horizontal, -12) }

    @ViewBuilder private var drawn: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let drawn = shape.fill(.fill.quaternary).overlay {
            shape.strokeBorder(Palette.accent, lineWidth: 3).mask(alignment: .leading) {
                LinearGradient(colors: [.black, .black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 14)
            }
        }
        if let marks { drawn.matchedGeometryEffect(id: "chosen", in: marks) } else { drawn }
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
