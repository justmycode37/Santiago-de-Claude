// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

/// Replays the display bench (tools/display-bench: labelled Bern video passes, per-frame OCR) through the display matcher,
/// frame by frame with a sliding 2 s window, as apps/web/tests/test_ar.mts does "as on a phone". Skipped when the repository's tools/ folder is not reachable (on a device).
final class DisplayBenchTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private struct OCR: Decodable { let frames: [Frame] }
    private struct Frame: Decodable { let image: String; let vehicles: [Vehicle] }
    private struct Vehicle: Decodable { let box: [Double]; let score: Double; let texts: [Text] }
    private struct Text: Decodable { let text: String; let box: [Double]; let score: Double }
    private struct Board: Decodable { let candidates: [Cand] }
    private struct Cand: Decodable { let line: String; let destination: String }
    private struct Events: Decodable { let events: [Event] }
    private struct Event: Decodable { let id: Int; let frames: [String] }
    private struct Labels: Decodable { let labels: [Label] }
    private struct Label: Decodable { let event: Int; let line: String; let destination: String }

    private struct Numbers: Equatable {
        var accepted = 0, positives = 0, flaggedRight = 0
        var wrongAccepted = 0, flagged = 0, negatives = 0, namedRight = 0, namedWrong = 0
    }

    private func load<T: Decodable>(_ dir: String,
                                    _ file: String) throws -> T
    {
        try RepoFiles.json(
            "tools/display-bench/\(dir)/\(file)"
        )
    }

    private func box(_ b: [Double]) -> TextBox {
        TextBox(b[0], b[1], b[2], b[3])
    }

    private func run(_ dir: String) throws -> Numbers {
        let ocr: OCR = try load(dir, "bern-video-ocr.json")
        let board: Board = try load(dir, "bern-board.json")
        let events: Events = try load(dir, "bern-video-events.json")
        let labels: Labels = try load(dir, "bern-video-labels.json")
        let brd = board.candidates.map { Sight.Departure(line: $0.line, destination: $0.destination) }
        let reader = DisplayMatcher()
        let frames = Dictionary(ocr.frames.map { ($0.image, $0) }, uniquingKeysWith: { a, _ in a })
        let byID = Dictionary(events.events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var uid = 0

        func readings(_ e: Event) -> [DisplayReading] {
            var out: [DisplayReading] = []
            for (index, name) in e.frames.enumerated() {
                guard let f = frames[name], var v = f.vehicles.first else { continue }
                for b in f.vehicles.dropFirst() where b.box[3] > v.box[3] { v = b }
                let others = f.vehicles.filter { $0.box != v.box }.map { box($0.box) }
                let texts = v.texts.map { SeenText(text: $0.text, box: box($0.box), score: $0.score) }
                uid += 1
                let r = reader.read(
                    texts,
                    detection: VehicleDetection(box: box(v.box), score: v.score),
                    others: others,
                    at: Double(index) * 0.5,
                    frameID: "u\(uid)"
                )
                if let r { out.append(r) }
            }
            return out
        }

        enum Result { case accepted, conflicting, unknown }
        func pass(_ rs: [DisplayReading], _ ride: Sight.Departure) -> (Result, OtherDisplay?) {
            reader.expect(ride, board: brd, before: [])
            var conflict = false
            var named: OtherDisplay?
            for i in rs.indices {
                let now = rs[i].at
                let win = rs[0 ... i].filter { now - $0.at <= 2 }
                let d = reader.decide(Array(win), lastSeen: now, now: now)
                if d.state == .match { return (.accepted, nil) }
                if d.state == .wrong { conflict = true; named = named ?? d.other }
            }
            return (conflict ? .conflicting : .unknown, named)
        }

        var n = Numbers()
        for label in labels.labels {
            guard let event = byID[label.event] else { continue }
            let truth = Sight.Departure(line: label.line, destination: label.destination), seen = readings(event)
            // the names of the displays: "9|wabern tram endstation"
            reader.expect(truth, board: brd, before: [])
            let own = reader.displays[0] ?? "", names = reader.displays.dropFirst().map { $0 ?? "" }
            func part(_ name: String, _ i: Int) -> Substring {
                name.isEmpty ? "-" : name.split(separator: "|", omittingEmptySubsequences: false)[i]
            }
            if label.line != "-" {
                n.positives += 1
                switch pass(seen, truth).0 {
                case .accepted: n.accepted += 1
                case .conflicting: n.flaggedRight += 1
                case .unknown: break
                }
            }
            let others = brd.indices.filter { names[$0] != own }
            let sameLine = Array(others.filter { part(names[$0], 0) == part(own, 0) }.prefix(1))
            let sameDest = Array(others.filter { part(names[$0], 1) == part(own, 1) }.prefix(1))
            let rest = others.filter { !sameLine.contains($0) && !sameDest.contains($0) }
            let offset = label.event % max(1, rest.count)
            let picks = sameLine + sameDest + [rest[offset % rest.count], rest[(offset + 7) % rest.count]]
            for i in picks {
                let wrong = brd[i]
                let (r, named) = pass(seen, wrong)
                n.negatives += 1
                if r == .accepted { n.wrongAccepted += 1 }
                if r == .conflicting { n.flagged += 1 }
                if let named {
                    if named.displays.contains(own) { n.namedRight += 1 }
                    else { n.namedWrong += 1 }
                }
            }
        }
        return n
    }

    func testDevSetMatchesTheWeb() throws {
        let n = try run("data")
        XCTAssertEqual(n.wrongAccepted, 0, "no wrong vehicle accepted")
        XCTAssertEqual(n.flaggedRight, 0, "no right vehicle flagged as wrong")
        XCTAssertEqual(n.namedWrong, 0)
        // apps/web/tests/test_ar.mts, mode "phone"
        XCTAssertEqual(n.accepted, 70)
        XCTAssertEqual(n.positives, 111)
        XCTAssertEqual(n.flagged, 226)
        XCTAssertEqual(n.negatives, 349)
        XCTAssertEqual(n.namedRight, 222)
    }

    func testHoldoutSetMatchesTheWeb() throws {
        let n = try run("data-holdout")
        XCTAssertEqual(n.wrongAccepted, 0)
        XCTAssertEqual(n.flaggedRight, 0)
        XCTAssertEqual(n.namedWrong, 0)
        XCTAssertEqual(n.accepted, 24)
        XCTAssertEqual(n.positives, 35)
        XCTAssertEqual(n.flagged, 77)
        XCTAssertEqual(n.negatives, 113)
        XCTAssertEqual(n.namedRight, 73)
    }
}
