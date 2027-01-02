import SwiftUI
import WidgetKit

/// A saved place in a widget; Home and Work are offered before they are set, too: a tap then opens the search for them.
nonisolated struct PlaceShown: Hashable, Sendable, Identifiable {
    var title: String
    var detail: String
    var symbol: String
    var link: OutsideLink
    var isSet = true
    /// A starred place's name says something about you; "Home" and "Work" do not.
    var isPrivate = false
    /// When to leave for it, where that is known.
    var way: OutsideWay?
    /// "As of 17:20", where that has to be said.
    var asOf: String?
    /// The time of that alone.
    var asOfTime: String?
    var id: OutsideLink { link }

    init(_ p: OutsidePlace, isSet: Bool = true) {
        (title, detail, symbol, link, self.isSet, isPrivate) = (
            p.title,
            p.detail,
            p.symbol,
            p.link,
            isSet,
            isSet && p.role == .star
        )
    }

    /// The chosen ones, else Home and Work, a starred one in place of the one that is not set. A chosen one that is no longer saved says so.
    static func list(_ state: OutsideState, chosen: [String], limit: Int) -> [PlaceShown] {
        ids(state, chosen: chosen, limit: limit)
            .map { id in state.places.first { $0.id == id }.map { PlaceShown($0) } ?? PlaceShown(
                state.missing(id),
                isSet: false
            ) }
    }
    static func ids(_ state: OutsideState, chosen: [String], limit: Int) -> [String] {
        guard chosen.isEmpty else { return Array(chosen.prefix(limit)) }
        let roles = [OutsidePlace.home, OutsidePlace.work],
            there = roles.filter { r in state.places.contains { $0.id == r } },
            stars = state.places.filter { $0.role == .star }.map(\.id)
        return Array((there + stars + roles.filter { !there.contains($0) }).prefix(min(limit, 2)))
    }
    /// The same with when to leave.
    static func list(_ state: OutsideState, chosen: [String], limit: Int, ways: [String: OutsideWays],
                     now: Double) -> [PlaceShown]
    {
        zip(ids(state, chosen: chosen, limit: limit), list(state, chosen: chosen, limit: limit)).map { id, p in
            var p = p
            guard p.isSet, let known = ways[id], let next = known.next(now) else { return p }
            p.way = next
            if now - known.asked >= OutsideWays.freshS {
                let time = OutsideClock.hm(Date(timeIntervalSince1970: known.asked))
                (p.asOf, p.asOfTime) = (OutsideWords.fill(state.words.asOf, time), time)
            }
            return p
        }
    }

    /// Under the way: as of when, and how sure it is; from where, while it is new.
    /// - Parameter isShort: there is one line: the age alone ("≈" says the rest)
    func foot(_ w: OutsideWords, isShort: Bool = false) -> String? {
        let note = way?.note(w)
        let all: [String?] = asOf == nil ? [note, way?.ride?.stop] : [asOf, isShort ? nil : note]
        let there = all.compactMap(\.self)
        return there.isEmpty ? nil : there.joined(separator: " · ")
    }
    /// It has the name of a stop.
    var isFootPrivate: Bool { asOf == nil && way?.ride != nil }

    /// Beside the date: "Home 17:31, S15"; "Home ≈ 17:31 · As of 17:20".
    var line: String {
        guard let way, let r = way.ride else { return title }
        let leave = "\(title) \(way.about)\(OutsideClock.hm(Date(timeIntervalSince1970: way.leave)))"
        return asOf.map { "\(leave) · \($0)" } ?? "\(leave), \(r.line.label)"
    }

    /// What VoiceOver says: what the widget shows.
    /// - Parameter isLocked: the names are hidden
    func spoken(_ w: OutsideWords, isLocked: Bool = false) -> String {
        if isLocked {
            let all: [String?] = [
                isPrivate ? nil : title,
                way.map { way in
                    way.ride == nil ? w.walk :
                        "\(w.leaveAt) \(OutsideClock.hm(Date(timeIntervalSince1970: way.leave)))"
                },
                way?.ride.map { "\(w.mode($0.line.mode)) \($0.line.label)" },
                way?.note(w),
                asOf
            ]
            return all.compactMap(\.self).joined(separator: ", ")
        }
        guard let way else { return isSet || detail.isEmpty ? title : "\(title), \(detail)" }
        let ride = way.ride
            .map { r in
                "\(w.mode(r.line.mode)) \(r.line.label), \(OutsideClock.hm(Date(timeIntervalSince1970: r.dep))), \(r.stop)"
            }
        return [
            title,
            way.ride == nil ? w.walk : "\(w.leaveAt) \(OutsideClock.hm(Date(timeIntervalSince1970: way.leave)))",
            ride,
            "\(w.arrival) \(OutsideClock.hm(Date(timeIntervalSince1970: way.arrive)))",
            way.note(w),
            asOf
        ]
        .compactMap(\.self).joined(separator: ", ")
    }
}

