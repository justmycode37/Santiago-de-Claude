import SwiftUI

/// What lies over the top of the map while a journey is followed: what to do now, and under it what the app asks.
struct TrackingOverlay: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        VStack(spacing: 8) {
            if let g = tracking.guidance {
                Button(action: open) { TripNowCard(guidance: g, isSoonOff: g.isSoonOff(now: tracking.now), isReplanning: tracking.isReplanning) { tracking.replan() } }
                    .buttonStyle(PressFade())
                    .accessibilityHint("Shows the whole journey")
            }
            if let q = tracking.question {
                AskCard(symbol: "mappin.and.ellipse", title: Text("Have you been to \(q.via)?"), detail: nil, yes: Text("Yes"), no: Text("No")) { tracking.answerVia($0) }
            } else if let o = tracking.offer {
                AskCard(symbol: o.line.mode.symbol, title: Text(verbatim: o.title), detail: Text(verbatim: o.body), yes: Text(verbatim: o.accept), no: Text("No, keep the route")) {
                    if $0 { tracking.takeOffer() } else { tracking.keepRoute() }
                }
            }
        }
        .frame(maxWidth: 480)
        // (the card has to leave the map room; the sheet says the same in words of any size)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.snappy(duration: 0.3), value: tracking.question?.id)
        .animation(.snappy(duration: 0.3), value: tracking.offer)
    }

    private func open() {
        guard let id = tracking.journeyID else { return }
        if case .tracking? = app.path.last { app.detent = app.detent == .large ? .half : .large } else { app.open(.tracking(id)) }
    }
}

extension Guidance {
    var isAlarm: Bool { kind == .trouble }

    func symbol(isSoonOff: Bool) -> String {
        switch action {
        case .walk: "figure.walk"
        case .alight where isSoonOff: "figure.walk.departure"
        case .wait, .ride, .alight: line?.mode.symbol ?? "tram.fill"
        case .arrived, .ended: "flag.checkered"
        case .offRoute: "arrow.triangle.turn.up.right.diamond.fill"
        case .missed, .cancelled, .skipped, .noTime: "exclamationmark.triangle.fill"
        }
    }
    /// The tile the sign stands on: sun for a walk, the line's own colour on board, rose where something is wrong.
    func tile(isSoonOff: Bool) -> (background: Color, sign: Color) {
        if isAlarm { return (Palette.rose, .white) }
        switch action {
        case .walk: return (Palette.sun, Color(hex: 0x344D77))
        case .alight where isSoonOff: return (Palette.tang, Color(hex: 0x1D2B45))
        case .wait, .ride, .alight:
            guard let line else { return (Palette.accent, .white) }
            let c = LineColors.color(for: line)
            return (c.badgeBackground, c.badgeForeground)
        default: return (Palette.accent, .white)
        }
    }
}

/// The present step, to be read at arm's length: the sign, how far or how soon, where to; under it the line, the time and what else counts.
struct TripNowCard: View {
    let guidance: Guidance
    var isSoonOff = false
    var isReplanning = false
    var onReplan: (() -> Void)?

    @ScaledMetric(relativeTo: .title2) private var tile = 52.0

    var body: some View {
        let g = guidance, colors = g.tile(isSoonOff: isSoonOff)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: g.symbol(isSoonOff: isSoonOff))
                    .font(.system(size: tile * 0.46, weight: .semibold))
                    .foregroundStyle(colors.sign)
                    .frame(width: tile, height: tile)
                    .background(colors.background, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 3) {
                    if let first { Text(verbatim: first).font(.title.bold().monospacedDigit()).contentTransition(.numericText()) }
                    Text(verbatim: g.title).font(first == nil ? .title2.bold() : .title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    GuidanceDetails(guidance: g)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if g.replan, let onReplan {
                Button(action: onReplan) {
                    HStack(spacing: 7) {
                        if isReplanning { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: "arrow.triangle.2.circlepath") }
                        Text(isReplanning ? "Looking for another way…" : "Find another way")
                    }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(Palette.accent, in: Capsule())
                }
                .buttonStyle(PressFade())
                .disabled(isReplanning)
            }
        }
        .padding(14)
        .multilineTextAlignment(.leading)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .glassEffect(glass, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .animation(.snappy(duration: 0.3), value: g.key)
        .accessibilityElement(children: g.replan ? .contain : .ignore)
        .accessibilityLabel(Text(verbatim: g.spoken))
    }

    private var glass: Glass { guidance.isAlarm ? .regular.tint(Palette.rose.opacity(0.22)) : isSoonOff ? .regular.tint(Palette.tang.opacity(0.22)) : .regular }

    /// The largest line: the metres on foot, the minutes while waiting.
    private var first: String? {
        switch guidance.action {
        case .walk: guidance.metres.map(JourneyTimeline.distance)
        case .wait: guidance.leaves.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        default: nil
        }
    }
}

/// Under the title: the line and where it goes, when, how late, the platform that moved, what to do when getting off.
private struct GuidanceDetails: View {
    let guidance: Guidance

    var body: some View {
        let g = guidance
        VStack(alignment: .leading, spacing: 4) {
            if g.line != nil || g.stopsText != nil || g.arrivesAt != nil {
                WrapLayout(spacing: 6, lineSpacing: 3) {
                    if let line = g.line, !g.isAlarm || g.action == .noTime { LineBadge(line) }
                    if let t = g.towardText { Text(verbatim: t).lineLimit(2) }
                    if let t = g.leaves, g.action != .wait { Text(verbatim: t).fontWeight(.semibold).monospacedDigit() }
                    if let t = g.stopsText { Text(verbatim: t).fontWeight(.semibold) }
                    if let t = g.arrivesAt { Text(verbatim: Guidance.clock(t)).monospacedDigit() }
                    if g.late >= 2 { DelayText(minutes: g.late) }
                }
            }
            if let t = g.second { Text(verbatim: t) }
            if g.isAlarm, let m = g.metres { Text("\(JourneyTimeline.distance(m)) away") }
            if let t = g.departureText { Text(verbatim: t) }
            if let t = g.movedText { QuietLine(text: Text(verbatim: t), symbol: "exclamationmark.triangle.fill", color: Palette.alert).fontWeight(.semibold) }
            if let h = g.hurry { QuietLine(text: Text(verbatim: h.text), symbol: "figure.run", color: h.level == .late ? Palette.alert : Palette.warn).fontWeight(.semibold) }
            if let t = g.cue { QuietLine(text: Text(verbatim: t), symbol: "arrow.turn.up.right", color: .primary) }
            if let t = g.nextStop { Text("Next stop \(t)") }
            if let t = g.changeText { QuietLine(text: Text(verbatim: t), symbol: "arrow.triangle.swap", color: .primary) }
            if g.timetable { QuietLine(text: Text("From the timetable, without your position"), symbol: "clock") }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

/// A question over the map with its two answers.
private struct AskCard: View {
    let symbol: String
    let title: Text
    let detail: Text?
    let yes: Text
    let no: Text
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol).foregroundStyle(Palette.accentInk).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.headline).fixedSize(horizontal: false, vertical: true)
                    if let detail { detail.font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            .accessibilityElement(children: .combine)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(spacing: 8) { buttons }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder private var buttons: some View {
        Button { answer(false) } label: { no.lineLimit(1).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44).background(.fill.secondary, in: Capsule()) }
            .buttonStyle(PressFade())
        Button { answer(true) } label: { yes.lineLimit(1).font(.subheadline.weight(.semibold)).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 44).background(Palette.accent, in: Capsule()) }
            .buttonStyle(PressFade())
    }
}
