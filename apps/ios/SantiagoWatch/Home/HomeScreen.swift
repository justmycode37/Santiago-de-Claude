import SwiftUI

/// The first page: the trip under way, when to leave for home and work, the stops around them, and the starred ones.
struct HomeScreen: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let words = model.words, w = model.watchWords, near = model.near.stops, error = model.clockError,
            // (the starred ones, then the one that was opened last on the iPhone)
            last = model.news?.last,
            others = ((model.news?.stops ?? []).filter { $0 != last } + [last].compactMap(\.self))
            .filter { s in !near.contains { $0.id == s.uic } }
        // (read here, so that a change of them draws the page: what is in `Ticking` is made later)
        let _ = model.whereabouts
        let turns = (model.tripPage?.turns ?? []).map { $0 + error }
            + model.ways.kept.values.flatMap(\.ways).map { $0.goesAt + OutsideJourney.grace + 0.1 }
        Ticking(turns: turns, error: error) { now in
            List {
                // (what the trip says is by the watch's clock)
                if let trip = model.tripPage {
                    NavigationLink(value: WatchPage.trip) { TripCard(page: trip, at: now - error) }
                        .plainRow(top: -4, bottom: 6)
                }
                let ways = ordered(now).map { (place: $0, shown: model.shown($0, now: now)) },
                    first = ways.first { $0.shown.best(now)?.isOnFoot == false }?.place
                ForEach(ways, id: \.place) { w in
                    NavigationLink(value: WatchPage.ways(w.place)) { PlaceRow(
                        place: w.place,
                        best: w.shown.best(now),
                        now: now,
                        words: words,
                        isFirst: w.place == first,
                        isPale: w.shown.isPale
                    ) }
                    .plainRow(top: w.place == first && model.tripPage == nil ? -4 : 5)
                }
                // (once for all of them)
                if let old = ways.first(where: { $0.shown.age != nil }), let age = old.shown.age {
                    Age(age, at: model.ways.kept[old.place.key]?.at, words).plainRow()
                } else if let why = none(ways.map(\.shown.why)) {
                    Says(text: why.text, symbol: why.symbol).plainRow()
                } else if ways.contains(where: \.shown.isPlan) {
                    Age(w.timetable, at: nil, words).plainRow()
                }
                if let why = model.noPosition { Says(text: why, symbol: "location.slash").plainRow() }
                // (which town they are in they know. How far a stop is only while it is known where they are)
                ForEach(near) { StopRow(
                    stop: $0.stop,
                    name: $0.shortName,
                    walk: model.here == nil ? nil : WatchMinutes.walk($0.metres)
                ) }
                ForEach(others, id: \.uic) { StopRow(stop: $0, symbol: $0 == last ? "clock" : "star") }
                if hasNoPlace { Says(text: w.noPlace, symbol: "iphone").plainRow() }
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
        .task(id: asked) {
            guard let asked else { return }
            await withTaskGroup(of: Void.self) { all in
                for spot in asked {
                    guard let p = places.first(where: { $0.spot == spot }) else { continue }
                    all.addTask { await model.ways.keep(p) { model.ask(p) } }
                }
            }
        }
        .task(id: model.here) {
            if case .at(let c, _) = model.whereabouts { await model.near.look(at: c) }
        }
    }

    private var hasNoPlace: Bool { [OutsidePlace.home, OutsidePlace.work].allSatisfy { model.place($0) == nil } }
    /// Those there is a way to: none where they are already.
    private var places: [WatchPlace] {
        [OutsidePlace.home, OutsidePlace.work].compactMap(model.place)
            .filter { !WatchAsks.isThere(model.here, $0.spot) }
    }
    /// Work first in the morning, else Home.
    private func ordered(_ now: Double) -> [WatchPlace] {
        let hour = SwissMidnight.calendar.component(.hour, from: Date(timeIntervalSince1970: now))
        return (3 ..< 12).contains(hour) ? places.reversed() : places
    }
    /// Where to ask the ways to while the page is on show, each place once; nil: it is not. (One that is set, moved or removed on the iPhone meanwhile makes it another.)
    private var asked: Set<WatchSpot>? { model.isHomeOnShow ? Set(places.map(\.spot)) : nil }
    /// Why there are no times, where it is worth a word here: once for all of them.
    private func none(_ all: [WaysShown.Why?]) -> (text: String, symbol: String?)? {
        if all.contains(.missing) { return (model.watchWords.noPosition, "location.slash") }
        if all.contains(.offline) { return (model.words.offline, "wifi.slash") }
        return all.contains(.failed) ? (model.watchWords.failed, nil) : nil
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
                        // (a long word on the smallest watch: rather without its picture than cut off)
                        Text(verbatim: now.verbShort ?? now.verb ?? "").font(.footnote.weight(.semibold)).lineLimit(1)
                            .fixedSize()
                        task(now.verbShort ?? now.verb ?? "", .footnote.weight(.semibold)).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(ink)
                    Spacer(minLength: 0)
                    clock.foregroundStyle(ink).layoutPriority(1)
                }
            }
            // (a wide sign and its line leave no room for the time on the smallest watch: the minutes above say the same)
            ViewThatFits(in: .horizontal) {
                about(isOver: isOver, hasTime: true)
                // (a name gets smaller instead)
                if now.sign != nil { about(isOver: isOver, hasTime: false) }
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

    /// Where, with which line, and when.
    private func about(isOver: Bool, hasTime: Bool) -> some View {
        let now = page.now
        return HStack(spacing: 6) {
            if let sign = now.sign, !isOver { TripSign(
                sign: sign,
                size: sign.count > 2 ? 15 : 18,
                isOutline: now.isAhead
            ) } else if now.tone != .trouble, let place = now.place {
                FittedLine(text: place, size: 17, weight: .semibold)
            }
            if let badge = now.badge, !isOver { TripBadge(badge: badge, isCompact: true) }
            Spacer(minLength: 0)
            if hasTime, let t = now.untilText, !isOver {
                Text(verbatim: t).foregroundStyle(Palette.small).fixedSize()
                if let late = now
                    .untilLate
                {
                    Text(verbatim: late).fontWeight(.semibold).foregroundStyle(Palette.alert).fixedSize()
                }
            }
        }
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
                size: 22,
                time: page.now.untilText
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
    /// The minutes are those from somewhere else.
    var isPale = false
    @Environment(\.layoutDirection) private var direction

    /// "Leave in", "Tomorrow · Leave at"
    private var label: String? {
        guard let best else { return nil }
        let what = WatchMinutes.counts(best.leave, now) ? words.leaveIn : words.leaveAt
        let all = [best.otherDay(words, now), isFirst ? what : nil].compactMap(\.self).joined(separator: " · ")
        return all.isEmpty ? nil : LineOrder.line(all, isRightToLeft: direction == .rightToLeft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let label {
                Text(verbatim: label).lineLimit(1).minimumScaleFactor(0.7)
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
                    Group {
                        if best.isOnFoot { Minutes(lasting: best.walkMin, words: words, size: 24) }
                        else { Minutes(until: best.leave, now: now, words: words, size: 24) }
                    }
                    .foregroundStyle(isPale ? Palette.small : Palette.ink)
                } else {
                    Image(symbol: place.symbol).font(.title3).foregroundStyle(Palette.accent).accessibilityHidden(true)
                }
            }
            if let best {
                // (with large letters the arrival goes below: no time is broken in two)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { sets(out: best); Spacer(minLength: 0); arrives(best) }
                    HStack(spacing: 6) { sets(out: best); Spacer(minLength: 0); arrives(best) }.font(.footnote)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) { sets(out: best) }
                        arrives(best).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .font(.callout).monospacedDigit().foregroundStyle(Palette.small)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [place.title, best?.spoken(words, now: now, start: now)]
                .compactMap(\.self).joined(separator: ", ")))
    }

    /// "S15 14:32 +3"
    @ViewBuilder private func sets(out way: OutsideJourney) -> some View {
        if let r = way.rides.first {
            TripBadge(badge: r.badge(words), isCompact: true)
            Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: r.dep))).fixedSize()
            Late(minutes: r.late)
        } else { Image(systemName: "figure.walk"); Text(verbatim: words.walk).fixedSize() }
    }
    private func arrives(_ way: OutsideJourney) -> some View {
        Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: way.end(now)))).fixedSize()
    }
}
