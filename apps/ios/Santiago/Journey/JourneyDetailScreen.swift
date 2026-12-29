import CoreLocation
import EventKitUI
import SwiftUI

/// One journey (docs/journeys.md, apps/web/src/app/sheet-content.ts): its lines and times and what to do first, the buttons, what is
/// worth knowing about it, and every step (`JourneyStepsView`). A step that is tapped is shown on the map.
struct JourneyDetailScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search
    @Environment(OnboardStore.self) private var onboard
    @Environment(TripAddons.self) private var tripAddons: TripAddons?
    @Environment(LastWayStore.self) private var lastWay: LastWayStore?

    @Environment(\.scenePhase) private var scene
    @Environment(\.page) private var page
    @Environment(\.route) private var route

    @State private var focus: StepFocus?
    /// The step the list goes to: the map opened at it, and half a sheet would show the first ones.
    @State private var sought: Int?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Group {
            if let j = store.journey(id: journeyID), let t = store.timelines[j.id] {
                ScrollViewReader { scroll in
                    ScrollView {
                        // (the minutes to the departure count down by themselves; the times are the store's)
                        Ticking(every: 10) { _ in content(j, t, context(j)) }
                            .padding(.horizontal, 20)
                            .padding(.top, 2)
                            .padding(.bottom, 24)
                    }
                    .task(id: sought) {
                        // (once the sheet has its height)
                        guard let step = sought, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
                        withAnimation(still ? nil : .snappy) { scroll.scrollTo(StepAnchor(step: step), anchor: .top) }
                        sought = nil
                    }
                }
                .sceneScroll()
                .cardEdges(foot: focus != nil)
                .footBar { bar(j, t) }
                .animation(.snappy(duration: 0.25), value: focus == nil)
                .onChange(of: focus) { _, f in show(f, j, t) }
                .task(id: "\(j.ridesKey)|\(store.isOnline)") { await store.loadFare(j) }
                .task(id: scene == .active ? j.id : nil) { if scene == .active { await lastWay?.watchThere { [store] in
                    store.journey(id: journeyID).map { (
                        $0.id,
                        store.timelines[$0.id]?.end
                    ) }
                } } }
            } else {
                SheetNote(
                    "This journey is no longer offered",
                    detail: Text("Go back and choose another one."),
                    symbol: "tram"
                )
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .cardHead {
            if isPage {
                PageBar(onBack: back, onMap: store.journey(id: journeyID) == nil ? nil : { app.showOnMap() })
            } else {
                JourneyHeader(title: title, onBack: back) { app.closeTrip() }
            }
        }
        .ownHeader()
        .onAppear {
            store.select(id: journeyID)
            // (a screen made anew: its times may be of a while ago, and the store's next round half a minute away)
            Task { await store.poll() }
            #if DEBUG
                if focus == nil { focus = JourneyScenes.step }
            #endif
            takeStep()
            // (back from a screen on top of this one: the step is still the one looked at)
            if let j = store.journey(id: journeyID), let t = store.timelines[j.id] { show(focus, j, t) }
        }
        .onChange(of: store.stepWanted) { _, _ in takeStep() }
        // (its live times stand still meanwhile)
        .onChange(of: app.isLookedAt(page, route, search)) { _, isBack in if isBack { Task { await store.poll() } } }
        .onDisappear { if !isPage { store.focusedPart = nil } }
    }

    /// On a page of its own rather than over the map.
    private var isPage: Bool { page != .map }

    private func back() {
        if case .journeyDetail = app.path.last { app.path.removeLast() }
    }

    /// A step that was tapped on the page is the one the map looks at.
    private func takeStep() {
        guard !isPage, let step = store.stepWanted else { return }
        store.stepWanted = nil
        (focus, sought) = (step, step.step)
    }

    // MARK: Content

    private func context(_ j: Journey) -> SheetContext {
        var c = SheetContext(app: app, store: store, journey: j, now: AppClock.now)
        c.span = tripAddons?.times(of: j) ?? TripSpan()
        return c
    }

    private func content(_ j: Journey, _ t: JourneyTimeline, _ c: SheetContext) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if isPage { PageTitle(title).padding(.bottom, -18) }
            JourneyHead(timeline: t, context: c, shared: store.shared)
            let way = lastWay?.there(j), isTooLate = way.map { $0.leave < end(t, c) } == true
            let notices = t.notices() + (way.flatMap { isTooLate ? [LastWay.tooLate($0)] : nil } ?? [])
            if !notices.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(notices.enumerated()), id: \.offset) { StepNoteView(note: $1) }
                }
            }
            if showsOnboard { OnboardCard() }
            JourneyStepsView(
                timeline: t,
                context: c,
                before: tripAddons?.part(.start, of: j),
                after: tripAddons?.part(.end, of: j),
                focus: $focus
            )
            if let way, !isTooLate {
                QuietLine(
                    text: Text(
                        line: "\(String(localized: "Last way home from there")) · \(String(localized: "Leave by \(SwissTime.clock(UInt32(way.leave)))"))"
                    ),
                    symbol: "house"
                )
            }
            if store.shared == nil, store.sharedBySender != nil { QuietLine(
                text: Text(verbatim: JourneyTimeline.senderNote),
                symbol: "person.2"
            ) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// When they are there, with what an add-on puts behind the journey.
    private func end(_ t: JourneyTimeline, _ c: SheetContext) -> Double {
        c.span.end ?? t.end
    }

    /// Where the list is not needed to choose, "Already on board?" stands here; and while it is about this journey.
    private var showsOnboard: Bool {
        if case .idle = onboard.state { return store.all.count == 1 && store.shared == nil }
        return true
    }

    private var title: Text {
        store.journey(id: journeyID).flatMap { store.timelines[$0.id] }
            .map { Text(verbatim: $0.destination) } ?? Text("Journey")
    }

    /// (a journey ends, and can no longer be joined, by itself: nothing is asked of the engine by then)
    private func bar(_ j: Journey, _ t: JourneyTimeline) -> some View {
        Ticking(every: 10) { _ in
            let c = context(j), isOver = t.hasEnded(now: c.now, c.span), isFollowed = store.isFollowed(j)
            JourneyActions(
                journey: j,
                timeline: t,
                canStart: !isOver && t.canStart(c, isFollowed: isFollowed),
                canJoin: store.canJoin,
                instead: !isOver && t.needsAnother(c, isFollowed: isFollowed) ? instead(of: j, c) : nil,
                focus: $focus
            )
        }
    }

    /// Where to go from a journey that cannot be made: the next one of the list that can.
    private func instead(of j: Journey, _ c: SheetContext) -> JourneyActions.Instead {
        let list = store.journeys.filter { store.join?.meetings[$0.id]?.offered != false }
        let spans = Dictionary(
            list.compactMap { j in tripAddons.map { (j.id, $0.times(of: j)) } },
            uniquingKeysWith: { a, _ in a }
        )
        return JourneyListModel.next(
            list.compactMap { store.timelines[$0.id] },
            insteadOf: j.id,
            spans: spans,
            by: store.deadline,
            c
        ).map { .next($0.id, at: $0.clock) } ?? .others
    }

    // MARK: The map

    private func show(_ f: StepFocus?, _ j: Journey, _ t: JourneyTimeline) {
        if isPage { // (there is no map here: the journey goes on over it, at that step)
            guard let f else { return }
            focus = nil
            store.stepWanted = f
            return app.showOnMap()
        }
        guard let f else {
            store.focusedPart = nil
            JourneyMapLayer.fit(j, app: app)
            return
        }
        store.focusedPart = t.part(ofStep: f.step)
        if app.detent == .large { (app.detent, sought) = (.half, f.step) }
        if let n = f.direction, case let all = t.directions(f.step), all.indices.contains(n),
           !all[n].coordinates.isEmpty
        {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = t.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18)
        } else {
            app.map.fit(t.coordinates(ofStep: f.step), maxZoom: 17)
        }
    }
}

