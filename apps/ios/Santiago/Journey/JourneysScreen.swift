import SwiftUI

/// The journey planner's sheet: the trip, and the journeys the engine offers for it (docs/journeys.md, apps/web/src/app/sheet-content.ts).
/// Tapping a journey chooses it (the map draws it) and opens its steps.
struct JourneysScreen: View {
    /// On a page of its own rather than over the map: the trip's ends are on it too.
    var isPage = false
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SettingsStore.self) private var settings
    @Environment(TrackingStore.self) private var tracking
    @Environment(OnboardStore.self) private var onboard
    @Environment(TripAddons.self) private var tripAddons: TripAddons?
    @Environment(SearchStore.self) private var search
    @Environment(\.page) private var page
    @Environment(\.route) private var route

    /// On foot rather than by public transport, where both are offered.
    @State private var onFoot = false
    /// The other journeys of a link whose own is not offered any more.
    @State private var showOthers = false
    @State private var pulled = false
    @State private var share: ShareItems?
    /// Not shown yet: whatever the map showed before, it is fitted to the trip.
    @State private var isNew = true
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var still

    /// There is something to go back to: a place, a board or an event the way was asked from.
    private var hasBack: Bool { (app.path.firstIndex(of: .journeys) ?? 0) > 0 }

    /// What decides that the journeys are planned again: the two ends, as chosen.
    private var tripKey: String { "\(app.originID ?? "")|\(app.to?.id ?? "")|\(app.isStartRough)" }

    var body: some View {
        ScrollViewReader { scroll in
            screen.task(id: store.phase == .loaded ? store.tripNumber : nil) {
                // (once the sheet has its height)
                guard (try? await Task.sleep(for: .milliseconds(350))) != nil,
                      let best = store.bestToShow() else { return }
                withAnimation(still ? nil : .snappy) { scroll.scrollTo(JourneyAnchor(id: best), anchor: .center) }
            }
        }
    }

    private var screen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if isPage {
                    PageTitle(store.join != nil ? Text("Join this trip") : Text("Timetable"))
                    TripEditor(isPage: true).padding(.bottom, 10)
                }
                if store.join != nil { joining }
                if !isOnboardIdle { OnboardCard().padding(.vertical, 10) }
                if app.isStartRough, store.join?.needsStart != true { RoughStartNote() }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            // (what is listed, not the page: found while the sheet still comes up, the journeys would animate its safe area too, and the
            // head would stay as far down as the sheet was just then)
            .animation(.snappy(duration: 0.25), value: store.phase)
        }
        .sceneScroll()
        .cardEdges()
        .cardHead { header }
        .ownHeader(swipesBack: isPage ||
            hasBack) // (from the first screen of the trip only ✕ leads out: it ends the trip)
        .refreshable {
            pulled = true
            await store.refresh()
            if store.phase == .loaded { Haptics.refreshed() } // (else what went wrong is felt already)
            pulled = false
        }
        .sharesJourney($share)
        .task(id: tripKey) { store.planIfNeeded() }
        .background { PositionWatch() }
        .onAppear {
            onFoot = store.selected?.isWalkOnly == true
            if isNew {
                (isNew, store.fitted) = (false, nil)
                aim()
            }
            fitSelected()
            store.listIsBack()
        }
        .onChange(of: store.tripNumber) { _, _ in
            showOthers = false
            aim()
        }
        .onChange(of: store.selected?.isWalkOnly) { _, walk in onFoot = walk == true }
        .onChange(of: fitKey) { _, _ in fitSelected() }
        .onChange(of: app.path.last) { _, last in if last == .journeys { fitSelected() } }
        // (its times stand still while one of its journeys, another page, the search or a cover lies over it)
        .onChange(of: app.isLookedAt(page, route, search)) { _, isBack in if isBack { store.listIsBack() } }
    }

    @ViewBuilder private var header: some View {
        if isPage {
            let isOnMap = store.phase == .loaded && store.selected != nil
            PageBar(onBack: { back() }, onMap: isOnMap ? { app.showOnMap() } : nil)
        } else {
            JourneyHeader(
                title: store.join != nil ? Text("Join this trip") : Text("Journeys"),
                onBack: hasBack ? { back() } : nil
            ) { app.closeTrip() }
        }
    }

    private func back() {
        if app.path.last == .journeys { app.path.removeLast() }
    }

    private var isOnboardIdle: Bool { if case .idle = onboard.state { return true } else { return false } }
    /// The same journeys are asked for again: they stay as they are meanwhile.
    private var refreshing: Bool { pulled || store.isRefreshing }
    private var isSameTrip: Bool { store.plannedTo?.id == app.to?.id && store.plannedFrom?.id == app.originID }

    // MARK: What there is

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle: idle
        case .loading where store.all.isEmpty || !(refreshing || isSameTrip):
            if let stand = store.waitsFor { EngineNote(stand: stand) } else { busy }
            if let copy = store.copy { JourneyCopyCard(copy: copy) }
            JourneySkeleton()
        case .noRoute:
            SheetNote(verbatim: store.query.windowS == nil ? JourneyTrip.Message.noWay :
                String(localized: "No journeys in this range. Try a wider time range or change your walking limit."),
                symbol: "point.topleft.down.to.point.bottomright.curvepath")
            {
                leaveNow
            }
            onboardHere
        case .failed(let message):
            // (planned by itself once the timetable is there)
            // (by how it is now, not as it was when the trip failed)
            if store.failedFor != nil, case let now = app.engine.stand, now != .ready, now != .away,
               now != .offline || store.isOnline
            {
                EngineNote(stand: now)
            } else {
                SheetNote(verbatim: store.failedFor != nil && !store.isOnline ? JourneyTrip.Message.offline : message,
                          symbol: store.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                {
                    if store.canRetry { Button("Try again") { store.plan() }.mainButton() } else { leaveNow }
                }
            }
            if !store.canRetry { onboardHere }
            if store.canRetry, let copy = store.copy { JourneyCopyCard(copy: copy) }
        default:
            if store.isSharedMissing, !showOthers {
                SheetNote(
                    "The shared connection is no longer offered.",
                    detail: store.shared.map { Text(verbatim: $0.shareText(now: AppClock.now)) },
                    symbol: "link"
                ) {
                    WrapLayout(spacing: 8, lineSpacing: 8) {
                        Button("See available routes") { withAnimation(.snappy) { showOthers = true } }
                            .buttonStyle(.chip())
                        Button { share = store.shareShared() } label: { Label(
                            "Share journey",
                            systemImage: "square.and.arrow.up"
                        ) }
                        .buttonStyle(.chip())
                    }
                }
            } else {
                if store.phase == .loading, !refreshing {
                    if let stand = store.waitsFor { EngineNote(stand: stand) } else { busy }
                }
                results.opacity(store.phase == .loading && !refreshing ? 0.5 : 1)
                    .disabled(store.phase == .loading && !refreshing) // (those of the time before are not to be opened)
            }
        }
    }

    @ViewBuilder private var idle: some View {
        if store.isReadingLink {
            busy
        } else if app.to == nil, isPage {
            TimetableStart()
        } else if app.to == nil {
            SheetNote(
                "Where to?",
                detail: Text("Pick a destination above, or search for a place and tap Directions."),
                symbol: AppSymbol.directions
            )
            SavedJourneysList()
        } else if store.join?.needsStart == true {
            SheetNote(
                "Where do you start?",
                detail: Text("Pick a start above to see where you can get on."),
                symbol: "person.2"
            )
        } else if app.location.isAuthorized {
            busy
        } else {
            SheetNote(
                "Where are you starting from?",
                detail: Text("Pick a start above, or turn on location."),
                symbol: "location.slash"
            )
        }
    }

    private var busy: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(store.phase == .idle && !store.isReadingLink ? "Finding where you are…" : "Finding a connection…")
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    /// "Already on board?" where no journey was found: the ride may be one the traveller is on.
    @ViewBuilder private var onboardHere: some View { if isOnboardIdle,
                                                         onboard.available { askOnboard.frame(maxWidth: .infinity) }
    }

    private var askOnboard: some View {
        Button { Task { await onboard.find() } } label: { moreLabel(Text("Already on board?"), symbol: "tram") }
            .buttonStyle(.words)
            .accessibilityHint("Tell me where to get off")
    }

    /// "Earlier" at the leading edge, "Already on board?" at the other; below each other with very large text.
    @ViewBuilder private func above(earlier: Bool) -> some View {
        let asks = isOnboardIdle && onboard.available
        if earlier || asks {
            let layout = size
                .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) :
                AnyLayout(HStackLayout(spacing: 12))
            layout {
                if earlier { self.earlier }
                if !size.isAccessibilitySize { Spacer(minLength: 0) }
                if asks { askOnboard }
            }
        }
    }

    @ViewBuilder private var leaveNow: some View {
        if !store.query
            .isNow
        {
            Button("Leave now") { Haptics.play(.select); store.query = .init(); store.plan() }.buttonStyle(.chip())
        }
    }

    private var joining: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label("Getting on your friend's trip", systemImage: "person.2.fill").labelStyle(TightLabel())
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("Back to the trip") { store.leaveJoin() }.foregroundStyle(Palette.accentInk).frame(minHeight: 44)
        }
        .font(.subheadline)
    }

    // MARK: The journeys

    @ViewBuilder private var results: some View {
        if let walk = store.walkOnly, !store.journeys.isEmpty { tabs(walk) }
        if let walk = store.walkOnly, onFoot || store.journeys.isEmpty {
            above(earlier: false)
            if let t = store.timelines[walk.id] { walkCard(walk, t) }
        } else {
            TripOffers()
            above(earlier: store.canEarlier)
            Ticking(every: 10) { now in
                VStack(alignment: .leading, spacing: 0) {
                    if let clock = store
                        .asOf
                    { QuietLine(text: Text("As of \(clock)"), symbol: "clock.arrow.circlepath").padding(
                        .vertical,
                        6
                    ) }
                    list(now: now)
                }
            }
            if store.canLater { later }
            if let end = store.timetableEnd { QuietLine(text: Text(verbatim: end), symbol: "calendar").padding(
                .vertical,
                12
            ) }
        }
    }

    private func tabs(_ walk: Journey) -> some View {
        // as the rows and the walk's card say it
        func minutes(_ j: Journey) -> Int {
            store.timelines[j.id].map { SwissTime.shownMinutes(
                from: $0.start,
                to: $0.end
            ) } ?? j.durationS / 60
        }
        let fastest = store.journeys.map(minutes).min() ?? 0
        return Picker("Way to go", selection: Binding(get: { onFoot }, set: { foot in
            Haptics.play(.select)
            onFoot = foot
            if let j = foot ? walk : store.journeys.first(where: { $0.id == store.bestID }) ?? store.journeys
                .first { store.select(j) }
        })) {
            Text(line: String(localized: "Public transport · \(SwissTime.shortDuration(fastest * 60))")).tag(false)
            Text(
                line: String(
                    localized: "On foot · \(store.timelines[walk.id].map { SwissTime.shortDuration(from: $0.start, to: $0.end) } ?? SwissTime.shortDuration(walk.durationS))"
                )
            )
            .tag(true)
        }
        .pickerStyle(.segmented)
        .padding(.vertical, 8)
    }

    private func list(now: Date) -> some View {
        let meetings = store.join?.meetings ?? [:], ctx = SheetContext(app: app, store: store, now: now)
        let spans = Dictionary(
            store.journeys.compactMap { j in tripAddons.map { (j.id, $0.times(of: j)) } },
            uniquingKeysWith: { a, _ in a }
        )
        var made = JourneyListModel.rows(
            store.journeys.compactMap { store.timelines[$0.id] },
            meetings: meetings,
            all: store.join?.all == true,
            open: store.selectedID,
            onboard: store.onboardJourney.map { [$0.id] } ?? [],
            spans: spans,
            ctx
        )
        let shown = made.rows.compactMap(\.meeting), alerts = made.rows.compactMap(\.alert?.text),
            texts = OperatorTexts.shared
        for i in made.rows.indices {
            guard let text = made.rows[i].alert?.text else { continue }
            made.rows[i].alert?.text = texts.shown(text)
            made.rows[i].isAlertTranslated = texts.isTranslated(text)
        }
        return VStack(alignment: .leading, spacing: JourneyTile.gap) {
            ForEach(made.rows) { row in
                if let day = row.day {
                    Text(verbatim: day).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(
                        .top,
                        10
                    ).accessibilityAddTraits(.isHeader)
                }
                Button { open(row.id) } label: {
                    JourneyRow(
                        row: row,
                        comparison: store.comparison(row),
                        isOnMap: !isPage && store.selected?.id == row.id,
                        scale: row.meeting.flatMap { JoinScale($0, among: shown) }
                    )
                }
                .buttonStyle(PressFade())
                .contextMenu { menu(row) }
                .contentShape(.contextMenuPreview, JourneyTile.shape)
                .id(JourneyAnchor(id: row.id))
            }
            if made.hidden > 0 {
                Button { withAnimation(.snappy) { store.showAllMeetings() } } label: { moreLabel(
                    Text("More ways to meet"),
                    symbol: "chevron.down"
                ) }
                .buttonStyle(.words)
            }
        }
        .task(id: [AppText.language.tag] + alerts) { for text in Set(alerts) { await texts.translate(text) } }
    }

    /// What can be done with a journey without opening it.
    @ViewBuilder private func menu(_ row: JourneyRowModel) -> some View {
        if let j = store.journey(id: row.id) {
            if !row.gone {
                Button("Start journey", systemImage: "location") {
                    store.select(j)
                    if !store.isFollowed(j) { app.open(.journeyDetail(j.id)) }
                    tracking.open(j)
                }
            }
            if isPage {
                Button("Show on the map", systemImage: "map") {
                    store.select(j); app.open(.journeyDetail(j.id)); app.showOnMap()
                }
            }
            JourneyKeepItems(journey: j, share: $share)
        }
    }

    private func walkCard(_ walk: Journey, _ t: JourneyTimeline) -> some View {
        let head = t.head(SheetContext(app: app, store: store, now: AppClock.now))
        return Button { open(walk.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                if let day = head.day { Text(verbatim: day).font(.headline) }
                Text(verbatim: SwissTime.shortDuration(from: t.start, to: t.end)).font(.title.bold())
                PartsText("\(JourneyTimeline.distance(Double(t.walkMetres(0) ?? Int(walk.api.walkM)))) · \(head.times)")
                    .monospacedDigit().foregroundStyle(.secondary)
                Label("Walking directions", systemImage: "figure.walk").labelStyle(TightLabel())
                    .foregroundStyle(Palette.accentInk).padding(
                        .top,
                        6
                    )
            }
            .journeyTile()
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var earlier: some View {
        Button { Task { await store.loadMore(earlier: true) } } label: {
            moreLabel(Text(store.isLoadingEarlier ? "Loading earlier journeys…" : "Earlier"), symbol: "chevron.up")
        }
        .buttonStyle(.words)
        .disabled(store.loadingMore)
        .accessibilityLabel("Earlier journeys")
    }

    /// The end of the list: a quiet word in the middle, tappable over the whole width.
    private var later: some View {
        let loading = store.loadingMore && !store.isLoadingEarlier
        return Button { Task { await store.loadMore(earlier: false) } } label: {
            Text("More")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .opacity(loading ? 0 : 1)
                .overlay { if loading { ProgressView().controlSize(.small) } }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.words)
        .disabled(store.loadingMore)
        .accessibilityLabel(loading ? "Loading later journeys…" : "Later journeys")
    }

    private func moreLabel(_ text: Text, symbol: String) -> some View {
        Label { text } icon: { Image(systemName: symbol) }
            .labelStyle(TightLabel(spacing: 6))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.accentInk)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func open(_ id: String) {
        withAnimation(still ? nil : .snappy) { store.select(id: id) }
        app.open(.journeyDetail(id))
    }

    // MARK: The map

    /// What the map is fitted to once the journeys are in: the trip and the chosen journey's rides.
    private var fitKey: String? { store.phase == .loaded ? JourneyFit.key(
        trip: store.tripNumber,
        journey: store.selected
    ) : nil }

    /// The map goes to a new trip's ends as soon as it is asked for, so that what is there comes while the engine plans.
    private func aim() {
        guard store.phase == .loading, let ends = store.asked else { return }
        store.aimed = nil
        guard app.tripHasMap else { return }
        JourneyMapLayer.fit(ends: ends, app: app)
        store.aimed = app.map.moves
    }

    /// The map shows the chosen journey whole: for a new trip and for another journey, not for a refresh of the times
    /// and not while a step has the camera; back from one it is shown whole again. A new trip's ends are seen already: it moves once more only where
    /// the way goes out of sight, and not once the traveller has moved it.
    private func fitSelected() {
        guard app.page != .map || app.tripHasMap else { return }
        let looksAtStep = store.focusedPart != nil && app.path.last != .journeys
        guard JourneyFit.shouldFit(last: store.fitted, key: fitKey, focused: looksAtStep),
              let j = store.selected else { return }
        let aimed = store.aimed
        (store.fitted, store.aimed) = (fitKey, nil)
        guard app.page == .map, JourneyFit.moves(
            aimed: aimed,
            now: app.map.moves,
            isSeen: JourneyMapLayer.shows(j, app: app)
        ) else { return }
        JourneyMapLayer.fit(j, app: app)
    }
}

/// Tells the store of each new position. A view of its own: read in the list's, each fix would draw every row again.
private struct PositionWatch: View {
    @Environment(LocationService.self) private var location
    @Environment(JourneyStore.self) private var store

    var body: some View { Color.clear.onChange(of: location.location, initial: true) { store.positionCame() } }
}

/// A journey's row, for the list to go to.
private struct JourneyAnchor: Hashable { var id: String }

extension SheetContext {
    /// How the settings and the trip on show word a journey.
    init(app: AppModel, store: JourneyStore, journey: Journey? = nil, now: Date) {
        let s = app.settings.settings.effective
        self.init(
            now: now.timeIntervalSince1970,
            stepFree: s.stepFree,
            fewerStairs: s.fewerStairs,
            lessOutside: store.routePreferences.lessOutside,
            maxWalkMin: Int(s.maxWalkMin),
            origin: store.plannedFrom.map { JourneyEnd($0).title } ?? JourneyEnd.yourLocation,
            onboard: journey != nil && store.onboardJourney?.id == journey?.id,
            meeting: journey.flatMap { store.join?.meetings[$0.id] }
        )
    }
}

/// The journey as it was when the app was last left, while there is no answer.
struct JourneyCopyCard: View {
    let copy: JourneyCopy

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: copy.title).font(.headline)
            ForEach(Array(copy.rides.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        "\(Text(verbatim: r.dep).monospacedDigit()) \(Text(verbatim: r.line).bold()) from \(place(r.from, r.fromAt))"
                    )
                    HStack(alignment: .firstTextBaseline, spacing: 4) { // (no "at": that text is for times)
                        Text(verbatim: r.arr).monospacedDigit()
                        Text(verbatim: place(r.to, r.toAt))
                    }
                    .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func place(_ name: String, _ platform: String) -> String {
        platform.isEmpty ? name : "\(name), \(platform)"
    }
}
