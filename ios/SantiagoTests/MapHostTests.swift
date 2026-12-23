import CoreLocation
import MapKit
import Testing
import UIKit
@testable import Santiago

/// The map view itself, without a window: what the layers ask for is what MapKit gets.
@Suite(.serialized)
struct MapHostTests {
    private final class Layer: MapLayer {
        var surface: MapSurface!
        var tapped: [String] = []
        var settled = 0
        func attach(to surface: MapSurface) { self.surface = surface }
        func cameraSettled(_ viewport: MapViewport) { settled += 1 }
        func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) { tapped.append(id) }
    }

    private static let hb = c(8.5402, 47.3779)
    private static func c(_ lon: Double, _ lat: Double) -> CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    private let model = MapModel(defaults: UserDefaults(suiteName: "map-host-tests")!)
    private let host: MapHost
    private let screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    private let layer = Layer()

    init() {
        host = model.hostView()
        host.view.frame = screen.bounds
        model.setCamera(center: Self.hb, zoom: 15, duration: 0) // (kept until the map has a size)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
    }

    private func until(_ what: () -> Bool) async -> Bool {
        // (many times longer than it takes: the tests run side by side on one main thread)
        for _ in 0..<1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return what()
    }

    private func marker(_ id: String, _ at: CLLocationCoordinate2D = MapHostTests.hb, _ change: (inout MapMarker) -> Void = { _ in }) -> MapMarker {
        var m = MapMarker(id: id, coordinate: at, icon: .start)
        change(&m)
        return m
    }

    private func line(_ id: String, _ band: MapBand, order: Double = 0, _ change: (inout MapShape) -> Void = { _ in }) -> MapShape {
        var s = MapShape(id: id, geometry: .line([Self.hb, Self.c(8.55, 47.38), Self.c(8.56, 47.38)]), stroke: .red, band: band, order: order)
        change(&s)
        return s
    }

    private var markers: Set<String> { Set(host.view.annotations.compactMap { ($0 as? MarkerAnnotation)?.marker.id }) }

    @Test func aMoveAskedForBeforeTheMapIsThereIsMadeThen() async {
        #expect(await until { layer.settled > 0 })
        #expect(abs(model.center.latitude - Self.hb.latitude) < 1e-4 && abs(model.center.longitude - Self.hb.longitude) < 1e-4)
        #expect(abs(model.zoom - 15) < 0.05)
    }

    @Test func onlyWhatChangedIsChanged() async {
        layer.surface.setMarkers([marker("a"), marker("b"), marker("c")])
        let a = layer.surface.markers["a"], b = layer.surface.markers["b"]
        layer.surface.setMarkers([marker("a"), marker("b", Self.c(8.6, 47.4)) { $0.selected = true }, marker("d")])
        #expect(layer.surface.markers["a"] === a && layer.surface.markers["b"] === b)
        #expect(b?.coordinate.longitude == 8.6 && b?.marker.selected == true)
        #expect(await until { markers == ["a", "b", "d"] })
        layer.surface.moveMarkers(["a": Self.c(8.5, 47.3), "nobody": Self.hb])
        #expect(a?.coordinate.longitude == 8.5 && a?.marker.coordinate.latitude == 47.3 && markers.count == 3)
        model.remove(layer)
        #expect(await until { markers.isEmpty })
    }

    @Test func shapesLieInTheOrderOfTheirBands() {
        let other = Layer()
        model.add(other)
        layer.surface.setShapes([line("ride", .journey, order: 2), line("edge", .journey, order: 1)])
        other.surface.setShapes([line("trail", .lines), line("name", .lines) { $0.aboveLabels = true }, line("area", .areas)])
        func below(_ level: MKOverlayLevel) -> [String] {
            host.view.overlays(in: level).compactMap { o in
                (layer.surface.shapes.values.first { $0.overlay === o } ?? other.surface.shapes.values.first { $0.overlay === o })?.shape.id
            }
        }
        #expect(below(.aboveRoads) == ["area", "trail", "edge", "ride"] && below(.aboveLabels) == ["name"])
        // another way takes the old one's place
        let was = layer.surface.shapes["edge"]
        layer.surface.setShapes([line("ride", .journey, order: 2), line("edge", .journey, order: 1) { $0.geometry = .line([Self.hb, Self.c(8.6, 47.4)]) }])
        #expect(layer.surface.shapes["edge"] !== was && below(.aboveRoads) == ["area", "trail", "edge", "ride"])
        model.remove(other)
        #expect(below(.aboveRoads) == ["edge", "ride"] && below(.aboveLabels).isEmpty)
    }

    @Test func partOfALineAtSomeZooms() async throws {
        layer.surface.setShapes([line("way", .journey) { $0.trim = 0...0.25; $0.zooms = ZoomSpan(to: 16); $0.rank = .line }])
        let way = try #require(layer.surface.shapes["way"]), r = try #require(way.renderer as? MKPolylineRenderer)
        #expect(r.strokeStart == 0 && r.strokeEnd == 0.25 && r.alpha == 1)
        // a tap counts on what is drawn only
        #expect(way.distance(to: MKMapPoint(Self.c(8.5427, 47.37843))) < 60)
        #expect(way.distance(to: MKMapPoint(Self.c(8.56, 47.38))) > 10_000)
        layer.surface.setShapes([line("way", .journey) { $0.trim = 0.25...1; $0.zooms = ZoomSpan(to: 16) }])
        #expect(layer.surface.shapes["way"] === way && r.strokeStart == 0.25 && r.strokeEnd == 1)
        model.setCamera(zoom: 17, duration: 0)
        #expect(await until { r.alpha == 0 })
        model.setCamera(zoom: 15, duration: 0)
        #expect(await until { r.alpha == 1 })
    }

    @Test func markersFollowTheZoom() async throws {
        layer.surface.setMarkers([marker("near") { $0.zooms = ZoomSpan(from: 16) }, marker("icon") { $0.scale = ZoomCurve([(15, 0.5), (17, 1)]); $0.fade = ZoomCurve([(15, 0.4), (17, 1)]) }])
        let near = try #require(layer.surface.markers["near"]), icon = try #require(layer.surface.markers["icon"])
        let full = MapIcon.start.size.width
        #expect(await until { layer.settled > 0 })
        #expect(!near.isThere && abs(icon.alpha - 0.4) < 0.03 && abs(icon.iconRect(at: .zero).width - full / 2) < 0.5)
        model.setCamera(zoom: 17, duration: 0)
        #expect(await until { near.isThere && icon.alpha > 0.98 && abs(icon.iconRect(at: .zero).width - full) < 0.2 })
    }

    @Test func tilesNobodySeesAreNotLoaded() async {
        let tiles = MapTiles(TileStore(name: "none", template: "") { _ in (Data(), 404) }, deepest: 16, box: MapModel.switzerland)
        func shape(_ alpha: Double) -> MapShape { MapShape(id: "net", geometry: .tiles(tiles), alpha: alpha, band: .base, zooms: ZoomSpan(to: 16)) }
        layer.surface.setShapes([shape(0.6)])
        #expect(!tiles.isPaused && host.view.overlays.contains { $0 === tiles })
        layer.surface.setShapes([shape(0.3)])
        #expect(layer.surface.shapes["net"]?.renderer.alpha == 0.3 && host.view.overlays.count == 1)
        model.setCamera(zoom: 17, duration: 0)
        #expect(await until { tiles.isPaused })
        model.setCamera(zoom: 14, duration: 0)
        #expect(await until { !tiles.isPaused })
    }

    @Test func whatTheSheetCoversIsNotTheMiddle() async {
        #expect(await until { layer.settled > 0 })
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 400, right: 0)
        func at(_ c: CLLocationCoordinate2D) -> CGPoint { host.view.convert(c, toPointTo: host.view) }
        // what was in the middle stays there, now that of the free part
        #expect(await until { abs(at(Self.hb).y - (60 + 474) / 2) < 3 && abs(at(Self.hb).x - 201) < 3 })
        let trip = [Self.c(8.50, 47.36), Self.c(8.58, 47.40)]
        model.fit(trip, maxZoom: 17)
        #expect(await until { trip.map(at).allSatisfy { CGRect(x: 0, y: 60, width: 402, height: 414).contains($0) } })
    }

    @Test func layersMakeRoomForEachOther() {
        let hike = Layer()
        model.add(hike)
        layer.surface.setStops(.edges)
        hike.surface.setStops(MapStops.none)
        #expect(model.shownStops == .none)
        model.remove(hike)
        #expect(model.shownStops == .edges)
        layer.surface.setStops(nil)
        #expect(model.shownStops == .all)
    }

    @Test func voiceOverOpensAThingOrPicksItsPlace() {
        host.activated("a", of: layer.surface, at: Self.hb)
        #expect(layer.tapped == ["a"])
        var picked: CLLocationCoordinate2D?
        model.pickPoint = { picked = $0 }
        host.activated("b", of: layer.surface, at: Self.hb)
        #expect(layer.tapped == ["a"] && picked?.latitude == Self.hb.latitude)
    }

    @Test func onlyWhatIsMeantToBeSaidIsSaid() {
        layer.surface.setMarkers([marker("sign") { $0.spoken = "Platform 7" }, marker("arrow") { $0.name = "drawn only" }, marker("stop") { $0.name = "Bern"; $0.rank = .stop }])
        #expect(layer.surface.markers["sign"]?.spoken == "Platform 7" && layer.surface.markers["arrow"]?.spoken == nil && layer.surface.markers["stop"]?.spoken == "Bern")
    }

    @Test func theMoreImportantNameHasTheRoom() async {
        #expect(await until { layer.settled > 0 })
        // (45 points apart: each name clear of the other's sign, not of its name)
        func named(_ id: String, _ importance: Double, open: Bool = false) -> MapMarker { marker(id, Self.c(8.5402 + importance * 0.00097, 47.3779)) { $0.name = "Zürich HB"; $0.importance = importance; $0.selected = open } }
        layer.surface.setMarkers([named("second", 2), named("first", 1)])
        func shown(_ id: String) -> Bool { layer.surface.markers[id]?.nameSide != nil }
        #expect(await until { shown("first") && !shown("second") })
        layer.surface.setMarkers([named("second", 2, open: true), named("first", 1)])
        #expect(await until { shown("second") && !shown("first") })
    }
}
