import SwiftUI

/// The followed journey in the sheet: what to do now, very large, and the buttons; at its lowest only that. Pulled up, the whole journey with its live
/// times runs under it, at the step under way (`TripList`); as far up as it goes it has the sheet for itself. The trip on one line floats over the map
/// (`TripPill`). Leaving this screen does not end following: "End" does.
struct TrackingScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(ReminderCenter.self) private var reminders
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.halfSheet) private var halfSheet
    /// It was followed here: that it is not any more means that it has ended.
    @State private var wasFollowed = false
    @State private var keeper = TripListKeeper()
    @State private var recenters = 0
    /// How high what to do now is, and the hint about the position under it.
    @State private var headHeight: CGFloat = 0
    @State private var hintHeight: CGFloat = 0
    /// What to do now stays over the list; and what is behind them is folded, as the list begins with it. (Kept while they are at half height.)
    @State private var isPinned = true
    @State private var folds = false

    var body: some View {
        Group {
            if tracking.follows(journeyID), let trip = tracking.trip {
                ScrollViewReader { list in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if !isWhole, !isPinned { now }
                            VStack(alignment: .leading, spacing: 28) {
                                VStack(alignment: .leading, spacing: 14) {
                                    TimelineView(.periodic(from: .now, by: 10)) { _ in TripArrival(trip: trip) }
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [keeper] in
                                            keeper.heading = $0
                                        }
                                    steps(trip, list)
                                }
                                if !hasHintAtHead { placeHint(isShort: false) }
                                noticeHint
                            }
                            .modifier(UnderNow(
                                low: hasLow ? PresentationDetent.now(app.nowHeight) : nil,
                                isUnseen: isLow
                            ))
                        }
                        .animation(still ? nil : .smooth(duration: 0.25), value: app.detent)
                        .padding(.horizontal, 24)
                        .padding(.top, isPinned && !isWhole || size.isAccessibilitySize ? 14 : 6)
                        .padding(.bottom, 24)
                        .coordinateSpace(.named(JourneyStepsView.space))
                        .id(TripList.Place.top)
                    }
                    // (there is nothing to scroll at the lowest height: a finger on it pulls the sheet, and with it the journey, up)
                    .scrollDisabled(isLow)
                    .sceneScroll()
                    .softEdges()
                    // (under the grabber alone the system's edge is a spot in the middle, round what `BarRoom` has in it, and takes a bite out of large words: `UnderHead` is enough)
                    .scrollEdgeEffectHidden(!isPinned || isWhole, for: .top)
                    .mask { UnderHead() }
                    .onScrollPhaseChange { _, phase in
                        keeper.isHeld = phase == .tracking || phase == .interacting || phase == .decelerating
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { keeper.seen = $1 }
                    .modifier(HowMuchMore { [keeper] in keeper.over = $0 })
                    .task(id: ask) { await go(list) }
                }
                .safeAreaBar(edge: .top, spacing: 0) {
                    if isPinned,
                       !isWhole
                    {
                        now.padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 10).transition(.opacity)
                    } else { BarRoom(height: 20) } // (the grabber)
                }
                .footBar { TripButtons(trip: trip, onEnd: end) }
                .onChange(
                    of: Pinning(detent: app.detent, head: headHeight, sheet: halfSheet,
                                isLarge: size.isAccessibilitySize),
                    initial: true
                ) { pin($0, $1) }
                .onChange(of: nowHeight, initial: true) { _, h in if h > 0 { app.nowHeight = h } }
            } else if wasFollowed {
                SheetNote("This journey has ended", symbol: "flag.checkered").frame(
                    maxHeight: .infinity,
                    alignment: .top
                )
            } else if app.journeys.journey(id: journeyID) == nil {
                SheetNote(
                    "This journey is no longer offered",
                    detail: Text("Go back and choose another one."),
                    symbol: "tram"
                )
                .frame(maxHeight: .infinity, alignment: .top)
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
        }
        // (the way back is on the bar over the map; VoiceOver has its own gesture for it)
        .toolbar(tracking.follows(journeyID) ? .hidden : .automatic, for: .navigationBar)
        .accessibilityAction(.escape) { if app.mapPath.last == .tracking(journeyID) { app.paths[.map].removeLast() } }
        .onAppear {
            if !wasFollowed { tracking.start(journeyID: journeyID) }
            wasFollowed = wasFollowed || tracking.follows(journeyID)
            app.detent = .peek
        }
        .onChange(of: tracking.isTracking) { _, on in if !on { leave() } }
        // (the map is theirs again)
        .onChange(of: tracking.camera.state) { _, s in if s == .on { tracking.showWhole(); recenters += 1 } }
        .onDisappear {
            tracking.showWhole()
            if app.detent == .peek, !app.mapPath.isEmpty { app.detent = .half }
        }
    }

    private var isWhole: Bool { app.detent == .large }
    /// The lowest height, with what to do now alone. (With very large text it is half the screen; and where it has no room even for that, the list is there
    /// and scrolls, as at half height.)
    private var isLow: Bool { app.detent == .peek && hasLow }
    private var hasLow: Bool {
        !size.isAccessibilitySize && headHeight <= PresentationDetent.nowMost - PresentationDetent.nowFoot
    }

    private struct Pinning: Equatable { var detent: PresentationDetent, head: CGFloat, sheet: CGFloat, isLarge: Bool }
    private func pin(_ old: Pinning, _ new: Pinning) {
        let stays = new.detent == .half && old.detent == .half && old.isLarge == new.isLarge
        let pins = !new.isLarge && TripList
            .pins(head: new.head + 36, sheet: new.sheet, was: stays ? isPinned : nil) // (with its own padding)
        if !stays { folds = !pins }
        isPinned = pins
    }
    private var hasPlaceHint: Bool { tracking.gpsOff || tracking.gpsRough }
    /// What keeps the app from knowing where they are is told with what to do now, in short; but not where only a little of the journey would be left to
    /// see, nor where the lowest height has no room for both.
    private var hasHintAtHead: Bool { !isWhole && (isLow ? fitsHint : !isPinned) }
    private var fitsHint: Bool { TripList.fits(
        head: headHeight,
        hint: hintHeight,
        lowest: PresentationDetent.nowMost - PresentationDetent.nowFoot
    ) }
    private var nowHeight: CGFloat {
        headHeight > 0 ? headHeight + (hasPlaceHint && hintHeight > 0 && fitsHint ? hintHeight + TripList.gap : 0) : 0
    }

    private var now: some View {
        VStack(alignment: .leading, spacing: TripList.gap) {
            // (measured as one: the sheet's lowest height has room for both)
            VStack(alignment: .leading, spacing: TripList.gap) {
                TripNowHead()
                LevelHere()
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headHeight = $0 }
            if hasHintAtHead,
               hasPlaceHint
            {
                placeHint(isShort: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { hintHeight = $0 }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var ask: TripList.Ask {
        .init(
            height: isWhole ? .whole : isLow ? .low : .half,
            focus: tracking.focus?.step,
            current: tracking.currentStep,
            isArrived: tracking.isArrived,
            isPinned: isPinned,
            recenters: recenters
        )
    }
    /// The list goes to its step, once nobody has it in their hand.
    private func go(_ list: ScrollViewProxy) async {
        let ask = ask, isNew = keeper.done == nil, isResting = keeper.done?.height == ask.height
        func go(animated: Bool) {
            withAnimation(animated && !still ? .snappy : nil) { show(ask.place, list) }
        }
        // (it counts from the first: who takes the list right after that has it)
        if isNew {
            go(animated: false)
            keeper.went(to: ask)
        }
        // (once the sheet has its height, and the steps are there)
        if !isResting { guard (try? await Task.sleep(for: .milliseconds(350))) != nil else { return } }
        while let left = keeper.wait(for: ask),
              left > 0 { guard (try? await Task.sleep(for: .seconds(left))) != nil else { return } }
        guard keeper.wait(for: ask) != nil else { return keeper.stays(at: ask) }
        go(animated: ask.height != .low && !isNew)
        keeper.went(to: ask)
        // (sent on while it still runs, as when a step begins just as the sheet comes up, the list can lose its way and stay at the step before: once more
        // when all is at rest. Mostly it is there, and nothing moves)
        guard ask.height != .low, (try? await Task.sleep(for: .milliseconds(700))) != nil,
              keeper.stands(at: ask) else { return }
        go(animated: true)
    }

    private func show(_ place: TripList.Place, _ list: ScrollViewProxy) {
        if case .step(let n) = place,
           !(isWhole && TripList.isWhole(over: keeper.over, heading: keeper.heading))
        {
            list.scrollTo(StepAnchor(step: n), anchor: UnitPoint(x: 0, y: TripList.top(seen: keeper.seen)))
        } else {
            list.scrollTo(TripList.Place.top, anchor: .top)
        }
    }

    private func steps(_ trip: JourneyTimeline, _ list: ScrollViewProxy) -> some View {
        var c = SheetContext(
            app: app,
            store: app.journeys,
            journey: trip.journey,
            now: Date(timeIntervalSince1970: tracking.now)
        )
        (c.riding, c.firstUnboarded) = (tracking.riding, tracking.firstUnboarded)
        // (what is behind them is folded where the list begins with what to do now: the step under way comes right after it)
        return JourneyStepsView(
            timeline: trip,
            context: c,
            focus: Binding { tracking.focus } set: { tracking.look(at: $0) },
            current: tracking.isArrived ? trip.steps.count : tracking.currentStep,
            showsPassed: !ask.folds(folds)
        ) { step, _ in
            // (a delay that comes in, or another text size, makes the rows over it higher: its first line would go under what to do now)
            if ask.place == .step(step), keeper.stands(at: ask) { show(ask.place, list) }
        }
    }

    /// What keeps the app from saying where to go, and the way to change it; the first one that is so.
    @ViewBuilder private func placeHint(isShort: Bool) -> some View {
        if tracking.gpsOff {
            hint(
                "Location is off: the journey is followed by its timetable.",
                detail: isShort ? nil : blind,
                "Turn it on in Settings"
            ) { open(UIApplication.openSettingsURLString) }
        } else if tracking.gpsRough {
            hint("Precise location is off: the journey is followed by its timetable.", "Use exact location") {
                app.location.askForPrecise()
            }
        }
    }
    /// What keeps it from saying when to get off: after the journey, which is what one looks for here.
    @ViewBuilder private var noticeHint: some View {
        if reminders.isDenied, tracking.wantsNotices, !tracking.gpsOff, !tracking.gpsRough {
            hint(
                "Notifications are off: with the app closed nothing tells you when to get off.",
                "Turn them on in Settings"
            ) { open(UIApplication.openNotificationSettingsURLString) }
        }
    }
    /// Without a position iOS lets the app do nothing out of sight.
    private var blind: LocalizedStringKey {
        tracking.wantsNotices && !reminders.isDenied
            ? "While your iPhone is locked, delays and platform changes are not noticed, and the alarm for your stop goes by the last known times."
            : "While your iPhone is locked, delays and platform changes are not noticed."
    }
    private func hint(
        _ text: LocalizedStringKey,
        detail: LocalizedStringKey? = nil,
        _ button: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            if let detail { Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Button(button, action: action).buttonStyle(.chip())
        }
    }
    private func open(_ settings: String) {
        if let url = URL(string: settings) { openURL(url) }
    }

    private func end() {
        Haptics.play(tracking.isArrived ? .select : .toggle(false))
        tracking.stop()
        leave()
    }
    private func leave() {
        app.paths[.map].removeAll { $0 == .tracking(journeyID) }
    }
}

/// Tells how much more of a list there is than is seen between its bars (below 0: room is left). (The container's size is without the bars.)
struct HowMuchMore: ViewModifier {
    let tell: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentSize.height - $0.containerSize.height
            } action: {
                tell($1)
            }
    }
}

/// The journey under what to do now: at the lowest height not seen, not read and not tapped; it comes up as the sheet is pulled. (The sheet's height is
/// read here: the steps are not built again for it.)
private struct UnderNow: ViewModifier {
    /// The lowest height; nil: it has room for the journey too.
    let low: CGFloat?
    let isUnseen: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        // (over the lowest height, without what the system adds at the foot. At rest anywhere but at the lowest height all of it is seen)
        content.opacity(isUnseen ? low.map { TripList.share(above: app.sheetHeight - app.sheetFoot - $0) } ?? 1 : 1)
            .allowsHitTesting(!isUnseen).accessibilityHidden(isUnseen)
    }
}

