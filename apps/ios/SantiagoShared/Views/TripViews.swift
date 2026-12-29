import AppIntents
import SwiftUI
import WidgetKit

// The followed journey outside the app: on the Lock Screen and in StandBy, in the Dynamic Island, on the watch and in CarPlay (docs/live.md, "The Live Activity").
// Two things are large, always at the same places: where, and how long until then. Over them what to do, under them the line, then the trip as the line
// the app has at its top (`JourneyPill`). Only what cannot be known otherwise is said in words.

// MARK: - Colours

/// The colours of the card. The widgets (`BoardViews`, `NextTripViews`) are drawn with the same.
struct TripInk {
    /// iOS draws the widget in one colour (tinted, clear, the Lock Screen, StandBy at night): only how strong something is counts, and what is filled is an outline.
    var isPlain = false
    var ink: Color { isPlain ? .primary : Palette.ink }
    var quiet: Color { isPlain ? .primary.opacity(0.68) : Palette.small }
    var accent: Color { isPlain ? .primary : Palette.accentInk }
    var alert: Color { isPlain ? .primary : Palette.alert }
    /// The platform's sign.
    var sign: Color { isPlain ? .primary : Palette.accent }
    var onSign: Color { Palette.onAccent }
}

extension EnvironmentValues {
    @Entry var tripInk = TripInk()
    /// The moment a widget's picture is for: iOS has them all drawn ahead. nil: now.
    @Entry var shownAt: Date?
    /// How far the phone's clock is behind the timetable's (s): what runs by itself goes by the phone's (`PhoneClock`).
    @Entry var clockError = 0.0
}

/// The card is the opened island: black, and in its colours, whatever the phone's look. (Solid: on glass the grey words are lost on a bright photo.)
enum TripGround {
    static let color = Color.black
}

// MARK: - The Lock Screen

/// The card on the Lock Screen and in StandBy (at most 160 points high).
struct TripLockCard: View {
    let now: TripNow
    let words: TripNowWords
    let isStale: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if now.tone == .trouble { TripTrouble(now: now, words: words) } else {
                VStack(alignment: .leading, spacing: 1) {
                    TripWhat(now: now, words: words, isStale: isStale)
                    TripWhere(now: now, words: words, size: 28, isStale: isStale)
                }
                .accessibilityElement(children: .combine)
                if now.tone != .arrived {
                    TripWith(now: now, words: words, isStale: isStale).padding(.top, 4)
                    TripLineRow(now: now, words: words, isStale: isStale).padding(.top, 7)
                }
            }
        }
        // (as much air as in the island, less of it where the words need the room: iOS cuts the card at 160 points)
        .padding(.horizontal, 24)
        .padding(.top, size > .large ? 12 : now.tone == .trouble ? 14 : 18)
        .padding(.bottom, size > .large ? 12 : now.tone == .trouble ? 14 : 16)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .environment(\.colorScheme, .dark)
    }
}

