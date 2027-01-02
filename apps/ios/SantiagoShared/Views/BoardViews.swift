import SwiftUI
import WidgetKit

/// A stop's departures as they are drawn at one moment: the widget's entry, and what Siri shows.
nonisolated struct BoardShown: Hashable, Sendable {
    var name: String
    var rows: [OutsideDeparture]
    /// "No connection · as of 09:41", and where that has no room "As of 09:41".
    var status: String
    var asOf = ""
    /// "09:41" of it, for the circle; nil: never read.
    var asOfTime: String?
    /// That has to be said: they are of a while ago, or nothing new came.
    var isOld = false
    /// In place of the rows.
    var empty: String?
    var words: OutsideWords
    /// What a tap opens; nil: the app as it is.
    var link: OutsideLink?
    /// The stop is the one opened last, not one chosen to be shown: its name is hidden while the iPhone is locked.
    var isPrivate = false
    var isRightToLeft = false
    /// More rows than any picture has room for are not carried along.
    static let mostRows = 11
    /// From this age on (s) the times say as of when they are.
    static let freshS = 900.0

    init(
        stop: OutsideStop?,
        board: KeptBoard?,
        words: OutsideWords,
        now: Date,
        isPrivate: Bool = false,
        isRightToLeft: Bool = false
    ) {
        self.words = words
        self.isPrivate = isPrivate && stop != nil
        self.isRightToLeft = isRightToLeft
        link = stop?.link
        name = stop?.name ?? words.departures
        rows = Array((board?.upcoming(now) ?? []).prefix(Self.mostRows))
        status = board?.status(words) ?? ""
        asOfTime = board?.at.map { OutsideClock.hm($0) }
        asOf = asOfTime.map { OutsideWords.fill(words.asOf, $0) } ?? status
        isOld = board.map { b in b.fails > 0 || b.at.map { now.timeIntervalSince($0) >= Self.freshS } ?? true } ?? false
        empty = !rows.isEmpty ? nil : stop == nil ? words.noStop : board.map { $0.empty(words) } ?? ""
    }

    /// The one the large minutes count down to: the first that runs.
    var first: OutsideDeparture? { rows.first { !$0.cancelled } }
    /// Beside the date: "S7 12:04 Rapperswil", and of a while ago "S7 12:04 · As of 09:41". nil: none runs.
    var line: String? {
        first.map { d in
            let at = "\(d.line.label) \(d.time)"
            return isOld ? LineOrder.line("\(at) · \(asOf)", isRightToLeft: isRightToLeft) : "\(at) \(d.to)"
        }
    }
    /// All of the first one for VoiceOver, with its age.
    func spoken(_ d: OutsideDeparture) -> String {
        [d.spoken(words), isOld ? asOf : nil].compactMap(\.self).joined(separator: ", ")
    }
    /// The others in their order; a cancelled one before `first` is among them, struck out.
    var others: [OutsideDeparture] {
        var left = rows
        if let i = rows.firstIndex(where: { !$0.cancelled }) { left.remove(at: i) }
        return left
    }
}

extension OutsideDeparture {
    func badge(_ w: OutsideWords) -> TripNow.Badge {
        TripNow.Badge(line, word: w.mode(line.mode))
    }
}

/// "+3", "Cancelled": in red where there is colour, and always in words.
private struct BoardNews: View {
    let departure: OutsideDeparture
    let words: OutsideWords
    @Environment(\.tripInk) private var ink
    @Environment(\.layoutDirection) private var direction
    var body: some View {
        if departure.cancelled { Text(verbatim: words.cancelled).foregroundStyle(ink.alert).lineLimit(1).fixedSize() }
        else if departure.late != 0 { Text(verbatim: SignedNumber.text(
            departure.late,
            isRightToLeft: direction == .rightToLeft
        )).monospacedDigit().foregroundStyle(departure.late > 0 ? ink.alert : ink.quiet).fixedSize() }
    }
}

