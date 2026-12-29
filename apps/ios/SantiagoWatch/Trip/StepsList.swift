import SwiftUI

/// The second page of the trip: its steps, and at their end the way out of it.
struct TripStepsPage: View {
    let journey: OutsideJourney
    let words: TripNowWords
    var isSilent = false
    @Environment(WatchModel.self) private var model
    @State private var isAsking = false

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                // (its times are by the timetable's clock)
                Ticking(turns: journey.rides.flatMap { [$0.dep, $0.arr] }, error: model.clockError) { now in
                    let steps = WatchStep.all(journey, now: now), current = WatchStep.current(steps)
                    StepsList(steps: steps, words: model.words)
                        // (it opens at the present step, and goes on with the trip)
                        .onChange(of: current, initial: true) { if let current, current > 0 { scroll.scrollTo(
                            current,
                            anchor: .top
                        ) } }
                }
                .padding(.horizontal, WatchSize.side)
                if isSilent { Says(text: model.watchWords.noNotices, symbol: "bell.slash").padding(
                    .horizontal,
                    WatchSize.side
                ).padding(.top, 12) }
                if !model.trip.isOwn { PhoneButton(link: .journey(OutsideJourney.followed)).padding(
                    .horizontal,
                    WatchSize.side
                ).padding(.top, 16) }
                // (at the end of everything)
                Button { isAsking = true } label: { Text(verbatim: words.end).frame(maxWidth: .infinity) }
                    .padding(.horizontal, WatchSize.side).padding(.top, model.trip.isOwn ? 16 : 4).id("end")
            }
            #if DEBUG
            .task {
                guard model.made.isDown, model.made.isAtEnd else { return }
                try? await Task.sleep(for: .seconds(0.8))
                scroll.scrollTo("end", anchor: .bottom)
                isAsking = model.made.isAsking
            }
            #endif
        }
        .modifier(AsksToEnd(words: words, isAsking: $isAsking))
    }
}

/// A journey from its start to its end, each ride beside its line in its own colour. What is over is pale, and on the present step is the traveller.
struct StepsList: View {
    let steps: [WatchStep]
    let words: OutsideWords

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(steps) { s in
                StepRow(step: s, words: words).opacity(s.when == .done ? 0.45 : 1).id(s.id)
            }
        }
    }
}

private struct StepRow: View {
    let step: WatchStep
    let words: OutsideWords
    @ScaledMetric(relativeTo: .callout) private var letters = 16.0
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            mark.frame(width: 14)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        // (the dot that shows where they are says nothing)
        .accessibilityAddTraits(step.isNow ? .isSelected : [])
    }

    @ViewBuilder private var content: some View {
        switch step.kind {
        case .walk(let min): foot(words.walk, min, "figure.walk")
        case .change(let min, let isMissed, let place):
            if isMissed {
                Text(verbatim: OutsideWords.fill(words.noTime, place)).font(.callout.weight(.semibold))
                    .foregroundStyle(Palette.alert)
            } else { foot(words.change, min, "figure.walk") }
        case .there(let name):
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: name).fontWeight(.semibold)
                Spacer(minLength: 4)
                time(step.from)
            }
            .font(.callout)
        case .ride(let r): ride(r)
        }
    }

    private func foot(_ what: String, _ min: Int, _ symbol: String) -> some View {
        Text(verbatim: LineOrder.line("\(what) · \(min) \(words.minutes)", isRightToLeft: direction == .rightToLeft))
            .foregroundStyle(Palette.small).font(.footnote).padding(
                .vertical,
                3
            )
    }

    private func ride(_ r: OutsideJourney.Ride) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            stop(r.from, r.dep, r.late, isOff: r.off?.takesNobody == true, of: r)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    TripBadge(badge: r.badge(words)); toward(r).fixedSize(); Spacer(minLength: 0); sign(r)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) { TripBadge(badge: r.badge(words)); Spacer(minLength: 0); sign(r) }
                    toward(r).fixedSize(horizontal: false, vertical: true)
                }
            }
            stop(r.to, r.arr, r.lateArr, isOff: r.trouble == .cancelled || r.off == .to || r.skipsBoth == true, of: r)
        }
    }

    private func toward(_ r: OutsideJourney.Ride) -> some View {
        Text(verbatim: r.trouble == .cancelled ? words.cancelled : r.toward)
            .font(r.trouble == .cancelled ? .callout.weight(.semibold) : .footnote)
            .foregroundStyle(r.trouble == .cancelled ? Palette.alert : Palette.small)
    }
    @ViewBuilder private func sign(_ r: OutsideJourney.Ride) -> some View {
        if let p = r.platform, r.trouble != .cancelled {
            TripSign(sign: p, size: p.count > 2 ? 14 : 17, isOutline: true, isChanged: r.planned != nil)
                .accessibilityLabel(Text(verbatim: ["\(words.noun(r.kind)) \(p)", r.planned.map { OutsideWords.fill(
                    words.instead,
                    $0
                ) }].compactMap(\.self).joined(separator: ", ")))
        }
    }

    private func stop(
        _ name: String,
        _ t: Double,
        _ late: Int,
        isOff: Bool,
        of r: OutsideJourney.Ride
    ) -> some View {
        // (that it is struck through is only seen; that all of the ride is cancelled is a word beside its line)
        let said = isOff && r.trouble != .cancelled ? OutsideWords.fill(words.skips, r.name(words), name) : name
        func title(_ k: Double) -> some View {
            Text(verbatim: name).font(.system(size: letters * k, weight: .semibold)).strikethrough(isOff)
                .accessibilityLabel(Text(verbatim: said))
        }
        return ViewThatFits(in: .horizontal) {
            ForEach([1, 0.9], id: \.self) { k in
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    title(k).fixedSize()
                    Spacer(minLength: 0)
                    Late(minutes: late).font(.footnote)
                    time(t, isOff: isOff)
                }
            }
            // (a long name has the whole width: no word is broken for the sake of the time)
            VStack(alignment: .leading, spacing: 1) {
                title(1).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    time(t, isOff: isOff); Late(minutes: late).font(.footnote)
                }
            }
        }
    }
    private func time(_ t: Double, isOff: Bool = false) -> some View {
        Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: t))).font(.callout).monospacedDigit()
            .strikethrough(isOff).fixedSize()
    }

    /// The line at the side: a ride's in its colour, dots on foot, and the traveller on the present one.
    private var mark: some View {
        GeometryReader { g in
            ZStack(alignment: .top) {
                switch step.kind {
                case .ride(let r):
                    let c = LineColors.color(for: r.line)
                    Capsule().fill(Color(hex: c.darkLine)).frame(width: 5)
                case .walk, .change:
                    VStack(spacing: 4) {
                        ForEach(0 ..< max(2, Int(g.size.height / 8)), id: \.self) { _ in
                            Circle().fill(Palette.small).frame(
                                width: 3.5,
                                height: 3.5
                            )
                        }
                    }
                    .frame(maxHeight: .infinity)
                case .there: Circle().strokeBorder(Palette.ink, lineWidth: 2.5).frame(width: 11, height: 11).padding(
                        .top,
                        4
                    )
                }
                if case .now(let share) = step.when {
                    ZStack {
                        Circle().fill(.white).frame(width: 14, height: 14)
                        Circle().fill(Palette.accent).frame(width: 9, height: 9)
                    }
                    .offset(y: max(0, (g.size.height - 14) * share))
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
        .accessibilityHidden(true)
    }
}