/// On the watch and in CarPlay: with which line or what, where and how long.
struct TripSmallCard: View {
    let now: TripNow
    let words: TripNowWords
    var isStale = false
    @Environment(\.tripInk) private var ink

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if now
                .tone ==
                .trouble
            {
                Text(verbatim: now.title).font(.headline).foregroundStyle(Palette.alert).lineLimit(3)
                    .minimumScaleFactor(0.7)
            } else {
                what.font(.callout).lineLimit(1).frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                TripWhere(now: now, words: words, size: 22, isStale: isStale)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.colorScheme, .dark)
    }

    /// To board something, its line and its time; before the trip that it is about setting out; else what to do.
    @ViewBuilder private var what: some View {
        if now.sign != nil, let badge = now.badge, !now.isAhead {
            HStack(spacing: 6) {
                TripBadge(badge: badge)
                if let t = now.untilText { Text(verbatim: t).monospacedDigit().foregroundStyle(ink.quiet) }
                if let late = now
                    .untilLate
                {
                    Text(verbatim: late).monospacedDigit().fontWeight(.semibold).foregroundStyle(ink.alert)
                }
            }
            .fixedSize()
        } else {
            let verb = now.clock == .leave ? (now.counts(nil) ? words.leaveIn : words.leaveAt) ?? "" : now.verb ?? ""
            ViewThatFits(in: .horizontal) {
                ForEach([true, false], id: \.self) { isFull in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        TripSymbol(now: now)
                        if now.isAhead, let then = words.then { Text(verbatim: then).foregroundStyle(ink.quiet) }
                        Text(verbatim: verb).fontWeight(.semibold)
                        Spacer(minLength: 0)
                        if isFull, now.clock != .leave, now.counts(nil),
                           let t = now.untilText { Text(verbatim: t).monospacedDigit().foregroundStyle(ink.quiet) }
                        if let late = now
                            .untilLate
                        {
                            Text(verbatim: late).monospacedDigit().fontWeight(.semibold).foregroundStyle(ink.alert)
                        }
                    }
                    .foregroundStyle(ink.accent)
                }
            }
            .minimumScaleFactor(0.8)
        }
    }
}

// MARK: - The island

/// Beside the camera: the platform to go to, on board the vehicle, and in petrol that it is time to get off.
struct TripIslandSign: View {
    let now: TripNow
    var isMinimal = false

    var body: some View {
        if let sign = now.sign {
            // ("41/42" fits alone too, smaller)
            TripSign(sign: sign, size: !isMinimal ? 18 : sign.count > 2 ? 11 : 17, isOutline: now.isAhead)
        } else {
            TripSymbol(now: now, size: 15)
        }
    }
}

/// "24 min", "4:12"; before the trip when to set out (24 min beside somebody walking would be how long they walk); the line that no longer goes.
struct TripIslandClock: View {
    let now: TripNow
    let words: TripNowWords
    var isStale = false

    var body: some View {
        if now.tone == .trouble { if let badge = now.badge { Text(verbatim: badge.label).font(.system(
            size: 15,
            weight: .semibold
        )).foregroundStyle(Palette.alert).lineLimit(1) } } else if now.clock == .leave {
            Text(verbatim: now.untilText ?? "").font(.system(size: 15, weight: .semibold)).monospacedDigit()
        } else {
            TripClock(now: now, unit: words.minutes ?? "min", size: 15)
                .foregroundStyle(isStale ? Palette.small : now.haste
                    .map(\.color) ?? (now.isLoud ? Palette.accentInk : .white))
        }
    }
}

/// Under the camera, the island held open.
struct TripIslandFoot: View {
    let now: TripNow
    let words: TripNowWords
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if now.tone == .trouble { TripTrouble(now: now, words: words) } else {
                if now.tone == .arrived { TripWhat(now: now, words: words) }
                TripWhere(now: now, words: words, size: 28, isStale: isStale)
                if now.tone != .arrived {
                    TripWith(now: now, words: words, isStale: isStale).padding(.top, 4)
                    TripLineRow(now: now, words: words, isStale: isStale).padding(.top, 6)
                }
            }
        }
        .padding(.horizontal, 6)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

// MARK: - Its rows

extension TripNow {
    /// It is time to get off.
    var isLoud: Bool { isNow == true && !isAhead }
    /// A clock runs: the time itself is said beside it.
    func counts(_ at: Date?) -> Bool {
        if case .time = left(now: at ?? .now) { false } else { until != nil }
    }
}

extension TripNow.Level {
    var color: Color { self == .late ? Palette.alert : Palette.warn }
}

/// What to do as a small picture, on petrol while it is time to get off: that is seen from the corner of an eye.
private struct TripSymbol: View {
    let now: TripNow
    var size = 13.0

    var body: some View {
        Image(systemName: now.symbol).font(.system(size: now.isLoud ? 13 : size, weight: .semibold))
            .foregroundStyle(now.isLoud ? Palette.onAccent : now.tone == .trouble ? Palette.alert : Palette.accentInk)
            .frame(width: now.isLoud ? 26 : nil, height: now.isLoud ? 22 : nil)
            .background { if now.isLoud { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.accent) } }
            .accessibilityHidden(true)
    }
}

