import SwiftUI
import WidgetKit

/// The next journey as it is drawn at one moment: the one that is followed, else the next of those saved (`OutsideJourney`).
nonisolated struct TripShown: Hashable, Sendable {
    /// nil: there is none.
    var now: TripNow?
    var words: OutsideWords
    var link: OutsideLink?
    /// The stop it is about.
    var stop = OutsideJourney.Stop(name: "")
    /// Its times are too old to go by.
    var isOld = false
    var isRightToLeft = false
    /// What stands under the time in the Lock Screen's circle, whether that is a stop's name, and the line beside the date.
    var circle = ""
    var isStopInCircle = false
    var line = ""
    /// Where there is none: what to do about it.
    var says: String

    /// - Parameters:
    ///   - now: the timetable's time
    ///   - isLast: the last picture there is, which may stay: no journey (`OutsideJourney.dates`)
    init(_ all: [OutsideJourney], words: OutsideWords, isRightToLeft: Bool = false, now: Double, isLast: Bool = false) {
        let next = OutsideJourney.next(of: all, now: now), j = isLast ? nil : next
        (self.words, self.isRightToLeft, link) = (words, isRightToLeft, j.map { .journey($0.id) })
        says = isLast && next != nil ? words.ranOut : words.noJourney
        self.now = j?.said(words, isRightToLeft: isRightToLeft, now: now)
        isOld = j?.isOld(now) ?? false
        if let j { stop = j.stop(now: now) }
        guard let n = self.now else { return }
        (circle, isStopInCircle, line) = Self.small(n, stop, now: now)
        let day = n.day.flatMap { $0.isEmpty ? nil : $0 }
        if n.tone == .trouble { line = parts([day, n.title]) } else if isOld {
            line = parts([[day, n.untilText].compactMap(\.self).joined(separator: " "), n.asOfText])
        }
    }
    private func parts(_ all: [String?]) -> String {
        LineOrder.line(
            all.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "),
            isRightToLeft: isRightToLeft
        )
    }

    /// For the circle, where its times are old: "As of 09:41", and the time alone (empty where they were never heard).
    var age: (text: String, time: String)? {
        guard isOld, let n = now, let text = n.asOfText else { return nil }
        return (text, n.asOf.map { OutsideClock.hm($0) } ?? "")
    }

    /// What VoiceOver says: what the widget shows.
    /// - Parameter isLocked: the names are hidden
    func spoken(isLocked: Bool = false) -> String {
        now?.spoken(words, isOld: isOld, isLocked: isLocked) ?? says
    }

    /// The Lock Screen's smallest. In the circle, under the time: the stop where it is the time of getting off (the line is the next ride's then), the day
    /// where it is another one, else the line. A clock that runs down needs no day. Beside the date: "Tomorrow 07:42 Stettbach"; what does not work,
    /// "Tomorrow · IC 8 is cancelled", and what is old, "07:42 · As of 07:01", are put together above.
    private static func small(_ n: TripNow, _ stop: OutsideJourney.Stop, now: Double) -> (String, Bool, String) {
        let day = n.day.flatMap { $0.isEmpty ? nil : $0 }
        let line = [day, n.untilText, n.place].compactMap(\.self).joined(separator: " ")
        guard n.isThen != true, let badge = n.badge else { return (stop.short, true, line) }
        if let day, case .time = n.left(now: Date(timeIntervalSince1970: now)) { return (day, false, line) }
        return (badge.label, false, line)
    }
}

