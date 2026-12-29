// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

nonisolated final class ShareLinkTests: XCTestCase {
    private let bern = AppPlace(id: "st:8507000", kind: .station, name: "Bern", point: .bern)
    private let zurich = AppPlace(id: "st:8503000", kind: .station, name: "Zürich HB", point: .zurich)
    private let olten = AppPlace(
        id: "st:8500218",
        kind: .station,
        name: "Olten",
        point: GeoPoint(lat: 47.35193, lon: 7.90770)
    )

    func testRoundTripWithViaAndWantedRides() throws {
        let original = SharedTripPayload(
            from: bern,
            to: zurich,
            via: [olten],
            at: 1_767_000_000,
            arriveBy: false,
            wantedRides: ["IC8|8507000|1767000000|8503000"]
        )

        let token = try ShareLinkCodec.encodeToken(original)
        XCTAssertFalse(token.contains("="))
        XCTAssertFalse(token.contains("+"))
        XCTAssertFalse(token.contains("/"))

        let url = try ShareLinkCodec.encodeURL(original)
        XCTAssertTrue(url.absoluteString.hasPrefix("https://justmycode37.github.io/Santiago-de-Claude/#trip="))

        let decoded = try ShareLinkCodec.decode(url: url)
        XCTAssertEqual(decoded.from.id, bern.id)
        XCTAssertEqual(decoded.from.name, "Bern")
        XCTAssertEqual(decoded.from.point.lat, bern.point.lat, accuracy: 1e-4)
        XCTAssertEqual(decoded.to.id, zurich.id)
        XCTAssertEqual(decoded.to.name, "Zürich HB")
        XCTAssertEqual(decoded.via.count, 1)
        XCTAssertEqual(decoded.via.first?.id, olten.id)
        XCTAssertEqual(decoded.at, 1_767_000_000)
        XCTAssertFalse(decoded.arriveBy)
        XCTAssertEqual(decoded.wantedRides, ["IC8|8507000|1767000000|8503000"])
        XCTAssertEqual(decoded.kanteWanted?.rides, "st:8507000|1767000000|st:8503000|IC8")
    }

    func testDecodesCrossPlatformSchemaFromQueryAndCustomScheme() throws {
        let rawJSON = """
        {"v":1,"f":{"i":"st:8507000","n":"Bern","y":46.9488,"x":7.4391},"t":{"i":"st:8503000","n":"Zürich HB","y":47.3779,"x":8.5402},"at":1767000000,"ab":true,"w":["IC8|8507000|1767000000|8503000"]}
        """
        let token = ShareLinkCodec.base64URLEncode(Data(rawJSON.utf8))

        let queryURL = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/?trip=\(token)")!
        let schemeURL = URL(string: "santiago://open?trip=\(token)")!
        let fragmentURL = URL(string: "santiago://open#foo=1&trip=\(token)")!

        for url in [queryURL, schemeURL, fragmentURL] {
            let decoded = try ShareLinkCodec.decode(url: url)
            XCTAssertEqual(decoded.from.name, "Bern")
            XCTAssertEqual(decoded.to.name, "Zürich HB")
            XCTAssertTrue(decoded.arriveBy)
            XCTAssertEqual(decoded.at, 1_767_000_000)
            XCTAssertEqual(decoded.wantedRides, ["IC8|8507000|1767000000|8503000"])
        }
    }

    func testRejectsMalformedInputsAndUnsupportedVersions() {
        XCTAssertThrowsError(try ShareLinkCodec.decode(url: URL(string: "https://example.ch/")!)) { error in
            XCTAssertEqual(error as? ShareLinkError, .missingTripParameter)
        }

        XCTAssertThrowsError(try ShareLinkCodec.decodeToken("%%%not-base64%%%")) { error in
            XCTAssertEqual(error as? ShareLinkError, .invalidBase64)
        }

        let badVersion = ShareLinkCodec.base64URLEncode(
            Data(#"{"v":99,"f":{"n":"A","y":46.9,"x":7.4},"t":{"n":"B","y":47.3,"x":8.5}}"#.utf8)
        )
        XCTAssertThrowsError(try ShareLinkCodec.decodeToken(badVersion)) { error in
            XCTAssertEqual(error as? ShareLinkError, .unsupportedVersion(99))
        }

        let badCoord = ShareLinkCodec.base64URLEncode(
            Data(#"{"v":1,"f":{"n":"A","y":123.0,"x":7.4},"t":{"n":"B","y":47.3,"x":8.5}}"#.utf8)
        )
        XCTAssertThrowsError(try ShareLinkCodec.decodeToken(badCoord)) { error in
            XCTAssertEqual(error as? ShareLinkError, .invalidCoordinates)
        }

        let oversized = String(repeating: "A", count: SharedTripPayload.maxPayloadBytes + 10)
        XCTAssertThrowsError(try ShareLinkCodec.decodeToken(oversized)) { error in
            XCTAssertEqual(error as? ShareLinkError, .payloadTooLarge)
        }
    }

    func testMatchesSharedCrossPlatformFixtureVectors() throws {
        struct FixtureRoot: Decodable {
            struct Vector: Decodable {
                struct Payload: Decodable {
                    struct Place: Decodable {
                        let i: String?
                        let n: String
                        let y: Double
                        let x: Double
                    }
                    let v: Int
                    let f: Place
                    let t: Place
                    let via: [Place]?
                    let at: UInt32?
                    let ab: Bool?
                    let w: [String]?
                }
                let name: String
                let payload: Payload
                let expectedWantedRides: String
            }
            let vectors: [Vector]
        }

        let thisFile = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureURL = repoRoot.appendingPathComponent("shared/fixtures/share-links.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixtureURL.path), "Missing \(fixtureURL.path)")
        let raw = try Data(contentsOf: fixtureURL)
        let parsed = try JSONDecoder().decode(FixtureRoot.self, from: raw)
        XCTAssertGreaterThanOrEqual(parsed.vectors.count, 2)

        let rawObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let rawVecs = try XCTUnwrap(rawObj["vectors"] as? [[String: Any]])
        for (idx, vec) in parsed.vectors.enumerated() {
            let payloadData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(rawVecs[idx]["payload"]))
            let token = ShareLinkCodec.base64URLEncode(payloadData)
            let decoded = try ShareLinkCodec.decodeToken(token)
            XCTAssertEqual(decoded.kanteWanted?.rides, vec.expectedWantedRides, "Mismatch in \(vec.name)")
            let roundTrip = try ShareLinkCodec.decodeToken(ShareLinkCodec.encodeToken(decoded))
            XCTAssertEqual(roundTrip.kanteWanted?.rides, vec.expectedWantedRides)
        }
    }
}
