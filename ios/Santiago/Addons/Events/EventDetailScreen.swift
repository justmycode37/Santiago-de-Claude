import EventKit
import EventKitUI
import NaturalLanguage
import SwiftUI
import Translation

/// One event's page (`.ev-page`, src/extensions/events/index.ts `renderEventPage`): its colour and sign, when and where, what it costs and who it
/// is for, a journey there. The calendar, the share and a translation are behind the button at the top.
struct EventDetailScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(EventsStore.self) private var events
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    /// Another one at the same place can be chosen on the page.
    @State private var eventID: String
    /// "Show journey" waits for the position.
    @State private var finding: Task<Void, Never>?
    @State private var addingToCalendar = false
    @State private var translating = false

    init(eventID: String) { _eventID = State(initialValue: eventID) }

    var body: some View {
        let event = events.event(id: eventID)
        ScrollView {
            if let event {
                VStack(spacing: 0) {
                    hero(event)
                    content(event)
                }
                .id(event.id)
            } else {
                SheetNote("Event not found", detail: Text("This event is over or has been removed."), symbol: "calendar.badge.exclamationmark").padding(.top, app.screen.top + 80)
            }
        }
        .ignoresSafeArea(edges: .top)
        .scrollIndicators(.hidden)
        .background(Palette.sheetBg.ignoresSafeArea())
        .overlay(alignment: .top) {
            HStack {
                Fab(WebIcon.Bar.back, line: 2.8, label: "Back") { if app.showSettings { dismiss() } else { app.back() } }
                Spacer()
                if let event { more(event) }
            }
            .padding(12)
        }
        .toolbar(.hidden, for: .navigationBar)
        .onDisappear { stopFinding() }
    }

    // MARK: What it says

    private func hero(_ event: CommunityEvent) -> some View {
        let icon = event.cat.icon, color = icon.tile ?? Palette.navy, top = app.screen.top
        return Color.clear.frame(height: 260 + top)
            .overlay { Icon(icon, size: 84, line: 1.8).foregroundStyle(icon.ink).padding(.top, top) }
            .overlay {
                // (few have one: an organiser's picture needs their permission, scripts/build-events-json.mjs)
                if let url = event.imageURL { PlaceImage(url: url, points: 440) { $0.resizable().scaledToFill() } placeholder: { _ in Color.clear } }
            }
            .background {
                GeometryReader { g in
                    let line = UnitPoint.line(degrees: 140, in: g.size)
                    LinearGradient(colors: [color, color.mix(with: .black, by: 0.28, in: .device)], startPoint: line.start, endPoint: line.end)
                    Circle().frame(width: 260, height: 260).offset(x: g.size.width - 180, y: -90)
                    Circle().frame(width: 150, height: 150).offset(x: -40, y: g.size.height - 90)
                }
                .foregroundStyle(.white.opacity(0.13))
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private func content(_ event: CommunityEvent) -> some View {
        let isOver = event.isOver(at: AppClock.now), color = event.cat.icon.tile ?? Palette.navy
        return VStack(alignment: .leading, spacing: 0) {
            Text(LocalizedStringKey(event.cat.label)).textCase(.uppercase).type(13, 700, tracking: 0.52).foregroundStyle(color.mix(with: Palette.barText, by: 0.55, in: .device))
            Text(verbatim: event.title).type(28, 700, line: 32.2, tracking: -0.28).padding(.top, 6).padding(.bottom, 18).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                row(WebIcon.EventPage.time, PartsText(event.whenLine), isOver ? Text("This event is over") : nil)
                row(WebIcon.EventPage.place, Text(verbatim: event.venue), event.venue.localizedStandardContains(event.city) ? nil : Text(verbatim: event.city))
                row(WebIcon.EventPage.cost, Text(verbatim: EventPhrases.text(event.cost)), Text(verbatim: EventPhrases.text(event.attendance)))
            }
            .padding(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.rowBg, in: RoundedRectangle(cornerRadius: 14, style: .circular))
            .padding(.bottom, 24)
            words(event.about)
            Text("Who it’s for").type(20, 700).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
            words(EventPhrases.text(event.audience))
            others(event)
            if let url = URL(string: event.url) {
                Button { openURL(url) } label: { Text("Organiser details").type(17, 600).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(.setButton)
                    .accessibilityRemoveTraits(.isButton).accessibilityAddTraits(.isLink)
                    .padding(.bottom, 10)
            }
            if !isOver { Button("Show journey") { showJourney(event) }.buttonStyle(EventButtonStyle()).disabled(finding != nil) }
            if finding != nil { Text("Finding your current location…").type(16, line: 23.2).padding(.top, 16) }
        }
        .foregroundStyle(Palette.barText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(EdgeInsets(top: 20, leading: 20, bottom: 28, trailing: 20))
    }

    private func row(_ icon: WebIcon, _ text: some View, _ small: Text?) -> some View {
        HStack(spacing: 12) {
            Icon(icon, size: 22).foregroundStyle(Palette.icon)
            VStack(alignment: .leading, spacing: 1) {
                text.type(16).textSelection(.enabled)
                if let small { small.type(13).foregroundStyle(Palette.barSecondary) }
            }
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }

    private func words(_ text: String) -> some View { Text(verbatim: text).type(16, line: 23.2).textSelection(.enabled).padding(.bottom, 22) }

    /// "Events at this map pin": the page of any of them.
    @ViewBuilder private func others(_ event: CommunityEvent) -> some View {
        let all = events.events(at: event)
        if all.count > 1, all.contains(where: { $0.id == event.id }) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Events at this map pin").type(16).accessibilityHidden(true)
                Menu {
                    Picker("Events at this map pin", selection: $eventID) { ForEach(all) { name($0).tag($0.id) } }
                } label: {
                    HStack(spacing: 8) {
                        name(event).type(16).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.up.chevron.down").font(.web(12, 600))
                    }
                    .foregroundStyle(Palette.barText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Palette.rowBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
                }
                .haptic(.select, trigger: eventID)
                .accessibilityLabel("Events at this map pin")
                .accessibilityValue(name(event))
            }
            .padding(.bottom, 20)
            .onChange(of: eventID) { stopFinding() }
        }
    }

    private func name(_ event: CommunityEvent) -> Text { Text(line: "\(event.title) · \(event.whenLine)") }

    // MARK: What the phone adds

    private func more(_ event: CommunityEvent) -> some View {
        Menu {
            if !event.isOver(at: AppClock.now), event.start != nil { Button("Add to calendar", systemImage: "calendar.badge.plus") { addingToCalendar = true } }
            if let url = event.link {
                ShareLink(item: url, subject: Text(verbatim: event.title), message: Text(verbatim: "\(event.title), \(event.whenLine)")) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            if Self.isForeign(event.about) { Button("Translate", systemImage: "translate") { translating = true } }
        } label: { FabLabel(WebIcon.Bar.dots) }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
            .sheet(isPresented: $addingToCalendar) { CalendarEditor(event: event).ignoresSafeArea() }
            .translationPresentation(isPresented: $translating, text: [event.title, event.about, event.audience].joined(separator: "\n\n"))
    }

    /// Whether the organiser's text is in another language than the app (iOS translates it).
    static func isForeign(_ text: String) -> Bool {
        guard let language = NLLanguageRecognizer.dominantLanguage(for: text) else { return false }
        return language.rawValue != AppText.locale.language.languageCode?.identifier
    }

    // MARK: The journey there

    private func stopFinding() {
        finding?.cancel()
        finding = nil
    }

    /// The journey, from the start already chosen or from here: waits for a position up to 15 seconds, then the planner asks.
    private func showJourney(_ event: CommunityEvent) {
        let location = app.location
        guard app.origin == nil, location.isAuthorized || location.authorization == .notDetermined else { return plan(event) }
        location.start()
        finding = Task {
            for _ in 0..<60 where location.location == nil && !Task.isCancelled {
                if location.authorization == .denied || location.authorization == .restricted { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return } // (the page was left)
            finding = nil
            plan(event)
        }
    }

    /// An event ahead is reached by its start.
    private func plan(_ event: CommunityEvent) {
        if app.isElsewhere { app.beginAnew() }
        if let start = event.start, start > AppClock.now {
            app.journeys.query = .init(arriveBy: true, date: start)
        } else if app.to == nil {
            app.journeys.query = .init()
        }
        app.to = event.place
        app.showSettings = false // (the page can be open from Settings › Add-ons)
        app.open(.journeys)
    }
}

/// "Show journey" (`.ev-map-btn`).
private struct EventButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.type(17, 600).foregroundStyle(.white).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 52)
                .background(configuration.isPressed ? Palette.userBlue.mix(with: .black, by: 0.18, in: .device) : Palette.userBlue, in: RoundedRectangle(cornerRadius: 14, style: .circular))
                .contentShape(Rectangle())
        }
    }
}

