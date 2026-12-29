import SwiftUI
import WidgetKit

// What all widgets are made of. They are one family with the Live Activity (`TripViews`): where is large at the top left, how long until then large to its right,
// or below it where the widget is small; then with which line; then, grey, what follows. Petrol is the only accent, and no heading names the app.

/// The sizes of the two large things, by the widget's size.
enum WidgetSize {
    static let place = 22.0, clock = 34.0, wide = 27.0
}

extension View {
    /// Draws a widget in the colours it has where iOS shows it, for the moment its picture is for.
    /// - Parameters:
    ///   - at: that moment, by the timetable
    ///   - error: how far the phone's clock is behind it (s)
    func widgetInk(at: Date, error: Double = 0) -> some View {
        modifier(WidgetInk(at: at, error: error))
    }
}

extension View {
    /// A name that is hidden while the iPhone is locked: VoiceOver says what the widget shows.
    func hiddenName(_ isPrivate: Bool = true) -> some View {
        modifier(HiddenName(isPrivate: isPrivate))
    }
}

private struct HiddenName: ViewModifier {
    let isPrivate: Bool
    @Environment(\.redactionReasons) private var reasons
    func body(content: Content) -> some View {
        content.privacySensitive(isPrivate).accessibilityHidden(isPrivate && reasons.contains(.privacy))
    }
}

private struct WidgetInk: ViewModifier {
    let at: Date, error: Double
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.redactionReasons) private var reasons
    #if os(watchOS)
        @Environment(\.isLuminanceReduced) private var isDimmed
    #endif
    func body(content: Content) -> some View {
        #if os(watchOS)
            let isPlain = mode != .fullColor || reasons.contains(.placeholder) || isDimmed
        #else
            let isPlain = mode != .fullColor || reasons.contains(.placeholder)
        #endif
        // (grey bars in place of words are grey altogether: no red platform that nobody knows of yet)
        content.environment(\.tripInk, TripInk(isPlain: isPlain))
            .environment(
                \.shownAt,
                at
            ).environment(\.clockError, error)
            // (a widget's size is fixed: beyond this larger words would only be fewer)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// What is tried one after the other until it fits. (One list for all of it: two in one `ViewThatFits` whose entries have the same ids end the extension.)
private struct Try: Identifiable { var id: Int; var text: String; var size: CGFloat }
private func tries(_ all: [(String, CGFloat)]) -> [Try] {
    all.enumerated().map { Try(
        id: $0.offset,
        text: $0.element.0,
        size: $0.element.1
    ) }
}

/// The same words on two lines of about the same length. (Left to itself a text breaks a word that is too long: "Weyermannsha-us".)
private func halved(_ s: String) -> String? {
    let half = s.count / 2, spaces = s.indices.filter { s[$0] == " " }
    guard let at = spaces.min(by: { abs(s.distance(from: s.startIndex, to: $0) - half) < abs(s.distance(
        from: s.startIndex,
        to: $1
    ) - half) }) else { return nil }
    return s[..<at] + "\n" + s[s.index(after: at)...]
}

/// A name that is never cut: a long one gets smaller, then it has two lines.
struct FittedName: View {
    let name: String
    let size: CGFloat
    /// Where there is room for one line only: "Bern, Weissenbühl" without its town.
    var isOneLine = false

    var body: some View {
        let stop = isOneLine ? name.firstIndex(of: ",")
            .map { name[name.index(after: $0)...].trimmingCharacters(in: .whitespaces) } : nil
        ViewThatFits(in: .horizontal) {
            ForEach(tries(ways(stop))) { t in
                text(t.text, size * t.size).fixedSize()
            }
            if isOneLine { text(stop ?? name, size * 0.77).lineLimit(1).minimumScaleFactor(0.7) } else { text(
                name,
                size * 0.72
            ).lineLimit(2).minimumScaleFactor(0.6).fixedSize(horizontal: false, vertical: true) }
        }
        .multilineTextAlignment(.leading)
        .lineSpacing(-1)
        .accessibilityLabel(Text(verbatim: name))
    }
    /// What is tried, the best first: the name, without its town, on two lines. (Step by step: as one expression it is too much for Xcode 27.2.)
    private func ways(_ stop: String?) -> [(String, CGFloat)] {
        let sizes: [CGFloat] = [1, 0.88, 0.77]
        var out: [(String, CGFloat)] = sizes.map { (name, $0) }
        if let stop, !stop.isEmpty { out += sizes.map { (stop, $0) } }
        if !isOneLine, let two = halved(name) { out += [(two, 0.72), (two, 0.64)] }
        return out
    }
    private func text(_ s: String, _ size: CGFloat) -> some View {
        Text(verbatim: s).font(.system(
            size: size,
            weight: .bold
        ))
    }
}

/// One line of small words: smaller where it is too long, then without what stands after a comma or in brackets, or on two lines, and only then cut.
struct FittedLine: View {
    let text: String
    var size: CGFloat
    var weight = Font.Weight.regular
    /// There is room for two.
    var isTall = false
    /// It grows with the letters of the iPhone. (Not on the Lock Screen, where the words beside it do not.)
    var grows = true
    @ScaledMetric(relativeTo: .subheadline) private var scale = 1.0

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(tries([1, 0.93, 0.86].map { (text, $0) } + (isTall ? halved(text).map { s in [0.8, 0.74].map { (
                s,
                $0
            ) } } ?? [0.8, 0.74, 0.68, 0.62].map { (text, $0) } : short
                .map { s in [1, 0.86].map { (s, $0) } } ?? [])))
            { t in line(
                t.text,
                t.size
            ).fixedSize() }
            // (a word that is still too long would be broken; that makes a third line, so both get smaller until there are two)
            if isTall { line(halved(text) ?? text, 0.74).lineLimit(halved(text) == nil ? 1 : 2).minimumScaleFactor(0.6)
            } else { line(
                text,
                0.86
            ).minimumScaleFactor(0.85) }
        }
        .lineLimit(isTall ? 2 : 1)
        .multilineTextAlignment(.leading)
        .accessibilityLabel(Text(verbatim: text))
    }
    private func line(_ s: String, _ k: Double) -> some View {
        Text(verbatim: s).font(.system(
            size: size * k * (grows ? scale : 1),
            weight: weight
        ))
    }
    private var short: String? {
        text.firstIndex { $0 == "," || $0 == "(" }.map { text[..<$0].trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.count < 3 ? nil : $0 }
    }
}

