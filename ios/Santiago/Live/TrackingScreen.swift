import SwiftUI

/// The followed journey in the sheet: at its lowest what to do now, very large, and the buttons; at half its height also when it is there and
/// the step under way; as far up as it goes the whole journey with its live times, at the step under way. The trip on one line floats over the map (`TripPill`). Leaving this screen does not end following: "End" does.
struct TrackingScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(ReminderCenter.self) private var reminders
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var still
    /// It was followed here: that it is not any more means that it has ended.
    @State private var wasFollowed = false
    @State private var hand = ListHand()

    var body: some View {
        Group {
            if tracking.follows(journeyID), let trip = tracking.trip {
                ScrollViewReader { list in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if !isWhole {
                                VStack(alignment: .leading, spacing: 20) {
                                    TripNowHead()
                                    placeHint
                                }
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { app.nowHeight = $0 }
                            }
                            VStack(alignment: .leading, spacing: 14) {
                                TimelineView(.periodic(from: .now, by: 10)) { _ in TripArrival(trip: trip) }
                                steps(trip)
                                if !isWhole {
                                    Button("Show full journey") { 
                                        Haptics.play(.select)
                                        if tracking.focus != nil { tracking.look(at: nil) }
                                        app.detent = .large
                                    }
                                    .buttonStyle(.chip())
                                }
                            }
                            // (at the lowest height only what to do now)
                            .modifier(Unseen(isLow))
                            if isWhole { placeHint }
                            noticeHint.modifier(Unseen(isLow))
                        }
                        .animation(still ? nil : .smooth(duration: 0.25), value: app.detent)
                        .padding(.horizontal, 24)
                        .padding(.top, 26)
                        .padding(.bottom, 24)
                        .id(Self.top)
                    }
                    .sceneScroll()
                    .softEdges()
                    .onScrollPhaseChange { _, phase in hand.isOn = phase == .tracking || phase == .interacting }
                    .task(id: isWhole) {
                        hand.begin()
                        let whole = isWhole
                        // (from the start of the trip its heading stays to be seen, and once they are there no step is under way)
                        let step = isWhole && !tracking.isArrived ? tracking.currentStep.flatMap { $0 > 0 ? $0 : nil } : nil
                        if step == nil { list.scrollTo(Self.top, anchor: .top) }
                        // (once the sheet has its height, and the steps are there. Made small as the glide of before comes to its end, the list
                        // loses the way to its top: then once more. Not out of somebody's hand)
                        guard step != nil || !isWhole, (try? await Task.sleep(for: .milliseconds(350))) != nil, hand.isFree, isWhole == whole else { return }
                        withAnimation(still ? nil : .snappy) {
                            if let step { list.scrollTo(StepAnchor(step: step), anchor: .top) } else { list.scrollTo(Self.top, anchor: .top) }
                        }
                    }
                }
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
        .accessibilityAction(.escape) { if app.mapPath.last == .tracking(journeyID) { app.paths[.map].removeLast() } }
        .onAppear {
            if !wasFollowed { tracking.start(journeyID: journeyID) }
            wasFollowed = wasFollowed || tracking.follows(journeyID)
            app.detent = .peek
        }
        .onChange(of: tracking.isTracking) { _, on in if !on { leave() } }
        // (the map is theirs again)
        .onChange(of: tracking.camera.state) { _, s in if s == .on { tracking.showWhole() } }
        .onDisappear {
            tracking.showWhole()
            if app.detent == .peek, !app.mapPath.isEmpty { app.detent = .half }
        }
    }

    private static let top = "top"
    private var isWhole: Bool { app.detent == .large }
    /// (with very large text the lowest height is half the screen)
    private var isLow: Bool { app.detent == .peek && !size.isAccessibilitySize }

    private func steps(_ trip: JourneyTimeline) -> some View {
        var c = SheetContext(app: app, store: app.journeys, journey: trip.journey, now: Date(timeIntervalSince1970: tracking.now))
        (c.riding, c.firstUnboarded) = (tracking.riding, tracking.firstUnboarded)
        return JourneyStepsView(timeline: trip, context: c, focus: Binding { tracking.focus } set: { tracking.look(at: $0) }, current: tracking.isArrived ? trip.steps.count : tracking.currentStep,
                                only: isWhole ? nil : tracking.isArrived ? trip.steps.count : tracking.focus?.step ?? tracking.currentStep ?? 0, showsPassed: true)
    }

    /// What keeps the app from saying where to go, and the way to change it; the first one that is so.
    @ViewBuilder private var placeHint: some View {
        if tracking.gpsOff {
            hint("Location is off: the journey is followed by its timetable.", detail: blind, "Turn it on in Settings") { open(UIApplication.openSettingsURLString) }
        } else if tracking.gpsRough {
            hint("Precise location is off: the journey is followed by its timetable.", "Use exact location") { app.location.askForPrecise() }
        }
    }
    /// What keeps it from saying when to get off: after the journey, which is what one looks for here.
    @ViewBuilder private var noticeHint: some View {
        if reminders.isDenied, tracking.wantsNotices, !tracking.gpsOff, !tracking.gpsRough {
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
    private func leave() { app.paths[.map].removeAll { $0 == .tracking(journeyID) } }
}

/// What the lowest height has no room for: not seen, not read and not tapped.
private struct Unseen: ViewModifier {
    let isUnseen: Bool
    init(_ isUnseen: Bool) { self.isUnseen = isUnseen }

    func body(content: Content) -> some View { content.opacity(isUnseen ? 0 : 1).allowsHitTesting(!isUnseen).accessibilityHidden(isUnseen) }
}

/// What to do now, and that the live times are old. (Its metres change with every fix: read here, the steps below are not built again for them.)
private struct TripNowHead: View {
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let g = tracking.guidance { NowHead(guidance: g) }
            if let s = tracking.stale { QuietLine(text: Text(line: s.text), symbol: s.isOffline ? "wifi.slash" : "clock.arrow.circlepath") }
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
    @Environment(Addons.self) private var addons
    @Environment(\.openURL) private var openURL
    @State private var shareSheet: ShareItems?
    @State private var shareFailed = false

    var body: some View {
        FootBar(title: title, isBusy: tracking.isReplanning, action: main) {
            if !tracking.isArrived {
                glass(Text("End"), action: onEnd).accessibilityLabel("End following")
                if title == nil, tracking.canGoBack {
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
            RoundGlassLabel("ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }

    private func share() async {
        if let link = await app.journeys.share(trip.journey) { shareSheet = ShareItems(items: [link.text, link.url]) } else { shareFailed = true }
    }
}

/// Whether somebody has taken a list since it was about to move by itself. (No view is drawn for it.)
final class ListHand {
    /// A finger is on it.
    var isOn = false { didSet { if isOn, !oldValue { took = true } } }
    private var took = false
    /// (the finger that pulled the sheet to this height by its list may still be on it: it counts only if it stays)
    func begin() { took = false }
    var isFree: Bool { !took && !isOn }
}
