import SwiftUI

/// The followed journey in the sheet (`buildHead`, `buildBody` and `renderFoot` of src/app/sheet-content.ts, `following`): what to do now at the top, all
/// there is at the lowest height, under it every step with its live times, and at the foot Stop, the way back to where they are and ••• for the rest. The
/// trip on one line is over the sheet as far up as it goes (`TripPill`). Leaving this screen does not end following: "Stop" does.
struct TrackingScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(TripAddons.self) private var tripAddons: TripAddons?
    /// It was followed here: that it is not any more means that it has ended.
    @State private var wasFollowed = false
    /// The map shows the whole journey, not where they are or a step of it.
    @State private var isWhole = false
    /// What else can be done with it, above its steps.
    @State private var showsMore = false

    var body: some View {
        Group {
            if tracking.follows(journeyID), let trip = tracking.trip {
                ScrollViewReader { scroll in
                    ScrollView {
                        // (what is over by now goes from the steps by itself; their times are the trip's)
                        Ticking(every: 10) { _ in steps(trip) }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 16)
                            .id(Self.top)
                    }
                    .onChange(of: showsMore) { _, shows in if shows { scroll.scrollTo(Self.top, anchor: .top) } }
                }
                .sceneScroll()
                .sheetHead {
                    if let f = tracking.focus, f.direction != nil { StepNav(directions: trip.directions(f.step), focus: focus(trip)) } else { TripNowHead(trip: trip) }
                }
                .sheetFoot { TripFoot(showsMore: $showsMore, onStop: stop) }
            } else if wasFollowed {
                SheetNote("This journey has ended", symbol: "flag.checkered").frame(maxHeight: .infinity, alignment: .top)
            } else if app.journeys.journey(id: journeyID) == nil {
                SheetNote("This journey is no longer offered", detail: Text("Go back and choose another one."), symbol: "tram")
                    .frame(maxHeight: .infinity, alignment: .top)
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
        }
        // (the way back is on the bar over the map; VoiceOver has its own gesture for it)
        .accessibilityAction(.escape) { if app.path.last == .tracking(journeyID) { app.path.removeLast() } }
        .onAppear {
            if !wasFollowed {
                tracking.start(journeyID: journeyID)
                if tracking.isRefused { app.journeys.say(TripHints.off, .warning) }
            }
            wasFollowed = wasFollowed || tracking.follows(journeyID)
            app.detent = .low
        }
        .onChange(of: tracking.isTracking) { _, on in if !on { leave() } }
        // (the map is theirs again)
        .onChange(of: tracking.camera.state) { _, s in if s == .on { tracking.showWhole(); isWhole = false } }
        .onChange(of: tracking.focus) { _, f in if f != nil { isWhole = false } }
        .refitsMap {
            if isWhole, let trip = tracking.trip { JourneyMapLayer.fit(trip.journey, app: app) } else if let f = tracking.focus { tracking.look(at: f) }
        }
        .onChange(of: tracking.currentStep) { _, _ in isWhole = false }
        .onChange(of: app.detent) { _, d in if d != .full { showsMore = false } }
        #if DEBUG
        .onAppear { showsMore = JourneyScenes.showsMore }
        #endif
        .onDisappear {
            tracking.showWhole()
            if app.detent == .low, !app.path.isEmpty { app.detent = .mid }
        }
    }

    private static let top = "top"

    private func steps(_ trip: JourneyTimeline) -> some View {
        var c = SheetContext(app: app, store: app.journeys, journey: trip.journey, now: Date(timeIntervalSince1970: tracking.now))
        (c.riding, c.firstUnboarded, c.span) = (tracking.riding, tracking.firstUnboarded, tripAddons?.times(of: trip.journey) ?? TripSpan())
        return JourneyBody(journey: trip.journey, timeline: trip, context: c, isFollowed: true, showsMore: showsMore, focus: focus(trip),
                           current: isWhole ? nil : tracking.currentStep, showWhole: isWhole ? nil : { showWhole(trip) })
    }
    private func focus(_ trip: JourneyTimeline) -> Binding<StepFocus?> {
        Binding { tracking.focus } set: { if let f = $0 { tracking.look(at: f) } else { showWhole(trip) } }
    }
    /// "Show full journey": the map lies over all of it, until they go back to where they are or the trip has gone on.
    private func showWhole(_ trip: JourneyTimeline) {
        tracking.camera.pause()
        tracking.showWhole()
        JourneyMapLayer.fit(trip.journey, app: app)
        isWhole = true
    }

    private func stop() {
        Haptics.play(tracking.isArrived ? .select : .toggle(false))
        tracking.stop()
        leave()
    }
    private func leave() { app.path.removeAll { $0 == .tracking(journeyID) } }
}