nonisolated extension PlaceShown {
    /// Home and Work for the widget gallery and the pictures.
    static func sample(_ w: OutsideWords, now: Date) -> [PlaceShown] {
        let t = (now.timeIntervalSince1970 / 60).rounded(.down) * 60
        func place(
            _ id: String,
            _ role: OutsidePlace.Role,
            _ title: String,
            _ symbol: String,
            _ leave: Double,
            _ ride: OutsideWay.Ride,
            _ arrive: Double
        ) -> PlaceShown {
            var p = PlaceShown(OutsidePlace(id: id, role: role, title: title, detail: "", symbol: symbol))
            p.way = OutsideWay(leave: t + leave * 60, arrive: t + arrive * 60, ride: ride)
            return p
        }
        return [
            place(
                OutsidePlace.home,
                .home,
                w.home,
                AppSymbol.house,
                13,
                .init(
                    dep: t + 19 * 60,
                    category: "S",
                    number: "15",
                    operator: "SBB",
                    toward: "Rapperswil",
                    stop: "Stettbach"
                ),
                52
            ),
            place(
                OutsidePlace.work,
                .work,
                w.work,
                "briefcase",
                32,
                .init(
                    dep: t + 38 * 60,
                    category: "IC",
                    number: "8",
                    operator: "SBB",
                    toward: "Romanshorn",
                    stop: "Zürich HB"
                ),
                96
            )
        ]
    }
}

nonisolated extension OutsideState {
    /// What stands for a place that is not there: Home and Work can be set, any other was taken off the saved places.
    func missing(_ id: String) -> OutsidePlace {
        switch id {
        case OutsidePlace.home: OutsidePlace(
                id: id,
                role: .home,
                title: words.home,
                detail: words.set,
                symbol: AppSymbol.house
            )
        case OutsidePlace.work: OutsidePlace(
                id: id,
                role: .work,
                title: words.work,
                detail: words.set,
                symbol: "briefcase"
            )
        default: OutsidePlace(id: id, role: .star, title: words.gone, detail: "", symbol: "mappin.slash")
        }
    }
}

private extension OutsideWay {
    nonisolated func note(_ w: OutsideWords) -> String? {
        let all = [guess == true ? w.walkEstimated : nil, unchecked == true ? w.stairsUnchecked : nil]
            .compactMap(\.self)
        return all.isEmpty ? nil : all.joined(separator: " · ")
    }
    /// Where there is no room for the words.
    nonisolated var about: String { guess == true || unchecked == true ? "≈ " : "" }
    func badge(_ w: OutsideWords) -> TripNow.Badge? {
        ride.map { TripNow.Badge($0.line, word: w.mode($0.line.mode)) }
    }
    /// "Leave in"; "Walk" where that is all there is to it.
    func label(_ w: OutsideWords,
               at: Date?) -> String
    {
        ride == nil ? w.walk : leave - (at ?? .now).timeIntervalSince1970 >= TripNow.countsS ? w
            .leaveAt : w.leaveIn
    }
}

/// "12 min": until it is time to go; how long the walk takes, where they walk all the way.
private struct WayClock: View {
    let way: OutsideWay
    let words: OutsideWords
    let size: CGFloat
    var body: some View {
        if way.ride == nil {
            HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
                Text(verbatim: "\(way.about)\(Int(((way.arrive - way.leave) / 60).rounded(.up)))").font(.system(
                    size: size,
                    weight: .semibold
                )).monospacedDigit()
                Text(verbatim: words.minutes).font(.system(size: size * 0.57, weight: .semibold))
            }
            .fixedSize()
        } else { WidgetClock(until: Date(timeIntervalSince1970: way.leave), words: words, size: size) }
    }
}

