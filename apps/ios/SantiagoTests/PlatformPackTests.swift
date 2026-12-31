// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class PlatformPackTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private static let pack: PlatformPack? = {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data").path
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

    /// The bundled file is the corrected one: all four tracks of Zürich Hardbrücke are on the ground, its trams on the bridge.
    func testHardbrueckeIsOnTheGround() throws {
        let p = try XCTUnwrap(Self.pack)
        let tracks = try XCTUnwrap(p.stop(uic: 8_503_020)).edges, trams = try XCTUnwrap(p.stop(uic: 8_591_060)).edges
        XCTAssertEqual(tracks.map { $0.level ?? 0 }, [0, 0, 0, 0])
        XCTAssertEqual(trams.map { $0.level ?? 0 }, [1, 1])
    }

    func testStopsAround() throws {
        let p = try XCTUnwrap(Self.pack)
        let here = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
        let near = p.stops(near: here, within: 250)
        XCTAssertTrue(near.contains { $0.stop.uic == 8_507_000 })
        XCTAssertEqual(near.map(\.distance), near.map(\.distance).sorted())
        // as a look at every stop finds them
        let all = (0 ..< p.count).filter { s in p.stop(at: s).edges.contains { PlatformPack.metres(
            here,
            $0.latitude,
            $0.longitude
        ) <= 250 } }
        XCTAssertEqual(Set(near.map(\.stop.uic)), Set(all.map { p.uics[$0] }))
        XCTAssertTrue(p.stops(near: .init(latitude: 40, longitude: 7), within: 500).isEmpty)
    }

    func testStopsInABox() throws {
        let p = try XCTUnwrap(Self.pack)
        for (w, s, e, n) in [(7.43, 46.94, 7.45, 46.95), (6.0, 45.8, 10.5, 47.8), (7.0, 46.5, 7.6, 47.1)] {
            let want = (0 ..< p.count)
                .filter {
                    p.stop(at: $0).edges
                        .contains { $0.longitude >= w && $0.longitude <= e && $0.latitude >= s && $0.latitude <= n }
                }
            XCTAssertEqual(p.stops(west: w, south: s, east: e, north: n), want)
        }
        XCTAssertTrue(p.stops(west: 8, south: 47, east: 7, north: 46).isEmpty)
    }

    func testBrokenBytesAreRefused() {
        XCTAssertNil(PlatformPack(Data("PLF2".utf8) + Data([255, 255, 255, 127])))
        XCTAssertNil(PlatformPack(Data()))
        XCTAssertNil(PlatformStore.unpack(Data(repeating: 7, count: 40)))
    }

    func testPlatformKey() {
        for label in ["Platform 7", "Track 7", "Voie 7 secteur B", "Binario 7A-D"] {
            XCTAssertEqual(PlatformPack.platformKey(label), "7")
            XCTAssertEqual(StationRouter.platformKey(label), "7")
            XCTAssertEqual(QuayText.key(label), "7")
        }
        XCTAssertTrue(Station.samePlatform("Track 7", "Gleis 7B"))
        XCTAssertFalse(Station.samePlatform("41/42", "41"))
        XCTAssertEqual(Station.refs(["Track 7", "Gleis 2", "Voie 7A"]), ["2", "7"])
        var quay = Kante_V1_Quay()
        quay.label = "Voie 7A"; quay.sectors = "BC"
        XCTAssertEqual(QuayText.split(quay).sectors, "B–C")
        XCTAssertEqual(PlatformPack.uic("ch:1:sloid:7000:3:7"), 8_507_000)
        XCTAssertEqual(QuayText.split("Track 7 sectors A-D").sectors, "A–D")
        XCTAssertEqual(Station.id(uic: "8503088"), "st:Parentch:1:sloid:3000")

        XCTAssertEqual(
            ["Gleis 7", "7A-D", "Kante H", "K 1", "gl. 12", "Quai", "", nil].map(PlatformPack.platformKey),
            ["7", "7", "H", "K1", "12", "QUAI", "", ""]
        )
    }
}