private extension TripNow {
    /// Over the clock: "Leave in", "Tomorrow"; on the way what to do there: "Get off".
    func label(_ w: OutsideWords, at: Date?) -> String {
        if let day { return day }
        switch clock {
        case .leave: return counts(at) ? w.leaveIn : w.leaveAt
        case .departure where verb == w.getOn: return counts(at) ? w.leavesIn : w.leavesAt
        default: return verb ?? ""
        }
    }
    /// "Platform 7" is said, the sign alone would be any number.
    nonisolated func spoken(_ w: OutsideWords, isOld: Bool, isLocked: Bool) -> String {
        let age = isOld ? asOfText : nil
        if tone == .trouble {
            return isLocked ? w.journeyOff ?? "" : [title, detail, age].compactMap(\.self).joined(separator: ", ")
        }
        let when = clock == .leave ? "\(day ?? "") \(w.leaveAt) \(untilText ?? "")" : [day, untilLabel, untilLate]
            .compactMap(\.self).joined(separator: " ")
        let with = [isThen == true ? w.then : nil, badge.map { "\($0.word) \($0.label)" }]
            .compactMap(\.self).joined(separator: " ")
        let all: [String?] = [
            isLocked ? nil : title,
            when.trimmingCharacters(in: .whitespaces),
            with,
            isLocked ? nil : warning ?? detail,
            isLocked ? nil : "\(w.arrival) \(arrival)",
            age
        ]
        return all.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The small one: where, how long until then, and with what.
struct NextTripSmall: View {
    let shown: TripShown
    @Environment(\.redactionReasons) private var hidden
    @Environment(\.tripInk) private var ink
    @Environment(\.shownAt) private var at

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let n = shown.now {
                if n.tone == .trouble { trouble(n) } else {
                    let stop = shown.stop
                    FittedName(name: stop.name, size: WidgetSize.place).foregroundStyle(ink.ink).widgetAccentable()
                        .privacySensitive()
                    Spacer(minLength: 2)
                    HStack(spacing: 5) {
                        Text(verbatim: n.label(shown.words, at: at)).foregroundStyle(ink.accent).lineLimit(1)
                            .minimumScaleFactor(0.75)
                        if let late = n.untilLate { Text(verbatim: late).foregroundStyle(ink.alert).fixedSize() }
                    }
                    .font(.subheadline.weight(.semibold))
                    ClockAndSign(sign: stop.isThen ? nil : stop.sign, isChanged: stop.isChanged) {
                        if let until = n.until {
                            WidgetClock(until: until, words: shown.words, size: WidgetSize.clock)
                                .foregroundStyle(ink.ink)
                        }
                    }
                    .frame(height: WidgetSize.clock * 1.04)
                    HStack(spacing: 7) {
                        if stop.isThen, n.isThen == true { then(n) } else {
                            if let badge = n.badge { TripBadge(badge: badge) }
                            ViewThatFits(in: .horizontal) {
                                ForEach(shown.isOld ? [n.asOfText ?? ""] : TripNow.shorter(n.detail ?? ""),
                                        id: \.self)
                                {
                                    Text(verbatim: $0).fixedSize()
                                }
                                Text(verbatim: TripNow.shorter(shown.isOld ? n.asOfText ?? "" : n.detail ?? "")
                                    .last ?? "").minimumScaleFactor(0.7)
                            }
                            .lineLimit(1).monospacedDigit().font(.callout).foregroundStyle(ink.quiet)
                        }
                    }
                    .padding(.top, 2)
                    TripLineMark(now: n, isStale: false, thick: 5).frame(height: 13).padding(.top, 5)
                }
            } else { NoTrip(says: shown.says) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: shown.spoken(isLocked: hidden.contains(.privacy))))
    }

    /// "Then S15, 41/42": the platform is one of a step to come, as on the Live Activity.
    private func then(_ n: TripNow) -> some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                ForEach([true, false], id: \.self) { hasWord in
                    HStack(spacing: 6) {
                        if hasWord {
                            Text(verbatim: shown.words.then).font(.subheadline).foregroundStyle(ink.quiet).fixedSize()
                        } else { Image(systemName: "arrow.forward").font(.footnote).foregroundStyle(ink.quiet) }
                        if let badge = n.badge { TripBadge(badge: badge) }
                        Spacer(minLength: 0)
                        if let sign = shown.stop.sign { TripSign(
                            sign: sign,
                            size: sign.count > 2 ? 13 : 17,
                            isOutline: true,
                            isChanged: shown.stop.isChanged
                        ) }
                    }
                }
            }
        }
    }

    private func trouble(_ n: TripNow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: n.title).font(.system(size: 20, weight: .bold)).foregroundStyle(ink.alert).lineLimit(4)
                .minimumScaleFactor(0.7).privacySensitive()
            Spacer(minLength: 4)
            if let badge = n.badge { TripBadge(badge: badge) }
            if let detail = n
                .detail
            {
                Text(verbatim: detail).font(.footnote).monospacedDigit().foregroundStyle(ink.quiet)
                    .lineLimit(n.day == nil ? 1 : 2)
                    .minimumScaleFactor(0.75).padding(
                        .top,
                        6
                    ).privacySensitive()
            }
        }
    }
}