/// One place: when to leave for it, and with what; else the place alone, and a tap plans the way.
struct PlaceSmall: View {
    @Environment(\.redactionReasons) private var hidden
    let place: PlaceShown
    let words: OutsideWords
    @Environment(\.tripInk) private var ink
    @Environment(\.shownAt) private var at
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FittedName(name: place.title, size: WidgetSize.place).foregroundStyle(place.isSet ? ink.ink : ink.quiet)
                .widgetAccentable().privacySensitive(place.isPrivate)
            if let way = place.way {
                Spacer(minLength: 2)
                Text(verbatim: way.label(words, at: at)).font(.subheadline.weight(.semibold))
                    .foregroundStyle(ink.accent).lineLimit(1)
                WayClock(way: way, words: words, size: WidgetSize.clock).foregroundStyle(ink.ink)
                    .frame(height: WidgetSize.clock * 1.04)
                HStack(spacing: 7) {
                    if let badge = way.badge(words) { TripBadge(badge: badge) }
                    if let r = way
                        .ride
                    {
                        Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: r.dep))).foregroundStyle(ink.ink)
                    } else {
                        Text(verbatim: "\(words.arrival) \(OutsideClock.hm(Date(timeIntervalSince1970: way.arrive)))")
                            .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(ink.quiet)
                    }
                    if let late = way.ride?.late, late != 0 {
                        Text(verbatim: SignedNumber.text(late, isRightToLeft: direction == .rightToLeft))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(late > 0 ? ink.alert : ink.quiet)
                    }
                }
                .font(.callout).monospacedDigit()
                .padding(.top, 2)
                if let foot = place.foot(words) {
                    Text(verbatim: foot).font(.footnote).foregroundStyle(ink.quiet)
                        .lineLimit(way.about.isEmpty ? 1 : 2)
                        .minimumScaleFactor(0.75).privacySensitive(place.isFootPrivate).padding(
                            .top,
                            3
                        )
                }
            } else {
                if !place.detail
                    .isEmpty
                {
                    Text(verbatim: place.detail).font(.footnote).foregroundStyle(place.isSet ? ink.quiet : ink.accent)
                        .lineLimit(2).minimumScaleFactor(0.8).privacySensitive(place.isSet).padding(
                            .top,
                            3
                        )
                }
                Spacer(minLength: 4)
                Image(symbol: place.symbol).font(.system(size: 30, weight: .light)).foregroundStyle(ink.accent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: place.spoken(words, isLocked: hidden.contains(.privacy))))
        .accessibilityHint(Text(verbatim: words.plans))
    }
}

/// Two places below each other, or up to four that were chosen; each its own link.
struct PlacesWide: View {
    @Environment(\.redactionReasons) private var hidden
    let places: [PlaceShown]
    let words: OutsideWords
    @Environment(\.tripInk) private var ink
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let isTight = places.count > 2
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(places.enumerated()), id: \.offset) { i, p in
                if i >
                    0 { Rectangle().fill(ink.isPlain ? Color.primary.opacity(0.2) : Palette.line).frame(height: 1 / 2) }
                Link(destination: p.link.url) { row(p, isTight).frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: .leading
                ).contentShape(Rectangle()) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: p.spoken(words, isLocked: hidden.contains(.privacy))))
                    .accessibilityHint(Text(verbatim: words.plans))
                    .accessibilityAddTraits(.isLink)
            }
        }
        .padding(.vertical, isTight ? -4 : -3)
    }

    @ViewBuilder private func row(_ p: PlaceShown, _ isTight: Bool) -> some View {
        let size = isTight ? 17.0 : 24.0
        if isTight {
            HStack(spacing: 8) {
                name(p, size)
                Spacer(minLength: 0)
                if let way = p.way { with(way, p, hasStop: false).font(.subheadline); WayClock(
                    way: way,
                    words: words,
                    size: size
                ).foregroundStyle(ink.ink).frame(minWidth: 58, alignment: .trailing) } else { sign(p, size) }
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    name(p, size).frame(maxWidth: .infinity, alignment: .leading)
                    if let way = p
                        .way
                    { WayClock(way: way, words: words, size: size).foregroundStyle(ink.ink).layoutPriority(1)
                    } else { sign(
                        p,
                        size
                    ) }
                }
                if let way = p.way { with(way, p, hasStop: true).font(.subheadline) } else if !p.detail.isEmpty {
                    Text(verbatim: p.detail).font(.subheadline).foregroundStyle(p.isSet ? ink.quiet : ink.accent)
                        .lineLimit(1).minimumScaleFactor(0.8).privacySensitive(p.isSet)
                }
            }
        }
    }
    private func name(_ p: PlaceShown, _ size: CGFloat) -> some View {
        FittedName(name: p.title, size: size).foregroundStyle(p.isSet ? ink.ink : ink.quiet).widgetAccentable()
            .privacySensitive(p.isPrivate)
    }
    private func sign(_ p: PlaceShown, _ size: CGFloat) -> some View {
        Image(symbol: p.symbol).font(.system(
            size: size * 0.9,
            weight: .light
        )).foregroundStyle(ink.accent)
    }

    @ViewBuilder private func with(_ way: OutsideWay, _ p: PlaceShown, hasStop: Bool) -> some View {
        HStack(spacing: 7) {
            if let badge = way.badge(words) { TripBadge(badge: badge, isCompact: true) }
            else {
                Text(verbatim: words.walk).fixedSize()
                if hasStop, let note = way.note(words) { FittedLine(text: note, size: 15) }
            }
            if let r = way.ride {
                Text(verbatim: (hasStop && p.asOf == nil ? "" : way.about) + OutsideClock
                    .hm(Date(timeIntervalSince1970: r.dep)))
                    .monospacedDigit().fixedSize()
                if r.late != 0 {
                    Text(verbatim: SignedNumber.text(r.late, isRightToLeft: direction == .rightToLeft))
                        .fontWeight(.semibold).monospacedDigit()
                        .foregroundStyle(r.late > 0 ? ink.alert : ink.quiet)
                        .fixedSize()
                }
                if hasStop {
                    // (beside its age there is room for the stop alone)
                    FittedLine(
                        text: [p.asOf == nil ? way.note(words) : nil, r.stop].compactMap(\.self)
                            .joined(separator: " · "),
                        size: 15
                    )
                    .privacySensitive()
                }
            }
            if hasStop {
                Spacer(minLength: 0)
                let there = OutsideClock.hm(Date(timeIntervalSince1970: way.arrive))
                ViewThatFits(in: .horizontal) {
                    if let old = p.asOf { Text(verbatim: old).fixedSize() }
                    else {
                        Text(verbatim: "\(words.arrival) \(there)").fixedSize(); Text(verbatim: there).fixedSize()
                    }
                }
                .monospacedDigit().lineLimit(1).layoutPriority(p.asOf == nil ? -1 : 1)
            } else if let old = p.asOfTime {
                HStack(spacing: 2) {
                    Image(systemName: "clock.arrow.circlepath")
                    Text(verbatim: old)
                }
                .font(.footnote).monospacedDigit().fixedSize()
            }
        }
        .foregroundStyle(ink.quiet)
    }
}

