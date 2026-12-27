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
    /// The iPhone has not been unlocked since its restart: grey bars, as before the first picture.
    var isLocked = false
}

struct DeparturesTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> DeparturesEntry { sample(.now) }
    private func sample(_ now: Date) -> DeparturesEntry {
        let state = OutsideStore.shared.state
        return DeparturesEntry(date: now, shown: .sample(now: now, words: state.words), isRightToLeft: state.isRightToLeft)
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
    private func entry(_ settings: DeparturesSettings, _ board: KeptBoard?, _ state: OutsideState, _ at: KeptBoard.Picture) -> DeparturesEntry {
        DeparturesEntry(date: at.at, shown: BoardShown(stop: stop(settings), board: board, words: state.words, now: at.now, isPrivate: settings.stop == nil), isRightToLeft: state.isRightToLeft)
    }
    private func moment(_ error: Double) -> KeptBoard.Picture {
        let phone = Date.now
        return .init(at: phone, now: phone.addingTimeInterval(error))
    }
    private func stop(_ settings: DeparturesSettings) -> OutsideStop? { settings.stop?.stop ?? OutsideStore.shared.lastStop }

    func snapshot(for settings: DeparturesSettings, in context: Context) async -> DeparturesEntry {
        let error = OutsideStore.shared.clockError
        if context.isPreview { return sample(.now) } // (the gallery; a widget that is placed never shows made-up trains)
        guard OutsideStore.shared.isOpen else { return locked }
        let board: KeptBoard? = if let stop = stop(settings) { await board(of: stop, error: error) } else { nil }
        return entry(settings, board, OutsideStore.shared.state, moment(error))
    }

    func timeline(for settings: DeparturesSettings, in context: Context) async -> Timeline<DeparturesEntry> {
        guard OutsideStore.shared.isOpen else { return Timeline(entries: [locked], policy: .after(.now.addingTimeInterval(OutsideStore.lockedS))) }
        let state = OutsideStore.shared.state, error = OutsideStore.shared.clockError
        // (the app draws the widgets again when a stop's board is opened there)
        guard let stop = stop(settings) else {
            return Timeline(entries: [entry(settings, nil, state, moment(error))], policy: .after(.now.addingTimeInterval(6 * 3600)))
        }
        let made = await board(of: stop, error: error).pictures(phone: .now, error: error)
        return Timeline(entries: made.pictures.map { entry(settings, made.board, state, $0) }, policy: .after(made.ask))
    }

    /// The stop's board now. Several widgets of one stop share an ask of the last half a minute.
    private func board(of stop: OutsideStop, error: Double) async -> KeptBoard {
        let store = OutsideStore.shared, now = Date.now.addingTimeInterval(error), kept = store.board(of: stop.uic)
        if let kept, kept.fails == 0, let at = kept.at, abs(now.timeIntervalSince(at)) < 30 { return kept }
        let board = (kept ?? KeptBoard(tried: now)).after(await OutsideBoard.load(stop, engine: store.state.engine), now: .now.addingTimeInterval(error))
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
        .redacted(reason: entry.isLocked ? .placeholder : [])
        .environment(\.layoutDirection, entry.isRightToLeft ? .rightToLeft : .leftToRight)
        .containerBackground(Palette.sheet, for: .widget)
        .widgetURL(shown.link?.url)
    }
}

#Preview("Small", as: .systemSmall) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own)) }
#Preview("Medium", as: .systemMedium) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own, isOffline: true)) }
#Preview("Large", as: .systemLarge) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own)) }
#Preview("Lock Screen", as: .accessoryRectangular) { DeparturesWidget() } timeline: { DeparturesEntry(date: .now, shown: .sample(now: .now, words: .own)) }
