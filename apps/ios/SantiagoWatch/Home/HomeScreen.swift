import SwiftUI

/// The first page: the trip under way, when to leave for home and work, the stops around them, and the starred ones.
struct HomeScreen: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let words = model.words, w = model.watchWords, near = model.near.stops,
            // (the iPhone names the one opened last first, then those with a star)
            told = model.news?.stops ?? [], others = (told.dropFirst() + told.prefix(1)).filter { s in !near.contains { $0.id == s.uic } }
        Ticking(turns: model.tripPage?.turns ?? []) { now in
            List {
                if let trip = model.tripPage {
                    NavigationLink(value: WatchPage.trip) { TripCard(page: trip) }.plainRow(top: 0, bottom: 10)
                }
                let ways = targets(now).map { p in (place: p, best: model.ways.kept[p.spot]?.best(now, here: model.here)) },
                    first = ways.first { $0.best?.isOnFoot == false }?.place
                ForEach(ways, id: \.place.spot) { w in
                    NavigationLink(value: WatchPage.ways(w.place)) { PlaceRow(place: w.place, best: w.best, now: now, words: words, isFirst: w.place == first) }
                        .plainRow(top: w.place == first && model.tripPage == nil ? -4 : 5)
                }
                if let (age, at) = ages(now) { Age(age, at: at, words).plainRow() }
                if model.whereabouts == .refused { Says(text: w.allowPosition, symbol: "location.slash").plainRow() }
                // (which town they are in they know)
                ForEach(near) { StopRow(stop: $0.stop, name: $0.shortName, walk: WatchMinutes.walk($0.metres)) }
                ForEach(others, id: \.uic) { StopRow(stop: $0, symbol: $0 == told.first ? "clock" : "star") }
                if places.isEmpty { Says(text: w.noPlace, symbol: "iphone").plainRow() }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                TextFieldLink(prompt: Text(verbatim: w.search)) { Image(systemName: "magnifyingglass") } onSubmit: {
                    model.typed = $0
                    model.path = [.search]
                }
                .tint(nil)
                .accessibilityLabel(Text(verbatim: w.search))
            }
        }
        .task(id: [model.isHomeOnShow, model.here != nil]) {
            guard model.isHomeOnShow else { return }
            await withTaskGroup(of: Void.self) { all in
                for p in places { all.addTask { await model.ways.keep(p) { model.ask(p) } } }
            }
        }
        .task(id: model.here) {
            if case .at(let c, _) = model.whereabouts { await model.near.look(at: c) }
        }
    }

    private var places: [WatchPlace] { [OutsidePlace.home, OutsidePlace.work].compactMap(model.place) }
    /// Work first in the morning, else Home; none where they are already.
    private func targets(_ now: Double) -> [WatchPlace] {
        let hour = SwissMidnight.calendar.component(.hour, from: Date(timeIntervalSince1970: now)),
            all = (3 ..< 12).contains(hour) ? places.reversed() : places
        return all.filter { p in model.here.map { WatchAsks.metres($0, p.spot) > 250 } ?? true }
    }
    /// Since when nothing new has come: once for both.
    private func ages(_ now: Double) -> (String, Double?)? {
        targets(now).lazy.compactMap { p in model.ways.kept[p.spot].flatMap { k in k.status(model.words, now: now).map { ($0, k.at) } } }.first
    }
}

/// The trip under way in short: what to do, where, how long until then.
private struct TripCard: View {
    let page: TripPage
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TripSmallCard(now: page.now, words: page.words, isStale: page.isStale)
            TripLineMark(now: page.now, isStale: page.isStale).frame(height: 16).padding(.horizontal, 8)
        }
        .padding(6)
        .background(Palette.tile, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// "Home   12 min" over "S15  14:32   15:05".
struct PlaceRow: View {
    let place: WatchPlace
    /// The way to take now.
    let best: OutsideJourney?
    let now: Double
    let words: OutsideWords
    /// It says what the minutes are, for those below it too.
    var isFirst = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isFirst, let best {
                Text(verbatim: WatchMinutes.counts(best.leave, now) ? words.leaveIn : words.leaveAt)
                    .font(.footnote).foregroundStyle(Palette.small).frame(maxWidth: .infinity, alignment: .trailing).padding(.bottom, -7)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                FittedLine(text: place.title, size: 22, weight: .bold)
                Spacer(minLength: 0)
                if let best {
                    Minutes(until: best.isOnFoot ? best.end(now) : best.leave, now: now, words: words, size: 24)
                } else { Image(symbol: place.symbol).font(.title3).foregroundStyle(Palette.accent).accessibilityHidden(true) }
            }
            if let best {
                HStack(spacing: 6) {
                    if let r = best.rides.first {
                        TripBadge(badge: r.badge(words), isCompact: true)
                        Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: r.dep)))
                        Late(minutes: r.late)
                    } else { Image(systemName: "figure.walk"); Text(verbatim: words.walk) }
                    Spacer(minLength: 0)
                    Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: best.end(now))))
                }
                .font(.callout).monospacedDigit().foregroundStyle(Palette.small)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
