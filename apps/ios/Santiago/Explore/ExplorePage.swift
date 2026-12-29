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
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var scale
    @Environment(\.photoZoom) private var zoom
    @Environment(\.layoutDirection) private var direction
    /// The photos that lie under the clock now, by where they are on the page.
    @State private var underClock = UnderClock()
    @State private var notesHeight: CGFloat = 0
    private let gallery = ExploreGallery.shared
    #if DEBUG
        @State private var store = ExploreScenes.standIn == nil ? ExploreStore() : ExploreStore { ExploreData() }
    #else
        @State private var store = ExploreStore()
    #endif

    var body: some View {
        GeometryReader { g in
            let safe = g.safeAreaInsets, whole = CGSize(
                width: g.size.width,
                height: g.size.height + safe.top + safe.bottom
            ), now = AppClock.now
            let picks = gallery.picks(
                for: store.cover + store.more + store.later,
                now: now,
                without: Set(tileKinds.compactMap { tilePhoto($0, now)?.file })
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ExploreCover(
                        list: store.cover,
                        picks: picks,
                        opening: opening(now),
                        data: store.data,
                        lack: store.lack,
                        isTodayOver: store.isTodayOver,
                        size: CGSize(width: whole.width, height: coverHeight(whole)),
                        clock: safe.top,
                        foot: typeSize.isAccessibilitySize ? foot : 0,
                        softEnd: softEnd(whole),
                        isShown: isShown,
                        looksAt: { store.inFront = $0 }
                    ) { app.open(.suggestion($0)) }
                        .modifier(MeetsClock(name: "cover", list: underClock, softEnd: softEnd(whole)))
                    notes.padding(.horizontal, 20)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { notesHeight = $0 }
                    tiles(now).padding(.top, notesHeight > 0 ? 16 : -Self.overlap)
                    // (a plain ground needs less room than a photo)
                    shelf("More ideas near you", store.more, picks, whole, height: 280, name: "more").padding(.top, 44)
                    shelf(
                        store.isLaterWeekend ? "For the weekend" : "Good for tomorrow",
                        store.later,
                        picks,
                        whole,
                        height: 400,
                        name: "later"
                    ).padding(.top, 44)
                    sources.padding(.horizontal, 20).padding(.top, 28)
                }
                .padding(.top, -safe.top)
                .padding(.bottom, 24)
            }
            .sceneScroll()
            .softEdges()
            .modifier(TopEdge(list: underClock))
            .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: foot - app.footInset) }
            .blurredFoot(strip: app.stripHeight, hasPhotos: true)
            .task(id: whole) { await gallery.warm(CGSize(width: whole.width, height: coverHeight(whole)), scale: scale)
            }
        }
        // (it may only be made as it is opened)
        .onChange(of: isShown, initial: true) { was, now in if now { gallery.retry() } else if was { store.leave() } }
        .task(id: watch) { await keepUpToDate() }
        .task(id: [isShown, app.location.isAuthorized]) { if isShown { await app.location.keepFixGood(for: "explore") }
        }
    }

    // MARK: Heights

    /// So much of the first tile looks in at rest, and so far it comes up into the cover's soft end, which is the page there already.
    private static let peek: CGFloat = 72, overlap: CGFloat = 28
    /// Up to the top of the strip.
    private var foot: CGFloat { ShellSize.tabs + ShellSize.gap + app.stripHeight }

    /// So high that at rest the strip lies over the first tile alone, whose name one reads above it. With very large text the words need all of the
    /// screen: the cover fills it, and the strip lies over the photo below them.
    private func coverHeight(_ screen: CGSize) -> CGFloat {
        typeSize.isAccessibilitySize ? screen.height : max(
            300,
            screen.height - foot - Self.peek + (notesHeight > 0 ? -notesHeight - 16 : Self.overlap)
        )
    }

    /// The cover's last points, in which it goes over into the page.
    private func softEnd(_ screen: CGSize) -> CGFloat {
        min(124, max(84, coverHeight(screen) * 0.17))
    }

    private func opening(_ now: Date) -> ExplorePhoto? {
        gallery.photos.ofKind(
            ExploreGallery.opening(now),
            now,
            missing: gallery.shelf.missing
        )
    }

    // MARK: Further down

    /// What has no photo, and the days to come: cards beside each other.
    @ViewBuilder private func shelf(
        _ title: LocalizedStringKey,
        _ list: [Suggestion],
        _ picks: [String: ExplorePhotos.Pick],
        _ screen: CGSize,
        height: CGFloat,
        name: String
    ) -> some View {
        if !list.isEmpty {
            let isLarge = typeSize.isAccessibilitySize, size = CGSize(
                width: isLarge ? screen.width - 40 : min(300, screen.width - 72),
                height: isLarge ? 520 : height
            )
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.title.bold()).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(list) { s in
                            // (the same place on both days is two cards)
                            ExploreCard(
                                suggestion: s,
                                pick: picks[s.id],
                                data: store.data,
                                room: size.height - 36,
                                margins: EdgeInsets(top: 18, leading: 18, bottom: 18, trailing: 18)
                            ) { app.open(.suggestion($0)) }
                                .frame(width: size.width, height: size.height)
                                .clipShape(.rect(cornerRadius: 30, style: .continuous))
                                .modifier(ZoomSource(id: s.id, zoom: zoom, corner: 30))
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .knowsItsDrag()
                .modifier(MeetsClock(name: name, list: underClock))
            }
            .animation(still ? nil : .smooth, value: list)
        }
    }

    /// Where the suggestions come from, and whose the photos are.
    private var sources: some View {
        let kinds = Set((store.cover + store.more + store.later).map(\.kind))
        return VStack(alignment: .leading, spacing: 4) {
            if !kinds.subtracting([.event, .hike]).isEmpty { OutdoorAttribution(text: ExploreText.attribution) }
            if kinds.contains(.hike) { OutdoorAttribution(text: Wanderland.attribution) }
            PhotoCredits()
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) { if store.isReady { noteLines } }.padding(
            .top,
            store.isReady && (store.isUnanswered || store.isAroundMap) ? 16 : 0
        )
    }

    @ViewBuilder private var noteLines: some View {
        if store.isUnanswered, !(store.cover + store.more + store.later).isEmpty {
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
                Text("From the middle of the map, as your location is not known.").font(.footnote)
                    .foregroundStyle(.secondary).wholeText()
                if app.location.authorization == .notDetermined || isNowhere {
                    Button { app.location.start() } label: {
                        Text("Use my location").font(.subheadline.weight(.medium)).foregroundStyle(Palette.accentInk)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.words)
                }
            }
        }
    }

    // MARK: The tiles

    /// Bikes in place of skis while there is no snow.
    private var tileKinds: [ExploreTile] { [
        ExplorePhotos.season(AppClock.now) == .winter ? .skiing : .biking,
        .hiking,
        .events,
        .trips
    ] }

    /// The season's over the whole width, two beside each other (below each other with very large text), and one wide again.
    private func tiles(_ now: Date) -> some View {
        let kinds = tileKinds
        return VStack(spacing: 12) {
            tile(kinds[0], now, height: 236)
            if typeSize.isAccessibilitySize {
                ForEach(kinds[1...]) { tile($0, now, height: 200) }
            } else {
                HStack(spacing: 12) { ForEach(kinds[1 ... 2]) { tile($0, now, height: 210) } }
                tile(kinds[3], now, height: 210)
            }
        }
        .padding(.horizontal, 20)
    }

    /// Another one than the page opens with, where there are more; the suggestions have others again.
    private func tilePhoto(_ t: ExploreTile, _ now: Date) -> ExplorePhoto? {
        gallery.photos.ofTile(
            t.photoKind,
            now,
            isTitleLeft: direction == .leftToRight,
            without: Set([opening(now)?.file].compactMap(\.self)),
            missing: gallery.shelf.missing
        )
    }

    private func tile(_ t: ExploreTile, _ now: Date, height: CGFloat) -> some View {
        Button {
            // (it is free and in the app already: who wants to go skiing need not get anything first)
            if let addon = t.addon, !addons.isEnabled(addon) { addons.install(addon) }
            app.open(t.route)
        } label: {
            TileLabel(tile: t, photo: tilePhoto(t, now), isFirst: t == tileKinds[0])
                .frame(height: height)
        }
        .buttonStyle(PressFade())
        .modifier(MeetsClock(name: t.rawValue, list: underClock))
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
        /// The engine on this device has opened: the travel times are asked for again.
        var opened: Int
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
    private var options: Int {
        [settings.settings.planOptions.hashValue, settings.settings.routePreferences.hashValue].hashValue
    }
    private var asksLifts: Bool { outdoors.ski.lifts?.isOn == true }

    private var watch: Watch {
        Watch(
            isShown: isShown,
            on: [Addon.events, .ski, .mtb, .hiking].map(addons.isEnabled),
            isPosition: isPosition,
            isBarrierFree: isBarrierFree,
            options: options,
            tags: settings.settings.eventTags,
            newcomer: settings.settings.newcomer,
            asksLifts: asksLifts,
            clock: app.clockEra,
            opened: app.engine.opened
        )
    }

    /// Where the traveller is, when that is known well enough: a new fix is waited for, for a moment, as the last one may be from another town
    /// (`keepFixGood` asks for it).
    private func position() async -> CLLocationCoordinate2D? {
        let service = app.location
        guard !isNowhere, service.isAuthorized else { return nil }
        if service.goodFix == nil {
            let end = ContinuousClock.now + .seconds(3)
            while service.goodFix == nil, .now < end,
                  !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        }
        return service.goodFix?.coordinate
    }

    /// Now and every minute: things begin and close, and one moves on.
    private func keepUpToDate() async {
        guard isShown else { return }
        store.turnDay(AppClock.now)
        await events.load()
        await gallery.load() // (which have a photo decides who comes on the cover)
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
            for (addon, kind) in [(Addon.events, Suggestion.Kind.event), (.ski, .ski), (.mtb, .bike), (.hiking, .hike)]
                where addons.isEnabled(addon) { kinds.insert(kind) }
            let c = ExploreStore.Circumstances(
                here: SportPoint(here ?? app.map.center),
                isPosition: here != nil,
                kinds: kinds,
                isBarrierFree: isBarrierFree,
                tags: Set(settings.settings.eventTags),
                events: kinds.contains(.event) ? events.visible(for: settings.settings, now: now) : [],
                options: options,
                pictured: { day in gallery.photos.pictured(
                    store.data.trips,
                    day,
                    shelf: gallery.shelf,
                    isOnline: app.journeys.takesPhotos
                ) },
                own: { day in gallery.photos.own(
                    store.data.trips,
                    day,
                    shelf: gallery.shelf,
                    isOnline: app.journeys.takesPhotos
                ) }
            )
            await store.update(c, now: now, openLifts: openLifts, ask: ask)
            #if DEBUG
                if let i = ExploreScenes.opens,
                   store.cover.indices
                       .contains(i) { ExploreScenes.opens = nil; app.open(.suggestion(store.cover[i])); return }
            #endif
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

/// The photos that lie under the clock now. (Read only by what changes with it: the page itself would be made anew in the middle of a scroll.)
@Observable
private final class UnderClock {
    @ObservationIgnored var names: Set<String> = ["cover"] {
        didSet { if names.isEmpty != oldValue.isEmpty { change() } }
    }
    private(set) var isOn = true
    @ObservationIgnored private var leaving: Task<Void, Never>?

    /// White at once; dark again only where the page stays without a photo there. (Between two of them the clock and the menu's button would
    /// change and change back within a few points: a flicker, and frames lost for it.)
    private func change() {
        leaving?.cancel()
        guard names.isEmpty else {
            if !isOn { isOn = true }
            return
        }
        leaving = Task {
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled, names.isEmpty, isOn { isOn = false }
        }
    }
}

/// Says while a photo lies under the clock. (Those of two tiles meet in the middle of the gap between them.)
private struct MeetsClock: ViewModifier {
    let name: String
    let list: UnderClock
    /// Its last points are the page's colour already, and the clock is dark again.
    var softEnd: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { [softEnd] in
                let f = $0.frame(in: .global); return f.minY < 43 && f.maxY - softEnd * 0.6 > 29
            } action: {
                if $0 { list.names.insert(name) } else { list.names.remove(name) }
            }
            .onDisappear { list.names.remove(name) }
    }
}

/// The system's soft edge at the top, but not over a photo: it goes on under the clock.
private struct TopEdge: ViewModifier {
    let list: UnderClock
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.scrollEdgeEffectHidden(list.isOn, for: .top)
            .onChange(of: list.isOn, initial: true) { app.photoTop.page = list.isOn }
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

    var photoKind: String {
        switch self {
        case .skiing: "ski"
        case .biking: "mtb"
        case .hiking: "hike"
        case .events: "event"
        case .trips: "trip"
        }
    }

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
    let photo: ExplorePhoto?
    /// At rest the strip lies over its middle: what one is to see is further up.
    let isFirst: Bool

    var body: some View {
        PhotoPoster(photo: photo, edge: .top, meetsClock: true, height: isFirst ? 0.3 : 0.5) {
            Text(tile.title).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.leading)
                .frame(
                    maxWidth: .infinity,
                    alignment: .leading
                ).goesUnderClock()
                .foregroundStyle(.white)
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                .padding(16)
        }
        .clipShape(.rect(cornerRadius: 26, style: .continuous))
        .contentShape(.rect(cornerRadius: 26, style: .continuous))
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

extension ExploreData.Trip {
    /// It on its own page, with what is known of it.
    var place: AppPlace {
        // (`kept`: our server is asked for the rest, a photo and a phone number)
        AppPlace(
            id: "trip:\(id)",
            name: name,
            subtitle: town.isEmpty ? nil : town,
            coordinate: at.coordinate,
            kind: .poi,
            symbol: Self.symbol(kind),
            category: ExploreText.englishKind(kind),
            info: [
                PlaceInfo.openingHours: hours,
                PlaceInfo.website: website,
                PlaceInfo.wheelchair: wheelchair,
                PlaceInfo.kept: "1"
            ].filter { !$0.value.isEmpty }
        )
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
                try await JourneyTrip(from: JourneyEnd(title: "", at: from.coordinate), to: JourneyEnd(
                    title: to.name,
                    at: to.at.coordinate
                ), query: query,
                options: settings.planOptions,
                lessOutside: settings.lessOutside,
                preferences: settings.routePreferences).plan(engine).result?.best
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
