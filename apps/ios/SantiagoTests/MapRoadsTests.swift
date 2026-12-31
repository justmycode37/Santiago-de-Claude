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
    /// What was asked for, and whether only on the phone.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(url: URL, isLocal: Bool)] = []
        var all: [(url: URL, isLocal: Bool)] { lock.withLock { list } }
        func add(_ url: URL, _ isLocal: Bool) {
            lock.withLock { list.append((url, isLocal)) }
        }
    }

    private let tile: Data, sent: [CLLocationCoordinate2D], laid: [CLLocationCoordinate2D], asked = Asked()

    init() throws {
        try RulesDoor.open()
        let known: Known = try RepoFiles.json("engine/rust/crates/rules/tests/roads/laid.json")
        let way = try #require(known.ways.first { $0.name == "the other way" })
        tile = known.file
        sent = way.way.map(VehicleBodies.coordinate)
        laid = try #require(way.laid).map(VehicleBodies.coordinate)
        // (one process answers all tests)
        _ = RoadsWire.forget()
    }

    private func roads(_ file: Data?) -> MapRoads {
        MapRoads { [asked] url, isLocal in
            asked.add(url, isLocal)
            return file
        }
    }
    private func look(_ roads: MapRoads, isPublic: Bool = true) {
        roads.look(LiveBox(round: sent[2], metres: 10), at: sent[2], zoom: 17, isTilted: false, isPublic: isPublic,
                   clock: 0)
    }
    private func bus(_ id: String) -> MapVehicle {
        let path = EncodedPath(Polyline.encode(sent, precision: Polyline.hopPrecision))
        return MapVehicle(
            id: id,
            hop: VehicleHop(from: sent[0], to: sent[sent.count - 1], dep: 0, arr: 100, nextSeq: 2, frac: 0.3, t: 30,
                            way: HopWayData(path: path), mode: .bus),
            make: .of(mode: .bus, category: "B", operator: "", name: "10"),
            line: ShownLine(category: "B", number: "10"),
            headsign: ""
        )
    }
    private func see(_ layout: VehicleLayout, _ v: MapVehicle, _ clock: Double) -> VehicleLayout.Placed? {
        layout.step([v], at: 30, clock: clock)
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
        look(roads)
        #expect(see(layout, v, 0) == nil, "it is not shown where it will not stay")
        // (the clock stands: however long the threads take, it does not wait in vain)
        try await until { see(layout, v, 0) != nil }
        let placed = try #require(see(layout, v, 0.1))
        #expect(off(placed.middle, laid) < 1, "on the right of its road")
        #expect(placed.cars?.isEmpty == false && placed.ride != nil)
        #expect(asked.all.contains { $0.url.path.contains("/14/8530/5766") } && asked.all.allSatisfy { !$0.isLocal })
    }

    @Test func withoutTheFilesItGoesAsItWasSent() async throws {
        let layout = VehicleLayout(), roads = roads(nil), v = bus("b")
        layout.waysWait = { roads.lay() }
        look(roads)
        try await until { see(layout, v, 0) != nil }
        #expect(off(try #require(see(layout, v, 0.1)).middle, sent) < 1)
    }

    @Test func aViewThatTellsWhereSomebodyIsLoadsNothing() async throws {
        look(roads(nil), isPublic: false)
        try await until { !asked.all.isEmpty }
        #expect(asked.all.allSatisfy(\.isLocal))
    }
}
