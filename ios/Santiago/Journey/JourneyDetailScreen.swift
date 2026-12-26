import CoreLocation
import EventKitUI
import SwiftUI

/// One journey (docs/journeys.md, `buildHead`, `buildBody` and `renderFoot` of src/app/sheet-content.ts): its lines and times and what to do first
/// at the top, every step (`JourneyStepsView`), and Start at the foot. A step that is tapped is shown on the map.
struct JourneyDetailScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search
    @Environment(TripAddons.self) private var tripAddons: TripAddons?
    @Environment(\.route) private var route
    @Environment(\.accessibilityReduceMotion) private var still

    @State private var focus: StepFocus?
    /// The step the list goes to: the map opened at it, and half a sheet would show the first ones.
    @State private var sought: Int?
    /// What else can be done with it, above its steps.
    @State private var showsMore = false

    var body: some View {
        Group {
            if let j = store.journey(id: journeyID), let t = store.timelines[j.id] {
                ScrollViewReader { scroll in
                    ScrollView {
                        // (the minutes to the departure count down by themselves; the times are the store's)
                        Ticking(every: 10) { _ in
                            JourneyBody(journey: j, timeline: t, context: context(j), showsMore: showsMore, focus: $focus, showWhole: focus == nil ? nil : { focus = nil })
                        }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 16)
                            .id(Self.top)
                    }
                    .task(id: sought) {
                        // (once the sheet has its height)
                        guard let step = sought, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
                        withAnimation(still ? nil : .snappy) { scroll.scrollTo(StepAnchor(step: step), anchor: .top) }
                        sought = nil
                    }
                    .onChange(of: showsMore) { _, shows in if shows { scroll.scrollTo(Self.top, anchor: .top) } }
                }
                .sceneScroll()
                .sheetFoot { foot(j, t) }
                .onChange(of: focus) { _, f in show(f, j, t) }
                .onChange(of: app.detent) { _, d in if d != .full { showsMore = false } }
                .task(id: "\(j.ridesKey)|\(store.isOnline)") { await store.loadFare(j) }
            } else {
                SheetNote("This journey is no longer offered", detail: Text("Go back and choose another one."), symbol: "tram")
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .sheetHead { head }
        .onAppear {
            store.select(id: journeyID)
            // (a screen made anew: its times may be of a while ago, and the store's next round half a minute away)
            Task { await store.poll() }
            #if DEBUG
            if focus == nil { focus = JourneyScenes.step }
            showsMore = JourneyScenes.showsMore
            #endif
            takeStep()
            // (back from a screen on top of this one: the step is still the one looked at)
            showAgain()
        }
        .refitsMap(showAgain)
        .onChange(of: store.stepWanted) { _, _ in takeStep() }
        // (its live times stand still meanwhile)
        .onChange(of: app.isLookedAt(route, search)) { _, isBack in if isBack { Task { await store.poll() } } }
        .onDisappear { store.focusedPart = nil }
    }

    private static let top = "top"

    /// The step it was opened at is the one the map looks at.
    private func takeStep() {
        guard let step = store.stepWanted else { return }
        store.stepWanted = nil
        (focus, sought) = (step, step.step)
    }

    private func context(_ j: Journey) -> SheetContext {
        var c = SheetContext(app: app, store: store, journey: j, now: AppClock.now)
        c.span = tripAddons?.times(of: j) ?? TripSpan()
        return c
    }

    // MARK: The head

    @ViewBuilder private var head: some View {
        if let j = store.journey(id: journeyID), let t = store.timelines[j.id] {
            if let f = focus, f.direction != nil { StepNav(directions: t.directions(f.step), focus: $focus) } else {
                JourneyHeader(back: back) { app.closeTrip() } title: {
                    if t.rides.count > 1 || t.via != nil { JourneyChainView(chain: t.chain(limit: 6), isTitle: true).accessibilityAddTraits(.isHeader) }
                    else { Text(verbatim: t.destination).sheetTitle(19) }
                } below: {
                    Ticking(every: 10) { _ in JourneyHead(timeline: t, context: context(j)).id(t.journey.id) }
                }
            }
        } else {
            JourneyHeader(back: back) { app.closeTrip() } title: { Text("Journey").sheetTitle(18) } below: {}
        }
    }

    private var back: (label: LocalizedStringKey, action: () -> Void)? {
        store.allOpen.count > 1 || store.journey(id: journeyID) == nil ? ("All journeys", { if case .journeyDetail = app.path.last { app.path.removeLast() } }) : nil
    }

    // MARK: The foot

    /// (a journey ends, and can no longer be joined, by itself: nothing is asked of the engine by then)
    private func foot(_ j: Journey, _ t: JourneyTimeline) -> some View {
        Ticking(every: 10) { _ in
            let c = context(j), isOver = t.hasEnded(now: c.now, c.span), isFollowed = store.isFollowed(j)
            JourneyFoot(journey: j, canStart: !isOver && t.canStart(c, isFollowed: isFollowed), instead: !isOver && t.needsAnother(c, isFollowed: isFollowed) ? instead(of: j, c) : nil, showsMore: $showsMore)
        }
    }

    /// Where to go from a journey that cannot be made: the next one of the list that can.
    private func instead(of j: Journey, _ c: SheetContext) -> JourneyFoot.Instead {
        let list = store.journeys.filter { store.join?.meetings[$0.id]?.offered != false }
        let spans = Dictionary(list.compactMap { j in tripAddons.map { (j.id, $0.times(of: j)) } }, uniquingKeysWith: { a, _ in a })
        return JourneyListModel.next(list.compactMap { store.timelines[$0.id] }, insteadOf: j.id, spans: spans, by: store.deadline, c).map { .next($0.id, at: $0.clock) } ?? .others
    }

    // MARK: The map

    private func showAgain() { if let j = store.journey(id: journeyID), let t = store.timelines[j.id] { show(focus, j, t) } }
    private func show(_ f: StepFocus?, _ j: Journey, _ t: JourneyTimeline) {
        guard let f else {
            store.focusedPart = nil
            JourneyMapLayer.fit(j, app: app)
            return
        }
        store.focusedPart = t.part(ofStep: f.step)
        if app.detent == .full { (app.detent, sought) = (.mid, f.step) }
        if let n = f.direction, case let all = t.directions(f.step), all.indices.contains(n), !all[n].coordinates.isEmpty {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = t.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18.5, takes: 0.7)
        } else {
            app.map.fit(t.coordinates(ofStep: f.step), maxZoom: t.nearest(ofStep: f.step))
        }
    }
}

