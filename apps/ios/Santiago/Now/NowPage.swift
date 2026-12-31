import SwiftUI

/// What Now is made of. Made once, with the app (`AppParts`): the first picture has the cards and departures of the last time in it, each with the time it is of.
@Observable
final class NowHome {
    let finder: HereFinder
    let store: NowStore
    let nearby: NearbyDepartures

    init(app: AppModel, search: SearchStore, defaults: UserDefaults = .standard) {
        let finder = HereFinder(), store = NowScenes.stand(app, search) ?? NowStore(
            app: app,
            search: search,
            defaults: defaults,
            finder: finder
        )
        let nearby = NearbyDepartures(defaults: defaults)
        (self.finder, self.store, self.nearby) = (finder, store, nearby)
        store.showKept()
        store.tellOutside() // (what was dropped while the app was closed)
        if defaults == .standard { NowKept.whenForgotten = { OutsideStore.shared.tell(NowKept()) } }
        let mayKeep: () -> Bool = { [weak app] in
            app.map { $0.settings.settings.searchHistory && $0.location.isAuthorized } ?? false
        }
        nearby.mayKeep = mayKeep
        #if DEBUG
            if DebugScene.requested != nil { return } // (nothing of the last start in a scene)
        #endif
        if mayKeep(),
           !NowScenes.hidesLocation { nearby.showKept(here: app.location.goodFix.map { LatLon($0.coordinate) }) }
    }
}

/// The first page: when to leave for work, for home and for the usual places, and below what leaves from here. Nothing has to be typed
/// (docs/layout.md, "Now").
struct NowPage: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(NowHome.self) private var home: NowHome?
    /// (where nobody has made one: in the tests)
    @State private var own: NowHome?

    var body: some View {
        if let home = home ?? own {
            NowPageContent(store: home.store, nearby: home.nearby, finder: home.finder)
        } else {
            PageFrame("Now") { EmptyView() }.onAppear { own = NowHome(app: app, search: search) }
        }
    }
}

