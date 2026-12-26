import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The followed journey on the Lock Screen, in StandBy, in the Dynamic Island and on the watch: what to do now, a clock that runs down to
/// the departure or the arrival by itself, and when they are there. Black and white, the sign and the bar in the accent, the line in its own
/// colour, red for what is wrong or late, orange for little time.
struct TripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripActivityAttributes.self) { context in
            TripBanner(now: context.state, words: context.attributes.words, isStale: context.isStale)
        } dynamicIsland: { context in
            let now = context.state, words = context.attributes.words
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { StepSign(now: now, size: 24).padding(.leading, 6).padding(.top, 4) }
                DynamicIslandExpandedRegion(.trailing) { Countdown(now: now).font(.title2.weight(.semibold)).frame(maxWidth: 84, alignment: .trailing).padding(.trailing, 6).padding(.top, 2) }
                DynamicIslandExpandedRegion(.center) { StepWords(now: now, isStale: context.isStale, words: words).frame(maxWidth: .infinity, alignment: .leading) }
                DynamicIslandExpandedRegion(.bottom) { TripFoot(now: now, words: words).padding(.horizontal, 6).padding(.top, 6) }
            } compactLeading: {
                if let badge = now.badge, now.tone != .walk, now.tone != .trouble { LineMark(badge: badge, isCompact: true) } else { StepSign(now: now, size: 15) }
            } compactTrailing: {
                Countdown(now: now, isShort: true).font(.subheadline.weight(.semibold)).frame(maxWidth: 52)
            } minimal: {
                StepSign(now: now, size: 14)
            }
        }
        .supplementalActivityFamilies([.small])
    }
}

/// The banner on the Lock Screen (at most 160 points high); smaller on the watch.
struct TripBanner: View {
    let now: TripNow
    let words: TripNowWords
    let isStale: Bool

    @Environment(\.activityFamily) private var family

    var body: some View {
        Group {
            if family == .small {
                HStack(spacing: 8) {
                    StepSign(now: now, size: 20)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: words.line(now.title)).font(.headline).lineLimit(2).minimumScaleFactor(0.7)
                        Countdown(now: now).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
            } else {
                VStack(spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        StepSign(now: now, size: 24)
                        StepWords(now: now, isStale: isStale, words: words).frame(maxWidth: .infinity, alignment: .leading)
                        Countdown(now: now).font(.title2.weight(.semibold)).frame(maxWidth: 88, alignment: .trailing)
                    }
                    TripFoot(now: now, words: words)
                }
                .padding(16)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // (its height is fixed by the system)
        .activitySystemActionForegroundColor(.primary)
    }
}

/// The step's sign by itself; red where something is wrong.
private struct StepSign: View {
    let now: TripNow
    let size: CGFloat

    var body: some View {
        Image(systemName: now.symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(now.tone == .trouble ? Palette.alert : Palette.accentInk)
            .frame(minWidth: size * 1.2)
            .accessibilityHidden(true)
    }
}

private struct StepWords: View {
    let now: TripNow
    let isStale: Bool
    let words: TripNowWords

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: words.line([now.distance, now.title].compactMap { $0 }.joined(separator: " · "))).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            if isStale { line(words.stale) } else {
                if now.badge != nil || now.detail != nil {
                    HStack(spacing: 6) {
                        if let badge = now.badge { LineMark(badge: badge) }
                        if let detail = now.detail { line(detail) }
                    }
                }
                if let warning = now.warning { line(warning, color: now.warningLevel == .late ? Palette.alert : Palette.warn) } else if let next = now.next { line(next) }
            }
        }
    }

    private func line(_ s: String, color: Color? = nil) -> some View {
        Text(verbatim: words.line(s)).font(.subheadline).foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary)).lineLimit(1).minimumScaleFactor(0.8)
    }
}

/// Minutes and seconds in the last hour, before that the time itself.
private struct Countdown: View {
    let now: TripNow
    var isShort = false