/// What to do now, beside it "Replan" or whether to hurry, and that the live times are old. (Its metres change with every fix: read here, the steps below
/// are not built again for them.)
private struct TripNowHead: View {
    let trip: JourneyTimeline
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            WrapLayout(spacing: 12, lineSpacing: 2, isSpread: true, endsLast: true) {
                if let g = tracking.guidance { NowHead(guidance: g, trip: trip) } else {
                    Text(verbatim: trip.destination).sheetType(22, 700, tracking: -0.45).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                }
                if tracking.wantsReplan {
                    Button { tracking.replan() } label: { HStack(spacing: 6) { Icon(WebIcon.K.refresh, size: 16); Text("Replan") } }
                        .buttonStyle(.pill(.small)).fixedSize().disabled(tracking.isReplanning)
                } else if let hurry = tracking.guidance?.hurry {
                    Text(line: hurry.text).sheetType(15, 700).monospacedDigit().foregroundStyle(hurry.level == .late ? Palette.alarm : Palette.warn)
                        .accessibilityHidden(true) // (said with what to do)
                }
            }
            if tracking.isReplanning { Text("Finding a connection…").sheetType(16).foregroundStyle(Palette.ink3) }
            if let s = tracking.stale { Text(line: s.text).sheetType(13).monospacedDigit().foregroundStyle(Palette.ink2) }
        }
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }
}

/// What keeps the app from saying where to go or when to get off, and the way to change it; the first one that is so.
struct TripHints: View {
    static var off: String { String(localized: "Location is off: the journey is followed by its timetable.") }

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(ReminderCenter.self) private var reminders
    @Environment(\.openURL) private var openURL

    var body: some View {
        if tracking.gpsOff {
            hint(Text(verbatim: Self.off), detail: blind, "Turn it on in Settings") { open(UIApplication.openSettingsURLString) }
        } else if tracking.gpsRough {
            hint(Text("Precise location is off: the journey is followed by its timetable."), "Use exact location") { app.location.askForPrecise() }
        } else if reminders.isDenied, tracking.wantsNotices {
            hint(Text("Notifications are off: with the app closed nothing tells you when to get off."), "Turn them on in Settings") { open(UIApplication.openNotificationSettingsURLString) }
        }
    }
    /// Without a position iOS lets the app do nothing out of sight.
    private var blind: LocalizedStringKey {
        tracking.wantsNotices && !reminders.isDenied
            ? "While your iPhone is locked, delays and platform changes are not noticed, and the alarm for your stop goes by the last known times."
            : "While your iPhone is locked, delays and platform changes are not noticed."
    }
    private func hint(_ text: Text, detail: LocalizedStringKey? = nil, _ button: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Notice(detail.map { Text("\(text) \(Text($0))") } ?? text)
            Button(button, action: action).buttonStyle(.pill)
        }
        .padding(.bottom, 10)
    }
    private func open(_ settings: String) { if let url = URL(string: settings) { openURL(url) } }
}

/// What stays at the bottom while the steps scroll under it (`.actionbar`): the end, the way back to where they are, and ••• for the rest.
private struct TripFoot: View {
    @Binding var showsMore: Bool
    let onStop: () -> Void

    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        HStack(spacing: 8) {
            Button("Stop", action: onStop).buttonStyle(.pill(haptic: nil)).accessibilityLabel("Stop following the trip")
            if tracking.canGoBack {
                Button { tracking.goBack() } label: { HStack(spacing: 8) { Icon(WebIcon.K.nav, size: 18); Text("Recenter") } }
                    .buttonStyle(.pill).accessibilityLabel("Back to where you are")
            }
            Spacer(minLength: 0)
            JourneyMoreButton(showsMore: $showsMore)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}
