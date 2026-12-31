// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Buses on the map's roads, through the layout that both maps draw. (How a way is laid on them: engine/rust/crates/rules/src/vehicle_map/roads.rs)
struct MapRoadsTests {
    /// A tile, ways through it, and where the website laid them on its roads.
    private struct Known: Decodable {
        struct Way: Decodable { var name: String, way: [[Double]], laid: [[Double]]? }
        var file: Data, ways: [Way]
    }

    private let tile: Data, sent: [CLLocationCoordinate2D], laid: [CLLocationCoordinate2D]

    init() throws {
        try RulesDoor.open()
        let known: Known = try RepoFiles.json("engine/rust/crates/rules/tests/roads/laid.json")
        let way = try #require(known.ways.first { $0.name == "the other way" })
        tile = known.file
        sent = way.way.map(VehicleBodies.coordinate)
        laid = try #require(way.laid).map(VehicleBodies.coordinate)
    }

    private func bus(_ id: String) -> MapVehicle {
        let path = Polyline.encode(sent, precision: Polyline.hopPrecision)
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
        LiveLine(line).project(c)?.d ?? .infinity
    }
    private func until(_ check: () -> Bool) async throws {
        for _ in 0 ..< 2500 where !check() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(check(), "in time")
    }

    @Test func aBusWaitsForItsRoadAndDrivesOnTheRightOfIt() async throws {
        let plain = try #require(see(VehicleLayout(), bus("plain"), 0))
        #expect(off(plain.middle, sent) < 1, "without roads it goes as it was sent")
        #expect(off(plain.middle, laid) > 2, "which is not where it drives")

        let roads = MapRoads { [tile] in $0.path.contains("/14/8530/5766") ? tile : nil }
        let layout = VehicleLayout(), v = bus("a")
        layout.waysWait = { roads.lay() }
        #expect(see(layout, v, 0, roads) == nil, "it is not shown where it will not stay")
        // (the clock stands: however long the threads take, it does not wait in vain)
        try await until { see(layout, v, 0, roads) != nil }
        let placed = try #require(see(layout, v, 0.1, roads))
        #expect(off(placed.middle, laid) < 1, "on the right of its road")
        #expect(placed.cars?.isEmpty == false && placed.ride != nil)
    }
}
