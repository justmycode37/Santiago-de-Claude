import AppIntents
import SwiftUI
import WidgetKit

/// Home, Work or a place you starred: when to leave for it, where the app has looked lately (`OutsideWaysSource`), and a tap plans the trip there.
struct PlacesWidget: Widget {
    static let kind = OutsideKind.places

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: PlacesSettings.self, provider: PlacesTimeline()) {
            PlacesView(entry: $0)
        }
        .configurationDisplayName("Saved places")
        .description(
            "Home, Work or a place you starred, and when to leave for it as Santiago last had it. A tap plans the trip there."
        )
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline
        ])
    }
}

struct PlacesSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Saved places"
    @Parameter(
        title: "Places",
        description: "Without a choice: Home, Work and the places starred first.",
        size: [.systemSmall: 1, .systemMedium: 4, .accessoryRectangular: 1, .accessoryCircular: 1, .accessoryInline: 1]
    )
    var places: [SavedPlaceEntity]?
}

struct PlacesEntry: TimelineEntry {
    /// When iOS shows it, by the phone's clock.
    var date: Date
    /// The same moment by the timetable.
    var now: Date
    var places: [PlaceShown]
    var words: OutsideWords
    var isRightToLeft = false
    /// The iPhone has not been unlocked since its restart: grey bars, not "nothing saved".
    var isLocked = false
}

struct PlacesTimeline: AppIntentTimelineProvider {
    private func limit(_ context: Context) -> Int {
        context.family == .systemMedium ? 4 : 1
    }

    private func entry(_ settings: PlacesSettings?, _ context: Context, ways: [String: OutsideWays] = [:],
                       now: Double) -> PlacesEntry
    {
        let store = OutsideStore.shared, state = store.state
        return PlacesEntry(
            date: Date(timeIntervalSince1970: now - store.clockError),
            now: Date(timeIntervalSince1970: now),
            places: PlaceShown.list(
                state,
                chosen: settings?.places?.map(\.id) ?? [],
                limit: limit(context),
                ways: ways,
                now: now
            ),
            words: state.words,
            isRightToLeft: state.isRightToLeft,
            isLocked: !store.isOpen
        )
    }
    private var now: Double { Date.now.timeIntervalSince1970 + OutsideStore.shared.clockError }

    /// In the gallery with times that are made up; one that is placed never has any.
    private func sample(_ context: Context) -> PlacesEntry {
        let state = OutsideStore.shared.state, now = Date.now
        return PlacesEntry(
            date: now,
            now: now,
            places: Array(PlaceShown.sample(state.words, now: now).prefix(min(2, limit(context)))),
            words: state.words,
            isRightToLeft: state.isRightToLeft
        )
    }

    func placeholder(in context: Context) -> PlacesEntry {
        sample(context)
    }
    func snapshot(for settings: PlacesSettings, in context: Context) async -> PlacesEntry {
        if context.isPreview { return sample(context) }
        let now = now
        return entry(settings, context, ways: OutsideStore.shared.ways, now: now)
    }
    /// The app has it drawn again when it knows something new; before the first unlock it is not known yet what it is.
    func timeline(for settings: PlacesSettings, in context: Context) async -> Timeline<PlacesEntry> {
        let store = OutsideStore.shared, now = now
        guard store.isOpen else { return Timeline(
            entries: [entry(settings, context, now: now)],
            policy: .after(.now.addingTimeInterval(OutsideStore.lockedS))
        ) }
        let ids = PlaceShown.ids(store.state, chosen: settings.places?.map(\.id) ?? [], limit: limit(context)),
            ways = await OutsideWaysSource.ways(
                of: ids,
                store
            )
        let dates = OutsideWays.dates(of: Array(ways.values), from: now)
        return Timeline(
            entries: dates.enumerated().map { i, d in entry(
                settings,
                context,
                ways: i == dates.count - 1 ? [:] : ways,
                now: d
            ) },
            policy: .never
        )
    }
}

struct PlacesView: View {
    let entry: PlacesEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .systemMedium { PlacesWide(places: entry.places, words: entry.words) }
            else if let p = entry.places.first {
                Group {
                    switch family {
                    case .accessoryInline: PlaceLine(place: p, words: entry.words)
                    case .accessoryCircular: PlaceCircle(place: p, words: entry.words)
                        .background { AccessoryWidgetBackground().clipShape(Circle()) }
                    case .accessoryRectangular: PlaceRectangle(place: p, words: entry.words)
                    default: PlaceSmall(place: p, words: entry.words)
                    }
                }
                .widgetURL(p.link.url)
            }
        }
        .outside(at: entry.now, isLocked: entry.isLocked, isRightToLeft: entry.isRightToLeft)
    }
}

#Preview("Small", as: .systemSmall) { PlacesWidget() } timeline: { PlacesEntry(
    date: .now,
    now: .now,
    places: PlaceShown.sample(.own, now: .now),
    words: .own
) }
#Preview("Medium", as: .systemMedium) { PlacesWidget() } timeline: { PlacesEntry(
    date: .now,
    now: .now,
    places: PlaceShown.sample(.own, now: .now),
    words: .own
) }
#Preview("Nothing saved", as: .systemMedium) { PlacesWidget() } timeline: { PlacesEntry(
    date: .now,
    now: .now,
    places: PlaceShown.list(.none, chosen: [], limit: 4),
    words: .own
) }
