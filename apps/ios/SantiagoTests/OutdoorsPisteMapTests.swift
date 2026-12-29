// LOGIC_TEST
import XCTest
@testable import Santiago

/// Your spot on a piste map, against the web's cases (apps/web/tests/test_extensions.mts).
final class OutdoorsPisteMapTests: XCTestCase {
    private func affine(_ p: SportPoint) -> CGPoint {
        CGPoint(
            x: 1000 + (p.lon - 8) * 20_000 - (p.lat - 46) * 3000,
            y: 800 - (p.lat - 46) * 25_000 + (p.lon - 8) * 2000
        )
    }
    private func map(_ marks: [PisteMap.Mark], _ name: String = "a") -> PisteMap {
        PisteMap(
            url: URL(string: "https://x.ch/\(name).jpg")!,
            width: 2000,
            height: 1200,
            marks: marks
        )
    }
    private lazy var flat = map([
        Out.p(7.98, 45.99),
        Out.p(8.02, 45.99),
        Out.p(7.98, 46.02),
        Out.p(8.02, 46.02),
        Out.p(8, 46.005)
    ].map { PisteMap.Mark(at: $0, x: affine($0).x, y: affine($0).y) })
    private func off(_ a: CGPoint?, _ b: CGPoint) -> Double {
        a.map { hypot($0.x - b.x, $0.y - b.y) } ?? .infinity
    }

    func testAPlaceInThePicture() throws {
        let p = Out.p(8.011, 46.013)
        XCTAssertLessThan(off(flat.pixel(p), affine(p)), 1e-6)
        var bent = flat
        bent.marks[4].x += 40
        for m in bent.marks { XCTAssertLessThan(
            off(bent.pixel(m.at), CGPoint(x: m.x, y: m.y)),
            1e-6,
            "the marks stay where they are"
        ) }
        let half = try XCTUnwrap(bent.pixel(Out.p(8.01, 46.005))), straight = affine(Out.p(8.01, 46.005))
        XCTAssertTrue(off(half, straight) < 40 && half.x > straight.x)
        XCTAssertNotNil(bent.spot(Out.p(8, 46.005)))
        XCTAssertNil(bent.spot(Out.p(8.2, 46.005)), "far from every mark")
        XCTAssertNil(bent.spot(Out.p(8, 46.02)), "over the picture's edge")
        let inLine = map((0 ... 4).map { PisteMap.Mark(
            at: Out.p(8 + Double($0) * 0.005, 46 + Double($0) * 0.003),
            x: 100 + Double($0) * 200,
            y: 100 + Double($0) * 150
        ) })
        XCTAssertNil(inLine.pixel(Out.p(8.01, 46.01)), "marks in one line say nothing about the sides")
        XCTAssertNil(inLine.spot(Out.p(8.01, 46.006)))
    }

    /// The bending is worked out once for a map; asked at every fix, it is only looked up.
    func testManyFixesAreQuick() {
        let marks = (0 ..< 200).map { i -> PisteMap.Mark in
            let p = Out.p(7.98 + Double(i % 20) * 0.002, 45.99 + Double(i / 20) * 0.003)
            return .init(at: p, x: affine(p).x + Double(i % 7), y: affine(p).y - Double(i % 5))
        }
        let large = map(marks), started = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        for i in 0 ..< 1000 { XCTAssertNotNil(large.pixel(Out.p(7.99 + Double(i) * 1e-5, 46))) }
        XCTAssertLessThan(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 - started, 5)
        var moved = flat
        for i in moved.marks.indices { moved.marks[i].x += 100 }
        let p = Out.p(8.011, 46.013)
        XCTAssertLessThan(
            off(moved.pixel(p), CGPoint(x: affine(p).x + 100, y: affine(p).y)),
            1e-6,
            "other marks, another bending"
        )
    }

