import SwiftUI

/// One journey of the list (`optionRow` of src/app/sheet-content.ts): when to leave and when it arrives, its lines and how long it
/// takes, where the first ride is boarded, and what is worth knowing at a glance.
struct JourneyRow: View, Equatable {
    let row: JourneyRowModel
    var isSelected = false
    /// Where the mark of the chosen one slides.
    var marks: Namespace.ID?
    /// The time scale of the ways to meet, shared by the rows.
    var scale: JoinScale?

    @Environment(\.dynamicTypeSize) private var size

    static func == (a: JourneyRow, b: JourneyRow) -> Bool {
        a.row == b.row && a.isSelected == b.isSelected && a.marks == b.marks && a.scale == b.scale
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            pair {
                Text(verbatim: row.title)
                    .font(.title3.bold())
                    .foregroundStyle(row.cancelled ? AnyShapeStyle(Palette.alert) : AnyShapeStyle(.primary))
                    .contentTransition(.numericText())
            } trailing: {
                Text("\(Text("Arrive").font(.subheadline).foregroundStyle(.secondary)) \(Text(verbatim: row.arrive).font(.title3.bold()).monospacedDigit())")
            }
            pair {
                JourneyChainView(chain: row.chain)
            } trailing: {
                Text(verbatim: "\(row.duration) · \(row.changes)").font(.subheadline).foregroundStyle(.secondary).lineLimit(size.isAccessibilitySize ? 3 : 1)
            }
            if let m = row.meeting { MeetingLine(meeting: m, scale: scale) }
            if row.board != nil || row.flag != nil || row.crowd != nil {
                WrapLayout(spacing: 12, lineSpacing: 4) {
                    if let b = row.board {
                        HStack(spacing: 5) {
                            Text("Board \(b.clock)").monospacedDigit().foregroundStyle(.secondary)
                            DelayText(minutes: b.late)
                            PlatformSign(platform: b.platform)
                        }
                    }
                    if let text = row.flagText, let flag = row.flag {
                        Label { Text(verbatim: text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }.labelStyle(TightLabel()).fontWeight(.semibold).foregroundStyle(flag.color ?? Palette.warn)
                    }
                    if let crowd = row.crowd { CrowdWord(level: crowd).foregroundStyle(.secondary) }
                }
                .font(.subheadline)
            }
            if let alert = row.alert {
                Label { Text(verbatim: alert.text).lineLimit(size.isAccessibilitySize ? 3 : 1) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .labelStyle(TightLabel())
                    .font(.subheadline)
                    .foregroundStyle(alert.severity == .severe ? Palette.alert : Palette.warn)
            }
            if let outside = row.outside {
                Label { Text(verbatim: outside) } icon: { Image(systemName: "thermometer.medium") }
                    .labelStyle(TightLabel()).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(row.gone ? 0.55 : 1)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .background { if isSelected { mark.padding(.horizontal, -12) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The chosen one: a quiet grey, with the accent at its leading edge.
    @ViewBuilder private var mark: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let drawn = shape.fill(.fill.quaternary).overlay {
            shape.strokeBorder(Palette.accent, lineWidth: 3).mask(alignment: .leading) {
                LinearGradient(colors: [.black, .black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 14)
            }
        }
        if let marks { drawn.matchedGeometryEffect(id: "chosen", in: marks) } else { drawn }
    }

    /// Side by side; the second under the first with very large text, or where the first needs the width.
    @ViewBuilder private func pair(@ViewBuilder _ leading: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        layout {
            leading().frame(maxWidth: size.isAccessibilitySize ? nil : .infinity, alignment: .leading)
            trailing().fixedSize(horizontal: !size.isAccessibilitySize, vertical: true)
        }
    }
}

/// Where a friend is met: their trip dashed above, yours joining it, and the words.
private struct MeetingLine: View {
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