/// What is seen of the list: nothing of it behind what to do now, whose large words the system's soft edge alone would leave standing in others, nor
/// under the grabber. (A step the list goes to begins below the fade: `TripList.room`.)
private struct UnderHead: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
            Color.black.ignoresSafeArea()
        }
    }
}

/// What to do now, and that the live times are old. (Its metres change with every fix: read here, the steps below are not built again for them.)
private struct TripNowHead: View {
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let g = tracking.guidance { NowHead(guidance: g) }
            if let s = tracking.stale { QuietLine(
                text: Text(line: s.text),
                symbol: s.isOffline ? "wifi.slash" : "clock.arrow.circlepath"
            ) }
        }
    }
}

/// Over the steps: how long still, when it is there and where.
private struct TripArrival: View {
    let trip: JourneyTimeline
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // (that they have arrived is said over it already)
            if !tracking.isArrived { Text(verbatim: left).font(.title2.bold()).contentTransition(.numericText()) }
            WrapLayout(spacing: 6, lineSpacing: 2) {
                PartsText("\(Guidance.clock(trip.end)) · \(trip.destination)").fixedSize(
                    horizontal: false,
                    vertical: true
                )
                DelayText(minutes: trip.arrivesLate)
            }
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var left: String {
        if trip.start - tracking.now > 60 { return String(localized: "Starts at \(Guidance.clock(trip.start))") }
        return String(
            localized: "\(SwissTime.shortDuration(Int(max(60, trip.end - max(tracking.now, trip.start))))) to go"
        )
    }
}

