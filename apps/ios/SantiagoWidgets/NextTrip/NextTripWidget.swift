#if os(watchOS)
    import RelevanceKit
#endif
import SwiftUI
import WidgetKit

/// The journey that is followed, else the next of those you saved: when to set out, from which platform, and on the way what comes next (docs/outside.md).
struct NextTripWidget: Widget {
    static let kind = OutsideKind.nextTrip

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NextTripTimeline()) { NextTripView(entry: $0) }
            .configurationDisplayName("Next trip")
            .description("The next journey you saved: when to leave, and on the way what comes next.")
            .supportedFamilies(.trip)
    }
}

nonisolated extension [WidgetFamily] {
    /// The sizes there are where it runs: on the watch those of its faces and of the Smart Stack.
    #if os(watchOS)
        static let trip: [WidgetFamily] = [
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline
        ]
    #else
        static let trip: [WidgetFamily] = [
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline
        ]
    #endif
}

struct NextTripEntry: TimelineEntry {
    /// When iOS shows it, by the phone's clock.
    var date: Date
    /// The same moment by the timetable.
    var now: Date
    var shown: TripShown
    /// The iPhone has not been unlocked since its restart: grey bars, not "nothing saved".
    var isLocked = false
    #if os(watchOS)
        var relevance: TimelineEntryRelevance?
    #endif
}

struct NextTripTimeline: TimelineProvider {
    private var store: OutsideStore { .shared }
    private var now: Double { Date.now.timeIntervalSince1970 + store.clockError }

    #if os(watchOS)
        /// (the followed trip as the watch app says it, `WatchFaceTrips`)
        private func entry(
            _ trips: WatchFaceTrips,
            _ texts: WatchTexts,
            now: Double,
            isLast: Bool = false,
            isLocked: Bool = false
        ) -> NextTripEntry {
            let score = WatchRelevance.tripScore(
                of: trips.all,
                watchTrips: store.watchTrips,
                now: now,
                isLast: isLast,
                isLocked: isLocked
            )
            return NextTripEntry(
                date: Date(timeIntervalSince1970: now - store.clockError),
                now: Date(timeIntervalSince1970: now),
                shown: TripShown(trips, texts, now: now, isLast: isLast),
                isLocked: isLocked,
                relevance: score.map { TimelineEntryRelevance(score: $0.score, duration: $0.duration) }
            )
        }
    #else
        private func entry(
            _ all: [OutsideJourney],
            _ state: OutsideState,
            now: Double,
            isLast: Bool = false,
            isLocked: Bool = false
        ) -> NextTripEntry {
            NextTripEntry(
                date: Date(timeIntervalSince1970: now - store.clockError),
                now: Date(timeIntervalSince1970: now),
                shown: TripShown(all, words: state.words, isRightToLeft: state.isRightToLeft, now: now, isLast: isLast),
                isLocked: isLocked
            )
        }
    #endif
    private func sample(isLocked: Bool = false) -> NextTripEntry {
        let now = now
        #if os(watchOS)
            var e = entry(WatchFaceTrips([.sample(now: now)], now: now), store.faceTexts, now: now, isLocked: isLocked)
        #else
            var e = entry([.sample(now: now)], store.state, now: now, isLocked: isLocked)
        #endif
        if isLocked { e.shown.link = nil }
        return e
    }

    func placeholder(in context: Context) -> NextTripEntry {
        sample()
    }

