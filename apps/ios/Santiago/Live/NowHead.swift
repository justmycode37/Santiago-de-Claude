import SwiftUI

/// What to do now, at the top of the sheet: a very large heading, to be read at arm's length, then the platform, the line and where it goes,
/// one grey line with the times, and below what else counts. Red only where something is wrong or late, orange where time is short, the line
/// in its own colour: nothing else has one.
struct NowHead: View {
    let guidance: Guidance

    var body: some View {
        let g = guidance
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: g.headline)
                .font(.largeTitle.bold()).dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .foregroundStyle(g.isAlarm ? Palette.alert : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
            if hasWay {
                WrapLayout(spacing: 8, lineSpacing: 4) {
                    if let m = g
                        .metres
                    {
                        Text(g
                            .isAlarm ? "\(JourneyTimeline.distance(m)) away" :
                            "\(Text(verbatim: JourneyTimeline.distance(m)))").fontWeight(.semibold).monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    if let t = g.onward { Text(verbatim: t) }
                    if let t = g.second { Text(verbatim: t) }
                    if let line = g.line, !g.isAlarm || g.action == .noTime { LineBadge(line) }
                    if let t = g.section ? g.towardText : g.toward { Text(verbatim: t) }
                }
                .font(.title3)
            }
            if hasTimes {
                WrapLayout(spacing: 6, lineSpacing: 2) {
                    if let t = g.departureText { Text(verbatim: t) }
                    if let t = g
                        .leaves
                    {
                        Text(verbatim: t.prefix(1).uppercased() + t.dropFirst()).foregroundStyle(.primary)
                            .fontWeight(.semibold)
                    }
                    if let t = g.stopsText { Text(verbatim: t).foregroundStyle(.primary).fontWeight(.semibold) }
                    if let t = g.arrivesAt { Text(verbatim: Guidance.clock(t)) }
                    if g.late >= 2 { DelayText(minutes: g.late) }
                    if g.timetable { Text("Timetable") }
                }
                .font(.body)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            // (one under the other, each a thing to do or to know)
            VStack(alignment: .leading, spacing: 4) {
                if let t = g.movedText { Text(verbatim: t).foregroundStyle(Palette.alert).fontWeight(.semibold) }
                if let h = g
                    .hurry
                {
                    Text(verbatim: h.text).foregroundStyle(h.level == .late ? Palette.alert : Palette.warn)
                        .fontWeight(.semibold)
                }
                if let t = g.cue { Text(verbatim: t) }
                if let t = g.changeText { Text(verbatim: t) }
                if let t = g.nextStop { Text("Next stop \(t)").foregroundStyle(.secondary) }
            }
            .font(.body)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy(duration: 0.3), value: g.key)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: g.spoken))
        .accessibilityAddTraits(.isHeader)
    }

    private var hasWay: Bool {
        guidance.metres != nil || guidance.second != nil || guidance
            .toward != nil || (guidance.line != nil && (!guidance.isAlarm || guidance.action == .noTime))
    }
    private var hasTimes: Bool {
        let g = guidance
        return g.departure != nil || g.leaves != nil || g.stopsText != nil || g.arrivesAt != nil || g.late >= 2 || g
            .timetable
    }
}

extension Guidance {
    var isAlarm: Bool { kind == .trouble }
}
