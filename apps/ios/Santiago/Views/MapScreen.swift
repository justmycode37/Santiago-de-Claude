import CoreLocation
import MapKit
import SwiftUI

extension GeoPoint {
    var coordinate2D: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(lat: coordinate.latitude, lon: coordinate.longitude)
    }
}

extension GeoBounds {
    var coordinateRegion: MKCoordinateRegion {
        MKCoordinateRegion(
            center: center.coordinate2D,
            span: MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: lonSpan)
        )
    }

    init(region: MKCoordinateRegion) {
        let halfLat = region.span.latitudeDelta / 2.0
        let halfLon = region.span.longitudeDelta / 2.0
        self.init(
            southWest: GeoPoint(
                lat: max(-90, region.center.latitude - halfLat),
                lon: max(-180, region.center.longitude - halfLon)
            ),
            northEast: GeoPoint(
                lat: min(90, region.center.latitude + halfLat),
                lon: min(180, region.center.longitude + halfLon)
            )
        )
    }
}

struct MapScreen: View {
    @Bindable var store: AppStore
    var bottomInset: CGFloat = 0
    @State private var cameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: GeoPoint.bern.coordinate2D,
            span: MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.18)
        )
    )
    @State private var inspectedPlace: AppPlace?
    @State private var visibleBounds: GeoBounds?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            MapReader { proxy in
                Map(position: $cameraPosition) {
                    UserAnnotation()
                    routeOverlayContent
                    tripOverlayContent
                    stopAnnotationsContent
                    vehicleAnnotationsContent
                }
                .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .onMapCameraChange(frequency: .onEnd) { context in
                    let bounds = GeoBounds(region: context.region)
                    visibleBounds = bounds
                    Task {
                        await store.loadVehicles(in: bounds)
                    }
                }
                .onTapGesture { screenPoint in
                    guard let coord = proxy.convert(screenPoint, from: .local) else { return }
                    let tapped = GeoPoint(coord)
                    Task {
                        inspectedPlace = await store.inspectMapTap(at: tapped)
                    }
                }
            }

            mapControlButtons
                .padding(.top, 60)
                .padding(.trailing, 12)

            if let place = inspectedPlace {
                VStack {
                    Spacer()
                    inspectedPlaceCard(place)
                        .padding(.horizontal, 14)
                        .padding(.bottom, bottomInset + 12)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: store.mapFocusToken) { _, _ in
            if let bounds = store.mapFocusBounds {
                withAnimation(.easeInOut(duration: 0.45)) {
                    cameraPosition = .region(bounds.coordinateRegion)
                }
            }
        }
    }

    // MARK: - Map Overlays

    @MapContentBuilder
    private var routeOverlayContent: some MapContent {
        if let journey = store.selectedJourney {
            ForEach(journey.legs) { leg in
                let coords = leg.path.map(\.coordinate2D)
                if coords.count >= 2 {
                    switch leg {
                    case .ride(let ride):
                        MapPolyline(coordinates: coords)
                            .stroke(
                                Color(rgb: ride.color.backgroundRGB),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                            )
                    case .walk:
                        MapPolyline(coordinates: coords)
                            .stroke(
                                Color.accentColor.opacity(0.85),
                                style: StrokeStyle(
                                    lineWidth: 4,
                                    lineCap: .round,
                                    lineJoin: .round,
                                    dash: [6, 6]
                                )
                            )
                    }
                }
            }
        }
    }

    @MapContentBuilder
    private var tripOverlayContent: some MapContent {
        if let trip = store.activeTrip {
            let coords = trip.path.map(\.coordinate2D)
            if coords.count >= 2 {
                MapPolyline(coordinates: coords)
                    .stroke(
                        Color(rgb: trip.color.backgroundRGB),
                        style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                    )
            }
            if let pos = trip.positionPoint {
                Annotation(trip.lineName, coordinate: pos.coordinate2D) {
                    LineBadge(name: trip.lineName, mode: trip.mode, color: trip.color, compact: true)
                        .shadow(radius: 3)
                }
            }
        }
    }

    @MapContentBuilder
    private var stopAnnotationsContent: some MapContent {
        if let origin = store.origin {
            Annotation(origin.name, coordinate: origin.point.coordinate2D) {
                placePin(color: .green, symbol: "circle.fill")
            }
        }
        if let destination = store.destination {
            Annotation(destination.name, coordinate: destination.point.coordinate2D) {
                placePin(color: .red, symbol: "flag.fill")
            }
        }
        if let journey = store.selectedJourney {
            ForEach(journey.rideLegs) { ride in
                if let boardPos = ride.from.quay.point {
                    Annotation(ride.from.quay.stationName, coordinate: boardPos.coordinate2D) {
                        stopDot(color: Color(rgb: ride.color.backgroundRGB))
                    }
                }
                if let alightPos = ride.to.quay.point {
                    Annotation(ride.to.quay.stationName, coordinate: alightPos.coordinate2D) {
                        stopDot(color: Color(rgb: ride.color.backgroundRGB))
                    }
                }
            }
        }
        if let boardStation = store.boardStation, store.activeTab == .departures {
            Annotation(boardStation.name, coordinate: boardStation.point.coordinate2D) {
                placePin(color: .blue, symbol: "clock.fill")
            }
        }
        if let inspected = inspectedPlace {
            Annotation(inspected.name, coordinate: inspected.point.coordinate2D) {
                placePin(color: .orange, symbol: "mappin")
            }
        }
    }

    @MapContentBuilder
    private var vehicleAnnotationsContent: some MapContent {
        if store.settings.showLiveVehicles {
            ForEach(store.vehicles.prefix(60)) { vehicle in
                Annotation("", coordinate: vehicle.point.coordinate2D) {
                    Button {
                        Task {
                            await store.openTrip(tripID: vehicle.tripID, serviceDate: vehicle.serviceDate)
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(vehicle.lineName)
                                .font(.system(size: 10, weight: .bold))
                            if let heading = vehicle.heading {
                                Image(systemName: "location.north.fill")
                                    .font(.system(size: 8))
                                    .rotationEffect(.degrees(heading))
                            }
                        }
                        .foregroundStyle(Color(rgb: vehicle.color.textRGB))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(Color(rgb: vehicle.color.backgroundRGB))
                        )
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Controls & Pin Views

    private var mapControlButtons: some View {
        VStack(spacing: 10) {
            Button {
                recenterMap()
            } label: {
                Image(systemName: "location.fill")
                    .font(.body.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            }
            .accessibilityLabel(store.t("Recenter"))

            Button {
                store.updateSettings { $0.showLiveVehicles.toggle() }
                if store.settings.showLiveVehicles, let bounds = visibleBounds {
                    Task { await store.loadVehicles(in: bounds) }
                }
            } label: {
                Image(systemName: store.settings.showLiveVehicles ? "tram.fill" : "tram")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(store.settings.showLiveVehicles ? Color.accentColor : Color.secondary)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            }
            .accessibilityLabel(store.t("Live vehicles"))
        }
    }

    private func placePin(color: Color, symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Circle().fill(color))
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(radius: 3)
    }

    private func stopDot(color: Color) -> some View {
        Circle()
            .fill(.white)
            .frame(width: 11, height: 11)
            .overlay(Circle().stroke(color, lineWidth: 3))
    }

    private func inspectedPlaceCard(_ place: AppPlace) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: place.kind.symbolName)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                        .font(.headline)
                        .lineLimit(1)
                    if let detail = place.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    store.toggleSavedPlace(place)
                } label: {
                    Image(systemName: store.isPlaceSaved(place) ? "bookmark.fill" : "bookmark")
                }
                Button {
                    inspectedPlace = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button(store.t("From here")) {
                    inspectedPlace = nil
                    Task { await store.selectPlace(place, for: .origin) }
                }
                .buttonStyle(.bordered)

                Button(store.t("Directions")) {
                    inspectedPlace = nil
                    Task { await store.selectPlace(place, for: .destination) }
                }
                .buttonStyle(.borderedProminent)

                if place.isStation {
                    Button(store.t("Departures")) {
                        inspectedPlace = nil
                        Task { await store.selectPlace(place, for: .boardStation) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.subheadline.weight(.medium))
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
    }

    private func recenterMap() {
        if let loc = store.userLocation {
            withAnimation(.easeInOut(duration: 0.4)) {
                cameraPosition = .region(
                    MKCoordinateRegion(
                        center: loc.coordinate2D,
                        span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.04)
                    )
                )
            }
        } else if let journey = store.selectedJourney {
            store.focusMap(around: journey.allPoints)
        } else {
            withAnimation(.easeInOut(duration: 0.4)) {
                cameraPosition = .region(GeoBounds.switzerland.coordinateRegion)
            }
        }
    }
}
