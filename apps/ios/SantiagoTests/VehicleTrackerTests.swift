// LOGIC_TEST
import XCTest
@testable import Santiago

/// Scripted replays through VehicleSession, the cases of the web app's tools/test_artrack.mts: after every event, what
/// each vehicle on screen must show (nothing, its display text, green or red), and no green or red anywhere else.
final class VehicleTrackerTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private static let sd = "2026-11-24"

    private static func entry(
        _ trip: String,
        _ line: String,
        _ headsign: String,
        servesTo: Bool? = nil,
        quay: String = "Q-A",
        label: String = "A",
        state: BoardEntry.State? = .approaching,
        eta: Double = 120,
        dep: Double? = 1,
        cancelled: Bool = false,
        live: Bool = false
    ) -> BoardEntry {
        BoardEntry(
            tripID: trip,
            serviceDate: sd,
            line: line,
            headsign: headsign,
            quayID: quay,
            quayLabel: label,
            state: state,
            etaS: eta,
            dep: dep,
            pickup: true,
            cancelled: cancelled,
            servesTo: servesTo,
            live: live
        )
    }

    private static let mine = entry("T10a", "10", "Ostermundigen, Rüti", servesTo: true, eta: 240)
    private static let base: [BoardEntry] = [
        mine,
        entry("T10b", "10", "Köniz, Schliern", servesTo: false, quay: "Q-B", label: "B"),
        entry("T9a", "9", "Wabern, Tram-Endstation", servesTo: false),
        entry("T9b", "9", "Bern, Wankdorf Bahnhof", servesTo: false, quay: "Q-B", label: "B"),
        entry("T19", "19", "Blinzern", servesTo: false),
    ]
    private static let ride = RideToBoard(
        line: "10",
        destination: "Ostermundigen, Rüti",
        mode: "bus",
        tripID: "T10a",
        serviceDate: sd,
        quayID: "Q-A",
        quayLabel: "A",
        stopsBefore: ["Bern, Zytglogge", "Bern, Kursaal", "Ostermundigen, Zollgasse"],
        dep: 1_764_000_000
    )

    private static let left = TextBox(0.05, 0.3, 0.35, 0.4), right = TextBox(0.6, 0.3, 0.35, 0.4)
    private static func mv(_ b: TextBox, _ dx: Double) -> TextBox {
        b.offset(dx: dx, dy: 0)
    }
    private static let ruti = ("10", "Ostermundigen Rüti")

    /// A vehicle's display as OCR sees it: its route number and destination in the upper band of its box.
    private static func displayOn(_ b: TextBox, _ line: String, _ dest: String) -> [SeenText] {
        var out: [SeenText] = []
        if !line.isEmpty { out.append(SeenText(
            text: line,
            box: TextBox(b.x + 0.05 * b.w, b.y + 0.08 * b.h, 0.08 * b.w, 0.08 * b.h),
            score: 0.95
        )) }
        if !dest.isEmpty { out.append(SeenText(
            text: dest,
            box: TextBox(b.x + 0.16 * b.w, b.y + 0.08 * b.h, 0.6 * b.w, 0.08 * b.h),
            score: 0.95
        )) }
        return out
    }

    enum Want {
        case absent, kind(VehicleLabel.Kind), text(VehicleLabel.Kind, String)
        static let none = Want.kind(.none), neutral = Want.kind(.neutral), green = Want.kind(.green),
                   red = Want.kind(.red)
        var kind: VehicleLabel.Kind? {
            switch self {
            case .absent: return nil
            case .kind(let k), .text(let k, _): return k
            }
        }
    }

    enum BoardStep { case set([BoardEntry], complete: Bool), fail }

    struct Step {
        var at: Double
        var say: String
        var det: [String: TextBox]?
        var shift: (dx: Double, dy: Double)?
        var words: (captured: Double, on: [String: (String, String)], free: [SeenText])?
        var board: BoardStep?
        var expect: [String: Want]
        var banner: String?

        init(
            _ at: Double,
            _ say: String,
            board: BoardStep? = nil,
            det: [String: TextBox]? = nil,
            shift: (dx: Double, dy: Double)? = nil,
            words: (captured: Double, on: [String: (String, String)])? = nil,
            free: [SeenText] = [],
            expect: [String: Want],
            banner: String? = nil
        ) {
            self.at = at; self.say = say; self.board = board; self.det = det; self.shift = shift
            self.words = words.map { ($0.captured, $0.on, free) }
            self.expect = expect; self.banner = banner
        }
    }

    private static func board(_ e: [BoardEntry] = base, _ complete: Bool = true) -> BoardStep {
        .set(
            e,
            complete: complete
        )
    }

    private func suite(
        _ name: String,
        _ steps: [Step],
        ride: RideToBoard = VehicleTrackerTests.ride,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let ses = VehicleSession(ride: ride)
        var whereAt: [String: [(at: Double, box: TextBox)]] = [:]
        var current: [String: TextBox] = [:]
        func boxAt(_ v: String, _ t: Double) -> TextBox? {
            (whereAt[v] ?? []).last { $0.at <= t + 1e-9 }?.box
        }
        for st in steps {
            switch st.board {
            case .set(let entries, let complete)?: ses.setBoard(VehicleBoard(
                    at: st.at,
                    entries: entries,
                    complete: complete
                ))
            case .fail?, nil: break
            }
            if let det = st.det {
                current = det
                for (v, b) in det { whereAt[v, default: []].append((st.at, b)) }
                ses.detections(
                    det.keys.sorted().map { VehicleDetection(box: det[$0]!, score: 0.9) },
                    at: st.at,
                    shift: st.shift
                )
            }
            if let w = st.words {
                let texts = w.on.keys.sorted().flatMap { v in Self.displayOn(
                    boxAt(v, w.captured)!,
                    w.on[v]!.0,
                    w.on[v]!.1
                ) } + w.free
                ses.words(texts, capturedAt: w.captured, now: st.at)
            }
            let labels = ses.labels(st.at)
            for (v, want) in st.expect {
                let l = current[v].flatMap { box in labels.first { $0.box == box } }
                let ok: Bool
                switch want {
                case .absent: ok = l == nil
                case .kind(let k): ok = l?.kind == k
                case .text(let k, let s): ok = l?.kind == k && l!.text.contains(s)
                }
                XCTAssertTrue(
                    ok,
                    "\(name) · t=\(st.at) \(st.say): \(v) wants \(want) (got \(l.map { "\($0.kind) \"\($0.text)\" \($0.reason)" } ?? "absent"))",
                    file: file,
                    line: line
                )
            }
            let allowed = st.expect.filter { $0.value.kind == .green || $0.value.kind == .red }
                .compactMap { current[$0.key] }
            for l in labels where (l.kind == .green || l.kind == .red) && !allowed.contains(l.box) {
                XCTFail(
                    "\(name) · t=\(st.at) \(st.say): unexpected \(l.kind) \"\(l.text)\" on track \(l.track)",
                    file: file,
                    line: line
                )
            }
            if let banner = st.banner {
                let b = ses.banner(st.at).text
                XCTAssertTrue(
                    b.range(of: banner, options: .regularExpression) != nil,
                    "\(name) · t=\(st.at) banner \(banner) (got \"\(b)\")",
                    file: file,
                    line: line
                )
            }
        }
    }

    private typealias S = Step
    private let L = left, R = right

    private var left: TextBox { Self.left }
    private var right: TextBox { Self.right }
    private func mv(_ b: TextBox, _ dx: Double) -> TextBox {
        Self.mv(b, dx)
    }
    private var ruti: (String, String) { Self.ruti }
    private func board(_ e: [BoardEntry] = VehicleTrackerTests.base, _ complete: Bool = true) -> BoardStep {
        Self.board(
            e,
            complete
        )
    }

    func testNoLabelWithoutARead() {
        var due = Self.mine
        due.etaS = 0
        due.state = .atStop
        var later = Self.mine
        later.etaS = 600
        suite("No label without a read", [
            S(
                0,
                "only my run is due",
                board: board([Self.mine]),
                det: ["A": L],
                expect: ["A": .none],
                banner: "in 4 min"
            ),
            S(1, "it is due now", board: board([due]), det: ["A": L], expect: ["A": .none], banner: "at the stop now"),
            S(
                2,
                "my run is 10 min away, a bus is here",
                board: board([later, Self.base[2]]),
                det: ["A": L],
                expect: ["A": .none],
                banner: "in 10 min"
            ),
        ])
    }

    func testGreenFromItsOwnReadRedFromTwoFrames() {
        suite("Green and red", [
            S(0, "board", board: board(), det: ["A": L, "B": R], expect: ["A": .none, "B": .none]),
            S(0.3, "A reads 10 Rüti", det: ["A": L, "B": R], words: (0.3, ["A": ruti]),
              expect: ["A": .text(.green, "Your bus 10 → Ostermundigen, Rüti"), "B": .none]),
            S(0.6, "B reads 9 Wabern once", det: ["A": L, "B": R], words: (0.6, ["B": ("9", "Wabern")]),
              expect: ["A": .green, "B": .text(.neutral, "Display: 9 → Wabern")]),
            S(0.9, "B reads 9 Wabern again", det: ["A": L, "B": R], words: (0.9, ["B": ("9", "Wabern")]),
              expect: ["A": .green, "B": .text(.red, "Not yours: 9 → Wabern")]),
            S(9.5, "no read for 8 s: labels expire", det: ["A": L, "B": R], expect: ["A": .none, "B": .none]),
        ])
    }

    func testOutOfServiceNeedsTwoFrames() {
        suite("Out of service", [
            S(0, "board", board: board(), det: ["A": L], expect: ["A": .none]),
            S(
                0.3,
                "Ausser Betrieb once",
                det: ["A": L],
                words: (0.3, ["A": ("", "Ausser Betrieb")]),
                expect: ["A": .text(.neutral, "not in service")]
            ),
            S(
                0.6,
                "and again",
                det: ["A": L],
                words: (0.6, ["A": ("", "Ausser Betrieb")]),
                expect: ["A": .text(.red, "Not in service")]
            ),
        ])
    }

    func testCrossingRevokesBoth() {
        suite("Crossing", [
            S(0, "board", board: board(), det: ["A": L, "B": R], expect: ["A": .none, "B": .none]),
            S(0.3, "A is my 10", det: ["A": L, "B": R], words: (0.3, ["A": ruti]), expect: ["A": .green, "B": .none]),
            S(0.6, "toward each other", det: ["A": mv(L, 0.1), "B": mv(R, -0.1)], expect: ["A": .green, "B": .none]),
            S(0.9, "they overlap", det: ["A": mv(L, 0.2), "B": mv(R, -0.2)], expect: ["A": .none, "B": .none]),
            S(1.2, "past each other", det: ["A": mv(L, 0.3), "B": mv(R, -0.3)], expect: ["A": .none, "B": .none]),
            S(1.5, "apart again", det: ["A": mv(L, 0.45), "B": mv(R, -0.45)], expect: ["A": .none, "B": .none]),
            S(
                1.8,
                "a read from before the crossing arrives late: nobody gets it",
                det: ["A": mv(L, 0.45), "B": mv(R, -0.45)],
                words: (0.45, ["A": ruti]),
                expect: ["A": .none, "B": .none]
            ),
            S(2.1, "B leaves", det: ["A": mv(L, 0.45)], expect: ["A": .none]),
            S(3.6, "gone for 1.5 s", det: ["A": mv(L, 0.45)], expect: ["A": .none]),
            S(3.9, "a vehicle appears where B was, with a read", det: ["A": mv(L, 0.45), "C": mv(R, -0.45)],
              words: (3.9, ["C": ruti]), expect: ["A": .none, "C": .green]),
        ])
    }

    func testAmbiguousMatchRevokes() {
        suite("Ambiguous match", [
            S(0, "board", board: board(), det: ["A": TextBox(0.3, 0.3, 0.3, 0.4)], expect: ["A": .none]),
            S(
                0.3,
                "A is my 10",
                det: ["A": TextBox(0.3, 0.3, 0.3, 0.4)],
                words: (0.3, ["A": ruti]),
                expect: ["A": .green]
            ),
            S(
                0.6,
                "two boxes fit A equally",
                det: ["A": TextBox(0.22, 0.3, 0.3, 0.4), "X": TextBox(0.38, 0.3, 0.3, 0.4)],
                expect: ["A": .none, "X": .none]
            ),
        ])
    }

    func testFastPanRevokesSlowOneKeeps() {
        suite("Pan", [
            S(0, "board", board: board(), det: ["A": L], expect: ["A": .none]),
            S(0.3, "A is my 10", det: ["A": L], words: (0.3, ["A": ruti]), expect: ["A": .green]),
            S(0.6, "the phone turns by 0.2", det: ["A": mv(L, 0.2)], shift: (0.2, 0), expect: ["A": .green]),
            S(0.9, "a jerk of 0.4", det: ["A": mv(L, 0.6)], shift: (0.4, 0), expect: ["A": .none]),
        ])
    }

    /// Held another way, the picture stands on another edge: no box and no label from before lies on what is seen now.
    func testThePhoneTurnedBeginsAfresh() {
        let s = VehicleSession(ride: Self.ride)
        s.setBoard(VehicleBoard(at: 0, entries: Self.base, complete: true))
        s.detections([VehicleDetection(box: L, score: 0.9)], at: 0.3)
        s.words(Self.displayOn(L, ruti.0, ruti.1), capturedAt: 0.3, now: 0.3)
        XCTAssertEqual(s.labels(0.3).map(\.kind), [.green])
        s.turned()
        XCTAssertTrue(s.labels(0.4).isEmpty)
        s.words(Self.displayOn(L, ruti.0, ruti.1), capturedAt: 0.3, now: 0.5)
        s.detections([VehicleDetection(box: L, score: 0.9)], at: 0.6)
        XCTAssertFalse(
            s.labels(0.6).contains { $0.kind == .green },
            "the box in the same place is another one until it is read"
        )
        s.words(Self.displayOn(L, ruti.0, ruti.1), capturedAt: 0.6, now: 0.7)
        XCTAssertEqual(s.labels(0.7).map(\.kind), [.green], "the board is still known")
    }

    func testLateReadGoesToTheVehicleThatHeldIt() {
        suite("Late read", [
            S(0, "board; A on the left", board: board(), det: ["A": L], expect: ["A": .none]),
            S(0.33, "A drives right", det: ["A": mv(L, 0.08)], expect: ["A": .none]),
            S(0.66, "B arrives behind it", det: ["A": mv(L, 0.16), "B": mv(L, -0.1)], expect: ["A": .none, "B": .none]),
            S(0.99, "both drive on", det: ["A": mv(L, 0.24), "B": mv(L, -0.02)], expect: ["A": .none, "B": .none]),
            S(
                1.32,
                "B is about where A was",
                det: ["A": mv(L, 0.32), "B": mv(L, 0.06)],
                expect: ["A": .none, "B": .none]
            ),
            S(1.6, "the read of t=0.33 arrives: A, not B", det: ["A": mv(L, 0.32), "B": mv(L, 0.06)],
              words: (0.33, ["A": ruti]), expect: ["A": .green, "B": .none]),
            S(
                7,
                "a read 4.5 s late is dropped",
                det: ["A": mv(L, 0.32), "B": mv(L, 0.06)],
                words: (2.5, ["B": ruti]),
                expect: ["B": .none]
            ),
        ])
    }

    func testSmallFarVehicleKeepsItsRead() {
        let big = TextBox(0, 0.2, 0.6, 0.7), far = TextBox(0.7, 0.35, 0.2, 0.15)
        suite("Small far vehicle", [
            S(0, "board", board: board(), det: ["BIG": big, "FAR": far], expect: ["BIG": .none, "FAR": .none]),
            S(
                0.3,
                "far reads 9 Wabern",
                det: ["BIG": big, "FAR": far],
                words: (0.3, ["FAR": ("9", "Wabern")]),
                expect: ["BIG": .none, "FAR": .neutral]
            ),
            S(
                0.6,
                "again",
                det: ["BIG": big, "FAR": far],
                words: (0.6, ["FAR": ("9", "Wabern")]),
                expect: ["BIG": .none, "FAR": .red]
            ),
        ])
    }

    func testAVehicleInItsPlaceInheritsNothing() {
        suite("Takes the place", [
            S(0, "A is my 10", board: board(), det: ["A": L], words: (0, ["A": ruti]), expect: ["A": .green]),
            S(0.2, "the detector sees nothing", det: [:], expect: [:]),
            S(0.5, "B where A was", det: ["B": L], expect: ["B": .none]),
        ])
    }

    func testTwoReadsOfOnePictureAreOneFrame() {
        suite("One picture", [
            S(0, "board", board: board(), det: ["A": L], expect: ["A": .none]),
            S(0.5, "a read of t=0.3", det: ["A": L], words: (0.3, ["A": ("9", "Wabern")]), expect: ["A": .neutral]),
            S(
                0.7,
                "another read 0.05 s apart: one frame",
                det: ["A": L],
                words: (0.35, ["A": ("9", "Wabern")]),
                expect: ["A": .text(.neutral, "Display: 9")]
            ),
            S(0.9, "a later picture: red", det: ["A": L], words: (0.9, ["A": ("9", "Wabern")]), expect: ["A": .red]),
        ])
    }

    func testMergedBoxRevokesNotHandsOn() {
        suite("Merged", [
            S(
                0,
                "A is my 10, B beside it",
                board: board(),
                det: ["A": TextBox(0.1, 0.3, 0.3, 0.4), "B": TextBox(0.46, 0.3, 0.3, 0.4)],
                words: (0, ["A": ruti]),
                expect: ["A": .green, "B": .none]
            ),
            S(0.33, "one box between them", det: ["X": TextBox(0.25, 0.3, 0.3, 0.4)], expect: ["X": .none]),
        ])
    }

    func testWrongGyroIsNeverUsed() {
        suite("Gyro", [
            S(
                0,
                "A is my 10, B right",
                board: board(),
                det: ["A": TextBox(0.1, 0.3, 0.25, 0.4), "B": TextBox(0.45, 0.3, 0.25, 0.4)],
                words: (0, ["A": ruti]),
                expect: ["A": .green, "B": .none]
            ),
            S(
                0.33,
                "gyro and boxes disagree",
                det: ["A": TextBox(-0.05, 0.3, 0.25, 0.4), "B": TextBox(0.3, 0.3, 0.25, 0.4)],
                shift: (0.2, 0),
                expect: ["A": .none, "B": .none]
            ),
        ])
    }

    func testShortTurnNeedsTwoFramesNamingIt() {
        let ride7 = RideToBoard(
            line: "7",
            destination: "Bern, Ostring",
            mode: "tram",
            tripID: "T7a",
            serviceDate: Self.sd,
            stopsBefore: ["Bern, Kursaal"]
        )
        suite("Short turn", [
            S(
                0,
                "board",
                board: board([Self.entry("T7a", "7", "Bern, Ostring", servesTo: true)] + Self.base.dropFirst()),
                det: ["A": L],
                expect: ["A": .none]
            ),
            // (no departure ends there by the timetable: the shared rules know it for a stop of the ride itself, and name it)
            S(0.3, "7 Kursaal", det: ["A": L], words: (0.3, ["A": ("7", "Bern Kursaal")]),
              expect: ["A": .text(.neutral, "Display: 7 → Bern, Kursaal")]),
            S(
                0.6,
                "7 Detrina: names nothing",
                det: ["A": L],
                words: (0.6, ["A": ("7", "Detrina")]),
                expect: ["A": .neutral]
            ),
            S(0.9, "7 Kursaal again", det: ["A": L], words: (0.9, ["A": ("7", "Bern Kursaal")]),
              expect: ["A": .text(.red, "Not yours: 7 → Bern, Kursaal")]),
        ], ride: ride7)
    }

    func testCompleteFreshBoardNeeded() {
        let both: [String: (String, String)] = ["A": ruti, "B": ("9", "Wabern")]
        suite("Board", [
            S(
                0,
                "a board cut at its limit",
                board: board(Self.base, false),
                det: ["A": L, "B": R],
                expect: ["A": .none]
            ),
            S(0.3, "reads", det: ["A": L, "B": R], words: (0.3, both),
              expect: ["A": .text(.neutral, "Display: 10 → Ostermundigen, Rüti"), "B": .neutral]),
            S(
                0.6,
                "complete board",
                board: board(),
                det: ["A": L, "B": R],
                words: (0.6, both),
                expect: ["A": .green, "B": .red]
            ),
            S(
                15.6,
                "poll fails",
                board: .fail,
                det: ["A": L, "B": R],
                words: (15.6, both),
                expect: ["A": .green, "B": .neutral],
                banner: "in [0-9] min"
            ),
            S(15.9, "again", det: ["A": L, "B": R], words: (15.9, both), expect: ["A": .green, "B": .red]),
            S(
                40.7,
                "board older than 40 s",
                det: ["A": L, "B": R],
                expect: ["A": .none, "B": .none],
                banner: "live times unavailable"
            ),
            S(
                41.0,
                "reads on the stale board",
                det: ["A": L, "B": R],
                words: (41.0, both),
                expect: ["A": .neutral, "B": .neutral]
            ),
            S(
                41.3,
                "a new board",
                board: board(),
                det: ["A": L, "B": R],
                words: (41.3, both),
                expect: ["A": .green, "B": .red]
            ),
        ])
    }

    func testNoBoardDisplayTextOnly() {
        suite("No board", [
            S(0, "A, no board", det: ["A": L], expect: ["A": .none], banner: "live times unavailable"),
            S(0.5, "reads", det: ["A": L], words: (0.5, ["A": ruti]), expect: ["A": .none]),
            S(1.0, "reads", det: ["A": L], words: (1.0, ["A": ruti]), expect: ["A": .none]),
            S(
                1.5,
                "third read: neutral only",
                det: ["A": L],
                words: (1.5, ["A": ruti]),
                expect: ["A": .text(.neutral, "Display: 10")]
            ),
        ])
    }

    func testBannerFollowsThePlannedTrip() {
        var moved = Self.mine
        moved.quayID = "Q-C"
        moved.quayLabel = "C"
        var cancelled = Self.mine
        cancelled.cancelled = true
        suite("Banner", [
            S(
                0,
                "an earlier 10 comes first",
                board: board([Self.entry("T10z", "10", "Ostermundigen, Rüti", servesTo: true, eta: 30), Self.mine]),
                expect: [:],
                banner: "10 → Ostermundigen, Rüti · in 4 min$"
            ),
            S(1, "my trip leaves from another quay", board: board([moved]), expect: [:], banner: "leaves from C today"),
            S(
                2,
                "not on the board",
                board: board(Array(Self.base.dropFirst())),
                expect: [:],
                banner: "not on the live board"
            ),
            S(3, "cancelled", board: board([cancelled]), expect: [:], banner: "cancelled"),
        ])
    }

    func testTwinBusesAreBothWithheld() {
        suite("Twins", [
            S(
                0,
                "two 10 Rüti due",
                board: board(Self.base + [Self.entry("T10c", "10", "Ostermundigen, Rüti", servesTo: true, eta: 400)]),
                det: ["A": L, "B": R],
                expect: ["A": .none, "B": .none]
            ),
            S(0.3, "A reads", det: ["A": L, "B": R], words: (0.3, ["A": ruti]), expect: ["A": .green, "B": .none]),
            S(0.6, "B reads too", det: ["A": L, "B": R], words: (0.6, ["B": ruti]),
              expect: ["A": .text(.neutral, "Display: 10"), "B": .text(.neutral, "Display: 10")]),
            S(1.0, "B leaves", det: ["A": L], words: (1.0, ["A": ruti]), expect: ["A": .green]),
        ])
    }

    func testExpressWithTheSameDisplayBlocksGreen() {
        suite("Express", [
            S(
                0,
                "a 10 Rüti that skips my stop",
                board: board(Self.base + [Self.entry("T10x", "10", "Ostermundigen, Rüti", servesTo: false, eta: 60)]),
                det: ["A": L],
                expect: ["A": .none]
            ),
            S(
                0.3,
                "A reads",
                det: ["A": L],
                words: (0.3, ["A": ruti]),
                expect: ["A": .text(.neutral, "Display: 10 → Ostermundigen, Rüti")]
            ),
            S(
                2,
                "a run that only sets down",
                board: board(Self.base + [Self.entry("T10y", "10", "Ostermundigen, Rüti", servesTo: true, dep: nil)]),
                det: ["A": L],
                words: (2, ["A": ruti]),
                expect: ["A": .neutral]
            ),
        ])
    }

    func testMemoryHoldsThroughGarbledReads() {
        let junk = { (b: TextBox) in [SeenText(
            text: "WW",
            box: TextBox(b.x + 0.1 * b.w, b.y + 0.1 * b.h, 0.1 * b.w, 0.08 * b.h),
            score: 0.9
        )] }
        var steps = [
            S(0, "board", board: board(), det: ["A": L], expect: ["A": .none]),
            S(0.3, "reads", det: ["A": L], words: (0.3, ["A": ruti]), expect: ["A": .green]),
            S(0.6, "reads again", det: ["A": L], words: (0.6, ["A": ruti]), expect: ["A": .green]),
        ]
        // garbled reads every 0.5 s for 12 s: still green (the plain hold would lapse after 8 s)
        var t = 1.0
        while t < 13 {
            steps.append(S(t, "garbled", det: ["A": L], words: (t, [:]), free: junk(L), expect: ["A": .green]))
            t += 0.5
        }
        // then only seen, nothing read: remembered for 20 s after the last good read (0.6), then lapsed
        while t <= 22 {
            steps.append(S(t, "seen", det: ["A": L], expect: ["A": t <= 20.6 ? .green : .none]))
            t += 0.5
        }
        suite("Memory", steps)
    }

    /// A display nothing here has takes the green back, an advert does not.
    func testAnUnlistedDisplayRevokesAnAdvertDoesNot() {
        suite("Unlisted", [
            S(0, "board", board: board(), det: ["A": L], expect: ["A": .none]),
            S(0.3, "reads", det: ["A": L], words: (0.3, ["A": ruti]), expect: ["A": .green]),
            S(0.8, "advert", det: ["A": L], words: (0.8, ["A": ("", "Lindenhofgruppe")]), expect: ["A": .green]),
            S(1.3, "advert", det: ["A": L], words: (1.3, ["A": ("", "Lindenhofgruppe")]), expect: ["A": .green]),
            S(1.8, "6 Worb Dorf", det: ["A": L], words: (1.8, ["A": ("6", "Worb Dorf")]), expect: ["A": .none]),
            S(2.3, "again", det: ["A": L], words: (2.3, ["A": ("6", "Worb Dorf")]), expect: ["A": .none]),
            S(4.4, "forgotten", det: ["A": L], expect: ["A": .none]),
        ])
    }

    func testRiderOfTheSevenSeesNotYoursForWabern() {
        let ost = Self.entry("T7", "7", "Bern, Ostring", servesTo: true, eta: 60, live: true)
        let w9 = Self.entry("T9w", "9", "Wabern, Tram-Endstation", servesTo: false, eta: 30, live: true)
        let w19 = Self.entry("T19", "19", "Wabern, Tram-Endstation", servesTo: false, eta: 900, live: true)
        let ride7 = RideToBoard(
            line: "7",
            destination: "Bern, Ostring",
            mode: "tram",
            tripID: "T7",
            serviceDate: Self.sd
        )
        suite("Context", [
            S(0, "board", board: board([ost, w9, w19]), det: ["A": L], expect: ["A": .none]),
            S(0.3, "Wabern", det: ["A": L], words: (0.3, ["A": ("", "Wabern")]), expect: [:]),
            S(0.9, "Wabern again", det: ["A": L], words: (0.9, ["A": ("", "Wabern")]),
              expect: ["A": .text(.red, "Not yours: 9/19 → Wabern, Tram-Endstation")]),
        ], ride: ride7)
    }
}
