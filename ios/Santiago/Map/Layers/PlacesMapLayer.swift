import MapKit
import SwiftUI

/// What the Places and Community events add-ons put on the map: toilets, drinking water, help, health … as small coloured
/// icons (the groups switched on under Settings › Events and places), and the venues of community events. A tap opens the
/// place's card or the event's page. `AddonStores` chooses what is drawn for the part of the map in view.
struct PlacesMapLayer: MapContent {
    @Environment(AppModel.self) private var app
    @Environment(PlacesStore.self) private var places
    @Environment(EventsStore.self) private var events

    var body: some MapContent {
        ForEach(places.shown) { place in
            Annotation(place.title, coordinate: place.coordinate, anchor: .center) {
                Button {
                    app.open(.place(place.appPlace(sources: places.sources)))
                } label: {
                    PlaceIcon(group: place.group, glyph: place.category.glyph)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(place.title)
            }
            .annotationTitles(places.zoom >= PlaceLayout.labelZoom ? .visible : .hidden)
            .tag(place.id)
        }
        ForEach(events.venues) { venue in
            Annotation(venue.first.title, coordinate: venue.coordinate, anchor: .bottom) {
                Button {
                    app.open(.event(venue.first.id))
                } label: {
                    EventPin(kind: venue.first.cat, count: venue.events.count)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(venue.first.title)
            }
            .annotationTitles(events.zoom >= 15 ? .visible : .hidden)
            .tag("event:" + venue.id)
        }
    }
}

/// A place's icon on the map: its group's colour with a white glyph (navy on sun).
struct PlaceIcon: View {
    let group: MapGroup
    let glyph: String
    var size: CGFloat = PlaceLayout.iconSize

    var body: some View {
        Image(systemName: PlaceGlyph.symbol(glyph))
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(group.color.ink)
            .frame(width: size, height: size)
            .background(group.color.fill, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// A venue's pin: the event's colour and glyph, with how many events there are when more than one.
struct EventPin: View {
    let kind: EventKind
    let count: Int

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: kind.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(kind.color.ink)
                .frame(width: 34, height: 34)
                .background(kind.color.fill, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if count > 1 {
                        Text("\(count)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Palette.navy, in: Capsule())
                            .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
                            .offset(x: 8, y: -6)
                    }
                }
            Triangle()
                .fill(kind.color.fill)
                .frame(width: 10, height: 6)
                .offset(y: -1)
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
