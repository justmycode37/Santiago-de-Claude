import CoreLocation
import SwiftUI

/// Explore: what is good for today and for the weekend, each with why, when to leave and how long the way is, and the lists behind large tiles. No map (docs/explore.md).
struct ExplorePage: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var settings
    @Environment(Addons.self) private var addons
    @Environment(EventsStore.self) private var events
    @Environment(Outdoors.self) private var outdoors
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .headline) private var tileWidth = 132.0
    #if DEBUG
    @State private var store = ExploreScenes.standIn == nil ? ExploreStore() : ExploreStore { ExploreData() }
    #else
    @State private var store = ExploreStore()
    #endif

    var body: some View {
        #if DEBUG
        if let draft = ExploreDraft.shown { ExploreDraftPage(draft: draft) } else { page }
        #else
        page
        #endif
    }

    private var page: some View {
        PageFrame("Explore") {
            VStack(alignment: .leading, spacing: 28) {
                today
                tiles
                later
                if store.today.contains(where: { $0.kind != .event }) || !store.later.isEmpty { OutdoorAttribution(text: ExploreText.attribution) }
            }
            .padding(.bottom, 24)
        }
        .onChange(of: isShown) { if !isShown { store.leave() } }
        .task(id: watch) { await keepUpToDate() }
        .task(id: [isShown, app.location.isAuthorized]) { if isShown { await app.location.keepFixGood(for: "explore") } }
    }

    // MARK: Good for today

    private var today: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !store.today.isEmpty {
                group("Good for today", store.today)
            } else if store.isReady {
                Text("Nothing more near you today. The lists below have more.").foregroundStyle(.secondary).wholeText()
            }
            if store.isReady { notes }
        }
        .animation(still ? nil : .smooth, value: store.today)
    }

    @ViewBuilder private var later: some View {
        if !store.later.isEmpty {
            group(store.isLaterWeekend ? "For the weekend" : "Good for tomorrow", store.later).animation(still ? nil : .smooth, value: store.later)
        }
    }

    private func group(_ title: LocalizedStringKey, _ list: [Suggestion]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            // (by its place in the list: another one comes into the same row)
            ForEach(Array(list.enumerated()), id: \.offset) { _, s in
                if s.isAsked {
                    SuggestionRow(suggestion: s).redacted(reason: .placeholder)
                        .accessibilityLabel("Loading…").accessibilityHidden(s.id != list.first(where: \.isAsked)?.id)
                } else {
                    Button { open(s) } label: { SuggestionRow(suggestion: s) }.buttonStyle(.row)
                }
            }
        }
    }

    @ViewBuilder private var notes: some View {
        if store.isUnanswered, !(store.today + store.later).isEmpty {
            Group {
                if app.journeys.isOnline {
                    Label("How long it takes could not be updated.", systemImage: "exclamationmark.triangle")
                } else {
                    Label("Offline: how long it takes is not known.", systemImage: "wifi.slash")
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
        if store.isAroundMap {
            VStack(alignment: .leading, spacing: 0) {
                Text("From the middle of the map, as your location is not known.").font(.footnote).foregroundStyle(.secondary).wholeText()
                if app.location.authorization == .notDetermined || isNowhere {
                    Button { app.location.start() } label: {
                        Text("Use my location").font(.subheadline.weight(.medium)).foregroundStyle(Palette.accentInk).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.words)
                }
            }
        }
    }

    private func open(_ s: Suggestion) {
        switch s.kind {
        case .event: app.open(.event(s.key))
        case .ski: app.open(.outdoor(.area(.ski, s.key)))
        case .bike: app.open(.outdoor(.area(.mtb, s.key)))
        case .hike: app.open(.outdoor(.hike("s:" + s.key)))
        case .trip: if let t = store.data.trips.first(where: { $0.id == s.key }) { app.open(.place(t.place)) }
        }
    }

    // MARK: The tiles

    /// Bikes in place of skis while there is no snow.
    private var tileKinds: [ExploreTile] { [SportTrip.isSkiSeason(AppClock.now) ? .skiing : .biking, .hiking, .events, .trips] }

    /// Two beside each other as long as "Mountainbike" has room on one line, also on the smallest iPhone.
    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 12)], spacing: 12) {
            ForEach(tileKinds) { t in
                let isOff = t.addon.map { !addons.isEnabled($0) } ?? false
                Button {
                    if isOff, let addon = t.addon { app.openSettings(at: .addon(addon)) } else { app.open(t.route) }
                } label: { TileLabel(tile: t, isOff: isOff) }
                    .buttonStyle(PressFade())
            }
        }
    }

    // MARK: Up to date

    /// What the choice is made anew for; leaving the page, or something over it, ends the questions to the engine.
    private struct Watch: Equatable {
        var isShown: Bool
        var on: [Bool]
        var isPosition: Bool
        var isBarrierFree: Bool
        var options: Int
        var tags: [String]
        var newcomer: Bool
        var asksLifts: Bool
        var clock: Int
    }

    private var isShown: Bool { scene == .active && app.isOnShow(.explore, search) }
    private var isPosition: Bool { app.location.hasGoodFix && !isNowhere }
    /// A picture without a position (`ExploreScenes`).
    private var isNowhere: Bool {
        #if DEBUG
        ExploreScenes.isNowhere
        #else
        false
        #endif
    }
    private var isBarrierFree: Bool { settings.settings.effective.stepFree }
    private var options: Int { [settings.settings.planOptions.hashValue, settings.settings.lessOutside.hashValue].hashValue }
    private var asksLifts: Bool { outdoors.ski.lifts?.isOn == true }

    private var watch: Watch {
        Watch(isShown: isShown, on: [Addon.events, .ski, .mtb, .hiking].map(addons.isEnabled), isPosition: isPosition, isBarrierFree: isBarrierFree, options: options,
              tags: settings.settings.eventTags, newcomer: settings.settings.newcomer, asksLifts: asksLifts, clock: app.clockEra)
    }

    /// Where the traveller is, when that is known well enough: a new fix is waited for, for a moment, as the last one may be from another town
    /// (`keepFixGood` asks for it).
    private func position() async -> CLLocationCoordinate2D? {
        let service = app.location
        guard !isNowhere, service.isAuthorized else { return nil }
        if service.goodFix == nil {
            let end = ContinuousClock.now + .seconds(3)
            while service.goodFix == nil, .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        }
        return service.goodFix?.coordinate
    }

    /// Now and every minute: things begin and close, and one moves on.
    private func keepUpToDate() async {
        guard isShown else { return }
        await events.load()
        #if DEBUG
        if ExploreScenes.isWaiting { store.patience = .seconds(3600) }
        #endif
        let ask = ExploreStore.engine(app), ski = outdoors.ski
        var openLifts: ((String) async -> Int?)?
        if asksLifts { openLifts = { (id: String) async -> Int? in await ski.openLifts(id) } }
        while !Task.isCancelled {
            let here = await position()
            guard !Task.isCancelled else { return }
            let now = AppClock.now
            var kinds: Set<Suggestion.Kind> = [.trip]
            for (addon, kind) in [(Addon.events, Suggestion.Kind.event), (.ski, .ski), (.mtb, .bike), (.hiking, .hike)] where addons.isEnabled(addon) { kinds.insert(kind) }
            let c = ExploreStore.Circumstances(here: SportPoint(here ?? app.map.center), isPosition: here != nil, kinds: kinds, isBarrierFree: isBarrierFree, tags: Set(settings.settings.eventTags),
                                               events: kinds.contains(.event) ? events.visible(for: settings.settings, now: now) : [], options: options)
            await store.update(c, now: now, openLifts: openLifts, ask: ask)
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

/// A suggestion: a symbol, the name (a long one on two lines) over what it is and how long the way is, and at the end when to leave.
private struct SuggestionRow: View {
    let suggestion: Suggestion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var width = 28.0

    var body: some View {
        HStack(spacing: 14) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: suggestion.symbol).font(.title3).foregroundStyle(.primary).frame(width: width)
            }
            if isLarge {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    Group {
                        if !facts.isEmpty { PartsText(facts) }
                        Parts([way, leave.map { [$0.word, $0.time].compactMap(\.self).joined(separator: " ") }])
                    }
                    .modifier(Grey())
                }
                .multilineTextAlignment(.leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        name.lineLimit(2).multilineTextAlignment(.leading)
                        Group {
                            if suggestion.kind == .event {
                                HStack(alignment: .firstTextBaseline, spacing: 0) {
                                    Text(line: facts).lineLimit(1) // (a long venue is cut, not the time it takes)
                                    if let way { Text(line: facts.isEmpty ? way : " · \(way)").lineLimit(1).fixedSize() }
                                }
                            } else {
                                Parts([facts, way])
                            }
                        }
                        .contentTransition(.opacity)
                        .modifier(Grey())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let leave {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(verbatim: leave.word).modifier(Grey())
                            if let time = leave.time { Text(verbatim: time).fontWeight(.semibold).monospacedDigit().foregroundStyle(.primary) }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 62)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ExploreText.spoken(suggestion, now: AppClock.now)))
        .accessibilityInputLabels([ExploreText.name(suggestion)])
    }

    /// The words need the whole width.
    private var isLarge: Bool { typeSize >= .xxLarge }
    private var name: some View { Text(verbatim: ExploreText.name(suggestion)).foregroundStyle(.primary) }
    private var facts: String { NumberUnit.tied(ExploreText.facts(suggestion, now: AppClock.now)) }
    private var way: String? { ExploreText.way(suggestion).map(NumberUnit.tied) }
    private var leave: (word: String, time: String?)? { ExploreText.leave(suggestion, now: AppClock.now) }

    /// "Museum · opens 10:00 · 32 min away" on one line; where that has no room each on its own, without a dot at the end.
    private struct Parts: View {
        let parts: [String]
        init(_ parts: [String?]) { self.parts = parts.compactMap(\.self).filter { !$0.isEmpty } }

        var body: some View {
            ViewThatFits(in: .horizontal) {
                Text(line: parts.joined(separator: " · ")).lineLimit(1)
                VStack(alignment: .leading, spacing: 2) { ForEach(parts, id: \.self) { PartsText($0) } }.multilineTextAlignment(.leading)
            }
        }
    }

    private struct Grey: ViewModifier {
        func body(content: Content) -> some View { content.font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
    }
}

