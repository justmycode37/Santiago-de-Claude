import SwiftUI

/// The next connections to a place: the one to take now on top.
struct WaysScreen: View {
    let place: WatchPlace
    @Environment(WatchModel.self) private var model

    var body: some View {
        let kept = model.ways.kept[place.spot], words = model.words
        Ticking { now in
            let left = kept?.left(now, here: model.here) ?? []
            List {
                VStack(alignment: .leading, spacing: 2) {
                    FittedName(name: place.title, size: 20 * WatchSize.k).accessibilityAddTraits(.isHeader)
                    if !left.isEmpty, let age = kept?.status(words, now: now) { Age(age, at: kept?.at, words) }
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
                if left.isEmpty { says(kept).plainRow() }
                ForEach(Array(left.enumerated()), id: \.element.id) { i, j in
                    NavigationLink(value: WatchPage.way(j)) {
                        WayRow(journey: j, now: now, words: words, isFirst: i == 0)
                    }.plainRow(
                        top: 3,
                        bottom: 3
                    )
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
        }
        .refreshable { if let ask = model.ask(place) { await model.ways.ask(place, ask) } }
        .task(id: [model.isOnShow(.ways(place)), model.here != nil]) {
            if model.isOnShow(.ways(place)) { await model.ways.keep(place) { model.ask(place) } }
        }
    }

    @ViewBuilder private func says(_ kept: KeptWays?) -> some View {
        let w = model.watchWords
        if let why = model.noPosition, place.from == nil { Says(text: why, symbol: "location.slash") }
        else if let kept, kept.fails >= WatchAsks.pausesS.count {
            Says(text: kept.isOffline ? model.words.offline : w.noWay, symbol: kept.isOffline ? "wifi.slash" : nil)
        } else if kept?.at != nil { Says(text: w.noWay) } else if model.whereabouts == .unknown, place.from == nil {
            Says(text: w.noPosition, symbol: "location.slash")
            MainButton(title: w.tryAgain) { model.position.want(true) }
        } else { Says(text: model.ask(place) == nil ? w.locating : w.asking) }
    }
}

/// "12 min   14:52" over its lines.
struct WayRow: View {
    let journey: OutsideJourney
    let now: Double
    let words: OutsideWords
    var isFirst = false
    @Environment(WatchModel.self) private var model

    var body: some View {
        let off = journey.off(now)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if journey.isOnFoot { onFoot } else {
                    Minutes(until: journey.leave, now: now, words: words, size: isFirst ? 26 : 22)
                        .foregroundStyle(off == nil ? Palette.ink : Palette.small)
                }
                Spacer(minLength: 0)
                Late(minutes: journey.rides.last?.lateArr ?? 0).font(.footnote)
                Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: journey.end(now)))).font(.body)
                    .monospacedDigit().foregroundStyle(Palette.small)
            }
            LineBadges(journey: journey, words: words)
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
