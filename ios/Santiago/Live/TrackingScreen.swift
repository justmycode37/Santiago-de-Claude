import SwiftUI

/// The followed journey in the sheet: at its lowest what to do now, very large, and the buttons; pulled up, when it is there and every step
/// with its live times. The trip on one line floats over the map (`TripPill`). Leaving this screen does not end following: "End" does.
struct TrackingScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(ReminderCenter.self) private var reminders
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var size
    @State private var focus: StepFocus?
    /// It was followed here: that it is not any more means that it has ended.
    @State private var wasFollowed = false

    var body: some View {
        Group {
            if tracking.follows(journeyID), let trip = tracking.trip {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        VStack(alignment: .leading, spacing: 20) {
                            TripNowHead()
                            hint
                        }
                        .sheetHead() // (at its lowest the sheet shows this and the buttons)
                        VStack(alignment: .leading, spacing: 14) {
                            TimelineView(.periodic(from: .now, by: 10)) { _ in TripArrival(trip: trip) }
                            steps(trip)
                        }
                        // (at the lowest height only what to do now)
                        .opacity(app.detent == .low && !size.isAccessibilitySize ? 0 : 1)
                        .animation(.smooth(duration: 0.25), value: app.detent)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 26)
                    .padding(.bottom, 24)
                }
                .sceneScroll()
                .sheetFoot { TripButtons(trip: trip, onEnd: end) }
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
            if !wasFollowed { tracking.start(journeyID: journeyID) }
            wasFollowed = wasFollowed || tracking.follows(journeyID)
            app.detent = .low
        }
        .onChange(of: tracking.isTracking) { _, on in if !on { leave() } }
        .onChange(of: focus) { _, f in show(f) }
        // (the map is theirs again, or the steps are another way's: none of them is looked at)
        .onChange(of: tracking.camera.state) { _, s in if s == .on { focus = nil } }
        .onChange(of: tracking.journeyID) { _, _ in focus = nil }
        .onDisappear {
            app.journeys.focusedPart = nil
            if app.detent == .low, !app.path.isEmpty { app.detent = .mid }
        }
    }

    private func steps(_ trip: JourneyTimeline) -> some View {
        var c = SheetContext(app: app, store: app.journeys, journey: trip.journey, now: Date(timeIntervalSince1970: tracking.now))
        (c.riding, c.firstUnboarded) = (tracking.riding, tracking.firstUnboarded)
        return JourneyStepsView(timeline: trip, context: c, focus: $focus, current: tracking.isArrived ? trip.steps.count : tracking.currentStep)
    }

    /// What keeps the app from saying where to go and when to get off, and the way to change it; the first one that is so.
    @ViewBuilder private var hint: some View {
        if tracking.gpsOff {
            hint("Location is off: the journey is followed by its timetable.", detail: blind, "Turn it on in Settings") { open(UIApplication.openSettingsURLString) }
        } else if tracking.gpsRough {
            hint("Precise location is off: the journey is followed by its timetable.", "Use exact location") { app.location.askForPrecise() }
        } else if reminders.isDenied, tracking.wantsNotices {
            hint("Notifications are off: with the app closed nothing tells you when to get off.", "Turn them on in Settings") { open(UIApplication.openNotificationSettingsURLString) }
        }
    }
    /// Without a position iOS lets the app do nothing out of sight.
    private var blind: LocalizedStringKey {
        tracking.wantsNotices && !reminders.isDenied
            ? "While your iPhone is locked, delays and platform changes are not noticed, and the alarm for your stop goes by the last known times."
            : "While your iPhone is locked, delays and platform changes are not noticed."
    }
    private func hint(_ text: LocalizedStringKey, detail: LocalizedStringKey? = nil, _ button: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            if let detail { Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Button(button, action: action).buttonStyle(.chip())
        }
    }
    private func open(_ settings: String) { if let url = URL(string: settings) { openURL(url) } }

    private func end() {
        Haptics.play(tracking.isArrived ? .select : .toggle(false))
        tracking.stop()
        leave()
    }
    private func leave() { app.path.removeAll { $0 == .tracking(journeyID) } }

    /// A step on the map; the map comes back to the traveller with "Recenter".
    private func show(_ f: StepFocus?) {
        guard let trip = tracking.trip else { return }
        guard let f else {
            app.journeys.focusedPart = nil
            if tracking.isTracking, tracking.camera.state != .on { tracking.camera.start() }
            return
        }
        app.journeys.focusedPart = trip.part(ofStep: f.step)
        tracking.camera.pause()
        if app.detent == .full { app.detent = .mid }
        if let n = f.direction, case let all = trip.directions(f.step), all.indices.contains(n), !all[n].coordinates.isEmpty {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = trip.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18.5, takes: 0.7)
        } else { app.map.fit(trip.coordinates(ofStep: f.step), maxZoom: trip.nearest(ofStep: f.step)) }
    }
}

