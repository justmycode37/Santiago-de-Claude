// LOGIC_TEST
import CoreImage
import CoreLocation
import XCTest
@testable import Santiago

/// How many of the web's 162 photos of stop signs (tools/scan-ocr-bench) Vision reads well enough for Scan to recognise the stop. Runs only
/// with the photos (`node tools/scan-ocr-bench/bench.mts --fetch`), on the Mac:
///   SIGN_PHOTOS=tools/cache/scan-ocr-bench/images apps/ios/scripts/test-logic.sh -c release -Xswiftc -enable-testing --filter SignBenchTests
final class SignBenchTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private struct Bench: Decodable { let photos: [Photo] }
    private struct Photo: Decodable { let id: String, uic: String, gps: [Double], region: String, sign: String }

    func testReadsStopSigns() async throws {
        guard let folder = ProcessInfo.processInfo.environment["SIGN_PHOTOS"]
        else { throw XCTSkip("SIGN_PHOTOS is not set") }
        let bench: Bench = try RepoFiles.json("tools/scan-ocr-bench/manifest.json"),
            pack = try XCTUnwrap(ScanSessionTests.pack), context = CIContext()
        var right = 0, wrong: [String] = [], n = 0, took = 0.0
        for p in bench.photos {
            guard let photo = CIImage(
                contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(p.id + ".jpg"),
                options: [.applyOrientationProperty: true]
            ) else { continue }
            let t0 = Date(), lines = try TextRecognizer.read(photo, settings: .sign, context: context)
            took += Date().timeIntervalSince(t0)
            n += 1
            let uic = try XCTUnwrap(Int(p.uic)), truth = try XCTUnwrap(pack.stop(uic: uic))
            let r = try await ScanSessionTests.judge(
                lines,
                width: photo.extent.width,
                height: photo.extent.height,
                uic: uic,
                at: .init(latitude: p.gps[1], longitude: p.gps[0])
            )
            // a station and its bus stop of the same name count as one
            func isRight(_ u: Int) -> Bool {
                guard let s = pack.stop(uic: u) else { return false }
                func key(_ n: String) -> String {
                    n.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        .filter { $0.isLetter || $0.isNumber }
                }
                return u == uic ||
                    ((key(StopName.short(s.name)) == key(StopName.short(truth.name)) || key(s.name) ==
                            key(truth.name))
                        && s.edges.contains { a in truth.edges.contains { GuidanceMath.distance(
                            a.coordinate,
                            $0.coordinate
                        ) < 500 } })
            }
            if r.recognised.contains(where: isRight) { right += 1 }
            if let w = r.recognised
                .first(where: { !isRight($0) }) { wrong.append("\(p.id) \(p.sign): \(pack.stop(uic: w)?.name ?? "")") }
        }
        print(
            "SIGN BENCH: \(n) photos, right stop from \(right), wrong \(wrong), \(Int(took * 1000 / Double(max(n, 1)))) ms a photo"
        )
        XCTAssertEqual(wrong, [])
        XCTAssertGreaterThan(Double(right), Double(n) * 0.7)
    }
}
