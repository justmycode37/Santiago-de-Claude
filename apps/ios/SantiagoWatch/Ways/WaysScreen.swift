import SwiftUI

/// The next connections to a place: the one to take now on top.
struct WaysScreen: View {
    let place: WatchPlace
    @Environment(WatchModel.self) private var model

    var body: some View {
        // (read here, so that a change of them draws the page: what is in `Ticking` is made later)
        let there = model.asNow(place, now: model.time), all = model.ways.kept, words = model.words,
            isOnShow = model.isOnShow(.ways(place))
        let _ = model.whereabouts
        Ticking(
            turns: (all[there.key]?.ways ?? []).map { $0.goesAt + OutsideJourney.grace + 0.1 }
                + [there.from?.at].compactMap(\.self),
            error: model.clockError
        ) { now in
            // (on the way with a trip they go on from another stop by and by)
            let there = model.asNow(place, now: now), kept = all[there.key],
                start = model.start(to: there, now: now).earliest(now)
            let shown = model.shown(there, now: now), left = shown.ways
            List {
                VStack(alignment: .leading, spacing: 2) {
                    FittedName(name: place.title, size: 20 * WatchSize.k).accessibilityAddTraits(.isHeader)
                    if let from = leavesFrom(there, now) {
                        Text(verbatim: from).font(.footnote).foregroundStyle(Palette.small)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let age = shown.age { Age(age, at: kept?.at, words) } else if shown.isPlan {
                        Age(model.watchWords.timetable, at: nil, words)
                    }
                    // (once for all of them what the two numbers of a row are)
                    if let first = left.first(where: { !$0.isOnFoot }) {
                        HStack {
                            Text(verbatim: WatchMinutes.counts(first.leave, now) ? words.leaveIn : words.leaveAt)
                            Spacer(minLength: 6)
                            Text(verbatim: words.arrival)
                        }
                        .font(.footnote).foregroundStyle(Palette.small).lineLimit(1).minimumScaleFactor(0.7)
                        .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainRow(top: -6, bottom: left.isEmpty ? 4 : -5)
                if let why = shown.why { says(why).plainRow() }
                ForEach(Array(left.enumerated()), id: \.element.id) { i, j in
                    NavigationLink(value: WatchPage.way(j, to: place)) {
                        WayRow(
                            journey: j, now: now, start: start, words: words, isFirst: i == 0, isPale: shown.isPale
                        )
                    }.plainRow(
                        top: 3,
                        bottom: 3
                    )
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
            .task(id: isOnShow ? there.key : nil) {
                if isOnShow { await model.ways.keep(there) { model.ask(there) } }
            }
        }
        .refreshable {
            let there = model.asNow(place, now: model.time)
            if let ask = model.ask(there) { await model.ways.ask(there, ask) } else { model.position.retry() }
        }
    }

    /// "from Olten · 14:30": where they do not leave from where they are now.
    private func leavesFrom(_ there: WatchPlace, _ now: Double) -> String? {
        guard let from = there.from, let start = there.start(here: model.here, now: now), start.spot == from.spot
        else { return nil }
        let time = start.time.map { OutsideClock.hm(Date(timeIntervalSince1970: $0)) }
        return LineOrder.line(
            [OutsideWords.fill(model.watchWords.from, from.name), time].compactMap(\.self).joined(separator: " · "),
            isRightToLeft: model.state.isRightToLeft
        )
    }

    @ViewBuilder private func says(_ why: WaysShown.Why) -> some View {
        let w = model.watchWords
        switch why {
        case .noWay: Says(text: w.noWay)
        case .offline: Says(text: model.words.offline, symbol: "wifi.slash")
        case .failed: Says(text: w.failed)
        case .refused: Says(text: model.noPosition ?? w.noPosition, symbol: "location.slash")
        case .missing:
            Says(text: w.noPosition, symbol: "location.slash")
            MainButton(title: w.tryAgain) { model.position.retry() }
        case .locating: Says(text: w.locating)
        case .asking: Says(text: w.asking)
        }
    }
}

/// "12 min   14:52" over its lines.
struct WayRow: View {
    let journey: OutsideJourney
    let now: Double
    /// When they can set out at the earliest: later than now where they are still on the way there.
    let start: Double
    let words: OutsideWords
    var isFirst = false
    /// The minutes are those from somewhere else.
    var isPale = false
    @Environment(WatchModel.self) private var model

    var body: some View {
        let off = journey.off(now)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if journey.isOnFoot { onFoot } else {
                    Minutes(until: journey.leave, now: now, words: words, size: isFirst ? 26 : 22)
                        .foregroundStyle(off == nil && !isPale ? Palette.ink : Palette.small)
                }
                Spacer(minLength: 0)
                Late(minutes: journey.rides.last?.lateArr ?? 0).font(.footnote)
                Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: journey.end(start)))).font(.body)
                    .monospacedDigit().foregroundStyle(Palette.small)
            }
            LineBadges(journey: journey, words: words)
            if let day = journey.otherDay(words, now) {
                Text(verbatim: day).font(.footnote).foregroundStyle(Palette.small)
            }
            if off != nil {
                Text(verbatim: journey.said(words, now: now).title).font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.alert)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: journey.spoken(words, now: now, start: start)))
    }
    /// They can set out at once, or when they are there: how long it takes stands with "Walk", for the minutes here are those until one leaves.
    @ViewBuilder private var onFoot: some View {
        if start > now { Minutes(at: start, size: isFirst ? 26 : 22) } else {
            Text(verbatim: model.watchWords.now).font(.system(size: isFirst ? 26 : 22, weight: .semibold)).lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}
