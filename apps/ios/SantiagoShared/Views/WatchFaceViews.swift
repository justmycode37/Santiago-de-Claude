#if os(watchOS)
    import SwiftUI
    import WidgetKit

    // Complications and Smart Stack cards for Apple Watch (docs/watch.md).
    // Compiled into both `SantiagoWatchWidgets` and `SantiagoWatch` (for `FaceScenes`), leaving iPhone's views untouched.
    // Reuses `TripBadge`, `TripSign`, `TripLineMark`, `RunningClock`, `WidgetClock`, `FittedName`, `FittedLine` from the shared views.

    // MARK: - Shared watch complication pieces

    /// Minutes counting down by themselves, without a "min" suffix so one number fits inside a 42–50 pt circle or a corner.
    /// Switches to HH:mm an hour or more ahead, and never shows seconds (also in Always On).
    struct WatchCount: View {
        let until: Date
        var size: CGFloat = 19
        var farSize: CGFloat = 13
        var weight: Font.Weight = .semibold
        var tint: Color?
        @Environment(\.shownAt) private var shownAt
        @Environment(\.clockError) private var error
        @Environment(\.tripInk) private var ink
        @Environment(\.isLuminanceReduced) private var isDimmed

        var body: some View {
            let at = shownAt ?? .now, s = until.timeIntervalSince(at)
            Group {
                if s >= TripNow.countsS {
                    number(OutsideClock.hm(until), size: farSize)
                } else if s > 0 {
                    // In Always On, `RunningClock(hasSeconds: false)` shows minutes without seconds; when the
                    // system pauses live timers under reduced luminance, showing the exact HH:mm avoids "--".
                    if isDimmed {
                        number(OutsideClock.hm(until), size: farSize)
                    } else {
                        RunningClock(
                            range: at.addingTimeInterval(-error) ... until.addingTimeInterval(-error),
                            size: size,
                            weight: weight,
                            hasSeconds: false
                        )
                    }
                } else {
                    number("0", size: size)
                }
            }
            .foregroundStyle(ink.isPlain ? ink.ink : (tint ?? ink.ink))
            .accessibilityHidden(true)
        }

        private func number(_ text: String, size: CGFloat) -> some View {
            Text(verbatim: text)
                .font(.system(size: size, weight: weight))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.58)
        }
    }

    /// One number over one short line inside a 42–50 pt watch face circle.
    struct WatchCircleFrame: View {
        let until: Date
        let label: String
        var tint: Color?
        @Environment(\.shownAt) private var shownAt
        @Environment(\.tripInk) private var ink
        @Environment(\.isLuminanceReduced) private var isDimmed

        var body: some View {
            let at = shownAt ?? .now
            let isFar = isDimmed || until.timeIntervalSince(at) >= TripNow.countsS
            VStack(spacing: isFar ? 1 : -2) {
                WatchCount(until: until, size: 19, farSize: 12, weight: .semibold, tint: tint)
                Text(verbatim: label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .foregroundStyle(ink.isPlain ? ink.ink.opacity(isDimmed ? 0.72 : 1) : ink.accent)
                    .widgetAccentable()
            }
            .padding(.horizontal, 4)
        }
    }

    /// Minutes until leaving, or walking duration when on foot all the way.
    struct WatchWayClock: View {
        let way: OutsideWay
        let words: OutsideWords
        let size: CGFloat
        @Environment(\.isLuminanceReduced) private var isDimmed

        var body: some View {
            if way.ride == nil {
                HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
                    Text(verbatim: "\(Self.walkMinutes(way))")
                        .font(.system(size: size, weight: .semibold))
                        .monospacedDigit()
                    Text(verbatim: words.minutes)
                        .font(.system(size: size * 0.57, weight: .semibold))
                }
                .fixedSize()
                .accessibilityHidden(true)
            } else if isDimmed {
                Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: way.leave)))
                    .font(.system(size: size, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityHidden(true)
            } else {
                WidgetClock(until: Date(timeIntervalSince1970: way.leave), words: words, size: size)
            }
        }

        static func walkMinutes(_ way: OutsideWay) -> Int {
            max(1, Int(((way.arrive - way.leave) / 60).rounded(.up)))
        }
    }

    /// Clock for watch rectangular headers: counts down in minutes while awake, shows static HH:mm in Always On.
    struct WatchHeaderClock: View {
        let until: Date
        let words: OutsideWords
        var size: CGFloat = 16
        @Environment(\.isLuminanceReduced) private var isDimmed

        var body: some View {
            if isDimmed {
                Text(verbatim: OutsideClock.hm(until))
                    .font(.system(size: size, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityHidden(true)
            } else {
                WidgetClock(until: until, words: words, size: size)
            }
        }
    }

    // MARK: - Next trip (watchOS)

    private extension TripNow {
        func watchClockColor(_ ink: TripInk) -> Color {
            if ink.isPlain { return ink.ink }
            if let haste { return haste.color }
            return isLoud ? ink.accent : ink.ink
        }

        func watchLabel(_ w: OutsideWords, at: Date?, isDimmed: Bool = false) -> String {
            if let day { return day }
            switch clock {
            case .leave: return (!isDimmed && counts(at)) ? w.leaveIn : w.leaveAt
            case .departure where verb == w.getOn: return (!isDimmed && counts(at)) ? w.leavesIn : w.leavesAt
            default: return verb ?? ""
            }
        }

        func watchSpoken(_ w: OutsideWords, isOld: Bool) -> String {
            if tone == .trouble { return [title, detail].compactMap(\.self).joined(separator: ", ") }
            let when = clock == .leave ? "\(day ?? "") \(w.leaveAt) \(untilText ?? "")" : [day, untilLabel, untilLate]
                .compactMap(\.self).joined(separator: " ")
            return [title, when.trimmingCharacters(in: .whitespaces), [
                isThen == true ? w.then : nil,
                badge.map { "\($0.word) \($0.label)" }
            ].compactMap(\.self).joined(separator: " "), warning ?? detail,
            "\(w.arrival) \(arrival)", isOld ? asOfText : nil].compactMap(\.self).filter { !$0.isEmpty }
                .joined(separator: ", ")
        }
    }

    /// Circular complication: minutes (or HH:mm) over the line label.
    struct WatchTripCircle: View {
        let shown: TripShown
        @Environment(\.tripInk) private var ink

        var body: some View {
            Group {
                if let n = shown.now {
                    if n.tone == .trouble {
                        VStack(spacing: 1) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(ink.alert)
                            if let badge = n.badge {
                                Text(verbatim: badge.label)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.65)
                                    .foregroundStyle(ink.ink)
                                    .widgetAccentable()
                            }
                        }
                        .padding(.horizontal, 4)
                    } else if let until = n.until {
                        WatchCircleFrame(
                            until: until,
                            label: WatchFaceLabels.tripCircle(badge: n.badge?.label, stop: shown.stop.name),
                            tint: n.watchClockColor(ink)
                        )
                    } else {
                        Image(systemName: n.symbol)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(ink.accent)
                            .widgetAccentable()
                    }
                } else {
                    Image(systemName: "bookmark")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(ink.accent)
                        .widgetAccentable()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: shown.now?.watchSpoken(shown.words, isOld: shown.isOld) ?? shown.says))
        }
    }

    /// Corner complication: countdown number (or symbol) in the corner with a curved `widgetLabel`.
    struct WatchTripCorner: View {
        let shown: TripShown
        @Environment(\.tripInk) private var ink

        var body: some View {
            let cornerText = WatchFaceLabels.tripCorner(
                now: shown.now,
                stop: shown.stop,
                says: shown.says,
                isRightToLeft: shown.isRightToLeft
            )
            cornerContent
                .widgetLabel {
                    Text(verbatim: cornerText)
                        .privacySensitive(shown.now != nil)
                        .widgetAccentable()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: shown.now?.watchSpoken(shown.words, isOld: shown.isOld) ?? shown
                        .says))
        }

        @ViewBuilder var cornerContent: some View {
            if let n = shown.now {
                if n.tone == .trouble {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(ink.alert)
                        .widgetAccentable()
                } else if let until = n.until {
                    WatchCount(until: until, size: 19, farSize: 10.5, weight: .bold, tint: n.watchClockColor(ink))
                        .padding(.horizontal, 2)
                        .widgetCurvesContent()
                } else {
                    Image(systemName: n.symbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(ink.accent)
                        .widgetAccentable()
                }
            } else {
                Image(systemName: "bookmark")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(ink.accent)
                    .widgetAccentable()
            }
        }
    }

    /// Rectangular complication and Smart Stack card: stop + countdown, line badge + detail/warning + platform, and progress line (or age when stale).
    struct WatchTripRectangle: View {
        let shown: TripShown
        @Environment(\.tripInk) private var ink
        @Environment(\.shownAt) private var at
        @Environment(\.isLuminanceReduced) private var isDimmed

        var body: some View {
            VStack(alignment: .leading, spacing: 2.5) {
                if let n = shown.now {
                    if n.tone == .trouble {
                        trouble(n)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            FittedName(name: shown.stop.name, size: 15.5, isOneLine: true)
                                .foregroundStyle(ink.ink)
                                .widgetAccentable()
                                .privacySensitive()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if n.clock == .leave {
                                Image(systemName: "figure.walk")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(ink.accent)
                                    .padding(.trailing, -2)
                            }
                            if let until = n.until {
                                WatchHeaderClock(until: until, words: shown.words, size: 15.5)
                                    .foregroundStyle(n.watchClockColor(ink))
                                    .layoutPriority(1)
                            }
                        }
                        HStack(spacing: 5) {
                            if let badge = n.badge {
                                TripBadge(badge: badge, isCompact: true)
                            }
                            detailLine(n)
                            Spacer(minLength: 0)
                            if let sign = shown.stop.sign {
                                TripSign(
                                    sign: sign,
                                    size: sign.count > 2 ? 10 : 11,
                                    isOutline: shown.stop.isThen,
                                    isChanged: shown.stop.isChanged
                                )
                            }
                        }
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .lineLimit(1)
                        if shown.isOld, let age = n.asOfText {
                            Text(verbatim: age)
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(ink.quiet)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        } else {
                            TripLineMark(now: n, isStale: shown.isOld, thick: 4)
                                .frame(height: 14)
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ink.accent)
                            .widgetAccentable()
                            .padding(.top, 1)
                        Text(verbatim: shown.says)
                            .font(.system(size: 11.5))
                            .foregroundStyle(ink.quiet)
                            .lineLimit(3)
                            .minimumScaleFactor(0.75)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: shown.now?.watchSpoken(shown.words, isOld: shown.isOld) ?? shown.says))
        }

        @ViewBuilder private func detailLine(_ n: TripNow) -> some View {
            if let warning = n.warning {
                Text(verbatim: LineOrder.line(warning, isRightToLeft: shown.isRightToLeft))
                    .fontWeight(.semibold)
                    .foregroundStyle(ink.alert)
                    .minimumScaleFactor(0.7)
            } else {
                HStack(spacing: 4) {
                    if let late = n.untilLate {
                        Text(verbatim: late)
                            .fontWeight(.semibold)
                            .foregroundStyle(ink.alert)
                            .fixedSize()
                    }
                    let options = details(n)
                    ViewThatFits(in: .horizontal) {
                        ForEach(options, id: \.self) { Text(verbatim: $0).fixedSize() }
                        Text(verbatim: options.last ?? "").minimumScaleFactor(0.72)
                    }
                    .foregroundStyle(ink.quiet)
                }
            }
        }

        private func details(_ n: TripNow) -> [String] {
            let rest = shown.stop.isThen ? "" : (n.detail ?? "").components(separatedBy: " · ").first ?? ""
            let isTime = rest.first?.isNumber == true
            let text = [
                n.day,
                isTime ? rest : n.day == nil ? n.watchLabel(shown.words, at: at, isDimmed: isDimmed) : nil
            ]
            .compactMap(\.self)
            .joined(separator: " · ")
            return TripNow.shorter(text).map { LineOrder.line($0, isRightToLeft: shown.isRightToLeft) }
        }

        private func trouble(_ n: TripNow) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink.alert)
                    Text(verbatim: n.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ink.alert)
                        .lineLimit(2)
                        .minimumScaleFactor(0.72)
                        .widgetAccentable()
                        .privacySensitive()
                }
                HStack(spacing: 5) {
                    if let badge = n.badge { TripBadge(badge: badge, isCompact: true) }
                    if let detail = n.detail {
                        Text(verbatim: LineOrder.line(detail, isRightToLeft: shown.isRightToLeft))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(ink.quiet)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .privacySensitive()
                    }
                }
            }
        }
    }

    /// Inline complication: icon + time + stop/platform.
    struct WatchTripLine: View {
        let shown: TripShown

        var body: some View {
            let text = WatchFaceLabels.tripInline(now: shown.now, says: shown.says, isRightToLeft: shown.isRightToLeft)
            let symbol = shown.now.map { $0.tone == .trouble ? "exclamationmark.triangle" : $0.symbol } ?? "bookmark"
            Label {
                Text(verbatim: text).privacySensitive(shown.now != nil)
            } icon: {
                Image(systemName: symbol)
            }
        }
    }

    // MARK: - Departures (watchOS)

    /// Circular complication: minutes until the next running departure over its line label.
    struct WatchBoardCircle: View {
        let shown: BoardShown
        @Environment(\.tripInk) private var ink
        @Environment(\.redactionReasons) private var hidden

        var body: some View {
            Group {
                if let d = shown.first {
                    WatchCircleFrame(until: d.date, label: d.line.label)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: shown.isPrivate && hidden.contains(.privacy)
                                ? d.spoken(shown.words) : "\(shown.name), \(d.spoken(shown.words))"))
                } else if let d = shown.rows.first {
                    VStack(spacing: 1) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ink.alert)
                        Text(verbatim: d.line.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .foregroundStyle(ink.ink)
                            .widgetAccentable()
                    }
                    .padding(.horizontal, 4)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: d.spoken(shown.words)))
                } else {
                    Image(systemName: "tram")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(ink.accent)
                        .widgetAccentable()
                        .accessibilityLabel(Text(verbatim: shown.empty ?? shown.name))
                }
            }
        }
    }

    /// Corner complication: minutes in the corner, line + destination curved along the bezel.
    struct WatchBoardCorner: View {
        let shown: BoardShown
        @Environment(\.tripInk) private var ink
        @Environment(\.redactionReasons) private var hidden

        var body: some View {
            let label = WatchFaceLabels.boardCorner(
                first: shown.first,
                fallback: shown.rows.first,
                stopName: shown.name,
                words: shown.words,
                isRightToLeft: shown.isRightToLeft
            )
            cornerContent
                .widgetLabel {
                    Text(verbatim: label)
                        .privacySensitive(shown.isPrivate)
                        .widgetAccentable()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spoken))
        }

        @ViewBuilder var cornerContent: some View {
            if let d = shown.first {
                WatchCount(until: d.date, size: 19, farSize: 10.5, weight: .bold)
                    .padding(.horizontal, 2)
                    .widgetCurvesContent()
            } else if shown.rows.first != nil {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ink.alert)
                    .widgetAccentable()
            } else {
                Image(systemName: "tram")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(ink.accent)
                    .widgetAccentable()
            }
        }

        private var spoken: String {
            if let d = shown.first ?? shown.rows.first {
                return shown.isPrivate && hidden.contains(.privacy)
                    ? d.spoken(shown.words) : "\(shown.name), \(d.spoken(shown.words))"
            }
            return shown.empty ?? shown.name
        }
    }

    /// Rectangular complication and Smart Stack card: stop + countdown, then two rows — or one row + age when stale/offline.
    struct WatchBoardRectangle: View {
        let shown: BoardShown
        @Environment(\.tripInk) private var ink
        @Environment(\.layoutDirection) private var direction

        var body: some View {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    FittedName(name: shown.name, size: 16, isOneLine: true)
                        .foregroundStyle(ink.ink)
                        .widgetAccentable()
                        .privacySensitive(shown.isPrivate)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let d = shown.first {
                        WatchHeaderClock(until: d.date, words: shown.words, size: 16)
                            .foregroundStyle(ink.ink)
                            .layoutPriority(1)
                    }
                }
                if let empty = shown.empty {
                    Text(verbatim: empty)
                        .font(.system(size: 11.5))
                        .foregroundStyle(ink.quiet)
                        .lineLimit(3)
                        .minimumScaleFactor(0.72)
                    if shown.isOld, !shown.status.isEmpty {
                        ageLine
                    }
                } else {
                    let rows = [shown.first].compactMap(\.self) + shown.others
                    if shown.isOld {
                        if let first = rows.first {
                            row(first, isFirst: true)
                        }
                        ageLine
                    } else {
                        ForEach(Array(rows.prefix(2).enumerated()), id: \.offset) { i, d in
                            row(d, isFirst: i == 0)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private var ageLine: some View {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: shown.status).fixedSize()
                Text(verbatim: shown.asOf).minimumScaleFactor(0.75)
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(ink.quiet)
            .lineLimit(1)
        }

        private func row(_ d: OutsideDeparture, isFirst: Bool) -> some View {
            HStack(spacing: 4) {
                TripBadge(badge: d.badge(shown.words), isCompact: true)
                    .opacity(d.cancelled ? 0.5 : 1)
                Text(verbatim: d.time)
                    .monospacedDigit()
                    .strikethrough(d.cancelled)
                    .foregroundStyle(isFirst ? ink.ink : ink.quiet)
                    .fixedSize()
                if d.cancelled {
                    Text(verbatim: shown.words.cancelled)
                        .foregroundStyle(ink.alert)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    FittedLine(
                        text: WatchFaceLabels.shortStop(d.to),
                        size: 12,
                        weight: isFirst ? .medium : .regular,
                        grows: false
                    )
                    .foregroundStyle(isFirst ? ink.ink : ink.quiet)
                }
                Spacer(minLength: 0)
                if !d.cancelled, d.late > 0 {
                    Text(verbatim: SignedNumber.text(d.late, isRightToLeft: direction == .rightToLeft))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(ink.alert)
                        .fixedSize()
                }
                if let p = d.platform, !d.cancelled {
                    TripSign(
                        sign: p,
                        size: p.count > 2 ? 9.5 : 10.5,
                        isOutline: !isFirst && d.planned == nil,
                        isChanged: d.planned != nil
                    )
                }
            }
            .font(.system(size: 12))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: d.spoken(shown.words)))
        }
    }

    /// Inline complication: tram + line, time, destination.
    struct WatchBoardLine: View {
        let shown: BoardShown

        var body: some View {
            let text = WatchFaceLabels.boardInline(
                first: shown.first,
                fallback: shown.rows.first,
                stopName: shown.name,
                words: shown.words,
                isRightToLeft: shown.isRightToLeft
            )
            let symbol = shown.first == nil && shown.rows.first != nil ? "exclamationmark.triangle" : "tram"
            Label {
                Text(verbatim: text).privacySensitive(shown.isPrivate)
            } icon: {
                Image(systemName: symbol)
            }
        }
    }

    // MARK: - Saved places (watchOS)

    private extension OutsideWay {
        func watchBadge(_ w: OutsideWords) -> TripNow.Badge? {
            ride.map { TripNow.Badge($0.line, word: w.mode($0.line.mode)) }
        }

        func watchLabel(_ w: OutsideWords, at: Date?, isDimmed: Bool = false) -> String {
            ride == nil ? w.walk
                : (isDimmed || leave - (at ?? .now).timeIntervalSince1970 >= TripNow.countsS) ? w.leaveAt : w.leaveIn
        }
    }

    /// Circular complication: minutes until leaving over line label, walk duration over walking symbol, or place symbol.
    struct WatchPlaceCircle: View {
        let place: PlaceShown
        let words: OutsideWords
        @Environment(\.tripInk) private var ink
        @Environment(\.isLuminanceReduced) private var isDimmed

        var body: some View {
            Group {
                if let way = place.way {
                    if let r = way.ride {
                        WatchCircleFrame(until: Date(timeIntervalSince1970: way.leave), label: r.line.label)
                    } else {
                        VStack(spacing: 0) {
                            Text(verbatim: "\(WatchWayClock.walkMinutes(way))")
                                .font(.system(size: 19, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(ink.ink)
                            Image(systemName: "figure.walk")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ink.isPlain ? ink.ink.opacity(isDimmed ? 0.72 : 1) : ink.accent)
                                .widgetAccentable()
                        }
                    }
                } else {
                    Image(symbol: place.symbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(place.isSet ? ink.accent : ink.quiet)
                        .widgetAccentable()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: place.spoken(words)))
            .accessibilityHint(Text(verbatim: words.plans))
        }
    }

    /// Corner complication: minutes to leave (or symbol) in the corner, place + line curved along the bezel.
    struct WatchPlaceCorner: View {
        let place: PlaceShown
        let words: OutsideWords
        var isRightToLeft = false
        @Environment(\.tripInk) private var ink

        var body: some View {
            let label = WatchFaceLabels.placeCorner(
                title: place.title,
                way: place.way,
                words: words,
                isRightToLeft: isRightToLeft
            )
            cornerContent
                .widgetLabel {
                    Text(verbatim: label)
                        .privacySensitive(place.isPrivate)
                        .widgetAccentable()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: place.spoken(words)))
                .accessibilityHint(Text(verbatim: words.plans))
        }

        @ViewBuilder var cornerContent: some View {
            if let way = place.way {
                if way.ride != nil {
                    WatchCount(until: Date(timeIntervalSince1970: way.leave), size: 19, farSize: 10.5, weight: .bold)
                        .padding(.horizontal, 2)
                        .widgetCurvesContent()
                } else {
                    Text(verbatim: "\(WatchWayClock.walkMinutes(way))")
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(ink.ink)
                        .widgetCurvesContent()
                }
            } else {
                Image(symbol: place.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(place.isSet ? ink.accent : ink.quiet)
                    .widgetAccentable()
            }
        }
    }

    /// Rectangular complication and Smart Stack card: place + leave countdown, leave label + age, and first ride badge.
    struct WatchPlaceRectangle: View {
        let place: PlaceShown
        let words: OutsideWords
        @Environment(\.tripInk) private var ink
        @Environment(\.shownAt) private var at
        @Environment(\.isLuminanceReduced) private var isDimmed
        @Environment(\.layoutDirection) private var direction

        var body: some View {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    FittedName(name: place.title, size: 16, isOneLine: true)
                        .foregroundStyle(place.isSet ? ink.ink : ink.quiet)
                        .widgetAccentable()
                        .privacySensitive(place.isPrivate)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let way = place.way {
                        WatchWayClock(way: way, words: words, size: 16)
                            .foregroundStyle(ink.ink)
                            .layoutPriority(1)
                    } else {
                        Image(symbol: place.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(place.isSet ? ink.accent : ink.quiet)
                            .widgetAccentable()
                    }
                }
                if let way = place.way {
                    if let r = way.ride {
                        HStack(spacing: 4) {
                            Text(verbatim: way.watchLabel(words, at: at, isDimmed: isDimmed))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(ink.accent)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            let foot = place.asOf ?? "\(words.arrival) \(OutsideClock.hm(Date(timeIntervalSince1970: way.arrive)))"
                            Text(verbatim: foot)
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(ink.quiet)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        HStack(spacing: 4) {
                            if let badge = way.watchBadge(words) {
                                TripBadge(badge: badge, isCompact: true)
                            }
                            Text(verbatim: OutsideClock.hm(Date(timeIntervalSince1970: r.dep)))
                                .monospacedDigit()
                                .foregroundStyle(ink.ink)
                                .fixedSize()
                            if r.late > 0 {
                                Text(verbatim: SignedNumber.text(r.late, isRightToLeft: direction == .rightToLeft))
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                    .foregroundStyle(ink.alert)
                                    .fixedSize()
                            }
                            FittedLine(text: WatchFaceLabels.shortStop(r.stop), size: 12, grows: false)
                                .foregroundStyle(ink.quiet)
                                .privacySensitive()
                        }
                        .font(.system(size: 12))
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "figure.walk")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ink.accent)
                            Text(verbatim: words.walk)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(ink.accent)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if let asOf = place.asOf {
                                Text(verbatim: asOf)
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(ink.quiet)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                        }
                        Text(verbatim: "\(words.arrival) \(OutsideClock.hm(Date(timeIntervalSince1970: way.arrive)))")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(ink.quiet)
                            .lineLimit(1)
                    }
                } else {
                    Text(verbatim: place.isSet ? words.plans : place.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(place.isSet ? ink.quiet : ink.accent)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: place.spoken(words)))
            .accessibilityHint(Text(verbatim: words.plans))
        }
    }

    /// Inline complication: place symbol + place name + leave time + line.
    struct WatchPlaceLine: View {
        let place: PlaceShown
        let words: OutsideWords
        var isRightToLeft = false

        var body: some View {
            let text = WatchFaceLabels.placeInline(
                title: place.title,
                way: place.way,
                words: words,
                isRightToLeft: isRightToLeft
            )
            Label {
                Text(verbatim: text).privacySensitive(place.isPrivate)
            } icon: {
                Image(symbol: place.symbol)
            }
        }
    }
#endif