/// "S7  Rapperswil  +3  12:04  7". The first, which the large minutes belong to, is stronger, and its platform is the sign of the Live Activity.
struct BoardRow: View {
    let departure: OutsideDeparture
    let words: OutsideWords
    var isFirst = false
    /// ("IC 61" fits, so that the destinations stand below each other)
    @ScaledMetric(relativeTo: .subheadline) private var badge = 52.0
    @ScaledMetric(relativeTo: .subheadline) private var sign = 17.0
    @ScaledMetric(relativeTo: .subheadline) private var platform = 26.0
    @Environment(\.tripInk) private var ink

    var body: some View {
        let d = departure
        HStack(spacing: 8) {
            TripBadge(badge: d.badge(words), isCompact: !isFirst).opacity(d.cancelled ? 0.5 : 1).frame(
                minWidth: badge,
                alignment: .leading
            )
            FittedLine(text: d.to, size: isFirst ? 16 : 15, weight: isFirst ? .semibold : .regular)
                .foregroundStyle(isFirst ? ink.ink : ink.quiet).frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )
            BoardNews(departure: d, words: words).fontWeight(.semibold)
            Text(verbatim: d.time).monospacedDigit().strikethrough(d.cancelled)
                .foregroundStyle(isFirst ? ink.ink : ink.quiet).fixedSize()
            if let p = d.platform {
                Group {
                    if isFirst || d.planned != nil { TripSign(
                        sign: p,
                        size: p.count > 2 ? sign * 0.8 : sign,
                        isChanged: d.planned != nil
                    ) } else { Text(verbatim: p).monospacedDigit().foregroundStyle(ink.quiet).fixedSize() }
                }
                .frame(minWidth: platform)
            }
        }
        .font(.system(isFirst ? .callout : .subheadline, weight: isFirst ? .semibold : .regular))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: d.spoken(words)))
    }
}

/// The small one: the stop, how long until the next one, which one, and what comes after it.
struct BoardSmall: View {
    let shown: BoardShown
    @Environment(\.tripInk) private var ink

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FittedName(name: shown.name, size: WidgetSize.place).foregroundStyle(ink.ink).widgetAccentable()
                .hiddenName(shown.isPrivate)
            Spacer(minLength: 4)
            if let d = shown.first {
                VStack(alignment: .leading, spacing: 5) {
                    ClockAndSign(sign: d.platform, isChanged: d.planned != nil) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            WidgetClock(until: d.date, words: shown.words, size: WidgetSize.clock)
                                .foregroundStyle(ink.ink)
                            BoardNews(departure: d, words: shown.words).font(.subheadline.weight(.semibold))
                        }
                    }
                    .frame(height: WidgetSize.clock * 1.12)
                    BoardGoes(badge: d.badge(shown.words), to: d.to)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: d.spoken(shown.words)))
                foot.font(.footnote).foregroundStyle(ink.quiet).padding(.top, 6)
            } else if let empty = shown.empty { WidgetSays(text: empty) } else if let d = shown.rows.first {
                // (none of those that are known runs)
                HStack(spacing: 7) {
                    TripBadge(badge: d.badge(shown.words)); Text(verbatim: d.time).monospacedDigit().strikethrough()
                        .foregroundStyle(ink.quiet)
                }.font(.callout)
                BoardNews(departure: d, words: shown.words).font(.callout.weight(.semibold)).padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder private var foot: some View {
        if shown
            .isOld
        {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: shown.status).fixedSize(); Text(verbatim: shown.asOf).minimumScaleFactor(0.8)
            }.lineLimit(1)
        } else {
            let next = Array(shown.others.prefix(2))
            ViewThatFits(in: .horizontal) {
                if next.count > 1 { HStack(spacing: 9) { short(next[0]); short(next[1]) } }
                if let one = next
                    .first
                {
                    HStack(spacing: 5) {
                        short(one); if one
                            .cancelled
                        {
                            Text(verbatim: shown.words.cancelled).foregroundStyle(ink.alert).lineLimit(1).fixedSize()
                        }
                    }
                }
                if let one = next.first { short(one) }
            }
        }
    }
    private func short(_ d: OutsideDeparture) -> some View {
        HStack(spacing: 5) {
            TripBadge(badge: d.badge(shown.words), isCompact: true).opacity(d.cancelled ? 0.5 : 1)
            Text(verbatim: d.time).monospacedDigit().strikethrough(d.cancelled).lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: d.spoken(shown.words)))
    }
}

