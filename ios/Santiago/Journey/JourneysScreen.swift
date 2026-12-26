import SwiftUI

/// The journey planner's sheet: the trip, and the journeys the engine offers for it (docs/journeys.md, src/app/sheet-content.ts).
/// Tapping a journey chooses it (the map draws it) and opens its steps.
struct JourneysScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(TrackingStore.self) private var tracking
    @Environment(OnboardStore.self) private var onboard
    @Environment(TripAddons.self) private var tripAddons: TripAddons?
    @Environment(SearchStore.self) private var search
    @Environment(\.route) private var route

    /// On foot rather than by public transport, where both are offered.
    @State private var onFoot = false
    /// The other journeys of a link whose own is not offered any more.
    @State private var showOthers = false
    @State private var pulled = false
    /// Which way `loadMore` was last asked to go.
    @State private var loadsEarlier = false
    @State private var share: JourneySharing.Share?
    /// Not shown yet: whatever the map showed before, it is fitted to the trip.
    @State private var isNew = true
    @Environment(\.accessibilityReduceMotion) private var still

    /// There is something to go back to: a place, a board or an event the way was asked from.
    private var hasBack: Bool { (app.path.firstIndex(of: .journeys) ?? 0) > 0 }

    /// What decides that the journeys are planned again: the two ends, as chosen.
    private var tripKey: String { "\(app.originID ?? "")|\(app.to?.id ?? "")|\(app.isStartRough)" }

    var body: some View {
        ScrollViewReader { scroll in
            screen.task(id: store.phase == .loaded ? store.tripNumber : nil) {
                // (once the sheet has its height)
                guard (try? await Task.sleep(for: .milliseconds(350))) != nil, let best = store.bestToShow() else { return }
                withAnimation(still ? nil : .snappy) { scroll.scrollTo(JourneyAnchor(id: best), anchor: .center) }
            }
        }
    }

    private var screen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if store.join != nil { joining }
                if app.isStartRough, store.join?.needsStart != true { RoughStartNote() }
                if let message { without(message) } else { results }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.bottom, 16)
            // (what is listed, not the page: found while the sheet still comes up, the journeys would animate its safe area too, and the
            // head would stay as far down as the sheet was just then)
            .animation(.snappy(duration: 0.25), value: store.phase)
        }
        .sceneScroll()
        .sheetHead { header }
        .refreshable {
            pulled = true
            await store.refresh()
            if store.phase == .loaded { Haptics.refreshed() } // (else what went wrong is felt already)
            pulled = false
        }
        .sharesJourney($share)
        .task(id: tripKey) { store.planIfNeeded() }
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
            // (what was asked for is to be seen)
            if app.detent == .low, app.path.last == .journeys { app.detent = .mid }
            aim()
        }
        .refitsMap { if store.phase == .loaded, let j = store.selected { JourneyMapLayer.fit(j, app: app) } }
        .onChange(of: onlyOne, initial: true) { _, only in if let only { app.open(.journeyDetail(only)) } }
        .onChange(of: store.selected?.isWalkOnly) { _, walk in onFoot = walk == true }
        .onChange(of: fitKey) { _, _ in fitSelected() }
        .onChange(of: app.path.last) { _, last in if last == .journeys { fitSelected() } }
        // (its times stand still while one of its journeys, the search or a cover lies over it)
        .onChange(of: app.isLookedAt(route, search)) { _, isBack in if isBack { store.listIsBack() } }
    }

    /// There is nothing to choose: the one journey opens by itself.
    private var onlyOne: String? { store.phase == .loaded && !store.isSharedMissing && store.join == nil && store.opensAlone && store.allOpen.count == 1 && app.path.last == .journeys ? store.all.first?.id : nil }

    // MARK: The head

    @ViewBuilder private var header: some View {
        let back: (label: LocalizedStringKey, action: () -> Void)? = hasBack ? ("Back", { if app.path.last == .journeys { app.path.removeLast() } }) : nil
        if let message {
            JourneyHeader(back: back) { app.closeTrip() } title: {
                Text(verbatim: app.to?.shownName ?? String(localized: "Journey")).sheetTitle(18)
            } below: { JourneyMessage(text: message.text, button: message.button) }
        } else {
            JourneyHeader(back: back) { app.closeTrip() } title: {
                if let walk = store.walkOnly, !store.journeys.isEmpty { tabs(walk) } else { Text("Journeys").sheetTitle(22) }
            } below: {}
        }
    }

    /// Public transport or on foot (`.tabs`), each with how long it takes.
    private func tabs(_ walk: Journey) -> some View {
        // (as the rows and the walk's card say it)
        func seconds(_ j: Journey) -> Int { store.timelines[j.id].map { SwissTime.shownSeconds(from: $0.start, to: $0.end) } ?? j.durationS }
        return HStack(spacing: 4) {
            tab(WebIcon.K.rail, SwissTime.shortDuration(store.journeys.map(seconds).min() ?? 0), "Public transport", isFoot: false)
            tab(WebIcon.K.walk, SwissTime.shortDuration(seconds(walk)), "On foot", isFoot: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) { Palette.line.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("How to travel")
    }

    private func tab(_ icon: WebIcon, _ time: String, _ label: LocalizedStringKey, isFoot: Bool) -> some View {
        Button {
            guard onFoot != isFoot else { return }
            onFoot = isFoot
            if let j = isFoot ? store.walkOnly : store.journeys.first(where: { $0.id == store.bestID }) ?? store.journeys.first { store.select(j) }
        } label: {
            let isOn = onFoot == isFoot
            HStack(spacing: 8) { Icon(icon, size: 20); Text(verbatim: time).type(14, isOn ? 700 : 500).monospacedDigit() }
                .foregroundStyle(isOn ? Palette.ink : Palette.ink2)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .overlay(alignment: .bottom) { if isOn { UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3, style: .circular).fill(Palette.ink).frame(height: 3).padding(.horizontal, 12) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(verbatim: time))
        .accessibilityAddTraits(onFoot == isFoot ? .isSelected : [])
    }

    private var isOnboardIdle: Bool { if case .idle = onboard.state { return true } else { return false } }
    /// The same journeys are asked for again: they stay as they are meanwhile.
    private var refreshing: Bool { pulled || store.isRefreshing }

    // MARK: Without journeys

    private struct Message {
        var text: String
        var button: (title: LocalizedStringKey, icon: WebIcon?, action: () -> Void)?
        /// They are being looked for.
        var isBusy = false
        var canRetry = false
    }

    /// Why there are none to show, and what can be done about it; nil: there are.
    private var message: Message? {
        let busy = Message(text: String(localized: "Finding a connection…"), isBusy: true)
        switch store.phase {
        case .idle:
            if store.isReadingLink { return busy }
            if store.join?.needsStart == true { return Message(text: "\(String(localized: "Where do you start?")) \(String(localized: "Pick a start above to see where you can get on."))") }
            if app.location.isAuthorized { return Message(text: String(localized: "Finding where you are…")) }
            return Message(text: "\(String(localized: "Where are you starting from?")) \(String(localized: "Pick a start above, or turn on location."))")
        case .loading: return refreshing ? nil : busy
        case .noRoute: return Message(text: JourneyTrip.Message.noWay, button: leaveNow)
        case .failed(let text):
            guard store.canRetry else { return Message(text: text, button: leaveNow) }
            return Message(text: text, button: ("Try again", WebIcon.K.refresh, { store.plan() }), canRetry: true)
        case .loaded: return store.isSharedMissing && !showOthers ? Message(text: String(localized: "The shared connection is no longer offered.")) : nil
        }
    }

    private var leaveNow: (title: LocalizedStringKey, icon: WebIcon?, action: () -> Void)? {
        store.query.isNow ? nil : ("Leave now", nil, { store.query = .init(); store.plan() })
    }

    @ViewBuilder private func without(_ message: Message) -> some View {
        if store.phase == .loaded { sharedGone } else if message.isBusy {
            if let copy = store.copy { JourneyCopyCard(copy: copy) }
            ForEach(0..<4, id: \.self) { _ in Skeleton() }
        } else if message.canRetry { if let copy = store.copy { JourneyCopyCard(copy: copy) } } else if store.phase != .idle { OnboardCard() }
    }

    /// The journey of a link is not offered any more.
    private var sharedGone: some View {
        VStack(alignment: .leading, spacing: 0) {
            SharedSummary(text: store.shared.map { $0.description ?? $0.when(now: AppClock.now) }, place: store.shared?.to.subtitle)
            WrapLayout(spacing: 8, lineSpacing: 8) {
                Button("See available routes") { withAnimation(.snappy) { showOthers = true } }
                Button { share = .init { await store.shareShared() } } label: { HStack(spacing: 8) { Icon(WebIcon.K.share, size: 18); Text("Share journey") } }.disabled(share != nil)
            }
            .buttonStyle(.pill)
        }
    }

    private var joining: some View {
        WrapLayout(spacing: 12, lineSpacing: 0, isSpread: true) {
            QuietLine(text: Text("Getting on your friend's trip"), icon: WebIcon.K.join)
            Button { store.leaveJoin() } label: { Text("Back to the trip").type(14, 700).foregroundStyle(Palette.accentInk).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.words)
        }
        .padding(.horizontal, 9)
    }

    // MARK: The journeys

    @ViewBuilder private var results: some View {
        if !isOnboardIdle { OnboardCard() }
        if let walk = store.walkOnly, onFoot || store.journeys.isEmpty {
            if isOnboardIdle { OnboardCard() }
            if let t = store.timelines[walk.id] { walkCard(walk, t) }
        } else {
            TripOffers()
            tools
            Ticking(every: 10) { now in
                VStack(alignment: .leading, spacing: 0) {
                    if let clock = store.asOf { QuietLine(text: Text("As of \(clock)"), icon: WebIcon.K.clock).padding(.horizontal, 12).padding(.bottom, 8) }
                    list(now: now)
                }
            }
            if store.canLater { more(isLoading ? "Loading later journeys…" : "Later") { load(earlier: false) }.disabled(store.loadingMore).accessibilityLabel("Later journeys") }
        }
    }

    /// "Earlier" at the leading edge, "Already on board?" at the other (`.option-tools`).
    @ViewBuilder private var tools: some View {
        let asks = isOnboardIdle && onboard.available
        if store.canEarlier || asks {
            WrapLayout(spacing: 8, lineSpacing: 0, isSpread: true) {
                if store.canEarlier {
                    tool(WebIcon.K.up, 16, isLoadingEarlier ? "Loading earlier journeys…" : "Earlier") { load(earlier: true) }.disabled(store.loadingMore).accessibilityLabel("Earlier journeys")
                }
                if asks { tool(WebIcon.K.tram, 20, "Already on board?") { Task { await onboard.find() } }.accessibilityHint("Tell me where to get off") }
            }
            .padding(.horizontal, 9)
        }
    }

    private func tool(_ icon: WebIcon, _ size: CGFloat, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) { Icon(icon, size: size); Text(title).type(14, 700) }.foregroundStyle(store.loadingMore ? Palette.ink3 : Palette.accentInk).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.words)
    }

    /// A button over the whole width (`.more`).
    private func more(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) { Icon(WebIcon.K.down, size: 16); Text(title).type(14, 700) }
                .foregroundStyle(store.loadingMore ? Palette.ink3 : Palette.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay { RoundedRectangle(cornerRadius: 22, style: .circular).strokeBorder(Palette.tonal2, lineWidth: 1) }
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .circular))
        }
        .buttonStyle(PressFade())
        .padding(.bottom, 8)
    }

    private var isLoading: Bool { store.loadingMore && !loadsEarlier }
    private var isLoadingEarlier: Bool { store.loadingMore && loadsEarlier }
    private func load(earlier: Bool) {
        loadsEarlier = earlier
        Task { await store.loadMore(earlier: earlier) }
    }

    private func list(now: Date) -> some View {
        let meetings = store.join?.meetings ?? [:], ctx = SheetContext(app: app, store: store, now: now)
        let spans = Dictionary(store.journeys.compactMap { j in tripAddons.map { (j.id, $0.times(of: j)) } }, uniquingKeysWith: { a, _ in a })
        var made = JourneyListModel.rows(store.journeys.compactMap { store.timelines[$0.id] }, meetings: meetings, all: store.join?.all == true,
                                         open: store.selectedID, onboard: store.onboardJourney.map { [$0.id] } ?? [], spans: spans, ctx)
        let shown = made.rows.compactMap(\.meeting), alerts = made.rows.compactMap(\.alert?.text), texts = OperatorTexts.shared
        for i in made.rows.indices {
            guard let text = made.rows[i].alert?.text else { continue }
            made.rows[i].alert?.text = texts.shown(text)
            made.rows[i].isAlertTranslated = texts.isTranslated(text)
        }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(made.rows) { row in
                let isShown = store.selected?.id == row.id
                VStack(alignment: .leading, spacing: 0) {
                    Palette.line.frame(height: 1)
                    if let day = row.day { Text(verbatim: day).sheetType(14).foregroundStyle(Palette.ink).padding(.top, 16).padding([.horizontal, .bottom], 8).accessibilityAddTraits(.isHeader) }
                    Button { open(row.id) } label: { JourneyRow(row: row, scale: row.meeting.flatMap { JoinScale($0, among: shown) }) }
                        .buttonStyle(JourneyRowStyle(isShown: isShown))
                        .accessibilityValue(isShown ? Text("Shown on the map") : Text(verbatim: ""))
                        .accessibilityAddTraits(isShown ? .isSelected : [])
                        .contextMenu { menu(row) }
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .circular))
                }
                .id(JourneyAnchor(id: row.id))
            }
            if made.hidden > 0 { more("More ways to meet") { withAnimation(.snappy) { store.showAllMeetings() } } }
        }
        .task(id: [AppText.language.tag] + alerts) { for text in Set(alerts) { await texts.translate(text) } }
    }

    /// What can be done with a journey without opening it.
    @ViewBuilder private func menu(_ row: JourneyRowModel) -> some View {
        if let j = store.journey(id: row.id) {
            if offersStart(j) {
                Button("Start journey", systemImage: "location") {
                    store.select(j)
                    if !store.isFollowed(j) { app.open(.journeyDetail(j.id)) }
                    tracking.open(j)
                }
            }
            JourneyKeepItems(journey: j, share: $share)
        }
    }

    /// As at the foot of its own page.
    private func offersStart(_ j: Journey) -> Bool {
        guard let t = store.timelines[j.id] else { return false }
        var c = SheetContext(app: app, store: store, journey: j, now: AppClock.now)
        c.span = tripAddons?.times(of: j) ?? TripSpan()
        return t.offersStart(c, isFollowed: store.isFollowed(j))
    }

    /// `.walkcard`
    private func walkCard(_ walk: Journey, _ t: JourneyTimeline) -> some View {
        Button { open(walk.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: SwissTime.shortDuration(from: t.start, to: t.end)).type(30, 700, line: 33)
                    Text(verbatim: JourneyTimeline.distance(Double(t.walkMetres(0) ?? Int(walk.api.walkM)))).sheetType(16)
                }
                Text(line: t.head(SheetContext(app: app, store: store, now: AppClock.now)).times).sheetType(14).monospacedDigit().foregroundStyle(Palette.ink2)
                HStack(spacing: 4) { Text("Walking directions").sheetType(16, 700); Icon(WebIcon.K.right, size: 16) }.padding(.top, 6)
            }
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .circular))
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func open(_ id: String) {
        withAnimation(still ? nil : .snappy) { store.select(id: id) }
        app.open(.journeyDetail(id))
        app.detent = .mid // (from the list pulled all the way up too: its line is on the map, `showPicked` of src/app/sheet-content.ts)
    }

    // MARK: The map

    /// What the map is fitted to once the journeys are in: the trip and the chosen journey's rides.
    private var fitKey: String? { store.phase == .loaded ? JourneyFit.key(trip: store.tripNumber, journey: store.selected) : nil }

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
        guard app.tripHasMap else { return }
        let looksAtStep = store.focusedPart != nil && app.path.last != .journeys
        guard JourneyFit.shouldFit(last: store.fitted, key: fitKey, focused: looksAtStep), let j = store.selected else { return }
        let aimed = store.aimed
        (store.fitted, store.aimed) = (fitKey, nil)
        guard JourneyFit.moves(aimed: aimed, now: app.map.moves, isSeen: JourneyMapLayer.shows(j, app: app)) else { return }
        JourneyMapLayer.fit(j, app: app)
    }
}

