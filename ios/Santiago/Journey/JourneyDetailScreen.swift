import CoreLocation
import EventKitUI
import SwiftUI

/// One journey (docs/journeys.md, src/app/sheet-content.ts): its lines and times and what to do first, the buttons, what is
/// worth knowing about it, and every step (`JourneyStepsView`). A step that is tapped is shown on the map.
struct JourneyDetailScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(OnboardStore.self) private var onboard
    @Environment(TripAddons.self) private var tripAddons: TripAddons?

    @State private var focus: StepFocus?

    var body: some View {
        Group {
            if let j = store.journey(id: journeyID), let t = store.timelines[j.id] {
                ScrollView {
                    // (the minutes to the departure count down by themselves; the times are the store's)
                    TimelineView(.periodic(from: .now, by: 10)) { _ in content(j, t, context(j)) }
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                        .padding(.bottom, focus == nil ? 24 : 84)
                }
                .sceneScroll()
                .overlay(alignment: .bottom) { if focus != nil { wholeJourney } }
                .animation(.snappy(duration: 0.25), value: focus == nil)
                .onChange(of: focus) { _, f in show(f, j, t) }
                .task(id: j.ridesKey) { await store.loadFare(j) }
            } else {
                SheetNote("This journey is no longer offered", detail: Text("Go back and choose another one."), symbol: "tram")
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .navigationTitle(Text("Journey"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.select(id: journeyID)
            #if DEBUG
            if focus == nil { focus = JourneyScenes.step }
            #endif
            if focus == nil, let j = store.journey(id: journeyID) { JourneyMapLayer.fit(j, app: app) }
        }
        .onDisappear { store.focusedPart = nil }
    }

    // MARK: Content

    private func context(_ j: Journey) -> SheetContext {
        var c = SheetContext(app: app, store: store, journey: j, now: AppClock.now)
        c.span = tripAddons?.times(of: j) ?? TripSpan()
        return c
    }

    private func content(_ j: Journey, _ t: JourneyTimeline, _ c: SheetContext) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            JourneyHead(timeline: t, context: c, shared: store.shared, offline: !store.isOnline)
            JourneyButtons(journey: j, timeline: t, canStart: !t.hasEnded(now: c.now, c.span))
            let notices = t.notices()
            if !notices.isEmpty {
                VStack(alignment: .leading, spacing: 8) { ForEach(Array(notices.enumerated()), id: \.offset) { StepNoteView(note: $1) } }
            }
            if showsOnboard { OnboardCard() }
            JourneyStepsView(timeline: t, context: c, before: tripAddons?.part(.start, of: j), after: tripAddons?.part(.end, of: j), focus: $focus)
            if store.shared == nil, store.sharedBySender != nil { QuietLine(text: Text(verbatim: JourneyTimeline.senderNote), symbol: "person.2") }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where the list is not needed to choose, "Already on board?" stands here; and while it is about this journey.
    private var showsOnboard: Bool {
        if case .idle = onboard.state { return store.all.count == 1 && store.shared == nil }
        return true
    }

    // MARK: The map

    private var wholeJourney: some View {
        Button { focus = nil } label: { Label("Show full journey", systemImage: "arrow.up.left.and.arrow.down.right").labelStyle(TightLabel(spacing: 7)).font(.subheadline.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 4) }
            .buttonStyle(.glass)
            .padding(.bottom, 14)
            .transition(.opacity)
    }

    private func show(_ f: StepFocus?, _ j: Journey, _ t: JourneyTimeline) {
        guard let f else {
            store.focusedPart = nil
            JourneyMapLayer.fit(j, app: app)
            return
        }
        store.focusedPart = t.part(ofStep: f.step)
        if app.detent == .large { app.detent = .half }
        if let n = f.direction, case let all = t.directions(f.step), all.indices.contains(n), !all[n].coordinates.isEmpty {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = t.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18)
        } else {
            app.map.fit(t.coordinates(ofStep: f.step), maxZoom: 17)
        }
    }
}

// MARK: - Head

/// "12:04 – 13:10", how long, and what to do first.
private struct JourneyHead: View {
    let timeline: JourneyTimeline
    let context: SheetContext
    let shared: SharedJourney?
    let offline: Bool

    @Environment(JourneyStore.self) private var store

    var body: some View {
        let head = timeline.head(context), stale = store.stale(offline: offline)
        VStack(alignment: .leading, spacing: 8) {
            if let shared {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Shared journey", systemImage: "person.2.fill").labelStyle(TightLabel()).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentInk)
                    Text(verbatim: timeline.destination).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    if let place = shared.to.subtitle { Text(verbatim: place).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
            if timeline.rides.count > 1 || timeline.via != nil { JourneyChainView(chain: timeline.chain()) }
            else if shared == nil { Text(verbatim: timeline.destination).font(.headline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: head.times).font(.title.bold().monospacedDigit()).contentTransition(.numericText()).accessibilityAddTraits(.isHeader)
                Text(verbatim: head.summary).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if timeline.hasEnded(now: context.now, context.span) { QuietLine(text: Text("This journey has ended"), symbol: "checkmark.circle") }
            else {
                HStack(alignment: .center, spacing: 8) {
                    first(timeline.firstAction(context))
                    LeaveBell(timeline: timeline, now: context.now)
                }
            }
            if let stale { QuietLine(text: Text(verbatim: stale), symbol: offline ? "wifi.slash" : "clock.arrow.circlepath") }
            if shared != nil { QuietLine(text: Text(verbatim: JourneyTimeline.senderNote), symbol: "info.circle") }
        }
    }

    /// "Leave in 5 min +3 min Platform 7".
    @ViewBuilder private func first(_ a: FirstAction) -> some View {
        if !a.text.isEmpty || a.platform?.label.isEmpty == false {
            WrapLayout(spacing: 8, lineSpacing: 4) {
                if !a.text.isEmpty {
                    Text("\(a.text)\(a.stop.map { " \($0)" } ?? "")")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(a.state == .onTime ? AnyShapeStyle(Palette.live) : a.state == .late ? AnyShapeStyle(Palette.alert) : a.state == .gone ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                DelayText(minutes: a.late)
                if let p = a.platform { PlatformSign(platform: p, full: true) }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Buttons

private struct JourneyButtons: View {
    let journey: Journey
    let timeline: JourneyTimeline
    let canStart: Bool

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(Addons.self) private var addons
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var size

    @State private var shareSheet: ShareItems?
    @State private var sharing = false
    @State private var shareFailed = false
    @State private var event: JourneyEvent?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            main
            WrapLayout(spacing: 8, lineSpacing: 8) {
                if store.canJoin, store.shared == nil { Button { join() } label: { Label("Join this trip", systemImage: "person.2") }.buttonStyle(.chip()) }
                if addons.isEnabled(.ar) {
                    Button {
                        app.arContext = ARGuidanceContext(journey: journey.api, destinationName: app.to?.name)
                        app.showAR = true
                    } label: { Label("AR", systemImage: "camera.viewfinder") }
                        .buttonStyle(.chip())
                        .accessibilityLabel("AR camera for the whole trip: your stop, your vehicle and the way")
                }
                Button { event = timeline.event(from: store.plannedFrom?.name ?? JourneyEnd.yourLocation) } label: { Label("Add to calendar", systemImage: "calendar.badge.plus") }
                    .buttonStyle(.chip())
                if !journey.isWalkOnly { FareChip(journey: journey, quote: store.fares[journey.ridesKey]) }
            }
        }
        .sheet(item: $shareSheet) { ActivityView(items: $0.items).presentationDetents([.medium, .large]) }
        .sheet(item: $event) { CalendarEntry(event: $0) { event = nil }.ignoresSafeArea() }
        .alert(Text("Couldn't share the journey"), isPresented: $shareFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The engine could not keep the journey for a link. Try again in a moment.")
        }
    }

    /// The large ones: a second row of them with very large text.
    @ViewBuilder private var main: some View {
        let ticket = TicketLink.url(for: journey)
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            if store.shared != nil, store.canJoin {
                CardAction("Join this trip", symbol: "person.2.fill", prominent: true) { join() }
            } else if canStart {
                CardAction("Start", symbol: "location.fill", prominent: true) { app.open(.tracking(journey.id)) }.accessibilityLabel("Start journey")
            }
            if let ticket {
                CardAction("Ticket", symbol: "ticket") { openURL(ticket) }.accessibilityLabel("Get a ticket for this journey on sbb.ch")
            }
            CardAction("Share", symbol: "square.and.arrow.up") { Task { await share() } }.disabled(sharing).accessibilityLabel("Share journey")
            if store.draft != nil {
                CardAction(store.isSaved ? "Saved" : "Save", symbol: store.isSaved ? "bookmark.fill" : "bookmark") { store.toggleSaved() }
                    .accessibilityLabel(store.isSaved ? "Remove from saved journeys" : "Save journey")
                    .sensoryFeedback(.selection, trigger: store.isSaved)
            }
        }
    }

    private func join() { store.joinTrip(); app.path.removeAll { if case .journeyDetail = $0 { return true } else { return false } } }

    private func share() async {
        sharing = true
        defer { sharing = false }
        if let link = await store.share(journey) { shareSheet = ShareItems(items: [link.text, link.url]) } else { shareFailed = true }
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
        func eventEditViewController(_ page: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) { onDone() }
    }
}

struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ page: UIActivityViewController, context: Context) {}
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
            .background((severe ? Palette.rose : Palette.tang).opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