/// "Walk 350 m" and what the clock below runs down to: "Leaves 07:53".
struct TripWhat: View {
    let now: TripNow
    let words: TripNowWords
    var isStale = false
    /// Where the island's camera is between them.
    enum Side { case both, what, when }
    var side = Side.both
    @Environment(\.tripInk) private var ink

    /// One way to fill the row: what has no room is left out by what it means.
    private struct Fill: Hashable { var how: String?, hasLabel = true }
    private var fills: [Fill] {
        // (once nothing new comes: since when)
        let hows: [String?] = (isStale ? now.asOfText.map { [$0] } : now.how.map(TripNow.shorter)) ?? []
        // Without its word "07:53" over "7 min" could be how long they walk; on board there is no doubt.
        return now.clock == .arrival ? (hows + [nil])
            .flatMap { [Fill(how: $0), Fill(how: $0, hasLabel: false)] } : (hows + [nil]).map { Fill(how: $0) } + [Fill(
                how: nil,
                hasLabel: false
            )]
    }

    var body: some View {
        Group {
            switch side {
            case .both:
                ViewThatFits(in: .horizontal) {
                    ForEach(fills, id: \.self) { f in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            what(f.how).fixedSize(); Spacer(minLength: 4); when(f.hasLabel).fixedSize()
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) { what(nil); Spacer(minLength: 0) }
                        .minimumScaleFactor(0.7)
                }
            case .what: ViewThatFits(in: .horizontal) {
                    what(nil).fixedSize(); what(nil, now.verbShort ?? now.verb).minimumScaleFactor(0.7)
                }
            case .when: ViewThatFits(in: .horizontal) { when(true).fixedSize(); when(false).minimumScaleFactor(0.7) }
            }
        }
        .font(.callout)
        .lineLimit(1)
    }

    private func what(_ how: String?, _ verb: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            TripSymbol(now: now).frame(minWidth: 17)
            if side == .both, now.isAhead, let then = words.then { Text(verbatim: then).foregroundStyle(ink.quiet) }
            Text(verbatim: verb ?? now.verb ?? "").fontWeight(.semibold).foregroundStyle(ink.accent)
            if let how { Text(verbatim: words.line(how)).monospacedDigit().foregroundStyle(ink.quiet) }
        }
    }

    @ViewBuilder private func when(_ hasLabel: Bool) -> some View {
        if side == .when, now.isAhead {
            Text(verbatim: words.then ?? "").foregroundStyle(ink.quiet)
        } else if now.clock == .leave {
            Text(verbatim: (now.counts(nil) ? words.leaveIn : words.leaveAt) ?? "").foregroundStyle(ink.quiet)
                .accessibilityLabel(Text(verbatim: words.leaveAt ?? ""))
        } else if now.counts(nil), let t = now.untilText {
            HStack(spacing: 4) {
                Text(verbatim: hasLabel ? now.untilLabel ?? t : t).foregroundStyle(ink.quiet)
                if let late = now.untilLate { Text(verbatim: late).fontWeight(.semibold).foregroundStyle(ink.alert) }
            }
            .monospacedDigit()
        }
    }
}