/// "S15 Rapperswil" in the small one. With large letters, where the name would have to be much smaller than its line, the line gives way first.
struct BoardGoes: View {
    let badge: TripNow.Badge, to: String
    @Environment(\.tripInk) private var ink
    @Environment(\.dynamicTypeSize) private var letters
    @ScaledMetric(relativeTo: .subheadline) private var scale = 1.0

    var body: some View {
        if letters <= .xLarge { row(isCompact: false) } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    TripBadge(badge: badge)
                    Text(verbatim: to).font(.system(size: 16 * 0.86 * scale)).lineLimit(1).fixedSize().hidden()
                }
                // (that it fits is asked with the name as small as it may be; it is drawn as large as the room allows)
                .hidden().frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { row(isCompact: false) }
                row(isCompact: true)
            }
        }
    }

    private func row(isCompact: Bool) -> some View {
        HStack(spacing: isCompact ? 5 : 7) {
            TripBadge(badge: badge, isCompact: isCompact)
            FittedLine(text: to, size: 16, isTall: true).foregroundStyle(ink.ink)
        }
    }
}

/// The wide and the large one: the stop and how long until the next one, that one below them, then the others.
struct BoardWide: View {
    let shown: BoardShown
    /// The most departures it takes after the first.
    let most: Int
    /// How high a row is, and the line under them.
    @ScaledMetric(relativeTo: .subheadline) private var row = 20.0
    @ScaledMetric(relativeTo: .footnote) private var foot = 18.0
    private let gap = 7.0
    @Environment(\.tripInk) private var ink

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                FittedName(name: shown.name, size: WidgetSize.wide).foregroundStyle(ink.ink).widgetAccentable()
                    .hiddenName(shown.isPrivate).frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                if let d = shown
                    .first
                {
                    WidgetClock(until: d.date, words: shown.words, size: WidgetSize.wide).foregroundStyle(ink.ink)
                        .layoutPriority(1)
                }
            }
            .frame(minHeight: WidgetSize.wide * 1.25)
            if let empty = shown.empty { WidgetSays(text: empty).padding(.top, 6); Spacer(minLength: 0) } else {
                if let d = shown.first { BoardRow(departure: d, words: shown.words, isFirst: true).padding(.top, 3) }
                GeometryReader { g in
                    // (Counted, not tried out with `ViewThatFits`: iOS has all pictures of a widget drawn within a minute, and drawing every number of rows for each took that long,
                    // which left it empty. A departure cut in half is left out.)
                    let others = shown.others, foot = shown.isOld ? foot + gap : 0, n = min(
                        most,
                        others.count,
                        max(0, Int((g.size.height - 2 - foot) / (row + gap)))
                    ), left = g.size.height - Double(n) * (row + gap) - foot
                    VStack(spacing: 0) {
                        ForEach(Array(others.prefix(n).enumerated()), id: \.offset) { _, d in BoardRow(
                            departure: d,
                            words: shown.words
                        ).frame(height: row).padding(.top, gap) }
                        if shown.isOld { age.frame(height: self.foot).padding(.top, gap) }
                    }
                    .padding(.top, min(12, max(0, left)))
                }
            }
            if shown.empty != nil, shown.isOld { age }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// "As of 09:41", and a way to ask again.
    private var age: some View {
        HStack(spacing: 8) {
            Text(verbatim: shown.status).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(ink.quiet)
            Spacer(minLength: 0)
            if shown.link != nil {
                // (44 pt to tap, without the row growing for it)
                Button(intent: RefreshBoardIntent()) {
                    Image(systemName: "arrow.clockwise").fontWeight(.medium).foregroundStyle(ink.accent).frame(
                        width: 44,
                        height: 44
                    ).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-14)
                .accessibilityLabel(Text(verbatim: shown.words.refresh))
            }
        }
        .font(.footnote)
    }
}

