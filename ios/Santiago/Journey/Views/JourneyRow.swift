import SwiftUI

/// One journey of the list (`optionRow` of src/app/sheet-content.ts): when to leave and when one is there, its lines and how long it takes, the
/// platform, and what else is worth knowing.
struct JourneyRow: View {
    let row: JourneyRowModel
    /// The time scale of the ways to meet, shared by the rows.
    var scale: JoinScale?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WrapLayout(spacing: 10, lineSpacing: 6, isSpread: true, endsLast: true) {
                Text(verbatim: row.title).foregroundStyle(row.cancelled ? AnyShapeStyle(Palette.alarm) : AnyShapeStyle(.foreground)).contentTransition(.numericText())
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Arrive").type(13, 500).foregroundStyle(Palette.ink2)
                    Text(verbatim: row.arrive).contentTransition(.numericText())
                }
            }
            .sheetType(21, 700, tracking: -0.55)
            .monospacedDigit()
            WrapLayout(spacing: 10, lineSpacing: 6, isSpread: true, endsLast: true) {
                JourneyChainView(chain: row.chain)
                Text(line: "\(row.duration) · \(row.changes)").sheetType(14).foregroundStyle(Palette.ink2)
            }
            if let m = row.meeting { MeetingLine(meeting: m, scale: scale) }
            if row.board != nil || row.skipped != nil || row.flag != nil { notes }
            if let alert = row.alert {
                line(WebIcon.K.alert, Text(verbatim: row.isAlertTranslated ? "\(alert.text) (\(String(localized: "Translated")))" : alert.text), alert.severity == .severe ? Palette.alarm : Palette.warn)
            }
            if let outside = row.outside { line(WebIcon.K.temp, Text(verbatim: outside).fontWeight(.semibold), Palette.outInk) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(row.gone && !row.cancelled ? Palette.ink2 : Palette.ink)
        .padding(.vertical, 15).padding(.horizontal, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
        .accessibilityInputLabels([row.leave, row.title])
    }

    private var notes: some View {
        WrapLayout(spacing: 10, lineSpacing: 6, isSpread: true) {
            if let b = row.board {
                WrapLayout(spacing: 6, lineSpacing: 6) {
                    Text("Board")
                    Text(verbatim: b.clock)
                    DelayText(minutes: b.late)
                    if !b.platform.label.isEmpty { PlatformSign(platform: b.platform).padding(.leading, 3) }
                }
                .monospacedDigit().foregroundStyle(Palette.ink2)
            }
            if let skipped = row.skipped { flag(skipped, Palette.alarm) }
            if let text = row.flagText { flag(text, row.flag == .missed ? Palette.alarm : Palette.warn) }
        }
        .sheetType(14)
    }

    private func flag(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 5) { Icon(WebIcon.K.alert, size: 15); Text(verbatim: text).fontWeight(.bold).fixedSize(horizontal: false, vertical: true) }.foregroundStyle(color)
    }

    private func line(_ icon: WebIcon, _ text: Text, _ color: Color) -> some View {
        HStack(spacing: 6) { Icon(icon, size: 15); text.fixedSize(horizontal: false, vertical: true) }.sheetType(14).foregroundStyle(color).padding(.top, -2)
    }
}

/// How a journey of the list is pressed, and how the one on the map is marked.
struct JourneyRowStyle: PrimitiveButtonStyle {
    var isShown = false

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(isShown: isShown)) }

    private struct Look: ButtonStyle {
        let isShown: Bool
        private let shape = RoundedRectangle(cornerRadius: 12, style: .circular)

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background {
                    if isShown || configuration.isPressed {
                        let ground = configuration.isPressed ? Palette.tonal : Palette.card
                        // (`box-shadow: inset 3px 0`: the ground, moved aside, leaves the colour under it to be seen)
                        ZStack { shape.fill(isShown ? Palette.accentInk : ground); if isShown { shape.fill(ground).offset(x: 3) } }.clipShape(shape)
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                }
                .contentShape(shape)
        }
    }
}

/// Where a friend is met: their trip above, yours joining it, and the words.
struct MeetingLine: View {
    let meeting: Meeting
    let scale: JoinScale?

    var body: some View {
        if let scale { JoinArt(scale: scale).frame(height: 30).padding(.horizontal, 5) }
        WrapLayout(spacing: 12, lineSpacing: 2, isSpread: true) {
            HStack(spacing: 4) { Text(verbatim: meeting.stop).fontWeight(.bold).foregroundStyle(Palette.ink); Text(verbatim: SwissTime.clock(UInt32(max(0, meeting.at)))) }
            Text(verbatim: meeting.text)
        }
        .sheetType(14).monospacedDigit().foregroundStyle(Palette.ink2)
    }
}

private struct JoinArt: View {
    let scale: JoinScale
    private static let mine = Color(light: 0x344D77, dark: 0xFFD34B)

    var body: some View {
        Canvas { context, size in
            let x = { (v: Double) in v * size.width }, unit = size.width / 1000
            let end = x(scale.end), meet = x(scale.meet), start = x(scale.mineStart), bend = min(meet, start + max(0, meet - start) - 34 * unit)
            var theirs = Path()
            theirs.move(to: CGPoint(x: x(scale.theirsStart), y: 6))
            theirs.addLine(to: CGPoint(x: end, y: 6))
            var mine = Path()
            mine.move(to: CGPoint(x: start, y: 25))
            if bend > start {
                mine.addLine(to: CGPoint(x: bend, y: 25))
                mine.addCurve(to: CGPoint(x: meet, y: 12), control1: CGPoint(x: bend + 20 * unit, y: 25), control2: CGPoint(x: meet - 20 * unit, y: 12))
            } else {
                mine.addCurve(to: CGPoint(x: meet, y: 12), control1: CGPoint(x: start, y: 14), control2: CGPoint(x: start, y: 12))
            }
            mine.addLine(to: CGPoint(x: end, y: 12))
            let line = StrokeStyle(lineWidth: 4, lineCap: .round), node = CGRect(x: meet - 9, y: 0, width: 18, height: 18)
            context.stroke(theirs, with: .color(Palette.ink3), style: line)
            context.stroke(mine, with: .color(Self.mine), style: line)
            context.fill(Path(ellipseIn: node), with: .color(Palette.surface))
            context.stroke(Path(ellipseIn: node.insetBy(dx: 2, dy: 2)), with: .color(Palette.ink), lineWidth: 4)
        }
        .flipsForRightToLeftLayoutDirection(true)
        .accessibilityHidden(true)
    }
}
