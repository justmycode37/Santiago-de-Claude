import EventKit
import EventKitUI
import NaturalLanguage
import SwiftUI
import Translation

/// One event's page: its picture, when and where, what it costs and who it is for, a journey there, the calendar, a share, and
/// the other events at the same pin (apps/web/src/extensions/events/index.ts `renderEventPage`).
struct EventDetailScreen: View {
    let eventID: String
    @Environment(AppModel.self) private var app
    @Environment(EventsStore.self) private var events
    @Environment(\.openURL) private var openURL

    /// "Show journey" waits for the position.
    @State private var finding: Task<Void, Never>?
    @State private var addingToCalendar = false
    @State private var translating = false

    var body: some View {
        if let event = events.event(id: eventID) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if event.imageURL != nil {
                        EventPicture(event: event, points: 420, glyph: 64)
                            .frame(height: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                    head(event)
                    facts(event)
                    about(event)
                    related(event)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .softEdges()
            .footBar(hasPhotos: event.imageURL != nil) { actions(event) }
            .navigationTitle(Text(LocalizedStringKey(event.cat.label)))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { app.map.show(event.place.coordinate) }
            .onDisappear { finding?.cancel(); finding = nil }
            .sheet(isPresented: $addingToCalendar) { CalendarEditor(event: event).ignoresSafeArea() }
            .translationPresentation(
                isPresented: $translating,
                text: [event.title, event.about, event.audience].joined(separator: "\n\n")
            )
        } else {
            ContentUnavailableView("Event not found", systemImage: "calendar.badge.exclamationmark",
                                   description: Text("This event is over or has been removed."))
        }
    }

    private func head(_ event: CommunityEvent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: event.title).font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            PartsText(event.whenLine).font(.headline).foregroundStyle(.secondary)
            if event.isOver(at: AppClock.now) {
                Label("This event is over", systemImage: "clock.badge.xmark").font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.alert)
            }
        }
    }

    private func actions(_ event: CommunityEvent) -> some View {
        let over = event.isOver(at: AppClock.now)
        return FootBar(
            title: over ? nil : finding != nil ? "Finding your current location…" : "Journey",
            stacks: true,
            isBusy: finding != nil
        ) { showJourney(event) } others: {
            if !over,
               event
                   .start !=
                   nil { RoundGlassButton("calendar.badge.plus", label: "Calendar") { addingToCalendar = true } }
            if let url = event.link {
                ShareLink(
                    item: url,
                    subject: Text(verbatim: event.title),
                    message: Text(verbatim: "\(event.title), \(event.whenLine)")
                ) {
                    RoundGlassLabel("square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share")
            }
            if let url = URL(string: event.url) { RoundGlassButton("safari", label: "Website") { openURL(url) } }
        }
    }

    private func facts(_ event: CommunityEvent) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            fact(
                "mappin.and.ellipse",
                event.venue,
                event.venue.localizedStandardContains(event.city) ? nil : event.city,
                note: event
                    .areaOnly == true ? "Only the town is known: the pin is a point in \(event.city), not the venue." :
                    nil
            )
            fact("ticket", EventPhrases.text(event.cost), EventPhrases.text(event.attendance))
            fact("person.2", EventPhrases.text(event.audience), nil, label: "Who it’s for")
        }
    }

    private func fact(
        _ symbol: String,
        _ text: String,
        _ small: String?,
        label: LocalizedStringKey? = nil,
        note: LocalizedStringKey? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.secondary).rowSymbol()
            VStack(alignment: .leading, spacing: 2) {
                Text(line: text).textSelection(.enabled)
                if let small, !small.isEmpty { Text(verbatim: small).font(.subheadline).foregroundStyle(.secondary) }
                if let label {
                    Text(label).font(.subheadline)
                        .foregroundStyle(.secondary)
                } // (what it is stands under it, as on a place's page)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func about(_ event: CommunityEvent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: event.about).textSelection(.enabled)
            if Self.isForeign(event.about) {
                Button { translating = true } label: { Label("Translate", systemImage: "translate").wordsReach() }
                    .font(.subheadline.weight(.medium)).tint(Palette.accentInk)
            }
        }
    }

    /// Whether the organiser's text is in another language than the app (iOS translates it).
    static func isForeign(_ text: String) -> Bool {
        guard let language = NLLanguageRecognizer.dominantLanguage(for: text) else { return false }
        return language.rawValue != AppText.locale.language.languageCode?.identifier
    }

    /// The other dates of the same event, then what else is at the pin, a series as one row.
    @ViewBuilder
    private func related(_ event: CommunityEvent) -> some View {
        let now = AppClock.now
        let all = events.events(at: event).filter { $0.id != event.id }.map { EventsScreen.Item($0, now: now) }
            .sorted { $0.day < $1.day }
        let dates = event.isOneDate ? all.filter { $0.event.title == event.title && $0.event.isOneDate } : []
        let others = EventsScreen.folded(all.filter { item in !dates.contains { $0.id == item.id } })
            .map { $0.worded(withDistance: false) }
        if !dates.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Other dates").font(.title3.bold()).accessibilityAddTraits(.isHeader).padding(.bottom, 4)
                ForEach(dates) { item in link(item.event) { PartsText(item.event.whenLine) } }
            }
        }
        if !others.isEmpty {
            LazyVStack(alignment: .leading, spacing: 4) {
                Text("Events at this map pin").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(others) { item in link(item.event) { EventRow(item: item).padding(.vertical, 6) } }
            }
        }
    }

    private func link(_ event: CommunityEvent, @ViewBuilder label: () -> some View) -> some View {
        NavigationLink(value: SheetRoute.event(event.id)) {
            HStack {
                label()
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeLook())
    }

    // MARK: The journey there

    /// The journey, from the start already chosen or from here: waits for a position up to 15 seconds, then the planner asks.
    private func showJourney(_ event: CommunityEvent) {
        let location = app.location
        guard app.origin == nil,
              location.isAuthorized || location.authorization == .notDetermined else { return plan(event) }
        location.start()
        finding = Task {
            for _ in 0 ..< 60 where location.location == nil && !Task.isCancelled {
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
        let place = EKStructuredLocation(title: event.venue.localizedStandardContains(event.city) ? event
            .venue : "\(event.venue), \(event.city)")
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
    func makeCoordinator() -> Coordinator {
        Coordinator { dismiss() }
    }

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let done: () -> Void
        init(done: @escaping () -> Void) {
            self.done = done
        }
        func eventEditViewController(
            _ controller: EKEventEditViewController,
            didCompleteWith action: EKEventEditViewAction
        ) {
            done()
        }
    }
}
