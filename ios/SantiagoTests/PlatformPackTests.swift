// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class PlatformPackTests: XCTestCase {
    private static let pack: PlatformPack? = {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Santiago/Resources/Data").path
        return (try? Data(contentsOf: URL(fileURLWithPath: dir + "/Stops/platforms.bin"))).flatMap(PlatformStore.unpack)
    }()

    func testReadsEveryStop() throws {
        let p = try XCTUnwrap(Self.pack)
        XCTAssertGreaterThan(p.count, 20_000)
        let bern = try XCTUnwrap(p.stop(uic: 8_507_000))
        XCTAssertEqual(bern.name, "Bern")
        XCTAssertEqual(bern.mode, .train)
        XCTAssertTrue(bern.edges.contains { $0.key == "7" })
        XCTAssertEqual(p.stop(id: "st:Parentch:1:sloid:7000")?.uic, 8_507_000)
        XCTAssertNil(p.stop(uic: 1))
        XCTAssertEqual(p.stop(at: p.count - 1).uic, p.uics.last)
        XCTAssertFalse(p.detail.sectors?.isEmpty ?? true)
    }

    func testStopsAround() throws {
        let p = try XCTUnwrap(Self.pack)
        let here = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
        let near = p.stops(near: here, within: 250)
        XCTAssertTrue(near.contains { $0.stop.uic == 8_507_000 })
        XCTAssertEqual(near.map(\.distance), near.map(\.distance).sorted())
        // as a look at every stop finds them
        let all = (0..<p.count).filter { s in p.stop(at: s).edges.contains { PlatformPack.metres(here, $0.latitude, $0.longitude) <= 250 } }
        XCTAssertEqual(Set(near.map(\.stop.uic)), Set(all.map { p.uics[$0] }))
        XCTAssertTrue(p.stops(near: .init(latitude: 40, longitude: 7), within: 500).isEmpty)
    }

    func testStopsInABox() throws {
        let p = try XCTUnwrap(Self.pack)
        for (w, s, e, n) in [(7.43, 46.94, 7.45, 46.95), (6.0, 45.8, 10.5, 47.8), (7.0, 46.5, 7.6, 47.1)] {
            let want = (0..<p.count).filter { p.stop(at: $0).edges.contains { $0.longitude >= w && $0.longitude <= e && $0.latitude >= s && $0.latitude <= n } }
            XCTAssertEqual(p.stops(west: w, south: s, east: e, north: n), want)
        }
        XCTAssertTrue(p.stops(west: 8, south: 47, east: 7, north: 46).isEmpty)
    }

    func testBrokenBytesAreRefused() {
        XCTAssertNil(PlatformPack(Data("PLF2".utf8) + Data([255, 255, 255, 127])))
        XCTAssertNil(PlatformPack(Data()))
        XCTAssertNil(PlatformStore.unpack(Data(repeating: 7, count: 40)))
    }

    func testOverflowingIDDeltaIsRefused() throws {
        // 130 stops, each with a 56-bit max varint delta (2^56 - 1): cumulative id overflows Int.max at stop 129.
        let n = 130
        let names = Data(Array(repeating: "A", count: n).joined(separator: "\n").utf8)
        let bigVarint: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]
        var ids = Data()
        for _ in 0..<n { ids.append(contentsOf: bigVarint) }
        let modes = Data(repeating: 0, count: n)
        let counts = Data(repeating: 1, count: n)
        let xy = Data(repeating: 0, count: n * 2)
        let refs = Data(repeating: 0, count: n)
        let bearings = Data(repeating: 0, count: n)
        let recorded = Data(repeating: 0, count: n)
        let sizes = [names.count, ids.count, modes.count, counts.count, xy.count, refs.count, bearings.count, recorded.count]
        let head = try JSONSerialization.data(withJSONObject: ["date": "2026-01-01", "refs": [""], "levels": [], "sizes": sizes])
        var len = UInt32(head.count).littleEndian
        var blob = Data("PLF2".utf8)
        blob.append(Data(bytes: &len, count: 4))
        blob.append(head)
        for part in [names, ids, modes, counts, xy, refs, bearings, recorded] { blob.append(part) }
        XCTAssertNil(PlatformPack(blob), "overflowing cumulative stop id must fail cleanly instead of trapping")
    }

    func testPlatformKey() {
        XCTAssertEqual(["Gleis 7", "7A-D", "Kante H", "K 1", "gl. 12", "Quai", "", nil].map(PlatformPack.platformKey), ["7", "7", "H", "K1", "12", "", "", ""])
    }
}