// MARK: - Head

/// "12:04 – 13:10" with how long beside it, and what to do first with the platform at the other end.
private struct JourneyHead: View {
    let timeline: JourneyTimeline
    let context: SheetContext
    let shared: SharedJourney?

    @Environment(JourneyStore.self) private var store
    @Environment(TrackingStore.self) private var tracking
    @Environment(ReminderCenter.self) private var reminders

    var body: some View {
        let head = timeline.head(context), stale = staleTimes
        VStack(alignment: .leading, spacing: 8) {
            if let shared {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shared journey").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentInk)
                    if let place = shared.to
                        .subtitle { Text(verbatim: place).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
            if let day = head.day { Text(verbatim: day).font(.headline).padding(.bottom, -4) }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    times(head.times).fixedSize(); summary(head.summary).fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    times(head.times).lineLimit(1).minimumScaleFactor(0.6); summary(head.summary).fixedSize(
                        horizontal: false,
                        vertical: true
                    )
                }
            }
            if timeline.rides.count > 1 || timeline.via != nil { JourneyChainView(chain: timeline.chain()).padding(
                .vertical,
                2
            ) }
            if timeline.hasEnded(now: context.now, context.span) { QuietLine(
                text: Text("This journey has ended"),
                symbol: "checkmark.circle"
            ) } else {
                let bell = LeaveBell(timeline: timeline, now: context.now)
                FirstActionRow(action: timeline.firstAction(context), hasBell: bell.isOffered(
                    by: reminders,
                    tracking
                )) {
                    bell
                }
            }
            if let stale { QuietLine(
                text: Text(line: stale.text),
                symbol: stale.isOffline ? "wifi.slash" : "clock.arrow.circlepath"
            ) }
            if shared != nil, store.sharedBySender != nil { QuietLine(
                text: Text(verbatim: JourneyTimeline.senderNote),
                symbol: "info.circle"
            ) }
        }
    }

