import AppIntents
import SwiftUI
import WidgetKit

/// The departures of a stop on the Home Screen, the Lock Screen and in StandBy (docs/outside.md).
struct DeparturesWidget: Widget {
    static let kind = OutsideKind.departures

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: DeparturesSettings.self, provider: DeparturesTimeline()) { DeparturesView(entry: $0) }
            .configurationDisplayName("Departures")
            .description("The next departures of a stop. Without one of its own, the stop you opened last in Santiago.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct DeparturesSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Departures"
    @Parameter(title: "Stop", description: "Without one: the stop you opened last in Santiago.") var stop: StopEntity?
}

struct DeparturesEntry: TimelineEntry {
    var date: Date
    var shown: BoardShown
    var isRightToLeft = false
}

struct DeparturesTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> DeparturesEntry { sample(.now) }
    private func sample(_ now: Date) -> DeparturesEntry {
        let state = OutsideStore.shared.state
        return DeparturesEntry(date: now, shown: .sample(now: now, words: state.words), isRightToLeft: state.isRightToLeft)
    }

    /// The stop's picture at a moment: the one chosen for the widget, else the one opened last, which is nobody else's business on a locked screen.
    private func entry(_ settings: DeparturesSettings, _ board: KeptBoard?, _ state: OutsideState, _ now: Date) -> DeparturesEntry {
        DeparturesEntry(date: now, shown: BoardShown(stop: stop(settings), board: board, words: state.words, now: now, isPrivate: settings.stop == nil), isRightToLeft: state.isRightToLeft)
    }
    private func stop(_ settings: DeparturesSettings) -> OutsideStop? { settings.stop?.stop ?? OutsideStore.shared.lastStop }

    func snapshot(for settings: DeparturesSettings, in context: Context) async -> DeparturesEntry {
        let now = Date.now
        if context.isPreview { return sample(now) } // (the gallery; a widget that is placed never shows made-up trains)
        let board: KeptBoard? = if let stop = stop(settings) { await board(of: stop, now: now) } else { nil }
        return entry(settings, board, OutsideStore.shared.state, now)
    }

    func timeline(for settings: DeparturesSettings, in context: Context) async -> Timeline<DeparturesEntry> {
        let state = OutsideStore.shared.state
        // (the app draws the widgets again when a stop's board is opened there)
        guard let stop = stop(settings) else {
            return Timeline(entries: [entry(settings, nil, state, .now)], policy: .after(.now.addingTimeInterval(6 * 3600)))
        }
        let board = await board(of: stop, now: .now), now = Date.now, ahead = board.ahead(from: now)
        return Timeline(entries: ahead.dates.map { entry(settings, ahead.board, state, $0) }, policy: .after(board.nextAsk(now)))
    }

    /// The stop's board now. Several widgets of one stop share an ask of the last half a minute.
    private func board(of stop: OutsideStop, now: Date) async -> KeptBoard {
        let store = OutsideStore.shared, kept = store.board(of: stop.uic)
        if let kept, kept.fails == 0, let at = kept.at, abs(now.timeIntervalSince(at)) < 30 { return kept }
        let board = (kept ?? KeptBoard(tried: now)).after(await OutsideBoard.load(stop, engine: store.state.engine), now: .now)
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
            switch family {
            case .accessoryInline: BoardLine(shown: shown)
            case .accessoryCircular: BoardCircle(shown: shown).background { AccessoryWidgetBackground().clipShape(Circle()) }
            case .accessoryRectangular: BoardRectangle(shown: shown)
            case .systemSmall: BoardHomeView(shown: shown, isSmall: true, most: 3)
            case .systemLarge: BoardHomeView(shown: shown, isSmall: false, most: 11)
            default: BoardHomeView(shown: shown, isSmall: false, most: 4)
            }
        }
        .environment(\.layoutDirection, entry.isRightToLeft ? .rightToLeft : .leftToRight)
        .containerBackground(Palette.sheet, for: .widget)
        .widgetURL(shown.link?.url)
    }
}

#Preview("Small", as: .systemSmall) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own)) }
#Preview("Medium", as: .systemMedium) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own, isOffline: true)) }
#Preview("Large", as: .systemLarge) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own)) }
#Preview("Lock Screen", as: .accessoryRectangular) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own)) }
