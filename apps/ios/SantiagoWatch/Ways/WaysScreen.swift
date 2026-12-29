import SwiftUI

/// The next connections to a place: the one to take now on top.
struct WaysScreen: View {
    let place: WatchPlace
    @Environment(WatchModel.self) private var model

    var body: some View {
        let kept = model.ways.kept[place.key], words = model.words
        // (read here, so that a change of it draws the page: what is in `Ticking` is made later)
        let _ = model.whereabouts
        Ticking(
            turns: (kept?.ways ?? []).map { $0.goesAt + OutsideJourney.grace + 0.1 }, error: model.clockError
        ) { now in
            let shown = model.shown(place, now: now), left = shown.ways
            List {
                VStack(alignment: .leading, spacing: 2) {
                    FittedName(name: place.title, size: 20 * WatchSize.k).accessibilityAddTraits(.isHeader)
                    if let start = leavesFrom(now) {
                        Text(verbatim: start).font(.footnote).foregroundStyle(Palette.small)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let age = shown.age { Age(age, at: kept?.at, words) }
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
                        WayRow(journey: j, now: now, words: words, isFirst: i == 0, isPale: shown.isPale)
                    }.plainRow(
                        top: 3,
                        bottom: 3
                    )
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
        }
        .refreshable {
            if let ask = model.ask(place) { await model.ways.ask(place, ask) } else { model.position.retry() }
        }
        .task(id: model.isOnShow(.ways(place))) {
            if model.isOnShow(.ways(place)) { await model.ways.keep(place) { model.ask(place) } }
        }
    }

    /// "from Olten · 14:30": where they do not leave from where they are now.
    private func leavesFrom(_ now: Double) -> String? {
        guard let from = place.from, let start = place.start(here: model.here, now: now), start.spot == from.spot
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
                Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: journey.end(now)))).font(.body)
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
        .accessibilityElement(children: .combine)
    }
    /// They can set out at once: how long it takes stands with "Walk", for the minutes here are those until one leaves.
    private var onFoot: some View {
        Text(verbatim: model.watchWords.now).font(.system(size: isFirst ? 26 : 22, weight: .semibold)).lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}