    /// The live times are old. For the journey that is followed as its trip's page has it: that one asks for them, and knows of the network first.
    private var staleTimes: TrackingStore.StaleTimes? {
        if tracking.isTracking, store.isFollowed(timeline.journey) { return tracking.stale }
        let isOffline = !store.isOnline
        return store.stale(offline: isOffline).map { .init(text: $0, isOffline: isOffline) }
    }

    private func times(_ s: String) -> some View {
        Text(line: s).font(.title.bold().monospacedDigit()).strikethrough(isCancelled)
            .foregroundStyle(isCancelled ? .secondary : .primary).contentTransition(.numericText())
            .accessibilityAddTraits(.isHeader)
    }
    private var isCancelled: Bool { timeline.isCancelled(context) }
    private func summary(_ s: String) -> some View {
        Text(line: s).font(.subheadline).foregroundStyle(.secondary)
    }
}

// MARK: - The bar at the bottom

/// What stays at the bottom while the steps scroll under it: Start, round buttons for the ticket, sharing and saving, and ••• with the rest.
private struct JourneyActions: View {
    /// In Start's place where the journey cannot be made and they are not on their way yet: a ride is cancelled or leaves out a stop, or a change is lost.
    enum Instead { case next(String, at: String), others }

    let journey: Journey
    let timeline: JourneyTimeline
    let canStart: Bool
    let canJoin: Bool
    let instead: Instead?
    @Binding var focus: StepFocus?

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(TrackingStore.self) private var tracking
    @Environment(Addons.self) private var addons
    @Environment(\.openURL) private var openURL
    @Environment(\.page) private var page

    @State private var share: JourneySharing.Share?
    @State private var event: JourneyEvent?
    @State private var showFares = false
    /// An iPhone that shows everything larger: 320 points across.
    @State private var isNarrow = false

    /// A friend's trip that can be joined: that is what the journey was opened for.
    private var joins: Bool { store.shared != nil && canJoin && instead == nil }
    /// Beside a longer name than "Start" there is no room for sharing and saving: they are in the menu.
    private var keepsInMenu: Bool { joins || instead != nil || isNarrow }

