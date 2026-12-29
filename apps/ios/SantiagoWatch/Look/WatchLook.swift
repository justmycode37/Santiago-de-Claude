import SwiftUI
import WatchKit

// What the pages of the watch have in common (docs/watch.md, "The look"): black ground, words and numbers without boxes, the lines' own colours, petrol for what
// can be tapped. The large things go with the width of the watch, the small ones with the size of text somebody has chosen.

enum WatchSize {
    /// Drawn for 42 mm, 187 points wide.
    static let k = WKInterfaceDevice.current().screenBounds.width / 187
    /// From the edge of the screen to the words.
    static let side = 10 * k
}

/// "12 min", stepping with the clock at the top; an hour and more before it the time itself.
struct Minutes: View {
    /// `time`: always the time itself; `length`: how long something takes, not until when.
    private enum What { case left, time, length }
    private var what = What.left
    let until: Double
    let now: Double
    let unit: String
    let size: CGFloat
    /// The time itself, where it is not `until`: what the trip says counts by the watch's clock, which may be off, and names the timetable's.
    private var time: String?
    private let weight = Font.Weight.semibold

    /// "14:05", also once that is over.
    init(at time: Double, size: CGFloat) {
        (what, until, now, unit, self.size) = (.time, time, time, "", size)
    }
    /// "14 min" on foot.
    init(lasting minutes: Int, words: OutsideWords, size: CGFloat) {
        (what, until, now, unit, self.size) = (.length, Double(minutes) * 60, 0, words.minutes, size)
    }
    init(until: Double, now: Double, unit: String, size: CGFloat, time: String? = nil) {
        (self.until, self.now, self.unit, self.size, self.time) = (until, now, unit, size, time)
    }
    init(until: Double, now: Double, words: OutsideWords, size: CGFloat) {
        self.init(
            until: until,
            now: now,
            unit: words.minutes,
            size: size
        )
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
            if what == .length || (what == .left && WatchMinutes.counts(until, now)) {
                number("\(WatchMinutes.left(until, now))")
                Text(verbatim: unit).font(.system(size: max(12, size * 0.57), weight: weight))
            } else { number(clock) }
        }
        .lineLimit(1)
        .fixedSize()
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: what == .length ? "\(WatchMinutes.left(until, now)) \(unit)" : clock))
    }
    private var clock: String { time ?? OutsideClock.hm(Date(timeIntervalSince1970: until)) }
    private func number(_ s: String) -> some View {
        Text(verbatim: s).font(.system(size: size, weight: weight)).monospacedDigit()
    }
}

/// What the large time beside it is the time of: "Leaves" over "14:32 +3".
struct TimeNote: View {
    var label: String?
    var time: String?
    var late: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if let label { Text(verbatim: label).font(.footnote).foregroundStyle(Palette.small).minimumScaleFactor(0.7)
            }
            HStack(spacing: 4) {
                if let time { Text(verbatim: time) }
                if let late { Text(verbatim: late).fontWeight(.semibold).foregroundStyle(Palette.alert) }
            }
            .font(.callout).monospacedDigit().fixedSize()
        }
        .lineLimit(1)
    }
}

/// "🚶 4 min": how far a stop is.
struct WalkNote: View {
    let minutes: Int
    let words: OutsideWords
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "figure.walk")
            Text(verbatim: "\(minutes) \(words.minutes)").monospacedDigit()
        }
        .font(.footnote).foregroundStyle(Palette.small).lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(words.walk) \(minutes) \(words.minutes)"))
    }
}

/// "+3": how late it is, in red.
struct Late: View {
    let minutes: Int
    @Environment(\.layoutDirection) private var direction
    var body: some View {
        if minutes > 0 {
            Text(verbatim: SignedNumber.text(minutes, isRightToLeft: direction == .rightToLeft))
                .fontWeight(.semibold).monospacedDigit().foregroundStyle(Palette.alert).lineLimit(1).fixedSize()
        }
    }
}