private struct NowPageContent: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(LastWayStore.self) private var lastWay: LastWayStore?
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var still
    let store: NowStore
    let nearby: NearbyDepartures
    let finder: HereFinder
    @State private var swipes = CardSwipes()

    /// A missing Home or Work is not asked for any more.
    @AppStorage("santiago.now.enough-places") private var hasEnough = false

    private var isOnShow: Bool { scene == .active && app.isOnShow(.now, search) }

    /// (allowed to know where you are, everything begins at once)
    private var watch: [Bool] { [isOnShow, app.location.isAuthorized] }

    var body: some View {
        PageFrame("Now") {
            MinuteView(isOn: isOnShow, goes: store.goes(after: AppClock.now) + (lastWay?.goes ?? [])) { cards(
                store,
                now: $0.timeIntervalSince1970
            ) }
            PaceNotice()
            if !needsLocation {
                NearbyDeparturesView(model: nearby, finder: finder, isOnShow: isOnShow).padding(.top, 10)
            }
        }
        .modifier(ClosesCards(swipes: swipes, isOnShow: isOnShow))
        .onChange(of: isOnShow, initial: true) { _, on in if on { finder.begin(app.location) } }
        .refreshable {
            if finder.place != .exact { finder.begin(app.location); app.location.renew() }
            await store.refreshAll(true)
            await nearby.refresh(finder, app.location, directory: app.stops, force: true)
            Haptics.refreshed()
        }
        .task(id: watch) {
            if isOnShow { await store.run() }
        }
        .task(id: watch) { if isOnShow { await app.location.keepFixGood(for: "now") } }
        // (it may have opened while another page was on show)
        .task(id: isOnShow ? app.engine.opened : 0) {
            if isOnShow { await store.engineOpened(app.engine.opened) }
        }
        // (this page is always there: back from a departure's vehicle the map is as it was)
        .onChange(of: app.mapPath) { old, path in search.mapReturn?.moved(
            from: old,
            to: path,
            willReturn: vehicles.stopFollowing
        ) }
    }

    /// The app may not know where you are, and it can be asked for.
    private var needsLocation: Bool { NowScenes.hidesLocation || (!app.location.isAuthorized && store.here == nil) }

    @ViewBuilder private func cards(_ store: NowStore, now: Double) -> some View {
        let saved = store.journeys.placed(now: now)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(saved.above) { savedCard($0, now: now) }
            if needsLocation {
                QuietRow(
                    symbol: "location",
                    title: Text("Show what leaves near you"),
                    detail: Text("Your location shows the stops around you and starts journeys there.")
                ) {
                    askForLocation()
                }
            } else {
                if store.isRough {
                    QuietRow(
                        symbol: "location",
                        title: Text("Your exact location is needed"),
                        detail: Text(
                            "The app only knows roughly where you are. To say when to leave it needs “Precise Location”."
                        )
                    ) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } else if let note = HereNote.of(
                    isKnown: store.here != nil,
                    finder.place,
                    stopsAreRough: nearby.isRough,
                    stopsAreSought: nearby.phase == .loading,
                    isOnline: store.isOnline
                ) {
                    QuietLine(text: note.text, symbol: note == .missing ? "location.slash" : "location").padding(
                        .bottom,
                        4
                    )
                }
                // (said once, not on each card and at each stop)
                if store.here != nil || nearby.phase == .shown, store.isOnline { EngineLine() }
                ForEach(store.cards) { c in LeaveCard(
                    card: c,
                    shown: store.shown(c, now: now),
                    now: now,
                    store: store,
                    swipes: swipes,
                    swipe: swipes.of(c.id)
                ).zIndex(c.target.isPinned ? 1 : 0) }
            }
            ForEach(saved.below) { savedCard($0, now: now) }
            SavedJourneysMore(placed: saved, store: store.journeys)
            LeaveReminders(now: now)
            LastWayRow(now: now)
            if store.missing.count == 2 {
                QuietRow(symbol: AppSymbol.house, title: Text("Add Home and Work")) { search.startAssigning(.home) }
            } else if let role = store.missing.first, !hasEnough {
                QuietRow(
                    symbol: role.icon.symbol,
                    title: role == .home ? Text("Set home") : Text("Set work"),
                    putAway: { withAnimation(.smooth) { hasEnough = true } }
                ) {
                    search.startAssigning(role)
                }
            }
        }
        .padding(.top,
                 saved.above
                     .isEmpty && (needsLocation || store.cards.isEmpty && saved.below.isEmpty) ? 8 :
                     0) // (a row without a card's edge, right under the heading)
        .animation(still ? nil : .smooth, value: [saved.above.map(\.id), store.cards.map(\.id), saved.below.map(\.id)])
    }

    private func savedCard(_ c: SavedCard, now: Double) -> some View {
        SavedJourneyCard(
            card: c,
            note: store.journeys.note(c, now: now, isOnline: store.isOnline),
            now: now,
            store: store.journeys,
            swipes: swipes,
            swipe: swipes.of(c.id)
        ).zIndex(c.isPinned ? 1 : 0)
    }

    /// The question of the system; once it was answered with no, only the iPhone's Settings can change that.
    private func askForLocation() {
        if app.location.authorization == .notDetermined { app.location.start() }
        else if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// "Work · Bus 107 · Bay T · there 08:15 · Leave in 6 min".
struct LeaveCard: View {
    let card: NowStore.Card
    let shown: NowShown
    let now: Double
    let store: NowStore
    let swipes: CardSwipes
    let swipe: CardSwipe
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var still

    private var place: AppPlace { card.target.to.searchResult.appPlace }

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        Button { search.planFromHere(to: place) } label: {
            // (very large text: how soon stands under the name)
            let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
                AnyLayout(HStackLayout(spacing: 14))
            layout {
                CardSymbol(symbol, isPinned: isLarge && card.target.isPinned)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        name.font(.title3.weight(.semibold)).lineLimit(isLarge ? 4 : 2)
                        if card.target.isPinned, !isLarge { CardPin() }
                    }
                    detail
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                switch shown {
                case .option(let next, _, let isDim): LeaveIn(option: next, now: now).opacity(isDim ? 0.35 : 1)
                case .searching: ProgressView()
                default: EmptyView()
                }
            }
            .padding(18)
            .frame(minHeight: 84)
            .background(Palette.tile, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(CardPress { [swipe, swipes] in swipe.isDragged || swipes.isScrolling && TouchWatch.isHere })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityInputLabels([title]) // (Voice Control: "Tap Work", not the whole sentence)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows the connections")
        .accessibilityActions { actions }
        .contextMenu { actions }
        .contentShape(.contextMenuPreview, shape)
        .modifier(SwipeCard(
            swipe: swipe,
            swipes: swipes,
            shape: shape,
            goesAtOnce: card.target.kind == .route,
            isPinned: card.target.isPinned,
            id: card.id,
            delete: delete,
            pin: pin
        ))
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    private var symbol: String {
        switch card.target.kind {
        case .home: AppSymbol.house
        case .work: "briefcase"
        case .route: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    private var title: String {
        switch card.target.kind {
        case .home: String(localized: "Home")
        case .work: String(localized: "Work")
        case .route: card.target.to.title
        }
    }
    private var name: Text { Text(verbatim: title) }

    /// The first ride and its platform, and when you are there; else why there is nothing.
    @ViewBuilder private var detail: some View {
        Group {
            switch shown {
            case .option(let next, let note, let isDim):
                Group {
                    if let line = next.lineText {
                        // (where the line needs two the delay stands under it, not in the middle of its end)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                ride(line, next); DelayText(minutes: next.late)
                            }
                            VStack(alignment: .leading, spacing: 3) { ride(line, next); DelayText(minutes: next.late) }
                        }
                        if let quay = next.quay, quay.planned != nil {
                            Label { Text(line: quay.text) } icon: { Image(systemName: "exclamationmark.triangle") }
                                .foregroundStyle(Palette.alert)
                        }
                    }
                    PartsText([String(localized: "there \(SwissTime.clock(UInt32(next.arrive)))"), next.changesText]
                        .compactMap(\.self).joined(separator: "\u{A0}· ")).monospacedDigit()
                    if let walk = next.walkNote { Text(verbatim: walk) }
                }
                .opacity(isDim ? 0.5 : 1)
                if let note { Text(verbatim: note.text) }
            case .noWay: Text("No connection found right now")
            case .noInternet: Text("No internet connection")
            case .failed: Text("Connections could not be loaded")
            case .finding, .notFound, .rough, .searching: EmptyView() // (the page says it once, not each card)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func ride(_ line: String, _ next: NowOption) -> some View {
        PartsText([line, next.quay?.planned == nil ? next.quay?.title : nil].compactMap(\.self)
            .joined(separator: "\u{A0}· "))
    }

    private var spoken: String {
        let says: [String?] = switch shown {
        case .option(let next, let note, let isDim):
            [next.spokenWhen(now: now),
             [next.lineText, next.quay?.text, next.late > 0 ? SheetTime.spoken(late: next.late) : nil]
                 .compactMap(\.self).joined(separator: ", "),
             String(localized: "arrive \(SwissTime.clock(UInt32(next.arrive)))"), next.changesText, next.walkNote,
             note?.text,
             isDim ? String(localized: "Searching…") : nil]
        case .finding: [String(localized: "Finding where you are…")]
        case .notFound: [String(localized: "No location found")]
        case .rough: [String(localized: "Your location is only approximate")]
        case .searching: [String(localized: "Searching…")]
        case .noWay: [String(localized: "No connection found right now")]
        case .noInternet: [String(localized: "No internet connection")]
        case .failed: [String(localized: "Connections could not be loaded")]
        }
        return ([title, card.target.isPinned ? String(localized: "Pinned") : nil] + says).compactMap(\.self)
            .filter { !$0.isEmpty }.joined(separator: ". ")
    }

    @ViewBuilder private var actions: some View {
        Button(
            card.target.isPinned ? "Unpin" : "Pin",
            systemImage: card.target.isPinned ? "pin.slash" : "pin",
            action: pin
        )
        Button("Show on map", systemImage: "map") {
            app.page = .map
            search.select(card.target.to.searchResult)
        }
        switch card.target.kind {
        case .home, .work:
            let role: SavedRole = card.target.kind == .home ? .home : .work
            Button("Change", systemImage: "pencil") { search.startAssigning(role) }
        case .route:
            Button("Save", systemImage: "star") { if search.role(of: place) == nil { search.toggleStar(place) } }
        }
        Button("Remove", systemImage: "trash", role: .destructive) { remove() }
    }

    private var motion: Animation? { still ? nil : .smooth }

    /// Up above the others, or back among them.
    private func pin() {
        let t = card.target
        Haptics.play(.toggle(!t.isPinned))
        withAnimation(motion) {
            guard t.isPinned else { return store.pin(t) }
            // (nothing but the pin kept it here: that is said, with a way back)
            guard let gone = store.unpin(t) else { return }
            search
                .flash(String(localized: "“\(title)” is no longer pinned"), .done) { [store, motion] in
                    withAnimation(motion) { store.cameBack(gone) }
                }
        }
    }

    /// By a swipe or the bin behind the card: it goes to the side first.
    private func delete() {
        swipes.close(swipe, still: still)
        swipes.gone(swipe)
        if still { remove() } else { swipe.leave { remove() } }
    }

    private func remove() {
        withAnimation(motion) { takeAway() }
    }

    private func takeAway() {
        let gone = store.forget(card.id)
        swipes.forget(card.id)
        let place = card.target.to, isBack = { [store, motion] in withAnimation(motion) { store.cameBack(gone) } }
        switch card.target.source {
        case .savedPlace(let id): if let s = search.saved.list.first(where: { $0.id == id }) { search.removeSaved(
                s,
                isBack: isBack
            ) }
        case .history: search.removeRecent(place: place, isBack: isBack)
        // (what the history may have of it, perhaps switched off, had no part in this card)
        case .pin: search.flash(String(localized: "“\(place.title)” removed"), .done, undo: isBack)
        }
    }
}

/// "Leave in" and, large, how soon: the one thing the page is opened for. A walk: how long it takes.
struct LeaveIn: View {
    let option: NowOption
    let now: Double

    var body: some View {
        // (on foot all the way it is always time to leave: large is how long it takes)
        let m = option.isWalk ? max(1, Int(((option.arrive - option.leave) / 60).rounded(.up))) : NowOption.minutes(
            option.leave,
            now: now
        )
        HowSoon(word: option.isWalk ? "On foot" : m == nil ? "Leave at" : m == 0 ? "Leave" : "Leave in",
                large: m.map { $0 == 0 ? String(localized: "Now") : SwissTime.minutes($0) } ?? SwissTime
                    .clock(UInt32(option.leave)), minutes: m,
                day: m == nil ? NowOption.otherDay(option.leave, now: now) : nil)
    }
}

/// A card's end: a word, and large below it the minutes or the time.
struct HowSoon: View {
    let word: LocalizedStringKey
    let large: String
    /// (that they count down)
    var minutes: Int?
    var day: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 0) {
            Text(word).font(.subheadline).foregroundStyle(.secondary)
            Text(verbatim: large)
                .font(.title.bold().monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
                .animation(.snappy, value: minutes)
            if let day { Text(verbatim: day).font(.subheadline).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: !typeSize.isAccessibilitySize,
                   vertical: true) // (under the name it has the card's width and may break)
    }
}

/// One line that offers something, without a card's weight. `putAway`: a ✕ at its end, for who does not want it.
struct QuietRow: View {
    let symbol: String
    let title: Text
    var detail: Text?
    var putAway: (() -> Void)?
    var putAwayLabel: LocalizedStringKey = "Don’t show this again"
    /// The arrow at its end; not where something else stands there.
    var hasArrow = true
    let action: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 14) {
                    Image(symbol: symbol).font(.title3).rowSymbol(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        title.font(.body.weight(.medium))
                        if let detail { detail.font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if putAway == nil,
                       hasArrow
                    {
                        Image(systemName: "chevron.forward").font(.footnote.weight(.medium)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.vertical, 8)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            if let putAway {
                Button(action: putAway) {
                    Image(systemName: "xmark").font(.footnote.weight(.medium)).foregroundStyle(.secondary).frame(
                        width: 44,
                        height: 44
                    ).contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                .padding(.trailing, -15) // (its ✕ stands where the others have their arrow)
                .accessibilityLabel(putAwayLabel)
            }
        }
        .padding(.horizontal, 18)
    }
}

private extension HereNote {
    var text: Text {
        switch self {
        case .finding: Text("Finding where you are…")
        case .rough: Text("Your location is only approximate")
        case .missing: Text("No location found")
        }
    }
}

extension NowShown.Note {
    /// "No internet · as of 14:05"
    var text: String {
        let t = SwissTime.clock(UInt32(asked))
        return switch why {
        case .old: String(localized: "As of \(t)")
        case .noInternet: String(localized: "No internet · as of \(t)")
        case .failed: String(localized: "Not updated · as of \(t)")
        }
    }
}

private extension NowOption {
    /// "1 change"; nil for a direct one.
    var changesText: String? {
        changes < 1 ? nil : changes == 1 ? String(localized: "1 change") : String(localized: "\(changes) changes")
    }

    func spokenWhen(now: Double) -> String {
        if isWalk { return String(localized: "On foot · \(SwissTime.shortDuration(Int(arrive - leave)))") }
        return NowOption.minutes(leave, now: now)
            .map {
                $0 == 0 ? String(localized: "Leave now") :
                    String(localized: "Leave in \(SwissTime.shortDuration($0 * 60))")
            }
            ?? [String(localized: "Leave at \(SwissTime.clock(UInt32(leave)))"), NowOption.otherDay(leave, now: now)]
            .compactMap(\.self).joined(separator: ", ")
    }

    /// "Bus 107", "IC 1".
    var lineText: String? {
        guard let line else { return nil }
        let shown = ShownLine(line)
        // (a number alone says too little: "Bus 107"; "IC 1" says it all)
        return shown.label.first?.isNumber == true ? "\(shown.mode.word) \(shown.label)" : shown.label
    }
}

extension ShownLine {
    nonisolated init(_ l: NowOption.Line) {
        self.init(
            category: l.category,
            number: l.number,
            operator: l.operator,
            to: l.to
        )
    }
}

/// What a card on Now is for. With very large text it stands over the words, and the pin beside it: beside the name that one would take a third of its line.
struct CardSymbol: View {
    let symbol: String, isPinned: Bool

    init(_ symbol: String, isPinned: Bool) {
        (self.symbol, self.isPinned) = (symbol, isPinned)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(symbol: symbol).font(.system(size: 21)).frame(width: 30).accessibilityHidden(true)
            if isPinned { CardPin().accessibilityHidden(true) }
        }
    }
}

/// The sign of a pinned card. (VoiceOver has the word, in the card's own.)
struct CardPin: View {
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Image(systemName: "pin")
            .font(size.isAccessibilitySize ? .system(size: 19, weight: .medium) : .footnote.weight(.medium))
            .foregroundStyle(.secondary)
    }
}
