import MapKit
import SwiftUI

/// The live vehicles on the map (src/app/live-vehicles.ts): a dot in the line's colour that glides along its way, with an
/// arrow for the way it drives in; from about zoom 16 the line's label too. A tap opens its card in the sheet.
struct LiveVehiclesLayer: MapContent {
    // (given, not read from the environment: map content does not reliably get it)
    let app: AppModel
    let store: LiveVehiclesStore

    var body: some MapContent {
        ForEach(store.markers) { m in
            Annotation("", coordinate: m.coordinate, anchor: .center) {
                VehicleDot(marker: m, labelled: store.showsLabels, mapHeading: store.mapHeading)
                    .onTapGesture {
                        store.selectedKey = m.id
                        if case .vehicle? = app.path.last { app.path.removeLast() }
                        app.open(.vehicle(m.id))
                    }
            }
            .annotationTitles(.hidden)
            .annotationSubtitles(.hidden)
        }
    }
}

/// A walk of the followed trip that was asked again from where the traveller was (src/app/walk-reroute.ts): the new way, solid in
/// sun over the planned one.
struct TrackingMapLayer: MapContent {
    let tracking: TrackingStore

    var body: some MapContent {
        ForEach(tracking.rerouted.keys.sorted(), id: \.self) { i in
            if let path = tracking.rerouted[i] {
                MapPolyline(coordinates: path)
                    .stroke(Color(hex: 0x14161A).opacity(0.55), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: path)
                    .stroke(Palette.walk, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

/// One vehicle: its line's colour, a small arrow in the direction it drives (turned with the map), the label from zoom 16.
struct VehicleDot: View {
    let marker: LiveVehiclesStore.Marker
    var labelled: Bool
    var mapHeading: Double

    var body: some View {
        let color = LineColors.color(for: marker.line)
        ZStack {
            if let h = marker.heading {
                Image(systemName: "arrowtriangle.up.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(color.stroke)
                    .offset(y: labelled ? -17 : -13)
                    .rotationEffect(.degrees(h - mapHeading))
                    .frame(width: 36, height: 36)
            }
            if labelled {
                Text(marker.line.label)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(color.badgeForeground)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 22, minHeight: 18)
                    .background(color.badgeBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color(light: 0xFFFFFF, dark: 0x0B0D10), lineWidth: 1.5))
            } else {
                Circle()
                    .fill(color.badgeBackground)
                    .overlay(Circle().strokeBorder(Color(light: 0xFFFFFF, dark: 0x0B0D10), lineWidth: 1.5))
                    .overlay {
                        Image(systemName: marker.line.mode.symbol)
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(color.badgeForeground)
                    }
                    .frame(width: 18, height: 18)
            }
            if marker.followed {
                Circle().strokeBorder(Palette.tang, lineWidth: 2.5).frame(width: labelled ? 34 : 28, height: labelled ? 34 : 28)
            }
        }
        .frame(width: 36, height: 36)
        .opacity(marker.dim ? 0.5 : 1)
        .contentShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(marker.line.label) to \(marker.headsign)")
        .accessibilityAddTraits(.isButton)
    }
}