/// The large tiles, each the door to a list.
enum ExploreTile: String, Identifiable {
    case skiing, biking, hiking, events, trips
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .skiing: "Skiing"
        case .biking: "Mountain biking"
        case .hiking: "Hiking"
        case .events: "Events"
        case .trips: "Day trips"
        }
    }

    /// nil: always there.
    var addon: Addon? {
        switch self {
        case .skiing: .ski
        case .biking: .mtb
        case .hiking: .hiking
        case .events: .events
        case .trips: nil
        }
    }

    var symbol: String { addon?.symbol ?? Suggestion.Kind.trip.symbol }

    var route: SheetRoute {
        switch self {
        case .skiing: .explore(.ski)
        case .biking: .explore(.mtb)
        case .hiking: .explore(.hikes)
        case .events: .events
        case .trips: .explore(.trips)
        }
    }
}

private struct TileLabel: View {
    let tile: ExploreTile
    let isOff: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tile.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            HStack(alignment: .lastTextBaseline) {
                Image(systemName: tile.symbol).font(.title2).foregroundStyle(Palette.accentInk).accessibilityHidden(true)
                Spacer(minLength: 8)
                if isOff { Text("Get").font(.subheadline.weight(.medium)).foregroundStyle(.secondary) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
        .background(Palette.quiet, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

extension Suggestion.Kind {
    var symbol: String {
        switch self {
        case .event: Addon.events.symbol
        case .ski: Addon.ski.symbol
        case .bike: Addon.mtb.symbol
        case .hike: Addon.hiking.symbol
        case .trip: "tram"
        }
    }
}

private extension Suggestion {
    /// A museum and a town look different.
    var symbol: String {
        switch why {
        case .visit(let kind, _, _), .check(let kind), .sight(let kind): ExploreData.Trip.symbol(kind)
        default: kind.symbol
        }
    }
}

extension ExploreData.Trip {
    /// It on its own page, with what is known of it.
    var place: AppPlace {
        // (`kept`: our server is asked for the rest, a photo and a phone number)
        AppPlace(id: "trip:\(id)", name: name, subtitle: town.isEmpty ? nil : town, coordinate: at.coordinate, kind: .poi, symbol: Self.symbol(kind), category: ExploreText.englishKind(kind),
                 info: [PlaceInfo.openingHours: hours, PlaceInfo.website: website, PlaceInfo.wheelchair: wheelchair, PlaceInfo.kept: "1"].filter { !$0.value.isEmpty })
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "museum", "castle": "building.columns"
        case "zoo": "pawprint"
        case "aquarium": "fish"
        case "viewpoint", "tower": "binoculars"
        case "town": "building.2"
        case "park": "tree"
        case "bridge": "water.waves"
        case "fountain": "drop"
        default: "binoculars" // (a star saves a place)
        }
    }
}

extension ExploreStore {
    /// Asks the engine as the journeys do, with the traveller's settings.
    static func engine(_ app: AppModel) -> Ask {
        #if DEBUG
        if ExploreScenes.isWaiting { return { _, _, _ in try await Task.sleep(for: .seconds(3600)); return .none } }
        #endif
        let engine = JourneyEngine(app.kante)
        return { to, from, at in
            let settings = app.settings.settings
            return try await ExploreTravel.ask(at, now: AppClock.now) { query in
                try await JourneyTrip(from: JourneyEnd(title: "", at: from.coordinate), to: JourneyEnd(title: to.name, at: to.at.coordinate), query: query,
                                      options: settings.planOptions, lessOutside: settings.lessOutside).plan(engine, shelter: .bundled).result?.best
            }
        }
    }
}

extension SportStore {
    /// How many lifts of an area are open, as LiftRadar says; nil: nobody says.
    func openLifts(_ id: String) async -> Int? {
        guard let area = await load(id), let lifts, await lifts.status(of: area) != nil else { return nil }
        return lifts.openCount(area)
    }
}
