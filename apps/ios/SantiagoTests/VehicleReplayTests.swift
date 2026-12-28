// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

/// The web app's AR scenarios (crossings, late reads, stale boards, twins, memory …), recorded from apps/web/src/artrack.ts by
/// scripts/ar-replay-fixture.mjs: the Swift tracker gives the same labels and banner after every step.
final class VehicleReplayTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private struct Run: Decodable { let ride: Ride; let steps: [Step] }
    private struct Ride: Decodable {
        let line: String, destination: String, mode: String?, tripId: String?, serviceDate: String?, quayId: String?,
            quayLabel: String?
        let vias: [String]?, stopsBefore: [String]?, dep: Double?
        var ride: RideToBoard {
            RideToBoard(
                line: line,
                destination: destination,
                vias: vias ?? [],
                mode: mode,
                tripID: tripId,
                serviceDate: serviceDate,
                quayID: quayId,
                quayLabel: quayLabel,
                stopsBefore: stopsBefore ?? [],
                dep: dep
            )
        }
    }
    private struct Step: Decodable {
        let op: String, at: Double
        let dets: [Det]?, shift: Shift?, pan: Double?
        let capturedAt: Double?, texts: [Text]?
        let board: Board?
        let target: [Double]?
        let labels: [Label], banner: String
    }
    private struct Det: Decodable { let box: [Double], score: Double }
    private struct Shift: Decodable { let dx: Double, dy: Double }
    private struct Text: Decodable { let text: String, box: [Double], score: Double }
    private struct Label: Decodable { let track: Int, box: [Double], kind: String, text: String, reason: String }
    private struct Board: Decodable { let at: Double, complete: Bool, entries: [Entry] }
    private struct Entry: Decodable {
        let tripId: String?, serviceDate: String?, line: String, headsign: String, quayId: String?, quayLabel: String?,
            state: String?
        let etaS: Double?, dep: Double?, pickup: Bool?, cancelled: Bool?, servesTo: Bool?, live: Bool?, vias: [String]?
        var entry: BoardEntry {
            BoardEntry(
                tripID: tripId,
                serviceDate: serviceDate,
                line: line,
                headsign: headsign,
                vias: vias ?? [],
                quayID: quayId,
                quayLabel: quayLabel,
                state: state == "approaching" ? .approaching : state == "at-stop" ? .atStop : state == "departed" ?
                    .departed : nil,
                etaS: etaS,
                dep: dep,
                pickup: pickup ?? true,
                cancelled: cancelled ?? false,
                servesTo: servesTo,
                live: live ?? false
            )
        }
    }

    private func box(_ b: [Double]) -> TextBox {
        TextBox(b[0], b[1], b[2], b[3])
    }
    private func same(_ a: TextBox,
                      _ b: [Double]) -> Bool
    {
        zip([a.x, a.y, a.w, a.h], b).allSatisfy { abs($0 - $1) < 2e-6 }
    }

    func testAnswersAsTheWebDoes() throws {
        let runs: [Run] = try RepoFiles.json("shared/ar-cases/vehicle-replays.json")
        XCTAssertGreaterThan(runs.count, 40)
        for (r, run) in runs.enumerated() {
            let s = VehicleSession(ride: run.ride.ride)
            for (i, step) in run.steps.enumerated() {
                let at = "scenario \(r), step \(i) (\(step.op) at \(step.at) s)"
                switch step.op {
                case "detections":
                    s.detections(step.dets!.map { VehicleDetection(box: box($0.box), score: $0.score) }, at: step.at,
                                 shift: step.shift.map { ($0.dx, $0.dy) }, pan: step.pan)
                case "words":
                    s.words(
                        step.texts!.map { SeenText(text: $0.text, box: box($0.box), score: $0.score) },
                        capturedAt: step.capturedAt!,
                        now: step.at
                    )
                case "board":
                    s.setBoard(VehicleBoard(
                        at: step.board!.at,
                        entries: step.board!.entries.map(\.entry),
                        complete: step.board!.complete
                    ))
                case "target":
                    let t = s.readTarget(step.at)
                    XCTAssertEqual(t == nil, step.target == nil, at)
                    if let t, let want = step.target { XCTAssertTrue(same(t, want), "\(at): \(t)") }
                default: break
                }
                let got = s.labels(step.at)
                XCTAssertEqual(got.map { "\($0.track) \($0.kind.rawValue) \($0.text) \($0.reason)" },
                               step.labels.map { "\($0.track) \($0.kind) \($0.text) \($0.reason)" }, at)
                for (g, w) in zip(got, step.labels) { XCTAssertTrue(same(g.box, w.box), at) }
                XCTAssertEqual(s.banner(step.at).text, step.banner, at)
            }
        }
    }
}