/// The Lock Screen: the minutes and the line in a circle, the stop and two departures in the rectangle.
struct BoardCircle: View {
    let shown: BoardShown
    @Environment(\.redactionReasons) private var hidden
    var body: some View {
        if let d = shown.first {
            LockCircle(
                until: d.date,
                label: d.line.label,
                words: shown.words,
                age: shown.isOld ? shown.asOfTime.map { (shown.asOf, $0) } : nil
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: shown.isPrivate && hidden.contains(.privacy) ? shown
                    .spoken(d) : "\(shown.name), \(shown.spoken(d))"))
        } else {
            Image(systemName: "tram").font(.title3).accessibilityLabel(Text(verbatim: shown
                    .empty ?? (shown.isPrivate && hidden.contains(.privacy) ? shown.words.departures : shown.name)))
        }
    }
}

/// How long until then, and what then: "4" over "S3"; under it, where they are old, as of when.
struct LockCircle: View {
    let until: Date
    let label: String
    let words: OutsideWords
    /// `label` is a stop's name: hidden while the iPhone is locked.
    var isPrivate = false
    /// "As of 09:41", and where that is too long the time alone, with a sign.
    var age: (text: String, time: String)?
    @Environment(\.shownAt) private var shownAt

    var body: some View {
        let isFar = until.timeIntervalSince(shownAt ?? .now) >= TripNow.countsS
        VStack(spacing: isFar ? 1 : -1) {
            WidgetClock(until: until, words: words, size: isFar ? 17 : 21).fixedSize()
            Text(verbatim: label).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                .widgetAccentable().hiddenName(isPrivate)
            if let age {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: age.text).fixedSize()
                    HStack(spacing: 2) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text(verbatim: age.time)
                    }
                    .fixedSize()
                }
                // (the circle is narrower down there)
                .font(.system(size: 9, weight: .medium)).monospacedDigit().lineLimit(1).padding(.horizontal, 5)
            }
        }
        .padding(.horizontal, 5)
    }
}

struct BoardRectangle: View {
    let shown: BoardShown
    @Environment(\.tripInk) private var ink
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FittedName(name: shown.name, size: 17, isOneLine: true).widgetAccentable()
                    .hiddenName(shown.isPrivate).frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                if let d = shown.first { WidgetClock(until: d.date, words: shown.words, size: 17) }
            }
            if let empty = shown
                .empty
            {
                Text(verbatim: empty).font(.footnote).foregroundStyle(ink.quiet).lineLimit(3).minimumScaleFactor(0.75)
            } else {
                let rows = [shown.first].compactMap(\.self) + shown.others
                ForEach(Array(rows.prefix(shown.isOld ? 1 : 2).enumerated()), id: \.offset) { i, d in
                    row(d).foregroundStyle(i == 0 ? ink.ink : ink.quiet)
                }
                // (their age counts more than the second one, as in the small widget)
                if shown.isOld {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: shown.status).fixedSize()
                        Text(verbatim: shown.asOf).minimumScaleFactor(0.8)
                    }
                    .font(.system(size: 13)).monospacedDigit().lineLimit(1).foregroundStyle(ink.quiet)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ d: OutsideDeparture) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: d.line.label).fontWeight(.bold).fixedSize()
            Text(verbatim: d.time).monospacedDigit().strikethrough(d.cancelled).fixedSize()
            if d.cancelled { Text(verbatim: shown.words.cancelled).lineLimit(1) }
            else { FittedLine(text: d.to, size: 13, grows: false) }
            Spacer(minLength: 0)
            BoardNews(departure: d, words: shown.words).opacity(d.cancelled ? 0 : 1).frame(width: d.cancelled ? 0 : nil)
            if let p = d.platform, !d.cancelled { TripSign(sign: p, size: 11, isChanged: d.planned != nil) }
        }
        .font(.system(size: 13))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: d.spoken(shown.words)))
    }
}

