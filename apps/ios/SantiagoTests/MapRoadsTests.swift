// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Buses on the map's roads, through the layout that both maps draw. (How a way is laid on them: engine/rust/crates/rules/src/vehicle_map/roads.rs)
@Suite(.serialized) struct MapRoadsTests {
    /// A tile, ways through it, and where the website laid them on its roads.
    private struct Known: Decodable {
        struct Way: Decodable { var name: String, way: [[Double]], laid: [[Double]]? }
        var file: Data, ways: [Way]
    }
    /// What was looked for.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [URL] = []
        var all: [URL] { lock.withLock { list } }
        func add(_ url: URL) {
            lock.withLock { list.append(url) }
        }
    }

    private static var ways = 0
    private let tile: Data, sent: [CLLocationCoordinate2D], laid: [CLLocationCoordinate2D], asked = Asked()

    init() throws {
        try RulesDoor.open()
        let known: Known = try RepoFiles.json("engine/rust/crates/rules/tests/roads/laid.json")
        let way = try #require(known.ways.first { $0.name == "the other way" })
        tile = known.file
        sent = way.way.map(VehicleBodies.coordinate)
        laid = try #require(way.laid).map(VehicleBodies.coordinate)
        // (one process answers all tests: the tiles are forgotten, but a way that was laid stays so. Each has its own.)
        _ = RoadsWire.forget()
        Self.ways += 1
    }

    private func roads(_ file: Data?) -> MapRoads {
        MapRoads { [asked] url in
            asked.add(url)
            return file
        }
    }
    private func bus(_ id: String) -> MapVehicle {
        // (it stands at its end as often as makes it another one)
        let way = sent + Array(repeating: sent[sent.count - 1], count: Self.ways)
        let path = EncodedPath(Polyline.encode(way, precision: Polyline.hopPrecision))
        return MapVehicle(
            id: id,
            hop: VehicleHop(from: sent[0], to: sent[sent.count - 1], dep: 0, arr: 100, nextSeq: 2, frac: 0.3, t: 30,
                            way: HopWayData(path: path), mode: .bus),
            make: .of(mode: .bus, category: "B", operator: "", name: "10"),
            line: ShownLine(category: "B", number: "10"),
            headsign: ""
        )
    }
    private func see(_ layout: VehicleLayout, _ v: MapVehicle, _ clock: Double, _ roads: MapRoads? = nil)
        -> VehicleLayout.Placed?
    {
        layout.step([v], at: 30, clock: clock)
        roads?.look(LiveBox(round: sent[2], metres: 10), at: sent[2], zoom: 17, isTilted: false, clock: clock)
        return layout.place([v], clock: clock) { _, _ in .yes }.first
    }
    /// Metres from a place to a line.
    private func off(_ c: CLLocationCoordinate2D, _ line: [CLLocationCoordinate2D]) -> Double {
        let p = line.map { LiveGeo.xy($0, from: c) }
        return zip(p, p.dropFirst()).map { a, b in
            let dx = b.x - a.x, dy = b.y - a.y, square = dx * dx + dy * dy
            let t = square == 0 ? 0 : min(1, max(0, -(a.x * dx + a.y * dy) / square))
            return hypot(a.x + t * dx, a.y + t * dy)
        }.min() ?? .infinity
    }
    private func until(_ check: () -> Bool) async throws {
        for _ in 0 ..< 2500 where !check() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(check(), "in time")
    }

    @Test func aBusWaitsForItsRoadAndDrivesOnTheRightOfIt() async throws {
        let plain = try #require(see(VehicleLayout(), bus("plain"), 0))
        #expect(off(plain.middle, sent) < 1, "without roads it goes as it was sent")
        #expect(off(plain.middle, laid) > 2, "which is not where it drives")

        let layout = VehicleLayout(), roads = roads(tile), v = bus("a")
        layout.waysWait = { roads.lay() }
        #expect(see(layout, v, 0, roads) == nil, "it is not shown where it will not stay")
        // (the clock stands: however long the threads take, it does not wait in vain)
        try await until { see(layout, v, 0, roads) != nil }
        let placed = try #require(see(layout, v, 0.1, roads))
        #expect(off(placed.middle, laid) < 1, "on the right of its road")
        #expect(placed.cars?.isEmpty == false && placed.ride != nil)
        #expect(asked.all.count == 1 && asked.all[0].path.contains("/14/8530/5766"), "each once")
    }

    @Test func withoutTheFilesItGoesAsItWasSentAndNothingLooksForThemForEver() async throws {
        let layout = VehicleLayout(), roads = roads(nil), v = bus("b")
        layout.waysWait = { roads.lay() }
        var clock = 0.0, shownAt: Double?
        while clock < 30 {
            let placed = see(layout, v, clock, roads)
            try await Task.sleep(for: .milliseconds(5))
            if let placed {
                shownAt = shownAt ?? clock
                #expect(off(placed.middle, sent) < 1)
            } else {
                #expect(shownAt == nil, "it does not go again")
            }
            clock += 0.25
        }
        #expect((shownAt ?? 99) < 3)
        #expect(asked.all.count <= 4)
    }
}
