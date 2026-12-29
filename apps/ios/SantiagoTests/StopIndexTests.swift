// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct StopIndexTests {
    private static let index: StopIndex? = {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data").path
        return (try? Data(contentsOf: URL(fileURLWithPath: dir + "/Stops/platforms.bin"))).flatMap(PlatformStore.unpack)
            .map(StopIndex.init)
    }()

    private func box(_ lat: Double, _ lon: Double, zoom: Double) -> GeoBox {
        let w = 402 * 360 / (512 * pow(2, zoom))
        return GeoBox(
            center: .init(latitude: lat, longitude: lon),
            latitudeDelta: w * 2 * cos(lat * .pi / 180),
            longitudeDelta: w
        )
    }

    private func names(_ i: StopIndex,
                       _ list: [StopIndex.Entry]) -> [String]
    {
        list.map { i.pack.name(at: Int($0.stop)) }
    }

    @Test func onlyLargeStationsFromFar() throws {
        let i = try #require(Self.index)
        let far = i.select(in: box(46.95, 7.44, zoom: 10), zoom: 10)
        #expect(names(i, far).contains("Bern"))
        #expect(far.allSatisfy { $0.mode == .train })
        #expect(far.count < 40)
        #expect(i.select(in: box(46.95, 7.44, zoom: 8), zoom: 8).isEmpty)
    }

    @Test func everyStopCloseIn() throws {
        let i = try #require(Self.index), b = box(46.9488, 7.4391, zoom: 16)
        let near = i.select(in: b, zoom: 16)
        #expect(near.contains { $0.mode == .bus || $0.mode == .tram })
        #expect(near.count <= StopIndex.limit)
        // none on top of another
        let k = 512 * pow(2, 16.0) / 360, s = 1 / cos(46.9488 * .pi / 180)
        for (n, a) in near.enumerated() {
            for b in near.dropFirst(n + 1) { #expect(hypot((a.lon - b.lon) * k, (a.lat - b.lat) * k * s) >= 23.5) }
        }
    }

    /// Close in, a platform in view is drawn wherever the middle of its station is, and however near the next stop's is.
    @Test func everyEdgeInViewHasItsStop() throws {
        let i = try #require(Self.index)
        var far = 0
        for (lat, lon) in [
            (47.3770, 8.5405),
            (47.3785, 8.5385),
            (46.9488, 7.4391),
            (47.5475, 7.5896),
            (46.2101, 6.1424)
        ] {
            for zoom in [16.995, 17.5, 18.5] {
                let b = box(lat, lon, zoom: zoom), shown = i.select(in: b, zoom: zoom), chosen = Set(shown.map(\.stop))
                for e in i.entries {
                    guard i.pack.stop(at: Int(e.stop)).edges.contains(where: { b.contains($0.coordinate) })
                    else { continue }
                    #expect(chosen.contains(e.stop), "\(i.pack.name(at: Int(e.stop))) at \(zoom)")
                    if !b.contains(e.coordinate) { far += 1 }
                }
            }
        }
        #expect(far > 0)
    }

    /// The middle of a tilted map goes down onto the land once that is known better, and the zoom with it: the stops stay, with their names and edges.
    @Test(arguments: [
        (StopIndex.signZoom, 520.0),
        (StopIndex.signZoom, 480),
        (StopIndex.edgeZoom, 490),
        (14, 460),
        (13, 420),
        (12, 300)
    ]) func stopsStayAsTheMapComesToLieOnTheLand(zoom: Double, height: Double) throws {
        let i = try #require(Self.index), bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391), b = box(
            46.9488,
            7.4391,
            zoom: zoom
        )
        var a = WorldAnchor()
        let c = MapCamera(middle: bern, zoom: zoom, pitch: 55, bearing: 0, size: CGSize(width: 402, height: 874))
        _ = a.frame(for: c, scale: 3, time: 0, step: 0) { _ in 500 }
        a.stop()
        let rest = a.rest(c) { _ in height }, now = try #require(rest).zoom
        let first = StopIndex.Detail(zoom: zoom), then = StopIndex.Detail(zoom: now, after: first)
        #expect(abs(now - zoom) > 0.01, "\(now)")
        #expect(first.signs == (zoom > 15) && then == first, "\(now)")
        #expect(
            i.select(in: b, zoom: now, detail: then).map(\.stop) == i.select(in: b, zoom: zoom, detail: first)
                .map(\.stop),
            "\(now)"
        )
    }

    @Test func namesGoOnceTheMapIsFurtherAway() {
        let close = StopIndex.Detail(zoom: 17), far = StopIndex.Detail(zoom: 15.3, after: close)
        #expect(close.signs && close.edges && !far.signs && !far.edges)
        #expect(!StopIndex.Detail(zoom: 15.45, after: far).signs && !StopIndex.Detail(zoom: 16.95, after: far).edges)
    }

    /// What stays is what was there: not on a map that comes to another place, nor after nothing was drawn.
    @Test func anotherPlaceBeginsAnew() {
        let bern = box(46.9488, 7.4391, zoom: 15.5), zurich = box(47.3785, 8.5385, zoom: 15.5)
        var last = StopIndex.Last()
        #expect(last.detail(zoom: 15.5, in: bern).signs && last.detail(zoom: 15.45, in: bern).signs)
        #expect(!last.detail(zoom: 15.45, in: zurich).signs)
        #expect(last.detail(zoom: 15.5, in: bern).signs)
        last.clear()
        #expect(!last.detail(zoom: 15.45, in: bern).signs)
    }

    /// A journey's names, arrows, door and levels begin at bare limits: they are held against a zoom that does not slip.
    @Test func aSteadyZoomGoesOutLater() {
        let bern = box(46.9488, 7.4391, zoom: 15.5), zurich = box(47.3785, 8.5385, zoom: 15.5)
        var s = StopIndex.Steady()
        // (15.42, asked twice: it does not go down step by step)
        #expect([15.5, 15.47, 15.42, 15.42].map { s.zoom($0, in: bern) } == [15.5, 15.5, 15.5, 15.5])
        #expect([15.39, 15.35, 15.45, 17].map { s.zoom($0, in: bern) } == [15.39, 15.39, 15.45, 17])
        #expect(s.zoom(16.95, in: zurich) == 16.95)
        s.clear()
        #expect(s.zoom(16.9, in: zurich) == 16.9)
    }

    /// Zoomed out quickly, a station is one sign on the way and not all of its platforms in a heap.
    @Test func edgesGoBeforeTheirStop() throws {
        let i = try #require(Self.index), hb = try #require(i.entries.first { $0.minZoom == 9 })
        #expect(StopIndex.Detail.from(hb, isAlone: true) < 9 && StopIndex.Detail.from(hb, isAlone: false) > 16.8)
        #expect(StopIndex.Detail(zoom: StopIndex.Detail.from(hb, isAlone: false), after: StopIndex.Detail(zoom: 17))
            .edges)
    }

    @Test func theMoreImportantGoesFirst() {
        #expect(StopIndex.minZoom(.train, edges: 12) < StopIndex.minZoom(.train, edges: 2))
        #expect(StopIndex.minZoom(.train, edges: 1) < StopIndex.minZoom(.tram, edges: 8))
        #expect(StopIndex.minZoom(.boat, edges: 1) < StopIndex.minZoom(.bus, edges: 1))
    }
}
