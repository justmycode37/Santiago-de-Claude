// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import Testing
@testable import Santiago

/// What the app keeps in memory on iPhones with little of it.
struct CacheRoomTests {
    /// The system says a little less than what the iPhone is sold with.
    @Test func anIPhoneHasTheRoomOfItsMemory() {
        #expect(CacheRoom.of(memory: 3_100_000_000) == .of3 && CacheRoom.of(memory: 2_950_000_000) == .of3)
        #expect(CacheRoom.of(memory: 3_950_000_000) == .of4 && CacheRoom.of(memory: 4_294_967_296) == .of4)
        for gb in [6.0, 8, 12, 16] { #expect(CacheRoom.of(memory: UInt64(gb * 0.93e9)) == .large, "\(gb) GB") }
    }

    @Test func withMuchMemoryAllIsAsItWas() {
        let r = CacheRoom.large
        #expect(r.land == 96 << 20 && r.buildings == 96 << 20 && r.places == 40_000_000 && r.explore == 32_000_000)
        #expect(r.icons == 0 && r.names == 0, "no limit but their number")
    }

    @Test func lessMemoryIsNeverMoreRoom() {
        for (a, b) in [(CacheRoom.of3, CacheRoom.of4), (.of4, .large)] {
            #expect(a.land < b.land && a.buildings < b.buildings && a.places < b.places && a.explore < b.explore)
            #expect(b.icons == 0 || a.icons < b.icons)
            #expect(b.names == 0 || a.names < b.names)
            #expect(a.icons > 0 && a.names > 0)
        }
    }

    private static let hasChip = MTLCreateSystemDefaultDevice() != nil

    /// Above the smaller room only what nobody has drawn for long goes: what is in the picture stays, however much it is.
    @MainActor @Test(.enabled(
        if: hasChip,
        "there is no graphics chip"
    )) func landThatWasNotDrawnForLongGoes() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init)), store = LandStore()
        let parent = LandGrid.key(6, CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391))
        func put(_ key: TileKey) async throws {
            let blob = try LandMesh(
                QuantizedMesh(LandTests.tile(4, low: 500, high: 700) { x, y in 520 + 80 * x + 40 * y }),
                key
            ).blob()
            store.put(key, blob, gpu, now: { 1 }) {}
            for _ in 0 ..< 1000 where store.slots[key] == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(store.slots[key] != nil)
        }
        func unused(_ key: TileKey, _ frames: Int) throws {
            store.used([try #require(store.slots[key]).place], gpu.ring.frame - frames)
        }
        let c = (0 ..< 4).map { LandGrid.child(parent, $0) }
        for k in [parent, c[0], c[1]] { try await put(k) }
        try unused(c[0], LandStore.long + 1)
        try unused(c[1], LandStore.long - 100)
        // (as on a large iPhone: nothing goes below the limit)
        store.soft = store.limit
        try await put(c[2])
        #expect(store.slots[c[0]] != nil)
        store.soft = 1
        try await put(c[3])
        #expect(store.slots[c[0]] == nil)
        #expect([parent, c[1], c[2], c[3]].allSatisfy { store.slots[$0] != nil })
        store.clear(gpu)
    }

    /// A house goes only from where nothing is asked for, long after it was wanted, and once it is no longer drawn.
    @MainActor @Test(.enabled(if: hasChip, "there is no graphics chip")) func housesFarAwayGo() throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap(WorldGPU.init)),
            store = BuildingStore(sets: .built), set = BuildingSets.built.sets[0]
        let data = try Data(contentsOf: RepoFiles.root
            .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
        let made = try #require(try BuildingMesh(
            BuildingFile(data),
            origin: BuildingCell(set, 1320, 1630).middle
        )), blob = try made.blob()
        let keys = (0 ..< 6).map { TileKey(set.level, 1320 + $0, 1630) }
        for k in keys.prefix(4) { #expect(store.put(k, blob, gpu, now: 0)) }
        store.far = 1000
        let now = BuildingStore.long + 10
        // the first is far and forgotten; the others are near, wanted a moment ago, or still stand
        for (k, away, wanted) in [(0, 5000.0, 0.0), (1, 500, 0), (2, 5000, now - 5), (3, 5000, 0)] {
            let c = try #require(store.cells[keys[k]])
            (c.away, c.wanted) = (away, wanted)
        }
        store.cells[keys[3]]?.fade.go(to: .near, at: 0)
        store.soft = store.limit
        #expect(store.put(keys[4], blob, gpu, now: now) && store.cells[keys[0]] != nil, "as on a large iPhone")
        store.soft = 1
        #expect(store.put(keys[5], blob, gpu, now: now))
        #expect(store.cells[keys[0]] == nil)
        #expect(keys.dropFirst().allSatisfy { store.cells[$0] != nil })
        store.clear(gpu)
    }
}
