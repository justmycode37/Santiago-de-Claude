import SwiftUI

/// What to do now while the journey is followed (`.guidance`, `guide` of src/app/live-line.ts): a large title, to be read at arm's length, under it the
/// platform, the line and where it goes, the times, and what else counts, one under the other. What is wrong is one line, in red.
struct NowHead: View {
    let guidance: Guidance
    let trip: JourneyTimeline?

    var body: some View {
        let g = guidance
        Group {
            switch g.action {
            case .walk, .wait, .ride, .alight: guide(g)
            case .ended: Text(verbatim: g.title).sheetType(22, tracking: -0.45).foregroundStyle(Palette.ink3)
            default: JourneyLiveLine(g, on: trip, size: 22, tracking: -0.45)
            }
        }
        .animation(.snappy(duration: 0.3), value: g.key)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: g.spoken))
        .accessibilityAddTraits(.isHeader)
    }

    private func guide(_ g: Guidance) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: g.title).sheetType(25, 700, tracking: -0.65).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
            VStack(alignment: .leading, spacing: 7) {
                WrapLayout(spacing: 9, lineSpacing: 7) { details(g) }
                if let cue = g.cue { Text(verbatim: cue).sheetType(17, 650).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true) }
                if let stop = g.nextStop { next { Text("Next stop"); name(stop) } }
                if let c = g.change {
                    next {
                        Text("Change to")
                        LineBadge(c.line, size: .small)
                        name(c.place)
                        if let at = c.at { Text(verbatim: Guidance.clock(at)) }
                    }
                }
            }
            .padding(.top, 5)
        }
        .sheetType(16, 500)
        .monospacedDigit()
        .foregroundStyle(Palette.ink2)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, g.alight ? 8 : 0).padding(.vertical, g.alight ? 2 : 0)
        .background { if g.alight { RoundedRectangle(cornerRadius: 8, style: .circular).fill(Palette.brandTint) } }
        .padding(.leading, g.alight ? -8 : 0)
    }

    @ViewBuilder private func details(_ g: Guidance) -> some View {
        if let m = g.metres { Text(verbatim: JourneyTimeline.distance(m)).contentTransition(.numericText()) }
        if let sign = g.second { Text(verbatim: sign) }
        if let line = g.line { LineBadge(line, size: .large) }
        if let toward = g.section ? g.towardText : g.toward { Text(verbatim: toward).fixedSize(horizontal: false, vertical: true) }
        if let t = g.leaves { Text(verbatim: t).fixedSize(horizontal: false, vertical: true) }
        if let t = g.stopsText { Text(verbatim: t) }
        if let t = g.arrivesAt { Text(verbatim: Guidance.clock(t)).fontWeight(.semibold).foregroundStyle(Palette.ink) }
        if g.late >= 2 { DelayText(minutes: g.late) }
        if let t = g.movedText { Text(verbatim: "· \(t)").fontWeight(.bold).foregroundStyle(Palette.warn) }
        if g.timetable { Text("Timetable") }
    }

    /// What comes after it, behind a ring (`.guide-next`).
    private func next(@ViewBuilder _ words: () -> some View) -> some View {
        WrapLayout(spacing: 7, lineSpacing: 2) {
            Circle().strokeBorder(Palette.accentInk, lineWidth: 3).frame(width: 14, height: 14)
            words()
        }
    }
    private func name(_ s: String) -> some View { Text(verbatim: s).sheetType(17, 700).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true) }
}