    func testWhichMap() {
        var moved = flat
        moved.url = URL(string: "https://x.ch/moved.jpg")!
        for i in moved.marks.indices { moved.marks[i].at.lon += 0.01 }
        let link = PisteMap(url: URL(string: "https://x.ch/link")!), maps = [
            "x": [flat],
            "z": [link, moved],
            "w": [flat, moved],
            "l": [link]
        ]
        func pick(_ ids: [String], _ lon: Double, _ lat: Double) -> String? {
            PisteMap.pick(
                maps,
                areas: ids,
                at: Out.p(lon, lat)
            ).map { $0.area + ($0.map == moved ? ":moved" : "") }
        }
        XCTAssertEqual(
            pick(["x", "z"], 8.012, 46.005),
            "x",
            "the nearest area that shows you, not a neighbour's picture"
        )
        XCTAssertEqual(pick(["x", "z"], 7.99, 46.005), "x")
        XCTAssertEqual(pick(["w"], 8.012, 46.005), "w:moved", "of two pictures the one with a mark nearest to you")
        XCTAssertEqual(pick(["w"], 8.02, 46.019), "w")
        XCTAssertEqual(pick(["x", "l"], 7.95, 46.005), "x")
        XCTAssertEqual(pick(["x"], 9, 47), "x")
        XCTAssertEqual(pick(["z", "x"], 9, 47), "z")
        XCTAssertEqual(pick(["l", "x"], 9, 47), "l")
        XCTAssertEqual(pick(["l", "x"], 8, 46.005), "x")
        XCTAssertNil(pick([], 8, 46.005))
        XCTAssertNil(pick(["y"], 8, 46.005))
        XCTAssertNil(pick(["y", "l"], 9, 47))
        XCTAssertNil(pick(["y", "x"], 8, 46.005), "a practice lift is not on its big neighbour's painting")
    }

    func testReadsTheFile() throws {
        let marks = "[[8,46,1,1],[8.1,46,9,1],[8,46.1,1,9],[8.1,46.1,9,9]]"
        let maps = try PisteMap
            .parse(
                Data(#"{"a":{"url":"https://x.ch/a.jpg","w":10,"h":10,"p":\#(marks)},"b":[{"url":"https://x.ch/b"},{"url":"http://x.ch/c"}],"c":{"url":"javascript:alert(1)"},"d":{"url":"https://x.ch/d.jpg","w":-1,"h":10,"p":\#(marks)}}"#
                    .utf8)
            )
        XCTAssertEqual(maps.keys.sorted(), ["a", "b", "d"])
        XCTAssertTrue(maps["a"]?[0].isPicture == true && maps["b"]?.count == 1 && maps["b"]?[0].isPicture == false)
        XCTAssertFalse(maps["d"]?[0].isPicture ?? true, "a size that is none: only its link")
    }
}