private extension UnitPoint {
    /// Where CSS's `linear-gradient(<degrees>deg, …)` starts and ends in a box of this size.
    static func line(degrees: Double, in size: CGSize) -> (start: UnitPoint, end: UnitPoint) {
        guard size.width > 0, size.height > 0 else { return (.top, .bottom) }
        let a = degrees * .pi / 180, (x, y) = (sin(a), -cos(a)), half = (abs(size.width * x) + abs(size.height * y)) / 2
        let (dx, dy) = (x * half / size.width, y * half / size.height)
        return (UnitPoint(x: 0.5 - dx, y: 0.5 - dy), UnitPoint(x: 0.5 + dx, y: 0.5 + dy))
    }
}

/// The system's page to add the event to the calendar; it needs no permission.
private struct CalendarEditor: UIViewControllerRepresentable {
    let event: CommunityEvent
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = EKEventStore(), entry = EKEvent(eventStore: store), page = EKEventEditViewController()
        entry.title = event.title
        entry.timeZone = EventDates.zone
        entry.startDate = event.start
        entry.endDate = EventDates.finish(event.when) ?? event.start?.addingTimeInterval(3600)
        let place = EKStructuredLocation(title: event.venue.localizedStandardContains(event.city) ? event.venue : "\(event.venue), \(event.city)")
        if event.areaOnly != true { place.geoLocation = CLLocation(latitude: event.lat, longitude: event.lon) }
        entry.structuredLocation = place
        entry.notes = event.about
        entry.url = URL(string: event.url)
        page.eventStore = store
        page.event = entry
        page.editViewDelegate = context.coordinator
        return page
    }

    func updateUIViewController(_ page: EKEventEditViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) { done() }
    }
}
