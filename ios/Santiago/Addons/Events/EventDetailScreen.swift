import SwiftUI

/// One event's page: its picture, when and where, what it costs, who it is for, the other events at the same pin, the
/// organiser's page, and a journey there (src/extensions/events/index.ts `renderEventPage`).
struct EventDetailScreen: View {
    let eventID: String
    @Environment(AppModel.self) private var app
    @Environment(EventsStore.self) private var events

    var body: some View {
        if let event = events.event(id: eventID) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    hero(event)
                    VStack(alignment: .leading, spacing: 14) {
                        Text(LocalizedStringKey(event.cat.label))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .foregroundStyle(event.cat.color.ink)
                            .background(event.cat.color.fill, in: Capsule())
                        Text(event.title).font(.title2.bold())
                        row("calendar", event.shortWhen())
                        row("mappin.and.ellipse", event.venue, event.venue.lowercased().contains(event.city.lowercased()) ? nil : event.city)
                        row("ticket", event.cost, event.attendance)
                        Text(event.about)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Who it’s for").font(.headline)
                            Text(event.audience)
                        }
                        related(event)
                        if let url = URL(string: event.url) {
                            Link(destination: url) { Label("Organiser details", systemImage: "arrow.up.right.square") }
                        }
                        Button {
                            app.from = nil
                            app.to = event.place
                            app.focus(event.place.coordinate)
                            app.open(.journeys)
                        } label: {
                            Label("Show journey", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        if event.areaOnly == true {
                            Text("Only the town is known: the pin is a point in \(event.city), not the venue.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 24)
            }
            .navigationTitle(event.cat.label)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { app.focus(event.place.coordinate, span: 0.01) }
        } else {
            ContentUnavailableView("Event not found", systemImage: "calendar.badge.exclamationmark",
                                   description: Text("This event is over or has been removed."))
        }
    }

    private func hero(_ event: CommunityEvent) -> some View {
        ZStack {
            event.cat.color.fill
            Image(systemName: event.cat.symbol)
                .font(.system(size: 54, weight: .semibold))
                .foregroundStyle(event.cat.color.ink.opacity(0.9))
            if let url = event.imageURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill().transition(.opacity) }
                }
            }
        }
        .frame(height: 180)
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityHidden(true)
    }

    private func row(_ symbol: String, _ text: String, _ small: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Palette.accentInk).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(text)
                if let small { Text(small).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder
    private func related(_ event: CommunityEvent) -> some View {
        let others = events.events(at: event).filter { $0.id != event.id }
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Events at this map pin").font(.headline)
                ForEach(others) { other in
                    NavigationLink(value: SheetRoute.event(other.id)) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(other.title).foregroundStyle(.primary)
                                Text(other.shortWhen()).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }
}