/// "Platform 41/42" or "Zürich HB", and how long until then: as large as each other.
struct TripWhere: View {
    let now: TripNow
    let words: TripNowWords
    let size: CGFloat
    var isStale = false
    @Environment(\.tripInk) private var ink

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            place.frame(maxWidth: .infinity, alignment: .leading)
            TripClock(now: now, unit: words.minutes ?? "min", size: size)
                .foregroundStyle(isStale ? ink.quiet : now.haste.map(\.color) ?? (now.isLoud ? ink.accent : ink.ink))
                .layoutPriority(1)
                .accessibilityHidden(now.counts(nil) && now.clock != .leave) // (the time is said above it)
        }
        .frame(minHeight: size * 1.3)
    }

    @ViewBuilder private var place: some View {
        if let sign = now.sign {
            // (the number says it, where the word has no room)
            ViewThatFits(in: .horizontal) {
                ForEach([1, 0.8], id: \.self) { k in
                    HStack(spacing: size * 0.27) {
                        Text(verbatim: now.place ?? "").font(.system(size: size * k, weight: .bold))
                            .foregroundStyle(ink.ink).fixedSize()
                        TripSign(sign: sign, size: size, isOutline: now.isAhead)
                    }
                }
                TripSign(sign: sign, size: size, isOutline: now.isAhead)
            }
        } else {
            // A long name gets smaller, then it has two lines: it is never cut.
            let name = now.place ?? now.title
            ViewThatFits(in: .horizontal) {
                ForEach([1, 0.87, 0.75], id: \.self) {
                    Text(verbatim: name).font(.system(size: size * $0, weight: .bold)).fixedSize()
                }
                Text(verbatim: name).font(.system(size: size * 0.62, weight: .bold)).lineLimit(2)
                    .minimumScaleFactor(0.7).fixedSize(
                        horizontal: false,
                        vertical: true
                    ).padding(.top, 2)
            }
            .foregroundStyle(ink.ink)
        }
    }
}

/// The platform's number as it hangs over the platform.
struct TripSign: View {
    let sign: String
    let size: CGFloat
    /// One of a step to come.
    var isOutline = false
    /// It is another one today.
    var isChanged = false
    @Environment(\.tripInk) private var ink

    var body: some View {
        // (without red a change has a sign of its own)
        if isChanged,
           ink
               .isPlain
        {
            HStack(spacing: size * 0.2) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: size * 0.62)); plate
            }
        } else { plate }
    }

    private var plate: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous),
            isOutline = isOutline || ink.isPlain,
            color = isChanged ? ink.alert : ink.sign
        return Text(verbatim: sign)
            .font(.system(size: size * 0.87, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(isOutline ? color : ink.onSign)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, size * 0.28)
            .frame(minWidth: size * 1.2, minHeight: size * 1.16)
            .fixedSize() // (else its ground gets narrower than what stands on it, where there is little room)
            .background {
                if isOutline { shape.strokeBorder(color, lineWidth: max(1.5, size * 0.07)) } else { shape.fill(color) }
            }
    }
}

/// "24 min", in the last five minutes "4:12", long before it the time. It runs by itself. (Spoken it is always the time.)
struct TripClock: View {
    let now: TripNow
    let unit: String
    let size: CGFloat
    var weight = Font.Weight.semibold
    @Environment(\.shownAt) private var at
    #if os(watchOS)
        @Environment(\.isLuminanceReduced) private var isDimmed
    #endif

    var body: some View {
        clock.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: now.untilText ?? ""))
    }

    @ViewBuilder private var clock: some View {
        switch now.left(now: at ?? .now) {
        case .none: EmptyView()
        case .time(let t): Text(verbatim: t).font(.system(size: size, weight: weight)).monospacedDigit().lineLimit(1)
            .fixedSize()
        case .seconds(let r):
            #if os(watchOS)
                if isDimmed {
                    Text(verbatim: now.untilText ?? "").font(.system(size: size, weight: weight)).monospacedDigit()
                        .lineLimit(1).fixedSize()
                } else {
                    RunningClock(range: r, size: size, weight: weight)
                }
            #else
                RunningClock(range: r, size: size, weight: weight)
            #endif
        case .minutes(let r):
            #if os(watchOS)
                if isDimmed {
                    Text(verbatim: now.untilText ?? "").font(.system(size: size, weight: weight)).monospacedDigit()
                        .lineLimit(1).fixedSize()
                } else {
                    MinutesClock(range: r, unit: unit, size: size, weight: weight)
                }
            #else
                MinutesClock(range: r, unit: unit, size: size, weight: weight)
            #endif
        }
    }
}

