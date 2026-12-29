import SwiftUI

/// When the Now page is drawn again by itself: as the app's clock passes a minute, where every countdown steps, and when something has gone.
/// In between it stands still, for the battery.
nonisolated struct MinuteTicks: TimelineSchedule {
    /// Not on show: it stays as it is.
    var isOn = true
    /// The app's clock less the phone's (`AppClock.offset`), as a simulated time has its own minutes.
    var offset = 0.0
    /// When something on show goes, by the app's clock.
    var goes: [Date] = []

    /// So long after the minute, so that the whole of it has passed (seconds).
    static let after = 0.05

    func entries(from start: Date, mode: TimelineScheduleMode) -> UnfoldFirstSequence<Date> {
        sequence(first: start) { isOn ? next(after: $0) : nil }
    }

    func next(after phone: Date) -> Date {
        let t = phone
            .timeIntervalSince1970 + offset + 0.01 // (a tick is not its own next one, however its time was rounded)
        let minute = (((t - Self.after) / 60).rounded(.down) + 1) * 60
        let next = goes.map(\.timeIntervalSince1970).filter { $0 + Self.after > t && $0 < minute }.min() ?? minute
        return Date(timeIntervalSince1970: max(next + Self.after, t) - offset)
    }

    /// The app's time to draw a tick for. (A picture can be drawn a little before its moment, and again long after it.)
    static func now(_ tick: Date, offset: Double, clock: Date) -> Date {
        max(tick.addingTimeInterval(offset), clock)
    }
}

/// Draws its content at `MinuteTicks`, with the app's time.
struct MinuteView<Content: View>: View {
    let isOn: Bool
    var goes: [Date] = []
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        let offset = AppClock.shared.offset
        TimelineView(MinuteTicks(isOn: isOn, offset: offset, goes: goes)) { content(MinuteTicks.now(
            $0.date,
            offset: offset,
            clock: AppClock.now
        )) }
    }
}
