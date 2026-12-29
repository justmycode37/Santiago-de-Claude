import AppIntents
#if os(watchOS)
    import CoreLocation
    import RelevanceKit
#endif
import SwiftUI
import WidgetKit

/// The departures of a stop on the Home Screen, the Lock Screen and in StandBy (docs/outside.md).
struct DeparturesWidget: Widget {
    static let kind = OutsideKind.departures

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: DeparturesSettings.self, provider: DeparturesTimeline()) {
            DeparturesView(entry: $0)
        }
        .configurationDisplayName("Departures")
        .description("The next departures of a stop. Without one of its own, the stop you opened last in Santiago.")
        .supportedFamilies(.board)
    }
}

nonisolated extension [WidgetFamily] {
    #if os(watchOS)
        static let board: [WidgetFamily] = [
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline
        ]
    #else
        static let board: [WidgetFamily] = [
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline
        ]
    #endif
}

struct DeparturesSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Departures"
    @Parameter(title: "Stop", description: "Without one: the stop you opened last in Santiago.") var stop: StopEntity?
}

struct DeparturesEntry: TimelineEntry {
    /// When iOS shows it, by the phone's clock.
    var date: Date
    /// The same moment by the timetable.
    var now: Date
    var shown: BoardShown
    /// The iPhone has not been unlocked since its restart: grey bars, as before the first picture.
    var isLocked = false
    #if os(watchOS)
        var relevance: TimelineEntryRelevance?
    #endif
}

struct DeparturesTimeline: AppIntentTimelineProvider {
    #if os(watchOS)
        /// Ready-made choices on the watch: dynamic last stop first, then starred stops from `OutsideStore`.
        func recommendations() -> [AppIntentRecommendation<DeparturesSettings>] {
            let store = OutsideStore.shared
            let choices = WatchRecommendations.departures(
                stops: store.starredStops,
                lastStop: store.lastStop,
                words: store.state.words
            )
            return choices.map { choice in
                let intent = DeparturesSettings()
                intent.stop = choice.stop.map(StopEntity.init)
                return AppIntentRecommendation(intent: intent, description: Text(verbatim: choice.title))
            }
        }

        /// Surfaces Departures in the Smart Stack near starred stops (without loading `PlatformStore`) and while commuting.
        func relevance() async -> WidgetRelevance<DeparturesSettings> {
            let store = OutsideStore.shared
            guard store.isOpen else { return WidgetRelevance([]) }
            var attributes: [WidgetRelevanceAttribute<DeparturesSettings>] = []
            for pin in WatchRelevance.departuresPins(pins: store.stopPins) {
                let intent = DeparturesSettings()
                intent.stop = StopEntity(stop: pin.stop)
                let region = CLCircularRegion(
                    center: CLLocationCoordinate2D(latitude: pin.latitude, longitude: pin.longitude),
                    radius: WatchRelevance.stopRadiusM,
                    identifier: "stop.\(pin.stop.uic)"
                )
                attributes.append(WidgetRelevanceAttribute(configuration: intent, context: .location(region)))
            }
            if store.lastStop != nil || !store.starredStops.isEmpty {
                attributes.append(WidgetRelevanceAttribute(
                    configuration: DeparturesSettings(),
                    context: .location(inferred: .commute)
                ))
            }
            return WidgetRelevance(attributes)
        }
    #endif

    func placeholder(in context: Context) -> DeparturesEntry {
        sample(.now)
    }
    private func sample(_ now: Date) -> DeparturesEntry {
        let state = OutsideStore.shared.state
        var shown = BoardShown.sample(now: now, words: state.words)
        shown.isRightToLeft = state.isRightToLeft
        return DeparturesEntry(date: now, now: now, shown: shown)
    }

    /// Which stop, and in which language, cannot be read yet (`FirstUnlock`).
    private var locked: DeparturesEntry {
        var e = sample(.now)
        (e.isLocked, e.shown.link) = (true, nil)
        return e
    }

    /// The stop's picture at a moment: the one chosen for the widget, else the one opened last, which is nobody else's business on a locked screen.
    /// - Parameters:
    ///   - at: the moment by the phone's clock, which iOS goes by, and as the timetable has it
    private func entry(
        _ settings: DeparturesSettings,
        _ board: KeptBoard?,
        _ state: OutsideState,
        _ at: KeptBoard.Picture
    ) -> DeparturesEntry {
        let shown = BoardShown(
            stop: stop(settings),
            board: board,
            words: state.words,
            now: at.now,
            isPrivate: settings.stop == nil,
            isRightToLeft: state.isRightToLeft
        )
        #if os(watchOS)
            let score = WatchRelevance.boardScore(of: board, now: at.now, isLocked: false)
            return DeparturesEntry(
                date: at.at,
                now: at.now,
                shown: shown,
                relevance: score.map { TimelineEntryRelevance(score: $0.score, duration: $0.duration) }
            )
        #else
            return DeparturesEntry(date: at.at, now: at.now, shown: shown)
        #endif
    }
    private func moment(_ error: Double) -> KeptBoard.Picture {
        let phone = Date.now
        return .init(at: phone, now: phone.addingTimeInterval(error))
    }
    private func stop(_ settings: DeparturesSettings) -> OutsideStop? {
        settings.stop?.stop ?? OutsideStore.shared
            .lastStop
    }