/// How long until then, or the time itself where that is an hour or more. It runs by itself.
struct WidgetClock: View {
    let until: Date
    let words: OutsideWords
    let size: CGFloat
    var weight = Font.Weight.semibold
    @Environment(\.shownAt) private var shownAt
    @Environment(\.clockError) private var error

    var body: some View {
        let at = shownAt ?? .now, s = until.timeIntervalSince(at)
        Group {
            if s >= TripNow.countsS { number(OutsideClock.hm(until)) } else if s > 0 { MinutesClock(
                range: at.addingTimeInterval(-error) ... until.addingTimeInterval(-error),
                unit: words.minutes,
                size: size,
                weight: weight
            ) } else {
                HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
                    number("0"); Text(verbatim: words.minutes).font(.system(
                        size: size * 0.57,
                        weight: weight
                    )).fixedSize()
                }.environment(\.layoutDirection, .leftToRight)
            }
        }
        .accessibilityHidden(true) // (the time is said with the line)
    }
    private func number(_ s: String) -> some View {
        Text(verbatim: s).font(.system(size: size, weight: weight))
            .monospacedDigit().lineLimit(1)
            .minimumScaleFactor(0.75)
    } // ("17:49" beside a platform is wider than the small widget)

    /// When it has to be drawn again before `until`: from the time to the minutes, and from two digits to one, which begin at the left like every other word.
    static func turns(_ until: Double) -> [Double] {
        [until - TripNow.countsS + 1, until - 599]
    }
}

/// How long until then at the start, at the end the platform: a long one ("41/42", "5E-H") gets smaller where both have no room.
struct ClockAndSign<Clock: View>: View {
    let sign: String?
    var isChanged = false
    @ViewBuilder let clock: Clock

    var body: some View {
        if let sign, sign.count > 2 {
            ViewThatFits(in: .horizontal) {
                row(sign, 18)
                row(sign, 14)
                row(sign, 11.5)
            }
        } else if let sign { row(sign, 24) // (it keeps its size; the clock gives way, as it can)
        } else {
            HStack(spacing: 6) { clock; Spacer(minLength: 0) }
        }
    }
    private func row(_ sign: String, _ size: Double) -> some View {
        HStack(spacing: 6) {
            clock
            Spacer(minLength: 0)
            TripSign(sign: sign, size: size, isChanged: isChanged)
        }
    }
}

/// In place of the times, where there are none: what to do about it.
struct WidgetSays: View {
    let text: String
    @Environment(\.tripInk) private var ink
    @ScaledMetric(relativeTo: .subheadline) private var size = 15.0

    /// How much smaller it may get, to be read to its end in the small widget: with large letters more, for they have further to go.
    static func least(_ size: Double) -> Double {
        11.25 / max(15, size)
    }

    var body: some View {
        Text(verbatim: text).font(.subheadline).foregroundStyle(ink.quiet).minimumScaleFactor(Self.least(size)).frame(
            maxWidth: .infinity,
            alignment: .leading
        )
    }
}
