// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct StopIndexTests {
    private static let index: StopIndex? = {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Santiago/Resources/Data").path
        return (try? Data(contentsOf: URL(fileURLWithPath: dir + "/Stops/platforms.bin"))).flatMap(PlatformStore.unpack).map(StopIndex.init)
    }()

    private func box(_ lat: Double, _ lon: Double, zoom: Double) -> GeoBox {
        let w = 402 * 360 / (512 * pow(2, zoom))
        return GeoBox(center: .init(latitude: lat, longitude: lon), latitudeDelta: w * 2 * cos(lat * .pi / 180), longitudeDelta: w)
    }

    private func names(_ i: StopIndex, _ list: [StopIndex.Entry]) -> [String] { list.map { i.pack.name(at: Int($0.stop)) } }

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

    @Test func theMoreImportantGoesFirst() {
        #expect(StopIndex.minZoom(.train, edges: 12) < StopIndex.minZoom(.train, edges: 2))
        #expect(StopIndex.minZoom(.train, edges: 1) < StopIndex.minZoom(.tram, edges: 8))
        #expect(StopIndex.minZoom(.boat, edges: 1) < StopIndex.minZoom(.bus, edges: 1))
    }
}