/// LiftRadar's lifts and waits.
final class OutdoorsLiftBusynessTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let theirs = [
        LiftRadar.Lift(name: "P1 • Zermatt - Furi (Matterhorn-Express)", type: "gondola", status: "open"),
        .init(name: "O1 • Zermatt - Furi (Pendelbahn)", type: "cable_car", status: "open"),
        .init(name: "U1 • Furgg - Sandiger Boden", type: "chairlift", status: "closed"),
        .init(name: "3S • Matterhorn Glacier Ride II", type: "gondola", status: "open")
    ]
    private func lift(_ name: String?, _ kind: String) -> SportLift {
        Out.lift(
            name,
            kind,
            [Out.p(7.75, 46), Out.p(7.76, 46.01)]
        )
    }
    private func date(_ s: String) -> Date {
        LiftRadar.date(s)!
    }

    func testMatchesTheLiftsByName() {
        XCTAssertEqual(
            LiftRadar.match(
                [
                    lift("Zermatt - Furi", "gondola"),
                    lift("Zermatt - Furi", "cable_car"),
                    lift("Furgg - Sandiger Boden", "chair_lift"),
                    lift("Matterhorn Glacier Ride II", "gondola"),
                    lift("Furi - Trockener Steg", "gondola"),
                    lift(nil, "chair_lift")
                ],
                theirs
            ),
            [0, 1, 2, 3, nil, nil]
        )
        XCTAssertEqual(LiftRadar.match([lift("Matterhorn-Express", "gondola")], theirs), [0])
        for (ours, name, same) in [
            ("Plateau Rosa 3", "X4 • Plateau Rosa 1", false),
            ("Plateau Rosa 3", "X4 • Plateau Rosa 3", true),
            ("Matterhorn Glacier Ride I", "3S • Matterhorn Glacier Ride II", false),
            ("Bambino II", "B • Bambino 02", true),
            ("Bambino II", "B • Bambino Ⅰ", false),
            ("Matterhorn Glacier Ride", "3S • Matterhorn Glacier Ride II", true)
        ] {
            XCTAssertEqual(
                LiftRadar.match([lift(ours, "gondola")], [.init(name: name, type: "gondola", status: "open")]),
                [same ? 0 : nil],
                "\(ours), \(name)"
            )
        }
        XCTAssertEqual(
            LiftRadar.match([lift("Skilift Oberdorf", "platter")], [.init(
                name: "F • Zauberteppich Oberdorf",
                type: "carpet",
                status: "open"
            )]),
            [nil]
        )
        let name = "Furgg - Sandiger Boden"
        XCTAssertEqual(
            LiftRadar.match(
                [
                    Out.lift(name, "chair_lift", [Out.p(7.7, 46.02), Out.p(7.7, 46.03)], goesOn: true),
                    Out.lift(name, "chair_lift", [Out.p(7.7, 46.01), Out.p(7.7, 46.02)], goesOn: true),
                    Out.lift(name, "chair_lift", [Out.p(7.7, 46), Out.p(7.7, 46.01)])
                ],
                theirs
            ),
            [2, 2, 2],
            "the pieces of one lift"
        )
    }

    /// LiftRadar names a gondola by its ends, with its own name behind; the map by that one only.
    func testMatchesALiftByItsOwnNameBesideTheOneOfItsEnds() {
        func up(_ name: String, _ kind: String, _ lon: Double, _ top: Double = 46.03) -> SportLift {
            Out.lift(
                name,
                kind,
                [Out.p(lon, 46), Out.p(lon, top)]
            )
        }
        let cable = up("Zermatt - Furi", "cable_car", 7.75), express = up("Matterhorn Express 1", "gondola", 7.751)
        XCTAssertEqual(LiftRadar.match([cable, express], theirs), [1, 0])
        XCTAssertEqual(LiftRadar.match([express, cable], theirs), [0, 1])
        XCTAssertEqual(
            LiftRadar.match([cable, up("Matterhorn Express 2", "gondola", 7.8)], theirs),
            [1, nil],
            "elsewhere"
        )
        XCTAssertEqual(
            LiftRadar.match([cable, up("Matterhorn Express 1", "gondola", 7.751, 46.05)], theirs),
            [1, nil],
            "it goes further"
        )
        XCTAssertEqual(LiftRadar.match([cable, up("Matterhorn Express 1", "chair_lift", 7.751)], theirs), [1, nil])
        XCTAssertEqual(LiftRadar.match([express], theirs), [nil], "nothing says that it goes to Furi")
    }

    func testTheResortsOfAnArea() {
        func resort(_ id: String, _ lat: Double, _ lon: Double, area: String? = nil,
                    country: String = "ch") -> LiftRadar.Resort
        {
            .init(
                id: id,
                country: country,
                at: Out.p(lon, lat),
                area: area
            )
        }
        let all = [
            resort("adelboden", 46.49, 7.56, area: "adelboden-lenk"),
            resort("zermatt", 46.02, 7.75),
            resort("saas-fee", 46.11, 7.93),
            resort("cervinia", 45.94, 7.63, country: "it"),
            resort("near", 45.99, 7.85)
        ]
        XCTAssertEqual(LiftRadar.resorts(of: "adelboden-lenk", SportBox(0, 0, 1, 1), in: all).map(\.id), ["adelboden"])
        XCTAssertEqual(
            LiftRadar.resorts(of: "zermatt", SportBox(7.65, 45.93, 7.84, 46.03), in: all).map(\.id),
            ["zermatt", "near"]
        )
    }

    func testHowLongAnAnswerIsKept() {
        let noon = date("2026-12-12T11:00:00Z")
        XCTAssertEqual(LiftRadar.keepUntil(noon, [date("2026-12-12T09:40:00+01:00")]), noon + 3600)
        XCTAssertEqual(
            LiftRadar.keepUntil(noon, [date("2026-12-12T09:40:00+01:00"), date("2026-12-11T23:30:00Z")]),
            date("2026-12-12T11:30:00Z")
        )
        XCTAssertEqual(LiftRadar.keepUntil(noon, []), noon + 3600)
        XCTAssertEqual(LiftRadar.keepUntil(noon, nil), noon + 300)
        XCTAssertTrue(LiftRadar.isFresh(date("2026-12-12T09:40:00+01:00"), now: noon))
        XCTAssertFalse(LiftRadar.isFresh(date("2026-12-11T13:40:00+01:00"), now: noon))
        XCTAssertNil(LiftRadar.date("soon"))
        XCTAssertNotNil(LiftRadar.date("2026-12-23T09:41:05.093871+01:00"))
    }

    func testWaits() {
        func wait(_ iso: String, _ kind: String = "gondola") -> Int {
            LiftRadar.wait(kind, at: date(iso))
        }
        func tuesday(_ hm: String, _ kind: String = "gondola") -> Int {
            wait("2027-01-12T\(hm):00Z", kind)
        }
        XCTAssertEqual([tuesday("06:00"), tuesday("17:00")], [0, 0])
        XCTAssertGreaterThan(wait("2027-01-16T08:30:00Z"), tuesday("08:30"), "Saturday")
        XCTAssertGreaterThan(tuesday("08:30"), tuesday("11:30"))
        XCTAssertGreaterThan(tuesday("08:30"), tuesday("08:30", "drag_lift"))
        XCTAssertLessThanOrEqual(wait("2027-02-13T08:30:00Z", "cable_car"), 25)
        let l = [lift("A", "gondola"), lift("B", "gondola")]
        XCTAssertEqual(
            ["06:00", "08:30", "21:30"].map { LiftRadar.waits(l, nil, at: date("2027-01-12T\($0):00Z"))[0] },
            [120, Double(tuesday("08:30")) * 60, 120],
            "the usual wait at night, not none"
        )
        XCTAssertEqual(
            LiftRadar.waits(l, .init(open: [true, false], updated: .now), at: date("2027-01-12T06:00:00Z")),
            [120, .infinity]
        )
    }

    func testReadsItsFilesAndAsksNoOneElse() throws {
        let r = try LiftRadar
            .resorts(
                Data(#"{"resorts":[{"id":"a b","country":"ch","location":{"lat":46,"lon":7},"linked_area":null},{"id":5},null]}"#
                    .utf8)
            )
        XCTAssertEqual(r.map(\.id), ["a b"])
        XCTAssertEqual(LiftRadar.url(r[0]).absoluteString, "https://liftradar.eu/json/ch/a%20b.json")
        XCTAssertTrue(LiftRadar.isOwn(LiftRadar.url(.init(id: "../../x", country: "ch", at: Out.p(0, 0), area: nil))))
        XCTAssertEqual(
            try LiftRadar.details(Data(#"{"details":"/json/ch/x/lifts.json"}"#.utf8))?.absoluteString,
            "https://liftradar.eu/json/ch/x/lifts.json"
        )
        for other in [
            "https://evil.example/x.json",
            "http://liftradar.eu/x",
            "//evil.example/x",
            "https://liftradar.eu@evil.example/"
        ] {
            XCTAssertNil(try LiftRadar.details(Data("{\"details\":\"\(other)\"}".utf8)), other)
        }
        let report = try XCTUnwrap(LiftRadar
            .report(
                Data(#"{"updated_at":"2026-12-12T09:40:00+01:00","lifts":[{"name":"U1 • Furgg - Sandiger Boden","type":"chairlift","status":"closed"},{"type":"x"}]}"#
                    .utf8)
            ))
        let ours = [lift("Furgg - Sandiger Boden", "chair_lift"), lift("Other", "gondola")],
            noon = date("2026-12-12T11:00:00Z")
        XCTAssertEqual(
            LiftRadar.status(ours, [report], now: noon),
            .init(
                open: [false, nil],
                at: [date("2026-12-12T09:40:00+01:00"), nil],
                updated: date("2026-12-12T09:40:00+01:00")
            )
        )
        XCTAssertNil(LiftRadar.status(ours, [report], now: noon + 86400), "too old")
    }

    /// Davos, Klosters and Engelberg do not say when: LiftRadar says when it read them.
    func testAReportWithoutATimeOfItsOwn() throws {
        let noon = date("2026-12-12T11:00:00Z"), read = date("2026-12-12T09:41:00+01:00"), ours = [
            lift("Jakobshorn", "cable_car"),
            lift("Other", "gondola")
        ]
        func report(_ times: String) throws -> LiftRadar.Report? {
            try LiftRadar
                .report(Data(#"{\#(times)"lifts":[{"name":"Jakobshorn","type":"cable_car","status":"open"}]}"#.utf8))
        }
        let own = try XCTUnwrap(report(#""updated_at":null,"fetched_at":"2026-12-12T09:41:00+01:00","#))
        let s = try XCTUnwrap(LiftRadar.status(ours, [own], now: noon))
        XCTAssertEqual(s.open, [true, nil])
        XCTAssertEqual(
            LiftRadar.line(ours[0], open: true, updated: s.time(ofLift: 0), now: noon).source,
            "infosnow via LiftRadar · read 09:41"
        )
        // beside a resort that says so, each lift has its own
        let other = LiftRadar.Report(
            updated: read - 3600,
            lifts: [.init(name: "Other", type: "gondola", status: "closed")]
        ), both = try XCTUnwrap(LiftRadar.status(ours, [own, other], now: noon))
        XCTAssertEqual(
            [both.time(ofLift: 0), both.time(ofLift: 1), both.time(both.updated)],
            [.init(at: read, isRead: true), .init(at: read - 3600), .init(at: read - 3600)]
        )
        XCTAssertEqual(
            try report(#""updated_at":"2026-12-12T09:00:00+01:00","fetched_at":"2026-12-12T09:41:00+01:00","#)?.isRead,
            false
        )
        XCTAssertNil(try report(""), "no time at all")
    }

    func testTheLineOfALift() {
        let at = date("2027-01-12T08:30:00Z"), night = date("2027-01-12T21:30:00Z"), m = LiftRadar.wait(
            "gondola",
            at: at
        ), l = lift("A", "gondola")
        func line(_ open: Bool?, _ now: Date, _ l: SportLift) -> [String?] {
            let x = LiftRadar.line(
                l,
                open: open,
                updated: .init(at: at - 600),
                now: now
            ); return [x.text, x.source]
        }
        XCTAssertEqual(line(true, at, l), ["Open · about \(m) min wait (estimate)", "infosnow via LiftRadar · 09:20"])
        XCTAssertEqual(line(nil, at, l), ["About \(m) min wait (estimate)", nil])
        XCTAssertEqual(line(false, at, l)[0], "Closed")
        XCTAssertEqual(line(true, night, l)[0], "Open")
        XCTAssertEqual(line(nil, night, l)[0], "Outside the usual opening hours")
        XCTAssertEqual(LiftRadar.asOf(at, now: at + 86400), "12 Jan, 09:30")
    }
}

/// The words of ways and paces.
final class OutdoorsTextTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testWays() {
        let path = [Out.p(8, 46), Out.p(8, 46.01)]
        let r = SportRoute(seconds: 3900, metres: 4200, up: 352, down: 118, legs: [
            SportLeg(kind: .walk, name: "", metres: 60, seconds: 60, path: path),
            SportLeg(kind: .lift, name: "", liftKind: "platter", metres: 900, seconds: 420, path: path),
            SportLeg(kind: .way, name: "12", grade: 2, metres: 900, seconds: 240, up: 14, path: path),
            SportLeg(kind: .walk, name: "", metres: 120, seconds: 120, path: path)
        ], hardest: 2)
        XCTAssertEqual(
            SportText.steps(r, .ski).map { [$0.title, $0.what, $0.detail] },
            [["Button lift", "Button lift", "7 min"], ["12", "Red run", "4 min"], ["On foot", "On foot", "2 min"]]
        )
        XCTAssertEqual(
            SportText.steps(r, .mtb).map { [$0.title, $0.what, $0.detail] },
            [
                ["Mountain lift", "Mountain lift", "7 min"],
                ["12", "S2 trail", "↑14 m · 4 min"],
                ["On foot", "On foot", "2 min"]
            ]
        )
        XCTAssertEqual(SportText.label(r, .ski), "With red · 1 mountain lift")
        XCTAssertEqual(SportText.label(r, .mtb), "Up to S2 · 1 mountain lift")
        XCTAssertEqual(SportText.summary(r), "4.2 km · 352 m up · 118 m down · hardest S2 · 1 mountain lift")
        XCTAssertEqual(
            SportText.label(SportRoute(seconds: 60, metres: 60, legs: [r.legs[0]], hardest: 1), .ski),
            "On foot"
        )
        XCTAssertEqual(
            SportText.label(SportRoute(seconds: 60, metres: 60, legs: [r.legs[1]], hardest: 1), .ski),
            "By lift"
        )
        XCTAssertEqual([10, 90, 3900].map(SportText.minutes), ["1 min", "2 min", "1 h 05 min"])
        XCTAssertEqual([20, 940, 960].map(SportText.distance), ["0 m", "950 m", "1.0 km"])
        XCTAssertEqual(SportText.liftTop(Out.lift(nil, "chair_lift", path), .mtb), "Chair lift, top")
    }

    func testMessages() {
        XCTAssertEqual(
            Sport.ski.howToStart(area: "Zermatt"),
            "You are not in Zermatt. Tap a lift or a restaurant there and choose Start, or hold a spot on its slopes."
        )
        XCTAssertEqual(
            Sport.mtb.howToStart(area: nil),
            "Turn on your location, or tap a lift or a place and choose Start, or hold a spot near a trail."
        )
        XCTAssertEqual(
            Sport.mtb.noWay(from: "Furi, top", picked: true),
            "No way there by bike from Furi, top. Close this to ride from where you are."
        )
        XCTAssertEqual(
            Sport.ski.noWayOnTrip(from: "your position", liftStates: true),
            "No runs or open lifts lead there from your position."
        )
        XCTAssertEqual(
            Sport.ski.startPicked("Furi, top"),
            "Start: Furi, top. Now tap a restaurant or a lift, or hold a spot on the slopes."
        )
    }

    func testStats() throws {
        let h = SportHistory(
            .ski,
            days: [
                "2026-12-11": ["advanced": SportTally(s: 100, m: 1000, top: 50)],
                "2026-12-12": [
                    "expert": SportTally(s: 100, m: 500, top: 40),
                    "easy": SportTally(s: 700, m: 7000, top: 45)
                ]
            ]
        )
        let s = try XCTUnwrap(SportStats(h))
        XCTAssertEqual(s.lastDay, "2026-12-12")
        XCTAssertEqual(s.rows.map(\.name), ["Blue run", "Black run"])
        XCTAssertEqual(s.rows[1].all, .init(main: "27 km/h", small: "top 50"), "both black runs are one row")
        XCTAssertEqual(s.rows[1].lastDay, .init(main: "18 km/h", small: "top 40"))
        XCTAssertEqual(SportPace.measured(h)?.label(.ski), "Mine, 36 km/h measured")
        let b = SportHistory(
            .mtb,
            days: [
                "2026-12-11": ["up1:+10": SportTally(s: 600, m: 1000, dz: 100, top: 9)],
                "2026-12-12": ["down2:-10": SportTally(s: 700, m: 3500, dz: -350, top: 30)]
            ]
        )
        let t = try XCTUnwrap(SportStats(b))
        XCTAssertEqual(t.rows.map(\.name), ["S2", "Climbing"])
        XCTAssertEqual(t.rows[1].all, .init(main: "600 m/h", small: "100 m up"))
        XCTAssertNil(t.rows[1].lastDay)
        XCTAssertNil(SportStats(SportHistory(.mtb)))
        XCTAssertEqual(SportPace.standard(.mtb).label(.mtb), "Steady, 16 km/h on the flat, 600 m an hour up")
    }
}
