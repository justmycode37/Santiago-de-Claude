import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The followed journey on the Lock Screen, in StandBy, in the Dynamic Island and on the watch: what to do now, a clock that runs down to
/// the departure or the arrival by itself, and when they are there.
struct TripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripActivityAttributes.self) { context in
            TripBanner(now: context.state, words: context.attributes.words, isStale: context.isStale)
        } dynamicIsland: { context in
            let now = context.state, words = context.attributes.words
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { StepTile(now: now, side: 46).padding(.leading, 4).padding(.top, 2) }
                DynamicIslandExpandedRegion(.trailing) { Countdown(now: now, words: words).font(.title2.bold()).frame(maxWidth: 84, minHeight: 46, alignment: .trailing).padding(.trailing, 4) }
                DynamicIslandExpandedRegion(.center) { StepWords(now: now, isStale: context.isStale, words: words).frame(maxWidth: .infinity, alignment: .leading) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        TripLine(now: now)
                        TripFoot(now: now, words: words)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                }
            } compactLeading: {
                if let badge = now.badge, now.tone != .walk { LineMark(badge: badge, compact: true) } else { Image(systemName: now.symbol).foregroundStyle(now.tone.ink) }
            } compactTrailing: {
                Countdown(now: now, words: words, isShort: true).font(.subheadline.bold()).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: now.symbol).foregroundStyle(now.tone.ink)
            }
            .keylineTint(now.tone.ink)
        }
        .supplementalActivityFamilies([.small])
    }
}

/// The banner on the Lock Screen (at most 160 points high); smaller on the watch.
private struct TripBanner: View {
    let now: TripNow
    let words: TripNowWords
    let isStale: Bool

    @Environment(\.activityFamily) private var family