/// "4:12", running down by itself, or only its minutes. In the extension iOS gives such a text all the width there is, and with `fixedSize` far more: nothing at
/// all is seen of the card around it then. So it lies on digits nobody sees, which are as wide as it gets.
struct RunningClock: View {
    /// (less than an hour)
    let range: ClosedRange<Date>
    let size: CGFloat
    let weight: Font.Weight
    var hasSeconds = true

    var body: some View {
        let minutes = range.upperBound.timeIntervalSince(range.lowerBound) >= 600 ? "00" : "0"
        styled(Text(verbatim: hasSeconds ? minutes + ":00" : minutes)).fixedSize().hidden()
            .overlay(alignment: .leading) {
                styled(Text(verbatim: minutes + ":00")).fixedSize().hidden()
                    .overlay(alignment: .trailing) {
                        // (a little room to spare on its left, where nothing is)
                        styled(Text(timerInterval: range, countsDown: true, showsHours: false))
                            .multilineTextAlignment(.trailing).frame(
                                maxWidth: .infinity,
                                alignment: .trailing
                            ).padding(.leading, -size * 0.3)
                    }
            }
            .clipped()
            // (also where one reads from the right: what is cut away are the seconds)
            .environment(\.layoutDirection, .leftToRight)
    }

    private func styled(_ t: Text) -> some View {
        t.font(.system(size: size, weight: weight)).monospacedDigit()
            .lineLimit(1)
    }
}

/// "24 min", running down by itself. The system has no clock of minutes alone that is short enough: this is the one of minutes and seconds, its seconds cut away.
struct MinutesClock: View {
    /// (less than an hour)
    let range: ClosedRange<Date>
    let unit: String
    let size: CGFloat
    var weight = Font.Weight.semibold

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
            RunningClock(range: range, size: size, weight: weight, hasSeconds: false)
            Text(verbatim: unit).font(.system(size: size * 0.57, weight: weight)).fixedSize()
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// With which line, or what comes then; in its place what is in the way. At its end a look at the step after.
struct TripWith: View {
    let now: TripNow
    let words: TripNowWords
    let isStale: Bool
    /// (a widget has none: a tap on it opens the trip)
    var hasButtons = true
    @Environment(\.tripInk) private var ink

    var body: some View {
        HStack(spacing: 7) {
            if isStale,
               now.asOfText == nil { said(words.stale, symbol: "clock.arrow.circlepath") }
            else if let warning = now.warning {
                if let badge = now.badge { TripBadge(badge: badge) }
                warns(warning).minimumScaleFactor(0.7)
            } else {
                if now.isThen == true,
                   let then = words.then { Text(verbatim: then).foregroundStyle(ink.quiet).fixedSize() }
                if let badge = now.badge { TripBadge(badge: badge) }
                else if now
                    .isThen ==
                    true
                {
                    Image(systemName: "figure.walk").font(.footnote.weight(.semibold)).foregroundStyle(ink.quiet)
                }
                if let detail = now.detail { said(detail) }
            }
            Spacer(minLength: 0)
            if hasButtons { buttons }
        }
        .font(.callout)
        .monospacedDigit()
        .frame(minHeight: 26)
    }