    func snapshot(for settings: DeparturesSettings, in context: Context) async -> DeparturesEntry {
        let error = OutsideStore.shared.clockError
        if context
            .isPreview { return sample(.now) } // (the gallery; a widget that is placed never shows made-up trains)
        guard OutsideStore.shared.isOpen else { return locked }
        #if os(watchOS)
            // (a picture for a moment, wanted at once: what is known says how old it is)
            let kept = stop(settings).flatMap { OutsideStore.shared.board(of: $0.uic) }, at = moment(error)
            if let kept, !kept.upcoming(at.now).isEmpty { return entry(settings, kept, OutsideStore.shared.state, at) }
        #endif
        let board: KeptBoard? = if let stop = stop(settings) { await board(of: stop, error: error) } else { nil }
        return entry(settings, board, OutsideStore.shared.state, moment(error))
    }

    func timeline(for settings: DeparturesSettings, in context: Context) async -> Timeline<DeparturesEntry> {
        guard OutsideStore.shared.isOpen else { return Timeline(
            entries: [locked],
            policy: .after(.now.addingTimeInterval(OutsideStore.lockedS))
        ) }
        let state = OutsideStore.shared.state, error = OutsideStore.shared.clockError
        // (the app draws the widgets again when a stop's board is opened there)
        guard let stop = stop(settings) else {
            return Timeline(
                entries: [entry(settings, nil, state, moment(error))],
                policy: .after(.now.addingTimeInterval(6 * 3600))
            )
        }
        let made = await board(of: stop, error: error).pictures(phone: .now, error: error)
        // (more of them only while they are few: an extension has 30 MB)
        let turns = made.board.turns(
            between: made.pictures.map(\.now),
            oldS: BoardShown.freshS,
            minutesS: TripNow.countsS
        ).prefix(max(0, KeptBoard.maxEntries - made.pictures.count))
        let all = (made.pictures + turns.map { .init(at: $0.addingTimeInterval(-error), now: $0) })
            .sorted { $0.at < $1.at }
        return Timeline(entries: all.map { entry(settings, made.board, state, $0) }, policy: .after(made.ask))
    }

    /// The stop's board now. Several widgets of one stop share an ask of the last half a minute.
    private func board(of stop: OutsideStop, error: Double) async -> KeptBoard {
        let store = OutsideStore.shared, now = Date.now.addingTimeInterval(error), kept = store.board(of: stop.uic)
        if let kept, kept.fails == 0, let at = kept.at, abs(now.timeIntervalSince(at)) < 30 { return kept }
        let engine = store.state.engine
        #if os(watchOS)
            var answer = await WatchFaceLine
                .open { send in await OutsideBoard.load(stop, engine: engine, send: send) }
            // (a server that takes too long is no missing connection, `BoardStore`)
            if case .failure(let e as URLError) = answer, !WatchAsks.isOffline(e) {
                answer = .failure(OutsideBoardError.noAnswer("timed out"))
            }
        #else
            let answer = await OutsideBoard.load(stop, engine: engine)
        #endif
        let board = (kept ?? KeptBoard(tried: now)).after(answer, now: .now.addingTimeInterval(error))
        store.keep(board, of: stop.uic)
        return board
    }
}

struct DeparturesView: View {
    let entry: DeparturesEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let shown = entry.shown
        Group {
            #if os(watchOS)
                switch family {
                case .accessoryInline: WatchBoardLine(shown: shown)
                case .accessoryCircular: WatchBoardCircle(shown: shown)
                    .background { AccessoryWidgetBackground().clipShape(Circle()) }
                case .accessoryCorner: WatchBoardCorner(shown: shown)
                default: WatchBoardRectangle(shown: shown)
                }
            #else
                switch family {
                case .accessoryInline: BoardLine(shown: shown)
                case .accessoryCircular: BoardCircle(shown: shown)
                    .background { AccessoryWidgetBackground().clipShape(Circle()) }
                case .accessoryRectangular: BoardRectangle(shown: shown)
                case .systemSmall: BoardSmall(shown: shown)
                default: BoardWide(shown: shown, most: BoardShown.mostRows)
                }
            #endif
        }
        .outside(at: entry.now, isLocked: entry.isLocked, isRightToLeft: shown.isRightToLeft)
        .widgetURL(shown.link?.url)
    }
}

extension View {
    /// What all of them have in common: the inks, the ground, grey bars before the first unlock, and which way it is read.
    func outside(at: Date, isLocked: Bool, isRightToLeft: Bool) -> some View {
        #if os(watchOS)
            let ground = Color.black
        #else
            let ground = Palette.card
        #endif
        return widgetInk(at: at, error: OutsideStore.shared.clockError)
            .redacted(reason: isLocked ? .placeholder : [])
            .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
            .containerBackground(ground, for: .widget)
    }
}

#if !os(watchOS)
    #Preview("Small", as: .systemSmall) { DeparturesWidget() } timeline: { DeparturesEntry(
        date: .now,
        now: .now,
        shown: .sample(now: .now, words: .own)
    ) }
    #Preview("Medium", as: .systemMedium) { DeparturesWidget() } timeline: { DeparturesEntry(
        date: .now,
        now: .now,
        shown: .sample(now: .now, words: .own, isOffline: true)
    ) }
    #Preview("Large", as: .systemLarge) { DeparturesWidget() } timeline: { DeparturesEntry(
        date: .now,
        now: .now,
        shown: .sample(now: .now, words: .own)
    ) }
#endif
#Preview("Lock Screen", as: .accessoryRectangular) { DeparturesWidget() } timeline: { DeparturesEntry(
    date: .now,
    now: .now,
    shown: .sample(now: .now, words: .own)
) }
