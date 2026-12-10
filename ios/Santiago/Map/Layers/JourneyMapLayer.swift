import MapKit
import SwiftUI

/// The chosen journey on the map (src/app/journey-map.ts): rides along their rails and roads in the colour the line
/// is known by, walks in sun, dashed, a marker where each ride is boarded and left, a pin at each end. It is drawn
/// while the sheet shows the journeys, a journey or its tracking; a step the traveller focuses keeps its colour and
/// the rest of the journey fades.
struct JourneyMapLayer: MapContent {
    // (given, not read from the environment: map content does not reliably get it)
    let app: AppModel
    private var store: JourneyStore { app.journeys }

    private var shown: Journey? {
        let open = app.path.contains { route in
            switch route {
            case .journeys, .journeyDetail, .tracking: return true
            default: return false
            }
        }
        return open ? store.selected : nil
    }

    var body: some MapContent {
        if let journey = shown {
            let segments = JourneyGeometry.segments(of: journey)
            let focus = store.focusedPart
            ForEach(segments, id: \.index) { s in
                let faded = focus != nil && focus != s.index
                switch s.kind {
                case .ride(let ride):
                    let color = LineColors.color(for: ride.line)
                    MapPolyline(coordinates: s.coordinates)
                        .stroke(Color(light: 0xFFFFFF, dark: 0x0B0D10).opacity(faded ? 0.3 : 0.9), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: s.coordinates)
                        .stroke(color.stroke.opacity(faded ? 0.35 : 1), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                case .walk:
                    MapPolyline(coordinates: s.coordinates)
                        .stroke(Color(hex: 0x14161A).opacity(faded ? 0.15 : 0.55), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: s.coordinates)
                        .stroke(Palette.walk.opacity(faded ? 0.4 : 1),
                                style: StrokeStyle(lineWidth: 5, lineCap: .butt, lineJoin: .round, dash: s.approximate ? [2, 5] : [8, 5]))
                }
            }
            ForEach(segments, id: \.index) { s in
                if case .ride(let ride) = s.kind {
                    let color = LineColors.color(for: ride.line)
                    let faded = focus != nil && focus != s.index
                    let stops = s.stops
                    // the stops between, small
                    ForEach(Array(stops.enumerated().dropFirst().dropLast()), id: \.offset) { _, stop in
                        Annotation("", coordinate: stop.coordinate, anchor: .center) {
                            Circle()
                                .fill(Color(light: 0xFFFFFF, dark: 0x0B0D10))
                                .overlay(Circle().strokeBorder(color.stroke, lineWidth: 2))
                                .frame(width: 8, height: 8)
                                .opacity(faded ? 0.4 : 1)
                        }
                        .annotationTitles(.hidden)
                    }
                    // where it is boarded and left
                    ForEach([0, max(0, stops.count - 1)].enumerated().map { $0 }, id: \.offset) { n, k in
                        if k < stops.count {
                            Annotation(stops[k].name, coordinate: stops[k].coordinate, anchor: .center) {
                                ZStack {
                                    Circle().fill(color.badgeBackground)
                                    Circle().strokeBorder(Color(light: 0xFFFFFF, dark: 0x0B0D10), lineWidth: 2)
                                    Image(systemName: n == 0 ? LineColors.categoryMode(ride.line.category).symbol : "arrow.down.to.line")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(color.badgeForeground)
                                }
                                .frame(width: 26, height: 26)
                                .opacity(faded ? 0.45 : 1)
                            }
                            .annotationTitles(focus == s.index ? .visible : .hidden)
                        }
                    }
                }
            }
            if let start = segments.first?.coordinates.first {
                Annotation("Start", coordinate: start, anchor: .center) {
                    Circle()
                        .fill(Palette.accent)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                        .frame(width: 18, height: 18)
                }
                .annotationTitles(.hidden)
            }
            if let end = segments.last?.coordinates.last {
                Marker(store.plannedTo?.name ?? "Destination", systemImage: "mappin", coordinate: end)
                    .tint(Palette.pin)
            }
        }
    }

    /// Fits the map to a journey, kept in the upper part so the sheet does not cover it.
    @MainActor static func fit(_ journey: Journey, app: AppModel, part: Int? = nil) {
        let segments = JourneyGeometry.segments(of: journey)
        let coords = part.map { p in segments.filter { $0.index == p }.flatMap(\.coordinates) } ?? segments.flatMap(\.coordinates)
        guard let r = JourneyGeometry.region(coords.isEmpty ? segments.flatMap(\.coordinates) : coords) else { return }
        withAnimation {
            app.camera = .region(MKCoordinateRegion(center: r.center, span: MKCoordinateSpan(latitudeDelta: r.latSpan, longitudeDelta: r.lonSpan)))
        }
    }
}