// MARK: - Body

/// What scrolls (`buildBody`): what else can be done with the journey, what is worth knowing before all else, and every step. The same while it is
/// followed (`TrackingScreen`).
struct JourneyBody: View {
    let journey: Journey
    let timeline: JourneyTimeline
    let context: SheetContext
    var isFollowed = false
    let showsMore: Bool
    @Binding var focus: StepFocus?
    /// The step the traveller is on.
    var current: Int?
    /// "Show full journey"; nil: the map does.
    let showWhole: (() -> Void)?

    @Environment(JourneyStore.self) private var store
    @Environment(OnboardStore.self) private var onboard
    @Environment(LastWayStore.self) private var lastWay: LastWayStore?
    @Environment(TripAddons.self) private var tripAddons: TripAddons?
    @Environment(\.scenePhase) private var scene

    /// It is one of the page's: a trip under way goes on also while the page is on another one.
    private var isShown: Bool { store.journey(id: journey.id) != nil }

    var body: some View {
        let j = journey, t = timeline, c = context
        VStack(alignment: .leading, spacing: 0) {
            if showsMore { JourneyMore(journey: j, timeline: t, isFollowed: isFollowed).transition(.opacity) }
            if let shared = store.shared, isShown {
                SharedSummary(text: t.headline, place: shared.to.subtitle, note: store.sharedBySender == nil ? nil : JourneyTimeline.senderNote) {
                    if store.canJoin { JoinButton(ground: Palette.sun).padding(.top, 5) }
                }
            } else if store.sharedBySender != nil, isShown {
                Text(verbatim: JourneyTimeline.senderNote).type(12, line: 16).foregroundStyle(Palette.ink3).padding(.top, 16).padding(.horizontal, 8)
            }
            if store.all.count < 2, !isFollowed { aboard(isOnboard: c.onboard) }
            // (a direction has its cross in the head)
            if let showWhole, focus?.direction == nil {
                Button(action: showWhole) { HStack(spacing: 8) { Icon(WebIcon.K.map, size: 16); Text("Show full journey") } }
                    .buttonStyle(.pill)
                    .padding(.top, 4).padding([.horizontal, .bottom], 8)
            }
            if isFollowed { TripHints() }
            let way = lastWay?.there(j), isTooLate = way.map { $0.leave < end(t, c) } == true
            ForEach(Array((t.notices() + (way.flatMap { isTooLate ? [LastWay.tooLate($0)] : nil } ?? [])).enumerated()), id: \.offset) { _, n in
                Notice(isSevere: n.isSevere) { if n.isOperators { OperatorText(text: n.text) } else { Text("\(n.text) \(Text(verbatim: n.name ?? "").bold())") } }.padding(.bottom, 10)
            }
            JourneyStepsView(timeline: t, context: c, before: tripAddons?.part(.start, of: j), after: tripAddons?.part(.end, of: j), focus: $focus, current: current)
                .padding(.top, 4).padding(.horizontal, 16)
            if let way, !isTooLate {
                QuietLine(text: Text("\(Text("Last way home from there")) \(Text("Leave by \(SwissTime.clock(UInt32(way.leave)))").bold().foregroundStyle(Palette.ink))"), icon: WebIcon.K.shelter).padding(.top, 12).padding(.horizontal, 16)
                    .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy(duration: 0.25), value: showsMore)
        .task(id: scene == .active && isShown ? j.id : nil) {
            if scene == .active, isShown { await lastWay?.watchThere { [store, id = j.id] in store.journey(id: id).map { ($0.id, store.timelines[$0.id]?.end) } } }
        }
    }

    /// When they are there, with what an add-on puts behind the journey.
    private func end(_ t: JourneyTimeline, _ c: SheetContext) -> Double { c.span.end ?? t.end }

    /// Where the list is not needed to choose, "Already on board?" stands here; and while it is about this journey.
    @ViewBuilder private func aboard(isOnboard: Bool) -> some View {
        switch onboard.state {
        case .idle, .chosen:
            if isOnboard {
                Button { Task { await onboard.find() } } label: {
                    Text("Not this vehicle?").type(14, line: 20).underline().foregroundStyle(Palette.ink2).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressFade()).padding(.top, 8)
            } else if store.shared == nil { OnboardCard() }
        default: OnboardCard()
        }
    }
}

// MARK: - Head

/// "12:04 – 13:10" with how long beside it (`.jhead-times`), and what to do first with the platform and the bell at the other end (`.jhead-act`).
private struct JourneyHead: View {
    let timeline: JourneyTimeline
    let context: SheetContext

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(TrackingStore.self) private var tracking
    /// Where they are on it by their position.
    @State private var follower: TripFollower
    @State private var isReplanning = false