/// A journey's row, for the list to go to.
private struct JourneyAnchor: Hashable { var id: String }

extension SheetContext {
    /// How the settings and the trip on show word a journey.
    init(app: AppModel, store: JourneyStore, journey: Journey? = nil, now: Date) {
        let s = app.settings.settings.effective
        self.init(now: now.timeIntervalSince1970, stepFree: s.stepFree, lessOutside: s.lessOutside, maxWalkMin: Int(s.maxWalkMin), shelter: .bundled,
                  origin: store.plannedFrom.map { JourneyEnd($0).title } ?? JourneyEnd.yourLocation,
                  onboard: journey != nil && store.onboardJourney?.id == journey?.id, meeting: journey.flatMap { store.join?.meetings[$0.id] })
    }
}

/// What a shared journey is, above its steps (`.shared-summary`).
struct SharedSummary<Extra: View>: View {
    let text: String?
    var place: String?
    var note: String?
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Shared journey").fontWeight(.bold).foregroundStyle(Palette.ink)
            ForEach([text, place, note].compactMap(\.self), id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true) }
            extra
        }
        .sheetType(14)
        .foregroundStyle(Palette.ink2)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
}

extension SharedSummary where Extra == EmptyView {
    init(text: String?, place: String? = nil) { self.init(text: text, place: place, note: nil) {} }
}

/// The journey as it was when the app was last left, while there is no answer (`.jcopy`).
struct JourneyCopyCard: View {
    let copy: JourneyCopy

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: copy.title).sheetType(14).foregroundStyle(Palette.ink2).padding(.bottom, 6)
            ForEach(Array(copy.rides.enumerated()), id: \.offset) { n, r in
                if n > 0 { Palette.line.frame(height: 1) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Text(verbatim: r.dep).bold()) \(Text(verbatim: r.line).bold()) from \(place(r.from, r.fromAt))")
                    Text("\(Text(verbatim: r.arr).bold()) at \(place(r.to, r.toAt))")
                }
                .sheetType(15)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
            }
        }
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10).padding(.horizontal, 12)
        .background(Palette.tonal, in: RoundedRectangle(cornerRadius: 12, style: .circular))
        .padding(.top, 4).padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }

    private func place(_ name: String, _ platform: String) -> String { platform.isEmpty ? name : "\(name), \(platform)" }
}
