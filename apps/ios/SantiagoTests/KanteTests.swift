// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class KanteTests: XCTestCase {
    func testPolylineRoundTrip() {
        let pts = [CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4474),
                   CLLocationCoordinate2D(latitude: 46.9490123, longitude: 7.4391234),
                   CLLocationCoordinate2D(latitude: -33.4489, longitude: -70.6693)]
        for precision in [5, 7] {
            let back = Polyline.decode(Polyline.encode(pts, precision: precision), precision: precision)
            XCTAssertEqual(back.count, pts.count)
            for (a, b) in zip(pts, back) {
                XCTAssertEqual(a.latitude, b.latitude, accuracy: pow(10, -Double(precision)))
                XCTAssertEqual(a.longitude, b.longitude, accuracy: pow(10, -Double(precision)))
            }
        }
    }

    func testGooglePolylineExample() {
        // Google's documented example at precision 5.
        let pts = Polyline.decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 5)
        XCTAssertEqual(pts.count, 3)
        XCTAssertEqual(pts[0].latitude, 38.5, accuracy: 1e-6)
        XCTAssertEqual(pts[0].longitude, -120.2, accuracy: 1e-6)
        XCTAssertEqual(pts[2].latitude, 43.252, accuracy: 1e-6)
        XCTAssertEqual(pts[2].longitude, -126.453, accuracy: 1e-6)
    }

    func testGrpcWebFrames() throws {
        var buffer: [UInt8] = [0, 0, 0, 0, 2, 0x08, 0x01]
        let trailer = Array("grpc-status: 5\r\ngrpc-message: not%20found\r\n".utf8)
        buffer += [0x80, 0, 0, 0, UInt8(trailer.count)] + trailer
        buffer += [0, 0, 0] // a partial frame stays
        var reader = GrpcWebFrameReader()
        let frames = try reader.feed(&buffer)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(buffer.count, 3)
        guard case .trailers(let t) = frames[1] else { return XCTFail("no trailers") }
        let error = KanteError.from(trailers: t)
        XCTAssertEqual(error?.reason, .refused)
        XCTAssertEqual(error?.message, "not found")
    }

    func testSettingsDecodeTolerant() throws {
        let json = #"{"walkKmh": 5.2, "maxWalkMin": 500, "unknown": true, "stepFree": true}"#
        let s = Settings.read(try JSONDecoder().decode([String: Settings.Field].self, from: Data(json.utf8)))
        XCTAssertEqual(s.walkKmh, 5.5)
        XCTAssertEqual(s.maxWalkMin, 20) // out of its range: the default, as on the web
        XCTAssertTrue(s.stepFree)
        XCTAssertEqual(s.planOptions.stairs, .never)
    }

    func testEffectiveSettingsMatchTheWeb() {
        var s = Settings()
        s.wheelchair = true
        XCTAssertEqual(s.planOptions.stairs, .never)
        XCTAssertFalse(s.planOptions.escalators)
        XCTAssertTrue(s.planOptions.wheelchair)

        s = Settings()
        s.ignoreHills = true
        XCTAssertFalse(s.planOptions.flatterChanges)

        s = Settings()
        s.avoidHills = true
        s.flatterChanges = false
        XCTAssertTrue(s.planOptions.flatterChanges)
        XCTAssertEqual(s.planOptions.hills, .avoid)
    }

    func testAPolylineThatIsNoneDoesNotStopTheApp() {
        // deltas of 2^62 − 1, again and again: the third would overflow the sum, which wraps
        let huge = "}" + String(repeating: "~", count: 11) + "F"
        XCTAssertEqual(Polyline.decode(String(repeating: huge, count: 8)).count, 4)
        // a number that goes on past what any number needs is where the path ends
        XCTAssertEqual(Polyline.decode("_p~iF~ps|U" + String(repeating: "~", count: 40), precision: 5).count, 1)
    }

    func testAFrameLongerThanAnyAnswerIsRefused() {
        var reader = GrpcWebFrameReader()
        var buffer: [UInt8] = [0, 0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3]
        XCTAssertThrowsError(try reader.feed(&buffer))
        var fits: [UInt8] = [0, 0, 0, 0, 2, 7]
        XCTAssertTrue(try reader.feed(&fits).isEmpty, "a frame still on its way is waited for")
    }
}