/// The wide one: the Live Activity's card, for a journey that is still to come too.
struct NextTripWide: View {
    let shown: TripShown
    @Environment(\.redactionReasons) private var hidden
    @Environment(\.tripInk) private var ink
    @Environment(\.shownAt) private var at

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let n = shown.now {
                if n.tone == .trouble { trouble(n) } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: n.symbol).font(.footnote.weight(.semibold)).frame(width: 17)
                            .foregroundStyle(ink.accent)
                        Text(verbatim: n.verb ?? "").fontWeight(.semibold).foregroundStyle(ink.accent).fixedSize()
                        if shown.isOld,
                           let age = n
                               .asOfText { Text(verbatim: age).foregroundStyle(ink.quiet).minimumScaleFactor(0.8) }
                        Spacer(minLength: 4)
                        Text(verbatim: right(n)).foregroundStyle(ink.quiet).minimumScaleFactor(0.8).layoutPriority(1)
                        if let late = n
                            .untilLate
                        {
                            Text(verbatim: late).fontWeight(.semibold).foregroundStyle(ink.alert).fixedSize()
                        }
                    }
                    .font(.callout).monospacedDigit().lineLimit(1)
                    HStack(spacing: 9) {
                        FittedName(name: n.place ?? "", size: WidgetSize.wide).foregroundStyle(ink.ink)
                            .widgetAccentable().privacySensitive()
                        if let sign = n.sign { TripSign(
                            sign: sign,
                            size: sign.count > 2 ? 19 : 23,
                            isChanged: n.warning != nil
                        ) }
                        Spacer(minLength: 0)
                        if let until = n
                            .until
                        {
                            WidgetClock(until: until, words: shown.words, size: WidgetSize.wide)
                                .foregroundStyle(ink.ink).layoutPriority(1)
                        }
                    }
                    .frame(minHeight: WidgetSize.wide * 1.25)
                    .padding(.top, 1)
                    Spacer(minLength: 2)
                    TripWith(now: n, words: words, isStale: false, hasButtons: false)
                    TripLineRow(now: n, words: words, isStale: false).padding(.top, 8)
                }
            } else { NoTrip(says: shown.says) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: shown.spoken(isLocked: hidden.contains(.privacy))))
    }

    /// Over the clock what it runs down to.
    private func right(_ n: TripNow) -> String {
        n.clock == .leave || n.day != nil || !n.counts(at) ? n.label(
            shown.words,
            at: at
        ) : n.untilLabel ?? ""
    }
    private var words: TripNowWords {
        let w = shown.words
        return TripNowWords(
            destination: "",
            next: "",
            end: "",
            stale: "",
            arrival: w.arrival,
            isRightToLeft: shown.isRightToLeft,
            then: w.then,
            minutes: w.minutes,
            leaveAt: w.leaveAt,
            leaveIn: w.leaveIn
        )
    }

    private func trouble(_ n: TripNow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: n.title).font(.system(size: 25, weight: .bold)).foregroundStyle(ink.alert).lineLimit(3)
                .minimumScaleFactor(0.7).privacySensitive()
            Spacer(minLength: 4)
            TripWith(now: n, words: words, isStale: false, hasButtons: false)
            TripLineRow(now: n, words: words, isStale: false).padding(.top, 8)
        }
    }
}

/// Nothing to show: what the widget is for.
private struct NoTrip: View {
    let says: String
    @Environment(\.tripInk) private var ink
    var body: some View {
        Image(systemName: "bookmark").font(.system(size: 24, weight: .light)).foregroundStyle(ink.accent).padding(
            .top,
            2
        )
        Spacer(minLength: 8)
        WidgetSays(text: says)
    }
}