    var body: some View {
        VStack(spacing: 2) {
            if focus != nil { wholeJourney } else { FarePrice(
                journey: journey,
                quote: store.fares[journey.ridesKey],
                isOpen: $showFares
            ).padding(.horizontal, 20) }
            switch instead {
            case .next(let id, let clock): FootBar(
                    title: "Next at \(clock)",
                    spoken: "Next at \(clock): opens the next journey that runs",
                    stacks: true
                ) { open(id) } others: { others }
            case .others: FootBar(title: "Other journeys", spoken: "Other journeys: back to the list", stacks: true) {
                    showOthers()
                } others: { others }
            case nil: FootBar(title: joins ? "Join this trip" : canStart ? "Start" : nil, stacks: true) {
                    if joins { join() } else { start() }
                } others: { others }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        // (the journey may be open on two pages: the one on show asks)
        .modifier(EndFollowing(
            asks: Binding { tracking.wantsStart == journey.id && app.page == page } set: {
                if !$0 { tracking.wantsStart = nil }
            },
            trip: tracking.underWay ?? ""
        ) { tracking.openInstead(journey) })
        .onGeometryChange(for: Bool.self) { $0.size.width < 360 } action: { isNarrow = $0 }
        .sharesJourney($share)
        .sheet(item: $event) { CalendarEntry(event: $0) { event = nil }.ignoresSafeArea() }
        .fareSheet(isPresented: $showFares, journey: journey, quote: store.fares[journey.ridesKey])
        .animation(.easeOut(duration: 0.2), value: store.fares[journey.ridesKey])
    }

    @ViewBuilder private var others: some View {
        if let ticket = TicketLink.url(for: journey) {
            RoundGlassButton("ticket", label: "Get a ticket for this journey on sbb.ch") { openURL(ticket) }
        }
        if !keepsInMenu {
            RoundGlassButton("square.and.arrow.up", label: "Share journey", action: shareIt).disabled(share != nil)
            if store.draft != nil {
                RoundGlassButton(
                    store.isSaved ? "bookmark.fill" : "bookmark",
                    label: store.isSaved ? "Remove from saved journeys" : "Save journey",
                    isOn: store.isSaved
                ) { store.toggleSaved() }
            }
        }
        Menu { more } label: { RoundGlassLabel("ellipsis") }
            .menuStyle(.button).buttonStyle(.plain)
            .accessibilityLabel("More")
    }

    @ViewBuilder private var more: some View {
        if canStart, joins || instead != nil { Button("Start journey", systemImage: "location") { start() } }
        if keepsInMenu { JourneyKeepItems(journey: journey, share: $share) }
        if canJoin, !joins,
           store.shared == nil || canStart { Button("Join this trip", systemImage: "person.2") { join() } }
        Button("Add to calendar", systemImage: "calendar.badge.plus") {
            event = timeline.event(from: store.plannedFrom?.shownName ?? JourneyEnd.shown(JourneyEnd.yourLocation))
        }
        if addons.isEnabled(.ar) {
            Button("AR camera", systemImage: "camera.viewfinder") {
                app.arContext = ARGuidanceContext(journey: journey.api, destinationName: app.to?.shownName)
                app.showAR = true
            }
            .accessibilityLabel("AR camera for the whole trip: your stop, your vehicle and the way")
        }
        if !journey.isWalkOnly { FareMenu(journey: journey, isOpen: $showFares) }
    }

    /// While the map looks at one step.
    private var wholeJourney: some View {
        Button { focus = nil } label: { Text("Show full journey").font(.subheadline.weight(.semibold)).padding(
            .horizontal,
            6
        ).padding(.vertical, 4) }
            .floating(isLarge: false)
            .foregroundStyle(.primary)
            .padding(.top, 8) // (the steps are gone before it: `cardEdges`)
            .transition(.opacity)
    }

    private func shareIt() {
        share = .init { await store.share(journey) }
    }
    private func start() {
        tracking.open(journey)
    }
    private func open(_ id: String) {
        guard case .journeyDetail = app.path.last else { return }
        Haptics.play(.select)
        store.select(id: id)
        app.path[app.path.count - 1] = .journeyDetail(id)
    }
    private func showOthers() {
        Haptics.play(.select)
        app.showJourneyList()
        Task { await store.findOthers() }
    }
    private func join() {
        store.joinTrip(); app.showJourneyList()
    }
}

// MARK: - System sheets

/// The system's own page for a new entry of the calendar: it needs no permission.
private struct CalendarEntry: UIViewControllerRepresentable {
    let event: JourneyEvent
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDone: onDone)
    }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = EKEventStore(), entry = EKEvent(eventStore: store), page = EKEventEditViewController()
        (entry.title, entry.startDate, entry.endDate, entry.location, entry.notes) = (
            event.title,
            event.start,
            event.end,
            event.location,
            event.notes
        )
        entry.timeZone = SwissTime.calendar.timeZone
        page.eventStore = store
        page.event = entry
        page.editViewDelegate = context.coordinator
        return page
    }

    func updateUIViewController(_ page: EKEventEditViewController, context: Context) {}

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        private let onDone: () -> Void
        init(onDone: @escaping () -> Void) {
            self.onDone = onDone
        }
        func eventEditViewController(_ page: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            if action == .saved { Haptics.play(.success) }
            onDone()
        }
    }
}

/// A message in a tinted box.
struct Notice: View {
    let text: String
    var severe = false

    var body: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .font(.subheadline)
            .foregroundStyle(severe ? Palette.alert : Palette.warn)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (severe ? Palette.alert : Palette.warn).opacity(0.1),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
    }
}