/// The Lock Screen: one place.
struct PlaceCircle: View {
    @Environment(\.redactionReasons) private var hidden
    let place: PlaceShown
    let words: OutsideWords
    var body: some View {
        if let way = place.way, way.ride != nil { LockCircle(
            until: Date(timeIntervalSince1970: way.leave),
            label: way.about + (way.ride?.line.label ?? ""),
            words: words,
            age: place.asOf.map { ($0, place.asOfTime ?? "") }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: place.spoken(words, isLocked: hidden.contains(.privacy))))
        } else { Image(symbol: place.symbol).font(.title3) }
    }
}

struct PlaceRectangle: View {
    @Environment(\.redactionReasons) private var hidden
    let place: PlaceShown
    let words: OutsideWords
    @Environment(\.tripInk) private var ink
    @Environment(\.shownAt) private var at
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FittedName(name: place.title, size: 17, isOneLine: true).widgetAccentable()
                    .privacySensitive(place.isPrivate).frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                if let way = place.way { WayClock(way: way, words: words, size: 17) }
                else { Image(symbol: place.symbol).font(.system(size: 16)) }
            }
            if let way = place.way {
                Text(verbatim: way.label(words, at: at)).font(.system(size: 13)).foregroundStyle(ink.quiet)
                if let r = way.ride {
                    HStack(spacing: 5) {
                        Text(verbatim: r.line.label).fontWeight(.bold).fixedSize()
                        Text(verbatim: way.about + OutsideClock.hm(Date(timeIntervalSince1970: r.dep)))
                            .monospacedDigit().fixedSize()
                        FittedLine(text: place.foot(words, isShort: true) ?? r.stop, size: 13, grows: false)
                            .foregroundStyle(ink.quiet).privacySensitive(place.isFootPrivate)
                    }
                    .font(.system(size: 13))
                } else if let foot = place.foot(words, isShort: true) {
                    FittedLine(text: foot, size: 13, grows: false).foregroundStyle(ink.quiet)
                }
            } else {
                Text(verbatim: place.isSet ? words.plans : place.detail).font(.system(size: 13))
                    .foregroundStyle(ink.quiet).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: place.spoken(words, isLocked: hidden.contains(.privacy))))
    }
}

/// "Home 17:31 · S15", beside the date.
struct PlaceLine: View {
    let place: PlaceShown
    let words: OutsideWords
    var body: some View {
        Label {
            Text(verbatim: place.line).hiddenName(place.isPrivate)
        } icon: { Image(symbol: place.symbol) }
    }
}