/// The Lock Screen: how long until then in a circle, where and with what in the rectangle.
struct NextTripCircle: View {
    let shown: TripShown
    @Environment(\.redactionReasons) private var hidden
    var body: some View {
        Group {
            if let n = shown.now, n.tone != .trouble, let until = n.until { LockCircle(
                until: until,
                label: shown.circle,
                words: shown.words,
                isPrivate: shown.isStopInCircle,
                age: shown.age
            ) } else {
                Image(systemName: shown.now == nil ? "bookmark" : "exclamationmark.triangle").font(.title3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: shown.spoken(isLocked: hidden.contains(.privacy))))
    }
}

struct NextTripRectangle: View {
    let shown: TripShown
    @Environment(\.redactionReasons) private var hidden
    @Environment(\.tripInk) private var ink
    @Environment(\.shownAt) private var at

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let n = shown.now {
                if n
                    .tone ==
                    .trouble
                {
                    Text(verbatim: n.title).font(.headline).lineLimit(n.day == nil ? 3 : 2).minimumScaleFactor(0.7)
                        .widgetAccentable().privacySensitive()
                    if n.day != nil, let detail = n.detail {
                        Text(verbatim: detail).font(.system(size: 13)).monospacedDigit().foregroundStyle(ink.quiet)
                            .lineLimit(1).minimumScaleFactor(0.8).privacySensitive()
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FittedName(name: shown.stop.name, size: 17, isOneLine: true).widgetAccentable()
                            .privacySensitive().frame(
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                        // (that they have to set out by then, not that the train leaves)
                        if n.clock == .leave { Image(systemName: "figure.walk").font(.system(
                            size: 12,
                            weight: .semibold
                        )).padding(.trailing, -3) }
                        if let until = n.until { WidgetClock(until: until, words: shown.words, size: 17) }
                    }
                    HStack(spacing: 5) {
                        if let badge = n.badge { Text(verbatim: badge.label).fontWeight(.bold).fixedSize() }
                        ViewThatFits(in: .horizontal) {
                            ForEach(details(n), id: \.self) { Text(verbatim: $0).fixedSize() }
                            Text(verbatim: details(n).last ?? "").minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(ink.quiet)
                        Spacer(minLength: 0)
                        if let sign = shown.stop
                            .sign { TripSign(sign: sign, size: 11, isChanged: shown.stop.isChanged) }
                    }
                    .font(.system(size: 13)).monospacedDigit().lineLimit(1)
                    TripLineMark(now: n, isStale: false, thick: 4).frame(height: 12)
                }
            } else { Text(verbatim: shown.says).font(.footnote).lineLimit(3).minimumScaleFactor(0.8) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: shown.spoken(isLocked: hidden.contains(.privacy))))
    }

    /// What is next to know: that its times are old, the day, else when it leaves; what stands beside it as a sign is not said.
    private func details(_ n: TripNow) -> [String] {
        if shown.isOld, let age = n.asOfText { return [age] }
        let rest = shown.stop.isThen ? "" : (n.detail ?? "").components(separatedBy: " · ").first ?? "",
            isTime = rest.first?.isNumber == true
        return [[n.day, isTime ? rest : n.day == nil ? n.label(shown.words, at: at) : nil].compactMap(\.self)
            .joined(separator: " · ")].flatMap(TripNow.shorter)
    }
}

/// "07:42 Stettbach", "Tomorrow 07:42 Stettbach", beside the date.
struct NextTripLine: View {
    let shown: TripShown
    var body: some View {
        if let n = shown.now {
            if n
                .tone ==
                .trouble
            {
                Label { Text(verbatim: shown.line).hiddenName() } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
            } else {
                Label { Text(verbatim: shown.line).hiddenName() } icon: {
                    Image(systemName: shown.isOld ? "clock.arrow.circlepath" : n.symbol)
                }
            }
        } else { Label { Text(verbatim: shown.says) } icon: { Image(systemName: "bookmark") } }
    }
}

nonisolated extension OutsideJourney {
    /// A journey for the widget gallery and the pictures: from Münchenbuchsee to Uster, `ahead` seconds from now.
    static func sample(now: Double, ahead: Double = 24 * 60, id: String = "sample") -> OutsideJourney {
        let t = ((now + ahead) / 60).rounded(.up) * 60
        func ride(
            _ label: String,
            _ cat: String,
            _ n: String,
            _ toward: String,
            _ a: String,
            _ b: String,
            _ dep: Double,
            _ arr: Double,
            _ p: String?
        ) -> Ride {
            Ride(
                label: label,
                category: cat,
                number: n,
                operator: "SBB",
                toward: toward,
                from: a,
                to: b,
                dep: t + dep * 60,
                arr: t + arr * 60,
                platform: p
            )
        }
        return OutsideJourney(
            id: id,
            rides: [
                ride("S3", "S", "3", "Belp", "Münchenbuchsee", "Bern", 11, 25, "2"),
                ride("IC 8", "IC", "8", "Romanshorn", "Bern", "Zürich HB", 34, 90, "7"),
                ride("S15", "S", "15", "Rapperswil", "Zürich HB", "Uster", 102, 116, "41/42")
            ],
            before: 11 * 60,
            after: 8 * 60,
            destination: "Uster",
            day: "",
            asOf: now
        )
    }
}