    var body: some View {
        Group {
            if family == .small {
                HStack(spacing: 8) {
                    StepTile(now: now, side: 32)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: now.title).font(.headline).lineLimit(2).minimumScaleFactor(0.7)
                        Countdown(now: now, words: words).font(.subheadline.bold()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
            } else {
                VStack(spacing: 9) {
                    HStack(alignment: .top, spacing: 12) {
                        StepTile(now: now, side: 46)
                        StepWords(now: now, isStale: isStale, words: words).frame(maxWidth: .infinity, alignment: .leading)
                        Countdown(now: now, words: words).font(.title.bold()).frame(maxWidth: 92, alignment: .trailing)
                    }
                    TripLine(now: now)
                    TripFoot(now: now, words: words)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // (its height is fixed by the system)
        .activityBackgroundTint(now.tone == .trouble ? Palette.rose.opacity(0.35) : now.tone == .getOff ? Palette.tang.opacity(0.35) : nil)
        .activitySystemActionForegroundColor(.primary)
    }
}

/// The sign of the step on its colour: sun on foot, the line's own on board, tang to get off, rose where something is wrong.
private struct StepTile: View {
    let now: TripNow
    let side: CGFloat

    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        Image(systemName: now.symbol)
            .font(.system(size: side * 0.46, weight: .semibold))
            .foregroundStyle(isDimmed ? AnyShapeStyle(now.tone.ink) : AnyShapeStyle(sign))
            .frame(width: side, height: side)
            .background(ground.opacity(isDimmed ? 0.25 : 1), in: RoundedRectangle(cornerRadius: side * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }

    private var ground: Color { now.tone == .ride ? now.badge.map { Color(hex: $0.background) } ?? Palette.accent : now.tone.ground }
    private var sign: Color { now.tone == .ride ? now.badge.map { Color(hex: $0.foreground) } ?? .white : now.tone.sign }
}

private struct StepWords: View {
    let now: TripNow
    let isStale: Bool
    let words: TripNowWords

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: [now.distance, now.title].compactMap { $0 }.joined(separator: " · ")).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            if isStale { Label { Text(verbatim: words.stale) } icon: { Image(systemName: "clock.arrow.circlepath") }.font(.subheadline).foregroundStyle(.secondary) }
            else {
                HStack(spacing: 6) {
                    if let badge = now.badge { LineMark(badge: badge) }
                    if let detail = now.detail { Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
                }
                if let line = now.warning ?? now.next {
                    Text(verbatim: line).font(.subheadline.weight(now.warning == nil ? .regular : .semibold)).foregroundStyle(now.warning == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.alert))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
        }
    }
}

/// Minutes and seconds in the last hour, before that the time itself.
private struct Countdown: View {
    let now: TripNow
    let words: TripNowWords
    var isShort = false

    var body: some View {
        Group {
            if let until = now.until, now.counts(now: .now) {
                Text(timerInterval: Date.now...until, countsDown: true)
            } else if let t = now.untilText ?? (isShort ? now.arrival : nil) { Text(verbatim: t) }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .foregroundStyle(now.tone == .trouble ? Palette.alert : .primary)
    }
}

/// How far along the trip is by the clock; it goes on without the app.
private struct TripLine: View {
    let now: TripNow

    var body: some View {
        ProgressView(timerInterval: now.start...max(now.start, now.end), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            .tint(now.tone == .ride ? now.badge.map { Color(hex: $0.background) } ?? Palette.accentInk : now.tone.ink)
            .accessibilityHidden(true)
    }
}

private struct TripFoot: View {
    let now: TripNow
    let words: TripNowWords

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(verbatim: now.arrival).fontWeight(.bold).monospacedDigit()
                    if let late = now.late { Text(verbatim: late).fontWeight(.semibold).foregroundStyle(Palette.alert) }
                }
                Text(verbatim: words.destination).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.subheadline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [words.arrival, now.arrival, now.late, words.destination].compactMap { $0 }.joined(separator: " ")))
            Spacer(minLength: 4)
            if now.tone != .arrived { Button(intent: NextStepIntent()) { Label { Text(verbatim: words.next) } icon: { Image(systemName: "chevron.right") } }.tint(.secondary) }
            Button(intent: EndTripIntent()) { Label { Text(verbatim: words.end) } icon: { Image(systemName: "xmark") } }.tint(Palette.rose)
        }
        .labelStyle(.titleOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .font(.subheadline.weight(.semibold))
    }
}

/// A line's badge, as `LineBadge` in the app.
struct LineMark: View {
    let badge: TripNow.Badge
    var compact = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(verbatim: badge.label)
            .font(.system(compact ? .caption : .subheadline, weight: .bold))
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

extension TripNow.Tone {
    var ground: Color {
        switch self {
        case .walk: Palette.sun
        case .ride, .arrived: Palette.accent
        case .getOff: Palette.tang
        case .trouble: Palette.rose
        }
    }
    var sign: Color {
        switch self {
        case .walk, .getOff: Color(hex: 0x1D2B45)
        default: .white
        }
    }
    /// As a sign by itself, on black.
    var ink: Color {
        switch self {
        case .walk: Palette.sun
        case .ride, .arrived: Palette.accentInk
        case .getOff: Palette.tang
        case .trouble: Palette.alert
        }
    }
}

// MARK: - Previews

private extension TripNow {
    static let ic = Badge(label: "IC 1", symbol: "tram.fill", word: "Train", background: 0xC55A82, foreground: 0x000000)
    static let bus = Badge(label: "12", symbol: "bus.fill", word: "Bus", background: 0x344D77, foreground: 0xFFFFFF)
    static func at(_ m: Double) -> Date { .now.addingTimeInterval(m * 60) }
    static var walk: TripNow {
        .init(tone: .walk, symbol: "figure.walk", title: "Walk to Platform 8", distance: "120 m", badge: ic, detail: "to St. Gallen", until: at(4), untilText: "12:31", start: at(-3), end: at(60), arrival: "13:27")
    }
    static var ride: TripNow {
        .init(tone: .ride, symbol: "tram.fill", title: "Get off at Olten", badge: ic, detail: "3 stops · Next stop Burgdorf", until: at(22), untilText: "12:57", start: at(-20), end: at(40), arrival: "13:27", late: "+2 min")
    }
    static var getOff: TripNow {
        .init(tone: .getOff, symbol: "figure.walk.departure", title: "Get off at Zytglogge", badge: bus, detail: "Next stop", next: "Change to IC 1 at Platform 7, 13:05", until: at(1), untilText: "12:58", start: at(-20), end: at(40), arrival: "13:27")
    }
    static var trouble: TripNow {
        .init(tone: .trouble, symbol: "exclamationmark.triangle.fill", title: "Not enough time to change at Olten", badge: ic, detail: "It leaves at 13:02", start: at(-20), end: at(40), arrival: "13:27")
    }
    static var arrived: TripNow { .init(tone: .arrived, symbol: "flag.checkered", title: "You have arrived", start: at(-60), end: at(0), arrival: "13:27") }
}
private let previewWords = TripActivityAttributes(words: .init(destination: "Zürich HB", next: "Next", end: "End", stale: "Not updated for a while", arrival: "Arrival"))

#Preview("Lock Screen", as: .content, using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride; TripNow.getOff; TripNow.trouble; TripNow.arrived }
#Preview("Expanded", as: .dynamicIsland(.expanded), using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride; TripNow.getOff; TripNow.trouble }
#Preview("Compact", as: .dynamicIsland(.compact), using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride; TripNow.getOff; TripNow.trouble }
#Preview("Minimal", as: .dynamicIsland(.minimal), using: previewWords) { TripLiveActivity() } contentStates: { TripNow.walk; TripNow.ride }