    /// (in the gallery one that is made up; a widget that is placed never has that)
    func getSnapshot(in context: Context, completion: @escaping @Sendable (NextTripEntry) -> Void) {
        if context.isPreview || !store.isOpen { return completion(sample(isLocked: !context.isPreview)) }
        #if os(watchOS)
            let now = now
            completion(entry(store.faceTrips(now: now), store.faceTexts, now: now))
        #else
            let heard = store.heard
            completion(entry(store.journeys.map { $0.with(heard[$0.id]) }, store.state, now: now))
        #endif
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<NextTripEntry>) -> Void) {
        guard store.isOpen else { return completion(Timeline(
            entries: [sample(isLocked: true)],
            policy: .after(.now.addingTimeInterval(OutsideStore.lockedS))
        )) }
        Task {
            #if os(watchOS)
                let store = OutsideStore.shared, asked = self.now
                let heard = await WatchFaceLine.open { send in await OutsideTrip.ask(store, now: asked, send: send) }
                // (saved, removed or ended in the app while it asked, which may have taken long: what is there now)
                let then = self.now, trips = store.faceTrips(now: then), texts = store.faceTexts,
                    dates = trips.dates(from: then)
                let ask = OutsideJourney.nextAsk(of: trips.all, heard: heard, now: then)
                let entries = dates.enumerated().map { i, d in
                    entry(trips, texts, now: d, isLast: i > 0 && i == dates.count - 1)
                }
            #else
                let store = OutsideStore.shared, state = store.state, now = now
                let heard = await OutsideTrip.ask(store, now: now)
                // (saved, removed or ended in the app while it asked: what is there now)
                let all = store.journeys.map { $0.with(heard[$0.id]) }, dates = OutsideJourney.dates(of: all, from: now)
                let ask = OutsideJourney.nextAsk(of: all, heard: heard, now: now)
                let entries = dates.enumerated()
                    .map { entry(all, state, now: $1, isLast: $0 > 0 && $0 == dates.count - 1) }
            #endif
            completion(Timeline(
                entries: entries,
                policy: ask.map { .after(Date(timeIntervalSince1970: $0 - store.clockError)) } ?? .never
            ))
        }
    }

    #if os(watchOS)
        /// Surfaces Next trip in the Smart Stack from before leaving until arrival, followed trip first.
        func relevance() async -> WidgetRelevance<Void> {
            guard store.isOpen else { return WidgetRelevance([]) }
            let now = now
            let windows = WatchRelevance.tripWindows(
                of: store.faceTrips(now: now).all,
                watchTrips: store.watchTrips,
                now: now,
                clockError: store.clockError
            )
            let attributes = windows.map { w in
                WidgetRelevanceAttribute(
                    context: .date(
                        range: Date(timeIntervalSince1970: w.start) ... Date(timeIntervalSince1970: w.end),
                        kind: .scheduled
                    )
                )
            }
            return WidgetRelevance(attributes)
        }
    #endif
}

struct NextTripView: View {
    let entry: NextTripEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let shown = entry.shown
        Group {
            #if os(watchOS)
                switch family {
                case .accessoryInline: WatchTripLine(shown: shown)
                case .accessoryCircular: WatchTripCircle(shown: shown)
                    .background { AccessoryWidgetBackground().clipShape(Circle()) }
                case .accessoryCorner: WatchTripCorner(shown: shown)
                default: WatchTripRectangle(shown: shown)
                }
            #else
                switch family {
                case .accessoryInline: NextTripLine(shown: shown)
                case .accessoryCircular: NextTripCircle(shown: shown)
                    .background { AccessoryWidgetBackground().clipShape(Circle()) }
                case .accessoryRectangular: NextTripRectangle(shown: shown)
                case .systemSmall: NextTripSmall(shown: shown)
                default: NextTripWide(shown: shown)
                }
            #endif
        }
        .outside(at: entry.now, isLocked: entry.isLocked, isRightToLeft: shown.isRightToLeft)
        .widgetURL(shown.link?.url)
    }
}

private func example(_ ahead: Double) -> NextTripEntry {
    let now = Date.now
    return NextTripEntry(
        date: now,
        now: now,
        shown: TripShown(
            [.sample(now: now.timeIntervalSince1970, ahead: ahead)],
            words: .own,
            now: now.timeIntervalSince1970
        )
    )
}
#if !os(watchOS)
    #Preview("Small", as: .systemSmall) { NextTripWidget() } timeline: { example(1440); example(-2700) }
    #Preview("Medium", as: .systemMedium) { NextTripWidget() } timeline: {
        example(1440); example(-1620); example(-2700)
    }
#endif
#Preview("Lock Screen", as: .accessoryRectangular) { NextTripWidget() } timeline: { example(1440); example(-2700) }