    init(timeline: JourneyTimeline, context: SheetContext) {
        (self.timeline, self.context) = (timeline, context)
        _follower = State(initialValue: TripFollower(timeline))
    }

    private var isFollowed: Bool { tracking.isTracking && store.isFollowed(timeline.journey) }

    var body: some View {
        let head = timeline.head(context)
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) { times(head.times); summary(head.summary) }.fixedSize()
                VStack(alignment: .leading, spacing: 2) { times(head.times).minimumScaleFactor(0.6); summary(head.summary).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.top, 6)
            Group {
                if timeline.hasEnded(now: context.now, context.span) { Text("This journey has ended").sheetType(16).foregroundStyle(Palette.ink3) }
                else if let g = isFollowed ? tracking.guidance : follower.headline(context) { now(g) }
                else { first(timeline.firstAction(context)) }
            }
            .padding(.top, 6)
            if let stale { Text(line: stale).sheetType(13).monospacedDigit().foregroundStyle(Palette.ink2).padding(.top, 2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            follower = TripFollower(lookedAt: timeline, own: store.followed(timeline.journey.id), options: tracking.walking, fixes: app.location.recentFixes, now: context.now)
        }
        .onChange(of: app.location.location) { _, l in if let l { follower.look(l, now: AppClock.now.timeIntervalSince1970) } }
        .onChange(of: context.now) { _, now in
            follower.took(timeline)
            follower.follow(now: now)
        }
    }

    /// The live times are old. For the journey that is followed as its trip's page has it: that one asks for them, and knows of the network first.
    private var stale: String? {
        isFollowed ? tracking.stale?.text : store.stale(offline: !store.isOnline)
    }

    private func times(_ s: String) -> some View {
        Text(line: s).type(22, 700, line: 29.3, tracking: -0.6).monospacedDigit().lineLimit(1).contentTransition(.numericText())
    }
    private func summary(_ s: String) -> some View { Text(line: s).sheetType(14).foregroundStyle(Palette.ink2) }