    private func warns(_ s: String) -> some View {
        Text(verbatim: words.line(s)).fontWeight(.semibold)
            .foregroundStyle(ink.isPlain ? ink.ink : now.warningLevel == .late ? Palette.alert : Palette.warn)
            .lineLimit(1)
    }
    private func said(_ s: String, symbol: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.footnote.weight(.semibold)).accessibilityHidden(true) }
            ViewThatFits(in: .horizontal) {
                ForEach(TripNow.shorter(s), id: \.self) { Text(verbatim: words.line($0)).fixedSize() }
                Text(verbatim: words.line(TripNow.shorter(s).last ?? s)).minimumScaleFactor(0.7)
            }
            .lineLimit(1)
        }
        .foregroundStyle(ink.quiet)
    }

    #if canImport(ActivityKit) // (the watch has no Live Activities of its own)
        @ViewBuilder private var buttons: some View {
            // (nobody ends it by chance: "End" comes with a look ahead)
            if now.isAhead {
                Button(intent: EndTripIntent()) {
                    Text(verbatim: words.end).font(.subheadline.weight(.medium)).foregroundStyle(ink.ink).lineLimit(1)
                        .fixedSize().padding(
                            .horizontal,
                            11
                        ).frame(height: 28).background(field, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            // (44 pt to tap, without the row growing for it)
            Button(intent: NextStepIntent()) {
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(ink.quiet).frame(
                    width: 28,
                    height: 28
                ).background(field, in: Circle()).padding(8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-8)
            .accessibilityLabel(Text(verbatim: words.next))
        }
    #else
        private var buttons: some View { EmptyView() }
    #endif
    private var field: Color { ink.ink.opacity(0.1) }
}

/// What no longer works, and what is left to do.
private struct TripTrouble: View {
    let now: TripNow
    let words: TripNowWords

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: now.symbol).font(.title2.weight(.medium)).foregroundStyle(Palette.alert).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: now.title).font(.title2.weight(.bold)).foregroundStyle(Palette.alert).lineLimit(2)
                    .minimumScaleFactor(0.75).fixedSize(
                        horizontal: false,
                        vertical: true
                    )
                // (the line, where the first words do not name it)
                let badge = now.badge.flatMap { now.title.contains($0.label) ? nil : $0 }
                if now.detail != nil || badge != nil {
                    HStack(spacing: 7) {
                        if let badge { TripBadge(badge: badge) }
                        if let detail = now
                            .detail
                        {
                            Text(verbatim: words.line(detail)).foregroundStyle(Palette.small).lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .font(.callout)
                    .padding(.top, badge == nil ? 0 : 3)
                }
                #if canImport(ActivityKit)
                    if let way = words.otherWay {
                        Button(intent: FindWayIntent()) {
                            Text(verbatim: way).font(.callout.weight(.semibold)).foregroundStyle(Palette.onAccent)
                                .lineLimit(1).minimumScaleFactor(0.8).padding(
                                    .horizontal,
                                    15
                                ).frame(height: 32).background(Palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 7)
                    }
                #endif
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - The line

/// The trip on one line, and when it ends.
struct TripLineRow: View {
    let now: TripNow
    let words: TripNowWords
    let isStale: Bool
    @Environment(\.tripInk) private var ink

    var body: some View {
        HStack(spacing: 10) {
            TripLineMark(now: now, isStale: isStale)
            // (on the last ride that time stands above already)
            if now.untilText != now.arrival || now.clock != .arrival {
                HStack(spacing: 4) {
                    Text(verbatim: now.arrival).foregroundStyle(ink.quiet)
                    if let late = now.late { Text(verbatim: late).fontWeight(.semibold).foregroundStyle(ink.alert) }
                }
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(words.arrival) \(now.arrival) \(now.late ?? "")"))
            }
        }
        .frame(height: 20)
    }
}

/// As the bar at the top of the app: rides in their colours, dots where they walk or wait, what is behind them pale, and themselves on it.
struct TripLineMark: View {
    let now: TripNow
    let isStale: Bool
    var thick: CGFloat = 6
    @Environment(\.tripInk) private var ink
    @Environment(\.shownAt) private var shownAt
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        GeometryReader { g in
            // (without news they stay where they were last)
            let at = isStale ? now.asOf ?? .now : shownAt ?? .now, here = now.place(now: at) ?? (
                now.start > at ? 0 : 1
            ),
                w = g.size.width, legs = now.legs ?? []
            ZStack(alignment: .leading) {
                ForEach(legs.indices, id: \.self) { n in
                    let a = n == 0 ? 0 : Double(legs[n - 1].to) / 1000, b = Double(legs[n].to) / 1000
                    leg(
                        legs[n],
                        width: max(0, (b - a) * w - (legs[n].color == nil ? 0 : 4)),
                        done: b > a ? min(1, max(0, (here - a) / (b - a))) : 1,
                        side: n == 0 ? .leading : n == legs.count - 1 ? .trailing : .center
                    ).offset(x: a * w + (legs[n].color == nil ? 0 : 2))
                }
                if now.place(now: at) != nil { ball.offset(x: min(w - 7, max(7, here * w)) - 10) }
            }
            .frame(width: w, height: g.size.height, alignment: .leading)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func leg(_ l: TripNow.Leg, width: CGFloat, done: Double, side: Alignment) -> some View {
        if let c = l.color {
            let color = ink.isPlain ? Color.primary : Color(light: c, dark: l.dark ?? c)
            Capsule().fill(color.opacity(0.32)).frame(width: width, height: thick)
                .overlay(alignment: .trailing) { if done < 1 { Capsule().fill(color).frame(width: max(
                    done > 0 ? 0 : thick,
                    width * (1 - done)
                )) } }
        } else {
            let n = max(1, Int((width + (side == .center ? 0 : 3)) / 7))
            HStack(spacing: 3.5) { ForEach(0 ..< n, id: \.self) { k in
                Circle().fill(ink.quiet.opacity(Double(k) + 0.5 < done * Double(n) ? 0.4 : 0.9)).frame(
                    width: 3.5,
                    height: 3.5
                )
            } }.frame(width: width, alignment: side)
        }
    }

    private var ball: some View {
        #if os(watchOS)
            let isCompact = thick <= 4
            let halo: CGFloat = isCompact ? 14 : 20
            let ring: CGFloat = isCompact ? 10 : 13
            let core: CGFloat = isCompact ? 6.5 : 9
            let stroke: CGFloat = isCompact ? 2 : 2.5
        #else
            let halo: CGFloat = 20, ring: CGFloat = 13, core: CGFloat = 9, stroke: CGFloat = 2.5
        #endif
        return ZStack {
            if ink.isPlain { Circle().fill(.primary).frame(width: ring, height: ring) }
            else if isStale { Circle().fill(TripGround.color).frame(
                width: ring,
                height: ring
            ); Circle().strokeBorder(ink.quiet, lineWidth: stroke).frame(width: ring - 1, height: ring - 1) } else {
                if !isDimmed { Circle().fill(Palette.accent.opacity(0.24)).frame(width: halo, height: halo) }
                Circle().fill(.white).frame(width: ring, height: ring)
                Circle().fill(Palette.accent).frame(width: core, height: core)
            }
        }
        .frame(width: 20, height: halo)
    }
}

/// A line's badge, as `LineBadge` in the app.
struct TripBadge: View {
    let badge: TripNow.Badge
    var isCompact = false
    @Environment(\.tripInk) private var ink
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // (in one colour a filled badge would hide its own number)
        let shape = RoundedRectangle(cornerRadius: isCompact ? 5 : 6, style: .continuous), isPlain = ink.isPlain
        let c = LineColor(
            bg: badge.background,
            fg: badge.foreground,
            line: badge.background,
            darkLine: badge.background,
            edge: badge.lightEdge,
            darkEdge: badge.edge
        )
        let edge = LineColors.edge(c, dark: scheme == .dark, strong: contrast == .increased)
        Text(verbatim: badge.label)
            .font(.system(isCompact ? .caption : .subheadline, weight: .semibold))
            .foregroundStyle(isPlain ? Color.primary : Color(hex: badge.foreground))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, isCompact ? 6 : 7)
            .padding(.vertical, isCompact ? 1 : 2)
            .background { if !isPlain { shape.fill(Color(hex: badge.background)) } }
            .overlay {
                if isPlain { shape.strokeBorder(.primary.opacity(0.55), lineWidth: 1) }
                else if let edge { shape.strokeBorder(
                    Color(hex: edge),
                    lineWidth: 1
                ) }
            }
            .accessibilityLabel(Text(verbatim: "\(badge.word) \(badge.label)"))
    }
}
