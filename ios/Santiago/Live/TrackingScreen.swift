import SwiftUI

/// The followed journey in the sheet: at its lowest what to do now, very large, and the buttons; pulled up, when it is there and every step
/// with its live times. The trip on one line floats over the map (`TripPill`). Leaving this screen does not end following: "End" does.
struct TrackingScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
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
                            if let g = tracking.guidance { NowHead(guidance: g) }
                            if tracking.gpsOff { locationOff }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { app.nowHeight = $0 }
                        VStack(alignment: .leading, spacing: 14) {
                            TimelineView(.periodic(from: .now, by: 10)) { _ in TripArrival(trip: trip) }
                            steps(trip)
                        }
                        // (at the lowest height only what to do now)
                        .opacity(app.detent == .peek && !size.isAccessibilitySize ? 0 : 1)
                        .animation(.smooth(duration: 0.25), value: app.detent)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 26)
                    .padding(.bottom, 24)
                }
                .sceneScroll()
                .safeAreaBar(edge: .bottom, spacing: 0) { TripButtons(trip: trip, onEnd: end) }
            } else if wasFollowed {
                SheetNote("This journey has ended", symbol: "flag.checkered").frame(maxHeight: .infinity, alignment: .top)
            } else if app.journeys.journey(id: journeyID) == nil {
                SheetNote("This journey is no longer offered", detail: Text("Go back and choose another one."), symbol: "tram")
                    .frame(maxHeight: .infinity, alignment: .top)
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
        }
        // (the way back is on the bar over the map; VoiceOver has its own gesture for it)
        .toolbar(tracking.follows(journeyID) ? .hidden : .automatic, for: .navigationBar)
        .accessibilityAction(.escape) { if app.path.last == .tracking(journeyID) { app.path.removeLast() } }
        .onAppear {
            if !wasFollowed { tracking.start(journeyID: journeyID) }
            wasFollowed = wasFollowed || tracking.follows(journeyID)
            app.detent = .peek
        }
        .onChange(of: tracking.isTracking) { _, on in if !on { leave() } }
        .onChange(of: focus) { _, f in show(f) }
        .onDisappear {
            app.journeys.focusedPart = nil
            if app.detent == .peek, !app.path.isEmpty { app.detent = .half }
        }
    }

    private func steps(_ trip: JourneyTimeline) -> some View {
        var c = SheetContext(app: app, store: app.journeys, journey: trip.journey, now: Date(timeIntervalSince1970: tracking.now))
        (c.riding, c.firstUnboarded) = (tracking.riding, tracking.firstUnboarded)
        return JourneyStepsView(timeline: trip, context: c, focus: $focus, current: tracking.isArrived ? trip.steps.count : tracking.place?.i)
    }

    private var locationOff: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Location is off: the journey is followed by its timetable.").fixedSize(horizontal: false, vertical: true)
            Button("Turn it on in Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                .buttonStyle(.chip())
        }
    }

    private func end() {
        tracking.stop()
        leave()
    }
    private func leave() { app.path.removeAll { $0 == .tracking(journeyID) } }

    /// A step on the map; the map comes back to the traveller with "Recenter".
    private func show(_ f: StepFocus?) {
        guard let trip = tracking.trip else { return }
        guard let f else {
            app.journeys.focusedPart = nil
            tracking.camera.start()
            return
        }
        app.journeys.focusedPart = trip.part(ofStep: f.step)
        tracking.camera.pause()
        if app.detent == .large { app.detent = .half }
        if let n = f.direction, case let all = trip.directions(f.step), all.indices.contains(n), !all[n].coordinates.isEmpty {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = trip.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18)
        } else { app.map.fit(trip.coordinates(ofStep: f.step), maxZoom: 17) }
    }
}

/// Over the steps: how long still, when it is there and where.
private struct TripArrival: View {
    let trip: JourneyTimeline
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let late = Int(((trip.end - Double(trip.journey.arr)) / 60).rounded())
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: left).font(.title2.bold()).contentTransition(.numericText())
            WrapLayout(spacing: 6, lineSpacing: 2) {
                Text(verbatim: "\(Guidance.clock(trip.end)) · \(trip.destination)").fixedSize(horizontal: false, vertical: true)
                DelayText(minutes: late)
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
/// longer works, another one, filled), and ••• with the rest.
private struct TripButtons: View {
    let trip: JourneyTimeline
    let onEnd: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.openURL) private var openURL
    @State private var shareSheet: ShareItems?
    @State private var shareFailed = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { main; Spacer(minLength: 0); more }
                HStack(alignment: .bottom, spacing: 8) { VStack(alignment: .leading, spacing: 8) { main }; Spacer(minLength: 0); more }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .animation(.snappy(duration: 0.3), value: tracking.camera.state)
        .animation(.snappy(duration: 0.3), value: tracking.guidance?.replan)
        .sheet(item: $shareSheet) { ActivityView(items: $0.items).presentationDetents([.medium, .large]) }
        .alert(Text("Couldn't share the journey"), isPresented: $shareFailed) {
            Button("OK", role: .cancel) {}
        } message: { Text("The engine could not keep the journey for a link. Try again in a moment.") }
    }

    @ViewBuilder private var main: some View {
        if tracking.isArrived {
            Button(action: onEnd) { Text("Done").fontWeight(.semibold).padding(.horizontal, 12) }.mainButton()
        } else {
            glass(Text("End"), action: onEnd).accessibilityLabel("End following")
            if tracking.guidance?.replan == true || tracking.isReplanning {
                Button { tracking.replan() } label: { Text(tracking.isReplanning ? "Looking for another way…" : "Find another way").fontWeight(.semibold).lineLimit(1) }
                    .mainButton()
                    .disabled(tracking.isReplanning)
            } else if tracking.camera.state != .on, tracking.isLive, !tracking.gpsOff {
                glass(Text("Recenter")) { tracking.camera.start() }.accessibilityLabel("Back to where you are")
            }
        }
    }

    private func glass(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title.fontWeight(.medium).lineLimit(1).padding(.horizontal, 6) }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
    }

    private var more: some View {
        Menu {
            if !tracking.isArrived { Button("Replan", systemImage: "arrow.triangle.2.circlepath") { tracking.replan() }.disabled(tracking.isReplanning) }
            Button("Share journey", systemImage: "square.and.arrow.up") { Task { await share() } }
            if let url = TicketLink.url(for: trip.journey) { Button("Ticket", systemImage: "ticket") { openURL(url) } }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .medium)).frame(width: 26, height: 26)
        }
        .menuStyle(.button).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
        .accessibilityLabel("More")
    }

    private func share() async {
        if let link = await app.journeys.share(trip.journey) { shareSheet = ShareItems(items: [link.text, link.url]) } else { shareFailed = true }
    }
}