    /// What they are at, or what is wrong; beside it "Replan", or whether to hurry.
    private func now(_ g: Guidance) -> some View {
        WrapLayout(spacing: 12, lineSpacing: 2, isSpread: true, endsLast: true) {
            JourneyLiveLine(g, on: timeline)
            HStack(spacing: 10) {
                if g.kind == .trouble {
                    Button { replan() } label: { HStack(spacing: 6) { Icon(WebIcon.K.refresh, size: 16); Text("Replan") } }.buttonStyle(.pill(.small)).fixedSize().disabled(isReplanning)
                } else if let hurry = g.hurry {
                    Text(line: hurry.text).sheetType(16, 700).monospacedDigit().foregroundStyle(hurry.level == .late ? Palette.alarm : Palette.warn)
                }
                LeaveBell(timeline: timeline, now: context.now)
            }
        }
        .accessibilityElement(children: .contain)
    }
    /// Another way, leaving now: on from the vehicle they are on, else from where they are.
    private func replan() {
        if isFollowed { return tracking.replan() }
        guard let own = store.followed(timeline.journey.id) else { return }
        let f = follower, at = f.surePlace(now: context.now), been = f.viasBehind(now: context.now)
        var next = own.ahead(on: f.trip, place: at.place, here: at.here, been: been, now: context.now)
        if let on = f.rideOn(now: context.now) {
            (next.from, next.startsHere) = (own.from, own.startsHere)
            isReplanning = true
            let shown = SheetRoute.journeyDetail(timeline.journey.id)
            Task {
                let found = await store.replan(next, from: on)
                isReplanning = false
                if let found, app.path.last == shown { app.path[app.path.count - 1] = .journeyDetail(found.id) }
            }
        } else {
            store.replan(next, isFromHere: at.here != nil)
            app.showJourneyList()
        }
    }

    private func first(_ a: FirstAction) -> some View {
        WrapLayout(spacing: 12, lineSpacing: 2, isSpread: true, endsLast: true) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(a.text)\(a.stop.map { " \($0)" } ?? "")").sheetType(16, a.state == .gone ? 400 : 700).foregroundStyle(color(a.state)).fixedSize(horizontal: false, vertical: true)
                DelayText(minutes: a.late)
            }
            HStack(spacing: 10) {
                if let p = a.platform { PlatformSign(platform: p, full: true) }
                LeaveBell(timeline: timeline, now: context.now)
            }
        }
        .sheetType(16)
        .accessibilityElement(children: .contain)
    }

    private func color(_ state: FirstAction.State) -> Color {
        switch state {
        case .plain: Palette.ink
        case .onTime: Palette.ok
        case .late: Palette.alarm
        case .gone: Palette.ink3
        }
    }
}

// MARK: - Foot

/// What stays at the bottom while the steps scroll under it (`.actionbar`): Start, the ticket, and ••• for the rest.
private struct JourneyFoot: View {
    /// In Start's place where the journey cannot be made and they are not on their way yet: a ride is cancelled or leaves out a stop, or a change is lost.
    enum Instead { case next(String, at: String), others }

    let journey: Journey
    let canStart: Bool
    let instead: Instead?
    @Binding var showsMore: Bool

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        HStack(spacing: 12) {
            switch instead {
            case .next(let id, let clock): start(Text("Next at \(clock)")) { open(id) }.accessibilityLabel("Next at \(clock): opens the next journey that runs")
            case .others: start(Text("Other journeys")) { showOthers() }.accessibilityLabel("Other journeys: back to the list")
            case nil: if canStart { start(Text("Start"), icon: WebIcon.K.nav) { tracking.open(journey) } } else { Spacer(minLength: 0) }
            }
            TicketButton(journey: journey)
            JourneyMoreButton(showsMore: $showsMore)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func start(_ title: Text, icon: WebIcon? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack(spacing: 8) { if let icon { Icon(icon, size: 18) }; title.minimumScaleFactor(0.6) } }.buttonStyle(StartStyle())
    }

    private func open(_ id: String) {
        guard case .journeyDetail = app.path.last else { return }
        store.select(id: id)
        app.path[app.path.count - 1] = .journeyDetail(id)
    }
    private func showOthers() {
        app.showJourneyList()
        Task { await store.findOthers() }
    }
}

/// ••• at the end of a journey's foot: what else can be done with it, at the top of the sheet as far up as it goes (`.trip-more`).
struct JourneyMoreButton: View {
    @Binding var showsMore: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        RoundButton(WebIcon.K.more, size: 44, glyph: 20, line: 2, ground: showsMore ? Palette.tonal2 : Palette.card, label: "More journey options") {
            showsMore.toggle()
            if showsMore { app.detent = .full }
        }
        .accessibilityValue(showsMore ? "Expanded" : "Collapsed")
    }
}

/// To SBB's page for the journey's ticket, where there is one.
private struct TicketButton: View {
    let journey: Journey
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let ticket = TicketLink.url(for: journey) {
            Button { openURL(ticket) } label: { HStack(spacing: 8) { Icon(WebIcon.K.ticket, size: 18); Text("Ticket") } }
                .buttonStyle(.pill)
                .fixedSize()
                .accessibilityLabel("Get a ticket for this journey on sbb.ch")
        }
    }
}