    var body: some View {
        Group {
            if let left = now.countdown(now: .now) {
                Text(timerInterval: left, countsDown: true)
            } else if let t = now.untilText ?? (isShort ? now.arrival : nil) { Text(verbatim: t) }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

/// When they are there and how far along the trip is by the clock, which goes on without the app; a look ahead and the end.
private struct TripFoot: View {
    let now: TripNow
    let words: TripNowWords

    var body: some View {
        VStack(spacing: 10) {
            ProgressView(timerInterval: now.start...max(now.start, now.end), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(Palette.accent)
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text(verbatim: now.arrival).fontWeight(.semibold).monospacedDigit()
                    if let late = now.late { Text(verbatim: late).foregroundStyle(Palette.alert) }
                    Text(verbatim: words.destination).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.subheadline)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: [words.arrival, now.arrival, now.late.map(SignedNumber.spoken), words.destination].compactMap { $0 }.joined(separator: " ")))
                Spacer(minLength: 4)
                Group {
                    if now.tone != .arrived { Button(intent: NextStepIntent()) { Text(verbatim: words.next) } }
                    Button(intent: EndTripIntent()) { Text(verbatim: words.end) }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.secondary)
                .foregroundStyle(.primary)
                .font(.subheadline)
            }
        }
    }
}

/// A line's badge, as `LineBadge` in the app.
struct LineMark: View {
    let badge: TripNow.Badge
    var isCompact = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(verbatim: badge.label)
            .font(.system(isCompact ? .caption : .subheadline, weight: .bold))
            .foregroundStyle(Color(hex: badge.foreground))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color(hex: badge.background), in: shape)
            .overlay { if let edge = badge.edge { shape.strokeBorder(Color(hex: edge), lineWidth: 1) } }
            .accessibilityLabel(Text(verbatim: "\(badge.word) \(badge.label)"))
    }
}

// MARK: - Previews

private extension TripNow {
    static let ic = Badge(label: "IC 1", symbol: "tram.fill", word: "Train", background: 0xC55A82, foreground: 0x000000)
    static let bus = Badge(label: "12", symbol: "bus.fill", word: "Bus", background: 0x344D77, foreground: 0xFFFFFF)
    static func at(_ m: Double) -> Date { .now.addingTimeInterval(m * 60) }
    static var walk: TripNow {
        .init(tone: .walk, symbol: "figure.walk", title: "Walk to Platform 8", distance: "120 m", badge: ic, detail: "to St. Gallen", warning: "Hurry: less than 1 min to spare", warningLevel: .tight, until: at(4), untilText: "12:31", start: at(-3), end: at(60), arrival: "13:27")
    }
    static var ride: TripNow {
        .init(tone: .ride, symbol: "tram.fill", title: "Get off at Olten", badge: ic, detail: "3 stops · Next stop Burgdorf", until: at(22), untilText: "12:57", start: at(-20), end: at(40), arrival: "13:27", late: "+2 min")
    }
    static var getOff: TripNow {
        .init(tone: .getOff, symbol: "figure.walk.departure", title: "Get off at Zytglogge", badge: bus, detail: "Next stop", next: "Change to IC 1 at Platform 7, 13:05", until: at(1), untilText: "12:58", start: at(-20), end: at(40), arrival: "13:27")
    }
    static var trouble: TripNow {
        .init(tone: .trouble, symbol: "exclamationmark.triangle", title: "Not enough time to change at Olten", badge: ic, detail: "It leaves at 13:02", start: at(-20), end: at(40), arrival: "13:27")
    }
    static var arrived: TripNow { .init(tone: .arrived, symbol: "flag.checkered", title: "You have arrived", start: at(-60), end: at(0), arrival: "13:27") }
}
private let previewWords = TripActivityAttributes(words: .init(destination: "Zürich HB", next: "Next", end: "End", stale: "Not updated for a while", arrival: "Arrival"))

#Preview("Lock Screen", as: .content, using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride; TripNow.getOff; TripNow.trouble; TripNow.arrived }
#Preview("Expanded", as: .dynamicIsland(.expanded), using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride; TripNow.getOff; TripNow.trouble }
#Preview("Compact", as: .dynamicIsland(.compact), using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride; TripNow.getOff; TripNow.trouble }
#Preview("Minimal", as: .dynamicIsland(.minimal), using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride }
