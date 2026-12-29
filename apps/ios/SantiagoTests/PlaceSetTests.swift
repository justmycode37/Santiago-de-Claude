// LOGIC_TEST
import Foundation
import Synchronization
import XCTest
@testable import Santiago

/// The whole set of the map's places: loaded once a build, a few at a time, going on where it was (made-up files).
final class PlaceSetTests: XCTestCase {
    private nonisolated final class Site: Sendable {
        struct State {
            var version = "v1", asked: [String] = [], off: Set<String> = [], isSparing = false
            var atOnce = 0, most = 0, sparing = true
        }
        let state = Mutex(State()), tiles: Int
        init(tiles: Int) {
            self.tiles = tiles
        }
        var now: State { state.withLock { $0 } }
        func change(_ what: (inout State) -> Void) {
            state.withLock { what(&$0) }
        }

        func get(_ r: URLRequest) async throws -> (data: Data, code: Int) {
            let name = r.url!.lastPathComponent
            let s = state.withLock { s in
                s.asked.append(name)
                (s.atOnce, s.most) = (s.atOnce + 1, max(s.most, s.atOnce + 1))
                if name != "index.json" { s.sparing = s.sparing && !r.allowsConstrainedNetworkAccess }
                return s
            }
            defer { change { $0.atOnce -= 1 } }
            try await Task.sleep(for: .milliseconds(2))
            if s.isSparing, !r.allowsConstrainedNetworkAccess {
                throw URLError(
                    .notConnectedToInternet,
                    userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained
                        .rawValue]
                )
            }
            if s.off.contains(name) { throw URLError(.timedOut) }
            if name == "index.json" {
                let list = (0 ..< tiles)
                    .map { #"["\#($0)-0",\#(7 + Double($0) / 10),46,\#(7.1 + Double($0) / 10),46.1,1]"# }
                return (
                    Data(#"{"generated":"x","version":"\#(s.version)","about":"","sources":["OpenStreetMap"],"cats":[["water","drop",3,"Drinking water"]],"tiles":[\#(list.joined(separator: ","))]}"#
                        .utf8),
                    200
                )
            }
            let i = Double(name.split(separator: "-")[0])!
            return (
                Data(#"{"v":"\#(s.version)","x":[\#(Int((7.05 + i / 10) * 1e6))],"y":[46050000],"c":[0,1],"n":[0],"d":{}}"#
                    .utf8),
                200
            )
        }
    }
    private let folder = FileManager.default.temporaryDirectory.appending(path: "places-\(UUID().uuidString)")
    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }
    private func store(_ site: Site) -> PlacesStore {
        PlacesStore(base: URL(string: "https://places.test/")!, directory: folder, get: { try await site.get($0) })
    }
    private let third = GeoBox(west: 7.21, south: 46.01, east: 7.29, north: 46.09)

    func testAllOfItAFewAtATimeAndOnlyOnce() async {
        let site = Site(tiles: 12), a = store(site)
        XCTAssertEqual(a.setState, .coming)
        await a.loadSet(pause: .zero)
        XCTAssertEqual(a.setState, .whole)
        XCTAssertEqual(site.now.asked.count, 13)
        XCTAssertLessThanOrEqual(site.now.most, PlaceSet.atOnce)
        XCTAssertTrue(site.now.sparing, "none of it in Low Data Mode")
        site.change { $0.asked = [] }
        let b = store(site)
        await b.loadSet(pause: .zero)
        XCTAssertEqual(b.setState, .whole)
        XCTAssertEqual(site.now.asked, ["index.json"])
        // what is looked at is read from there
        await b.loadBox(third, onlyKept: true)
        XCTAssertEqual(b.loaded(in: third).flatMap(\.self).count, 1)
        XCTAssertEqual(site.now.asked, ["index.json"])
    }

    func testItGoesOnWhereItWas() async {
        let site = Site(tiles: 12), missing = PlaceParsing.fileName(tile: "7-0"), a = store(site)
        site.change { $0.off = [missing] }
        await a.loadSet(rounds: 2, pause: .zero)
        XCTAssertEqual(a.setState, .failed)
        XCTAssertEqual(site.now.asked.count { $0 == missing }, 2)
        XCTAssertEqual(site.now.asked.count { $0 != "index.json" }, 13, "the others are not asked for again")
        site.change { ($0.off, $0.asked) = ([], []) }
        await store(site).loadSet(pause: .zero)
        XCTAssertEqual(site.now.asked, ["index.json", missing])
    }

    func testWithoutPermissionNothingIsAskedFor() async {
        let site = Site(tiles: 4), a = store(site)
        await a.loadBox(third, onlyKept: true)
        XCTAssertEqual(site.now.asked, [])
        site.change { $0.off = ["index.json"] }
        await a.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(a.setState, .failed)
        XCTAssertNil(a.notice, "nobody asked for it: nothing is said")
    }

    /// Until the new one is whole the one before stays in use.
    func testANewBuildTakesOverOnceItIsWhole() async {
        let site = Site(tiles: 4), a = store(site)
        await a.loadSet(pause: .zero)
        site.change { ($0.version, $0.off) = ("v2", [PlaceParsing.fileName(tile: "3-0")]) }
        let b = store(site)
        await b.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(b.version, "v1")
        XCTAssertEqual(b.setState, .whole)
        await b.loadBox(third, onlyKept: true)
        XCTAssertEqual(b.loaded(in: third).flatMap(\.self).count, 1)
        site.change { $0.off = [] }
        await b.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(b.version, "v2")
        let left = try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(left, ["index.json", "v2"])
    }

    func testInLowDataModeItIsHeldBack() async {
        let site = Site(tiles: 4), a = store(site)
        site.change { $0.isSparing = true }
        await a.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(a.setState, .heldBack)
        site.change { $0.isSparing = false }
        await a.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(a.setState, .whole)
    }

    func testWhatIsHereIsUsedWithoutANetwork() async {
        let site = Site(tiles: 4)
        await store(site).loadSet(pause: .zero)
        site.change { ($0.asked, $0.off) = ([], ["index.json"]) }
        let b = store(site)
        await b.lookOnDevice()
        XCTAssertEqual(b.setState, .whole)
        XCTAssertEqual(site.now.asked, [])
        await b.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(b.setState, .whole)
    }

    /// Where nothing can be written nothing is said to be here.
    func testWithoutRoomItIsNotWhole() async throws {
        try Data().write(to: folder) // (a file where the folder should be)
        let a = store(Site(tiles: 4))
        await a.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(a.setState, .failed)
        await a.lookOnDevice()
        XCTAssertEqual(a.setState, .failed)
    }

    func testANewBuildThatCannotBeKeptLeavesTheOldOne() async throws {
        let site = Site(tiles: 4)
        await store(site).loadSet(pause: .zero)
        try Data().write(to: folder.appending(path: "v2"))
        site.change { $0.version = "v2" }
        let b = store(site)
        await b.loadSet(rounds: 1, pause: .zero)
        XCTAssertEqual(b.version, "v1")
        XCTAssertEqual(b.setState, .whole)
        await b.loadBox(third, onlyKept: true)
        XCTAssertEqual(b.loaded(in: third).flatMap(\.self).count, 1)
    }
}