/// `.actionbar .pill-btn.start`: what a journey is opened for.
private struct StartStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.type(18, 700).lineLimit(1).foregroundStyle(Color(hex: 0x141B26))
                .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 50)
                .background(Palette.sun, in: RoundedRectangle(cornerRadius: 15, style: .circular))
                .contentShape(Rectangle())
                .colorMultiply(Color(white: configuration.isPressed ? 0.94 : 1))
        }
    }
}

// MARK: - The rest

/// "Join this trip", onto a friend's journey.
private struct JoinButton: View {
    var ground = Palette.card
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store

    var body: some View {
        Button { store.joinTrip(); app.showJourneyList() } label: {
            HStack(spacing: 8) { Icon(WebIcon.K.join, size: 18); Text("Join this trip") }.foregroundStyle(ground == Palette.sun ? Color(hex: 0x141B26) : Palette.ink)
        }
        .buttonStyle(.pill(ground: ground))
    }
}

/// What ••• shows above the steps (`.trip-extras`): AR, joining, sharing, saving, the calendar and what it costs; under way also the ticket and the
/// stop on the way, which are elsewhere before.
private struct JourneyMore: View {
    let journey: Journey
    let timeline: JourneyTimeline
    let isFollowed: Bool

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(Addons.self) private var addons
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking

    @State private var share: JourneySharing.Share?
    @State private var event: JourneyEvent?

    /// It is the page's: what saves and joins is about that one.
    private var isSelected: Bool { store.selected?.id == journey.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WrapLayout(spacing: 8, lineSpacing: 8) {
                if addons.isEnabled(.ar) {
                    Button {
                        app.arContext = ARGuidanceContext(journey: journey.api, destinationName: isFollowed ? timeline.destination : app.to?.shownName)
                        app.showAR = true
                    } label: { Text(verbatim: "AR") }
                        .buttonStyle(.pill)
                        .accessibilityLabel("AR camera for the whole trip: your stop, your vehicle and the way")
                }
                if isFollowed {
                    TicketButton(journey: journey)
                    if store.features.contains("via"), tracking.vias.count < 2 {
                        Button(tracking.vias.isEmpty ? "Add a via stop" : "Change the via stop") { changeVia() }.buttonStyle(.pill)
                    }
                }
                if isSelected, store.canJoin, store.shared == nil { JoinButton() }
                Button { share = .init { await store.share(journey) } } label: { HStack(spacing: 8) { Icon(WebIcon.K.share, size: 18); Text("Share") } }
                    .buttonStyle(.pill)
                    .disabled(share != nil)
                    .accessibilityLabel("Share journey")
                if isSelected, store.draft != nil {
                    RoundButton(store.isSaved ? WebIcon.K.bookmark.solid : WebIcon.K.bookmark, size: 44, line: 2, label: store.isSaved ? "Remove from saved journeys" : "Save journey") { store.toggleSaved() }
                        .accessibilityAddTraits(store.isSaved ? .isSelected : [])
                }
                if !isFollowed {
                    Button("Add to calendar") { event = timeline.event(from: store.plannedFrom?.shownName ?? JourneyEnd.shown(JourneyEnd.yourLocation)) }
                        .buttonStyle(.pill)
                }
            }
            JourneyFare(journey: journey)
        }
        .padding(.top, 4).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Palette.line.frame(height: 1) }
        .padding(.horizontal, 8).padding(.bottom, 14)
        .sharesJourney($share)
        .sheet(item: $event) { CalendarEntry(event: $0) { event = nil }.ignoresSafeArea() }
    }

    /// (`openVia`: on the trip's card, over the lowered sheet)
    private func changeVia() {
        app.detent = .low
        if tracking.vias.isEmpty { search.begin(.via) } else { app.editsVia = true }
    }
}

// MARK: - System sheets

/// The system's own page for a new entry of the calendar: it needs no permission.
private struct CalendarEntry: UIViewControllerRepresentable {
    let event: JourneyEvent
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = EKEventStore(), entry = EKEvent(eventStore: store), page = EKEventEditViewController()
        (entry.title, entry.startDate, entry.endDate, entry.location, entry.notes) = (event.title, event.start, event.end, event.location, event.notes)
        entry.timeZone = SwissTime.calendar.timeZone
        page.eventStore = store
        page.event = entry
        page.editViewDelegate = context.coordinator
        return page
    }

    func updateUIViewController(_ page: EKEventEditViewController, context: Context) {}

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        private let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func eventEditViewController(_ page: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            if action == .saved { Haptics.play(.success) }
            onDone()
        }
    }
}
