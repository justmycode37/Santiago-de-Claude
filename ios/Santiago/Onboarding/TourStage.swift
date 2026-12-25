import CoreLocation
import UIKit

/// The tour's stage: the app's own map, which goes on under the clear cover. Each page has its place in it; the journey of the third is
/// `DemoTimeline`, drawn with what the map has for journeys and vehicles.
final class TourStage {
    struct Shot { var center: CLLocationCoordinate2D, zoom: Double, pitch: Double, heading: Double }

    private let map: MapModel
    private var way: TourWay?
    private var tram: VehicleLayer?
    private let quiet = Quiet()
    /// How the app had it, for the end of the tour.
    private let was: (insets: UIEdgeInsets, showsUser: Bool, style: MapStyleChoice)

    init(map: MapModel) {
        self.map = map
        was = (map.insets, map.showsUser, map.style)
        map.style = .standard // (drawn, whatever the traveller has chosen)
        map.showsUser = false
        map.add(quiet)
    }

    /// Bern's station from the west, its trains below.
    static var station = Shot(center: .init(latitude: 46.9482, longitude: 7.4366), zoom: 16.8, pitch: 60, heading: 64)
    static let town = Shot(center: .init(latitude: 46.9480, longitude: 7.4475), zoom: 14.6, pitch: 50, heading: 80)

    func show(_ page: TourPage, at time: Double) {
        map.insets = page == .guide ? UIEdgeInsets(top: 170, left: 0, bottom: 350, right: 0) : UIEdgeInsets(top: 60, left: 0, bottom: 300, right: 0)
        guard page == .guide else {
            clear()
            let s = page == .hello ? Self.station : Self.town
            return map.setCamera(center: s.center, zoom: s.zoom, heading: s.heading, pitch: s.pitch, duration: 0)
        }
        let f = DemoTimeline.frame(at: time)
        if way == nil {
            let w = TourWay(), t = VehicleLayer(source: TourTram(time: time))
            (way, tram) = (w, t)
            map.add(w)
            map.add(t)
        }
        way?.you = f.asTram ? nil : f.you
        map.setCamera(center: f.center, zoom: 17.3, heading: f.heading, pitch: 55, duration: 0)
    }

    /// The map is the app's again.
    func strike() {
        clear()
        map.remove(quiet)
        (map.insets, map.showsUser, map.style) = was
    }

    private func clear() {
        if let way { map.remove(way) }
        if let tram { map.remove(tram) }
        (way, tram) = (nil, nil)
    }
}

/// No stops and their names: the stage is a picture, nothing on it can be tapped.
private final class Quiet: MapLayer {
    func attach(to surface: MapSurface) { surface.setStops(MapStops.none) }
}

/// The journey's lines, its stops and you.
private final class TourWay: MapLayer {
    private var surface: MapSurface?
    /// nil: on the tram, which one sees.
    var you: CLLocationCoordinate2D? { didSet { draw() } }
    private static let line = ShownLine(category: "T", number: "9", operator: "Städtische Verkehrsbetriebe Bern"), walk = UIColor(Palette.walk)

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.setStops(MapStops.none)
        draw()
    }

    private func draw() {
        guard let surface else { return }
        let color = LineColors.color(for: Self.line)
        let ride = DemoRoute.track.coordinates(from: DemoRoute.rideStart, to: DemoRoute.rideEnd)
        func dots(_ id: String, _ l: DemoRoute.Line) -> MapShape {
            MapShape(id: id, geometry: .line(l.coordinates()), stroke: Self.walk, width: 6, dash: [0.01, 1.75], band: .journey, order: 4)
        }
        surface.setShapes([MapShape(id: "ride", geometry: .line(ride), stroke: UIColor(hex: color.bg), width: 8, band: .journey, on: .road, order: 2),
                           dots("walk1", DemoRoute.walk1), dots("walk3", DemoRoute.walk3)])
        func stop(_ id: String, _ at: Double, _ name: String) -> MapMarker {
            var m = MapMarker(id: id, coordinate: DemoRoute.coordinate(DemoRoute.track.at(at)), icon: .rideStop(color, radius: 5.5, stroke: 2.5))
            (m.name, m.band, m.importance) = (name, .stops, -1000)
            m.nameStyle = MapNameStyle(size: 14, weight: .semibold, maxWidth: 150, lines: 2, sides: [.right, .left, .above])
            return m
        }
        var markers = [stop("from", DemoRoute.rideStart, "Hirschengraben"), stop("to", DemoRoute.rideEnd, "Bern, Bahnhof")]
        if let you {
            var dot = MapMarker(id: "you", coordinate: you, icon: .you)
            (dot.band, dot.order) = (.user, 1)
            markers.append(dot)
        }
        surface.setMarkers(markers)
    }
}

/// Tram 9 between the two stops, by the demo's clock.
private final class TourTram: VehicleSource {
    let vehicles: [MapVehicle]
    let layout = VehicleLayout()
    let isStale = false, focusedVehicle: String? = nil, openVehicle: String? = nil, showsAtAnyZoom = false
    /// A tram cannot do it in the film's seconds: its own clock runs faster.
    private static let leaves = 1000.0, takes = 34.0
    private let time: Double

    init(time: Double) {
        let time = Self.leaves + (time - DemoTimeline.t4) / DemoTimeline.ride * Self.takes
        self.time = time
        var line = Kante_V1_Line()
        (line.mode, line.category, line.name, line.operator) = (.tram, "T", "9", "Städtische Verkehrsbetriebe Bern")
        func part(_ a: Double, _ b: Double) -> HopWayData {
            HopWayData(path: Polyline.encode(DemoRoute.track.coordinates(from: a, to: b, step: 4), precision: 5), motion: HopMotion(accel: 1, brake: 1, cruise: 11, lenM: b - a))
        }
        let a = DemoRoute.rideStart, b = DemoRoute.rideEnd
        func at(_ s: Double) -> CLLocationCoordinate2D { DemoRoute.coordinate(DemoRoute.track.at(s)) }
        let share = min(max((time - Self.leaves) / Self.takes, 0), 1)
        var hop = VehicleHop(from: at(a), to: at(b), dep: Self.leaves, arr: Self.leaves + Self.takes, nextSeq: 2, frac: share, t: time, way: part(a, b), point: nil,
                             onward: OnwardHop(nextSeq: 3, to: at(DemoRoute.track.total), dep: Self.leaves + 200, arr: Self.leaves + 230, way: part(b, DemoRoute.track.total)), mode: .tram)
        hop.behind = part(0, a)
        hop.lineName = "9"
        vehicles = [MapVehicle(id: "tour", hop: hop, make: .of(mode: .tram, category: "T", operator: "Städtische Verkehrsbetriebe Bern", name: "9"),
                               line: ShownLine(line, to: "Wankdorf Bahnhof"), headsign: "", live: true, extra: false)]
    }

    func engineNow() -> Double { time }
    func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] { [] }
    func vehicleTapped(_ id: String) {}
}