// MARK: - The buttons

/// They float at the foot of the sheet, what scrolls blurs out under them: the end, the way back to where you are (or, when the journey no
/// longer works, first of all another one, filled), and ••• with the rest.
private struct TripButtons: View {
    let trip: JourneyTimeline
    let onEnd: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(\.openURL) private var openURL
    @State private var share: ShareItems?
    @State private var changing: TrackingStore.ViasAhead?

    var body: some View {
        FootBar(title: title, stacks: true, isBusy: tracking.isReplanning, action: main) {
            if !tracking.isArrived {
                glass(Text("End"), action: onEnd).accessibilityLabel("End following")
                if title == nil, tracking.canGoBack {
                    glass(Text("Recenter")) { Haptics.play(.select); tracking.camera.start() }
                        .accessibilityLabel("Back to where you are")
                }
            }
            if title == nil { Spacer(minLength: 0) }
            more
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(.snappy(duration: 0.3), value: tracking.camera.state)
        .animation(.snappy(duration: 0.3), value: tracking.wantsReplan)
        .sharesJourney($share)
        #if DEBUG
            .task { if LiveScenes.opensVias,
                       (try? await Task.sleep(for: .seconds(8))) != nil { changing = tracking.viasAhead() }
            }
        #endif
            .sheet(item: $changing) { ahead in
                TripViasSheet(ahead: ahead) { tracking.changeVias($0, behind: ahead.behind) } onMap: { vias in
                    changing = nil
                    search.pickOnMap(.underWay) { tracking.addVia($0, to: vias, of: ahead) }
                }
            }
            // (another way was found meanwhile)
            .onChange(of: tracking.viasID) { _, id in if let c = changing, c.id != id { changing = nil } }
    }

    /// The one filled button, where there is one thing to do.
    private var title: LocalizedStringKey? {
        if tracking.isArrived { return "Done" }
        if tracking.isReplanning { return "Looking for another way…" }
        return tracking.wantsReplan ? "Find another way" : nil
    }
    private func main() {
        if tracking.isArrived { onEnd() } else { tracking.replan() }
    }

    private func glass(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title.fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6)
        }
        .floating()
    }

    private var more: some View {
        Menu {
            if !tracking
                .isArrived
            {
                Button("Replan", systemImage: "arrow.triangle.2.circlepath") { tracking.replan() }
                    .disabled(tracking.isReplanning)
            }
            if !tracking.isArrived {
                Button(
                    trip.via == nil || tracking.viasAhead().vias.isEmpty ? "Add a via stop" : "Change the via stops",
                    systemImage: "mappin.and.ellipse"
                ) { changing = tracking.viasAhead() }.disabled(tracking.isReplanning)
            }
            Button("Share journey", systemImage: "square.and.arrow.up") {
                share = app.journeys.share(trip, of: tracking.own)
            }
            if let url = TicketLink.url(for: trip.journey) { Button("Ticket", systemImage: "ticket") { openURL(url) } }
            if addons.isEnabled(.ar), !tracking.isArrived {
                Button("AR camera", systemImage: "camera.viewfinder") {
                    app.arContext = ARGuidanceContext(journey: trip.journey.api, destinationName: trip.destination)
                    app.showAR = true
                }
                .accessibilityLabel("AR camera for the whole trip: your stop, your vehicle and the way")
            }
        } label: {
            RoundGlassLabel("ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }
}

/// They look at another level of the station than the one the app has them on: one tap says that they are there.
private struct LevelHere: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let levels = app.map.levels
        if tracking.stationKey != nil, levels.station?.key == tracking.stationKey, levels.isByHand,
           let floor = levels.station?.floor(levels.level), floor.id != tracking.stationLevel ?? levels.here,
           floor.id != tracking.told?.level
        {
            Button {
                Haptics.play(.select)
                tracking.stands(on: floor.id)
            } label: { Text("I’m on level \(floor.tag)") }
                .buttonStyle(.chip(on: false, haptic: nil))
        }
    }
}