/// What to do now, and that the live times are old. (Its metres change with every fix: read here, the steps below are not built again for them.)
private struct TripNowHead: View {
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let g = tracking.guidance { NowHead(guidance: g) }
            if let s = tracking.stale { QuietLine(text: Text(line: s.text), icon: WebIcon.K.clock) }
        }
    }
}

/// Over the steps: how long still, when it is there and where.
private struct TripArrival: View {
    let trip: JourneyTimeline
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: left).font(.title2.bold()).contentTransition(.numericText())
            WrapLayout(spacing: 6, lineSpacing: 2) {
                Text(line: "\(Guidance.clock(trip.end)) · \(trip.destination)").fixedSize(horizontal: false, vertical: true)
                DelayText(minutes: trip.arrivesLate)
            }
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var left: String {
        if tracking.isArrived { return String(localized: "You have arrived") }
        if trip.start - tracking.now > 60 { return String(localized: "Starts at \(Guidance.clock(trip.start))") }
        return String(localized: "\(SwissTime.shortDuration(Int(max(60, trip.end - max(tracking.now, trip.start))))) to go")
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
    @State private var shareSheet: ShareItems?
    @State private var shareFailed = false

    var body: some View {
        FootBar(title: title, isBusy: tracking.isReplanning, action: main) {
            if !tracking.isArrived {
                glass(Text("End"), action: onEnd).accessibilityLabel("End following")
                if title == nil, tracking.camera.state != .on, tracking.isLive, !tracking.gpsOff, !tracking.gpsRough {
                    glass(Text("Recenter")) { Haptics.play(.select); tracking.camera.start() }.accessibilityLabel("Back to where you are")
                }
            }
            if title == nil { Spacer(minLength: 0) }
            more
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(.snappy(duration: 0.3), value: tracking.camera.state)
        .animation(.snappy(duration: 0.3), value: tracking.wantsReplan)
        .sheet(item: $shareSheet) { ActivityView(items: $0.items).presentationDetents([.medium, .large]) }
        .alert(Text("Couldn't share the journey"), isPresented: $shareFailed) {
            Button("OK", role: .cancel) {}
        } message: { Text("There is no link to the journey right now. Try again in a moment.") }
    }

    /// The one filled button, where there is one thing to do.
    private var title: LocalizedStringKey? {
        if tracking.isArrived { return "Done" }
        if tracking.isReplanning { return "Looking for another way…" }
        return tracking.wantsReplan ? "Find another way" : nil
    }
    private func main() { if tracking.isArrived { onEnd() } else { tracking.replan() } }

    private func glass(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title.fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6) }
            .floating()
    }

    private var more: some View {
        Menu {
            if !tracking.isArrived { Button("Replan", systemImage: "arrow.triangle.2.circlepath") { tracking.replan() }.disabled(tracking.isReplanning) }
            if !tracking.isArrived, app.journeys.features.contains("via"), tracking.vias.count < 2 {
                let isNew = tracking.vias.isEmpty
                Button(isNew ? "Add a via stop" : "Change the via stop", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    app.detent = .low
                    if isNew { search.begin(.via) } else { app.editsVia = true }
                }
            }
            Button("Share journey", systemImage: "square.and.arrow.up") { Task { await share() } }
            if let url = TicketLink.url(for: trip.journey) { Button("Ticket", systemImage: "ticket") { openURL(url) } }
            if addons.isEnabled(.ar), !tracking.isArrived {
                Button("AR camera", systemImage: "camera.viewfinder") {
                    app.arContext = ARGuidanceContext(journey: trip.journey.api, destinationName: trip.destination)
                    app.showAR = true
                }
                .accessibilityLabel("AR camera for the whole trip: your stop, your vehicle and the way")
            }
        } label: {
            FabLabel("ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }

    private func share() async {
        if let link = await app.journeys.share(trip.journey) { shareSheet = ShareItems(items: [link.text, link.url]) } else { shareFailed = true }
    }
}