/// The lines of a journey beside each other, one after the other in the next row where there are many.
struct LineBadges: View {
    let journey: OutsideJourney
    let words: OutsideWords
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        if journey.isOnFoot {
            HStack(spacing: 5) {
                Image(systemName: "figure.walk").accessibilityHidden(true)
                Text(verbatim: LineOrder.line(
                    "\(words.walk) · \(journey.walkMin) \(words.minutes)",
                    isRightToLeft: direction == .rightToLeft
                ))
            }
            .font(.callout).foregroundStyle(Palette.small)
        } else {
            let rides = journey.rides
            ViewThatFits(in: .horizontal) {
                row(rides, spacing: 5)
                row(rides, spacing: 3)
                VStack(alignment: .leading, spacing: 4) {
                    row(Array(rides.prefix(3)), spacing: 4)
                    row(Array(rides.dropFirst(3)), spacing: 4)
                }
            }
        }
    }
    private func row(_ rides: [OutsideJourney.Ride], spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(Array(rides.enumerated()), id: \.offset) { _, r in
                TripBadge(badge: r.badge(words), isCompact: true).opacity(r.off == nil ? 1 : 0.5)
            }
        }
        .fixedSize()
    }
}

/// "No connection · as of 14:05"; where that has no room only since when.
struct Age: View {
    let status: String
    let short: String

    init(_ status: String, at: Double?, _ words: OutsideWords) {
        self.status = status
        short = at.map { OutsideWords.fill(words.asOf, OutsideClock.hm(Date(timeIntervalSince1970: $0))) } ?? status
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: status).fixedSize()
            Text(verbatim: short).fixedSize()
            Text(verbatim: short).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote).foregroundStyle(Palette.small)
        .accessibilityLabel(Text(verbatim: status))
    }
}

/// A quiet sentence in place of rows, or under them.
struct Says: View {
    let text: String
    var symbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.title3).foregroundStyle(Palette.small).accessibilityHidden(true)
            }
            Text(verbatim: text).font(.footnote).foregroundStyle(Palette.small)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The one filled button of a page.
struct MainButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.body.weight(.semibold)).accessibilityHidden(true) }
                Text(verbatim: title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(isDimmed ? Palette.accent : Palette.onAccent)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(isDimmed ? .clear : Palette.accent)
    }
}

/// Has the iPhone open what is on the page: only for what it knows too. It says so there with a notification, now or once it is near.
struct PhoneButton: View {
    let link: OutsideLink
    @Environment(WatchModel.self) private var model
    @State private var isTold = false

    var body: some View {
        Button {
            if !model.phone.ask(.open(link)) { model.phone.leave(.open(link)) }
            WKInterfaceDevice.current().play(.success)
            isTold = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isTold ? "checkmark" : "iphone").accessibilityHidden(true)
                Text(verbatim: model.watchWords.onPhone).lineLimit(2).minimumScaleFactor(0.8)
            }
            .font(.callout).frame(maxWidth: .infinity)
        }
        .tint(nil)
        .disabled(isTold)
    }
}

extension View {
    /// A row of ours in a list: without the grey ground of the system's, held apart by room.
    func plainRow(top: CGFloat = 5, bottom: CGFloat = 5) -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: top, leading: WatchSize.side, bottom: bottom, trailing: WatchSize.side))
    }
}

/// When a page is drawn again by itself: with each minute of the clock, and when something on it turns.
struct WatchTicks: TimelineSchedule {
    var turns: [Double] = []
    var error = 0.0

    func entries(from start: Date, mode: TimelineScheduleMode) -> UnfoldFirstSequence<Date> {
        sequence(first: start) { d in
            let t = d.timeIntervalSince1970 + error + 0.01, minute = ((t / 60).rounded(.down) + 1) * 60
            return Date(timeIntervalSince1970: (turns.filter { $0 > t && $0 < minute }.min() ?? minute) - error)
        }
    }
}

/// Its content with the time it is drawn for (Unix seconds).
struct Ticking<Content: View>: View {
    var turns: [Double] = []
    /// How far the watch's clock is behind the one of what is on the page (`WatchModel.clockError`): both times here are by that one.
    var error = 0.0
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.isLuminanceReduced) private var isDimmed
    var body: some View {
        TimelineView(WatchTicks(turns: turns, error: error)) { at in
            // (what runs by itself begins at the tick: a hundredth of a second after "10:00" it would have room for one digit only, a second too soon)
            content(max(at.date, .now).timeIntervalSince1970 + error).environment(\.shownAt, at.date).environment(
                \.isLuminanceReduced,
                isDimmed
            )
        }
    }
}
