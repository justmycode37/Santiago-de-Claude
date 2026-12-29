import SwiftUI

/// The first page: the trip under way, when to leave for home and work, the stops around them, and the starred ones.
struct HomeScreen: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let words = model.words, w = model.watchWords, near = model.near.stops,
            // (the starred ones, then the one that was opened last on the iPhone)
            last = model.news?.last,
            others = ((model.news?.stops ?? []).filter { $0 != last } + [last].compactMap(\.self))
            .filter { s in !near.contains { $0.id == s.uic } }
        Ticking(turns: model.tripPage?.turns ?? []) { now in
            List {
                if let trip = model.tripPage {
                    NavigationLink(value: WatchPage.trip) { TripCard(page: trip, at: now) }.plainRow(top: -4, bottom: 6)
                }
                let ways = targets(now)
                    .map { p in (place: p, best: model.ways.kept[p.spot]?.best(now, here: model.here)) },
                    first = ways.first { $0.best?.isOnFoot == false }?.place
                ForEach(ways, id: \.place.spot) { w in
                    NavigationLink(value: WatchPage.ways(w.place)) { PlaceRow(
                        place: w.place,
                        best: w.best,
                        now: now,
                        words: words,
                        isFirst: w.place == first
                    ) }
                    .plainRow(top: w.place == first && model.tripPage == nil ? -4 : 5)
                }
                if let (age, at) = ages(now) { Age(age, at: at, words).plainRow() }
                if let why = model.noPosition { Says(text: why, symbol: "location.slash").plainRow() }
                // (which town they are in they know)
                ForEach(near) { StopRow(stop: $0.stop, name: $0.shortName, walk: WatchMinutes.walk($0.metres)) }
                ForEach(others, id: \.uic) { StopRow(stop: $0, symbol: $0 == last ? "clock" : "star") }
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
        targets(now).lazy
            .compactMap { p in model.ways.kept[p.spot].flatMap { k in k.status(model.words, now: now).map { (
                $0,
                k.at
            ) } } }.first
    }
}

/// The trip under way in short: "Change here   10 min" over "41/42  S15   15:11".
private struct TripCard: View {
    let page: TripPage
    let at: Double

    var body: some View {
        let now = page.now, isOver = now.tone == .trouble || now.tone == .arrived,
            ink = page.isStale ? Palette.small : Palette.accent
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if isOver {
                    Text("\(Image(systemName: now.symbol)) \(now.tone == .trouble ? now.title : now.verb ?? now.title)")
                        .font(.headline)
                        .foregroundStyle(now.tone == .trouble ? Palette.alert : Palette.accent).fixedSize(
                            horizontal: false,
                            vertical: true
                        )
                } else {
                    ViewThatFits(in: .horizontal) {
                        task(now.verb ?? "", .headline).fixedSize()
                        task(now.verbShort ?? now.verb ?? "", .headline).fixedSize()
                        task(now.verbShort ?? now.verb ?? "", .footnote.weight(.semibold)).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(ink)
                    Spacer(minLength: 0)
                    clock.foregroundStyle(ink).layoutPriority(1)
                }
            }
            HStack(spacing: 6) {
                if let sign = now.sign, !isOver { TripSign(
                    sign: sign,
                    size: sign.count > 2 ? 15 : 18,
                    isOutline: now.isAhead
                ) } else if now.tone != .trouble, let place = now.place {
                    FittedLine(text: place, size: 17, weight: .semibold)
                }
                if let badge = now.badge, !isOver { TripBadge(badge: badge, isCompact: true) }
                Spacer(minLength: 0)
                if let t = now.untilText, !isOver {
                    Text(verbatim: t).foregroundStyle(Palette.small).fixedSize()
                    if let late = now
                        .untilLate
                    {
                        Text(verbatim: late).fontWeight(.semibold).foregroundStyle(Palette.alert).fixedSize()
                    }
                }
            }
            .font(.footnote).monospacedDigit()
            if let age = page
                .age { Text(verbatim: page.words.line(age)).font(.footnote).foregroundStyle(Palette.small) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func task(_ verb: String, _ font: Font) -> some View {
        HStack(spacing: 4) {
            Image(systemName: page.now.symbol).font(.footnote.weight(.semibold)).accessibilityHidden(true)
            Text(verbatim: verb).font(font)
        }
        .lineLimit(1)
    }
    @ViewBuilder private var clock: some View {
        if let until = page.now.until?.timeIntervalSince1970, until > at {
            let unit = page.words.minutes ?? "min"
            if until - at < TripNow.secondsS { TripClock(now: page.now, unit: unit, size: 22) } else { Minutes(
                until: until,
                now: at,
                unit: unit,
                size: 22
            ) }
        }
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
                    .font(.footnote).foregroundStyle(Palette.small).frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(
                        .bottom,
                        -7
                    )
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                FittedLine(text: place.title, size: 22, weight: .bold)
                Spacer(minLength: 0)
                if let best {
                    Minutes(until: best.isOnFoot ? best.end(now) : best.leave, now: now, words: words, size: 24)
                } else {
                    Image(symbol: place.symbol).font(.title3).foregroundStyle(Palette.accent).accessibilityHidden(true)
                }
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