/// One line beside the date: "S7 12:04 Rapperswil"; an old one says as of when in place of where to.
struct BoardLine: View {
    let shown: BoardShown
    var body: some View {
        if let line = shown.line {
            Label { Text(verbatim: line) } icon: {
                Image(systemName: shown.isOld ? "clock.arrow.circlepath" : "tram")
            }
        } else {
            Label { Text(verbatim: shown.name).hiddenName(shown.isPrivate) } icon: { Image(systemName: "tram") }
        }
    }
}

/// The answer to "Next departures" in Siri and Shortcuts.
struct BoardSnippet: View {
    let shown: BoardShown
    var isRightToLeft = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                FittedName(name: shown.name, size: WidgetSize.place).frame(maxWidth: .infinity, alignment: .leading)
                if let d = shown.first { WidgetClock(until: d.date, words: shown.words, size: WidgetSize.place) }
            }
            if let empty = shown.empty { Text(verbatim: empty).foregroundStyle(Palette.small) }
            if let d = shown.first { BoardRow(departure: d, words: shown.words, isFirst: true) }
            ForEach(Array(shown.others.prefix(4).enumerated()), id: \.offset) { _, d in BoardRow(
                departure: d,
                words: shown.words
            ) }
            Text(verbatim: shown.status).font(.footnote).foregroundStyle(Palette.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
    }
}

nonisolated extension BoardShown {
    /// A board for the widget gallery and the pictures: Uster, from now on.
    static func sample(now: Date, words: OutsideWords, isOffline: Bool = false) -> BoardShown {
        func d(
            _ min: Double,
            _ cat: String,
            _ n: String,
            _ to: String,
            _ p: String?,
            late: Double = 0,
            planned: String? = nil,
            off: Bool = false
        ) -> OutsideDeparture {
            let t = now.timeIntervalSince1970 + min * 60 + 20
            return OutsideDeparture(
                dep: UInt32(t + late * 60),
                aimed: UInt32(t),
                live: true,
                cancelled: off,
                category: cat,
                number: n,
                operator: "SBB",
                to: to,
                platform: p,
                planned: planned,
                kind: .platform
            )
        }
        let all = [
            d(4, "S", "15", "Rapperswil", "2"), d(7, "S", "5", "Zug", "3", late: 3), d(
                12,
                "S",
                "9",
                "Schaffhausen",
                "4",
                planned: "2"
            ), d(17, "S", "14", "Hinwil", "1", off: true),
            d(19, "S", "15", "Niederweningen", "3"), d(26, "S", "5", "Pfäffikon SZ", "2"),
            d(31, "S", "9", "Uster", "4"),
            d(
                34,
                "S",
                "15",
                "Rapperswil",
                "2"
            ), d(39, "S", "14", "Affoltern am Albis", "3"),
            d(46, "S", "5", "Zug", "3"), d(49, "S", "15", "Niederweningen", "3"), d(56, "S", "9", "Schaffhausen", "2"),
        ]
        let board = KeptBoard(
            departures: all,
            at: now.addingTimeInterval(isOffline ? -1500 : 0),
            tried: now,
            fails: isOffline ? 2 : 0,
            isOffline: isOffline
        )
        return BoardShown(stop: OutsideStop(uic: "8503125", name: "Uster"), board: board, words: words, now: now)
    }
}
