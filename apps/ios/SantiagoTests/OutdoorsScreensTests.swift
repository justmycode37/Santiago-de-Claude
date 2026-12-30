// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// What the outdoor screens and their map layers show: figures, names, signs, files.
final class OutdoorsScreensTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let a = Out.p(8, 46), b = Out.p(8, 46.01), c = Out.p(8, 46.02)

    func testTheMiddleOfALine() {
        // a kilometre and a bit up, then as far again: half way is the bend
        XCTAssertEqual(SportGeo.middle([a, b, c]).lat, 46.01, accuracy: 1e-6)
        XCTAssertEqual(SportGeo.middle([a, c]).lat, 46.01, accuracy: 1e-6)
        XCTAssertEqual(SportGeo.middle([a]), a)
        XCTAssertEqual(SportGeo.middle([a, a]).lat, 46, accuracy: 1e-9)
    }

    func testRunsAreGatheredByDifficulty() {
        let area = Out.area(ways: [
            Out.run("Black", .advanced, [a, b]),
            Out.run(nil, nil, [a, b]),
            Out.run("Blue", .easy, [a, b]),
            Out.run("Blue 2", .easy, [b, c])
        ])
        let parts = SportMapParts(area)
        XCTAssertEqual(
            parts.ways.map(\.grade),
            [nil, SkiGrade.easy.rawValue, SkiGrade.advanced.rawValue],
            "the harder one on top"
        )
        XCTAssertEqual(parts.ways.map(\.lines.count), [1, 2, 1])
    }

    func testANameIsNotWrittenTwiceSideBySide() {
        let near = [Out.p(8.001, 46), Out.p(8.001, 46.009)], far = [Out.p(8, 46.1), Out.p(8, 46.11)]
        let area = Out.area(lifts: [Out.lift("Furi", "gondola", [a, c]), Out.lift(nil, "t-bar", [a, b])],
                            ways: [Out.run("7", .easy, [a, b]), Out.run("7", .easy, near), Out.run("7", .easy, far)])
        let names = SportMapParts(area).names
        XCTAssertEqual(names.map(\.text).filter { $0 == "7" }.count, 2)
        XCTAssertEqual(names.first?.text, "Furi", "the longest first")
        XCTAssertEqual(names.count, 3, "nothing without a name")
    }

    /// The streets and farm tracks of a bike area are apart from its trails, and have no names on the map.
    func testRoadsAreNotTrails() {
        let line = [(8.0, 46.0, 800.0), (8.0, 46.01, 900.0)]
        func isRoad(_ name: String?, _ kind: String, grade: Int? = nil) -> Bool {
            Out.trail(
                name,
                kind,
                line,
                grade: grade
            ).isRoad
        }
        XCTAssertTrue(isRoad("Dorfstrasse", "residential") && isRoad(nil, "track") && isRoad("Wengiboden", "footway"))
        XCTAssertFalse(isRoad(nil, "path") || isRoad("Grütsch-Trail", "path") || isRoad(nil, "track", grade: 0))
        XCTAssertFalse(
            isRoad("Flowtrail Weissenstein", "cycleway") || isRoad("DOWNHILL Haldi", "track"),
            "the name says so"
        )
        XCTAssertFalse(Out.run(nil, nil, [a, b]).isRoad, "a run without a grade is a run")

        let parts = SportMapParts(Out.area(ways: [
            Out.trail("Dorfstrasse", "residential", line),
            Out.trail("Grütsch-Trail", "path", line),
            Out.trail(nil, "track", line, grade: 1)
        ]))
        XCTAssertEqual(parts.roads.count, 1)
        XCTAssertEqual(parts.ways.map(\.grade), [nil, 1])
        XCTAssertEqual(parts.names.map(\.text), ["Grütsch-Trail"])
    }

    /// Grindelwald and Wengen have the trails between them both: each is drawn once, by the first of the two.
    func testWhatTwoAreasShareIsDrawnOnce() {
        let shared = Out.run("Shared", .easy, [a, b]), own = Out.run("Own", .easy, [b, c]), black = Out.run(
            "Black",
            .advanced,
            [a, c]
        )
        let one = SportMapParts(Out.area("one", ways: [shared, black])), two = SportMapParts(Out.area(
            "two",
            ways: [shared, own]
        )), three = SportMapParts(Out.area("three", ways: [black]))
        let parts = SportMapParts.apart([one, two, three])
        XCTAssertEqual(parts.map { $0.ways.map(\.lines.count) }, [[1, 1], [1], []])
        XCTAssertEqual(parts.map { Set($0.names.map(\.text)) }, [["Shared", "Black"], ["Own"], []])
        XCTAssertEqual(
            SportMapParts.apart([two, one])[0].ways.map(\.lines.count),
            [2],
            "the first one has all of its own"
        )
    }

    /// A journey is louder than the runs under it, unless one of the areas is open.
    func testRunsAreQuietUnderAJourney() {
        func look(way: Bool = false, journey: Bool = false, open: Bool = false) -> SportMapLook {
            SportMapLook(
                hasWay: way,
                hasJourney: journey,
                isOpen: open
            )
        }
        XCTAssertEqual(look(), .full)
        XCTAssertEqual(look(journey: true), .underJourney)
        XCTAssertEqual(look(journey: true, open: true), .full)
        XCTAssertEqual(look(way: true, journey: true, open: true), .underWay)
        XCTAssertEqual(look(journey: true).lines, 1 / 3, accuracy: 0.05)
        XCTAssertFalse(look(journey: true).hasNames)
        XCTAssertTrue(look().hasNames && look().lines == 1 && look().areaSigns == 1 && look().placeSigns == 1)
    }

    func testSignsKeepTheirDistance() {
        func info(_ id: String, _ lon: Double, _ size: Double) -> SportAreaInfo {
            SportAreaInfo(
                id: id,
                name: id,
                box: SportBox(lon - size, 46 - size, lon + size, 46 + size)
            )
        }
        let areas = [info("small", 8.02, 0.01), info("large", 8, 0.05), info("away", 9, 0.01)]
        XCTAssertEqual(SportAreas.signs(areas, zoom: 8).map(\.id), ["large", "away"])
        XCTAssertEqual(Set(SportAreas.signs(areas, zoom: 13).map(\.id)), ["large", "small", "away"])
        XCTAssertEqual(SportAreas.signs(areas.reversed(), zoom: 8).map(\.id), ["large", "away"], "in any order")
    }

    func testAnAreaInFigures() {
        let area = Out.area(ways: [
            Out.run(nil, nil, [a, b]),
            Out.run("1", .advanced, [a, b]),
            Out.run("2", .expert, [a, b]),
            Out.run("3", .easy, [a, c])
        ])
        let f = SportAreaFigures(area, .ski)
        XCTAssertEqual(f.rows.map(\.name), ["Blue run", "Black run", "Other runs"])
        XCTAssertEqual(
            SportAreaFigures(Out.area(ways: [Out.run(nil, nil, [a, b])]), .ski).rows.map(\.name),
            ["Run"],
            "on its own"
        )
        XCTAssertEqual(f.rows[1].km, 2.22, accuracy: 0.02)
        XCTAssertEqual(f.km, 5.56, accuracy: 0.03)
        XCTAssertEqual(SportText.kilometres(0.4), "Under 1 km")
        XCTAssertEqual(SportText.kilometres(f.km), "6 km")
        XCTAssertTrue(SportAreaFigures(Out.area(), .mtb).rows.isEmpty)
    }

    /// The card counts the trails that the map draws, not the streets and farm tracks beside them.
    func testRoadsAreNotInTheFigures() {
        let line = [(8.0, 46.0, 800.0), (8.0, 46.01, 900.0)], road = Out.trail("Dorfstrasse", "residential", line)
        let area = Out.area(ways: [
            road,
            Out.trail(nil, "track", line),
            Out.trail("Grütsch-Trail", "path", line),
            Out.trail(nil, "track", line, grade: 1)
        ])
        let f = SportAreaFigures(area, .mtb), drawn = SportMapParts(area).ways
        XCTAssertEqual(f.rows.map(\.grade), [1, nil])
        XCTAssertEqual(f.rows.last?.name, "Other trails")
        XCTAssertEqual(f.km, 2.22, accuracy: 0.02)
        XCTAssertEqual(drawn.reduce(0) { $0 + $1.lines.count }, 2, "the same ones")
        XCTAssertTrue(SportAreaFigures(Out.area(ways: [road]), .mtb).rows.isEmpty, "no trails at all")
    }

    func testTheLiftsAreListedOnceAndByName() {
        let area = Out.area(lifts: [
            Out.lift("Sektion 10", "chair_lift", [a, b]),
            Out.lift("Sektion 2", "gondola", [a, b]),
            Out.lift(nil, "t-bar", [a, b]),
            Out.lift("Sektion 2", "gondola", [b, c], goesOn: true)
        ])
        let rows = SportLiftRow.rows(area, .ski)
        XCTAssertEqual(rows.map(\.name), ["Sektion 2", "Sektion 10", "T-bar"])
        XCTAssertEqual(rows.map(\.index), [1, 0, 2])
        XCTAssertEqual(rows.map(\.kind), ["Gondola", "Chair lift", nil])
    }

    func testTheSeason() throws {
        func at(_ s: String) throws -> Date {
            try Date(s, strategy: .iso8601)
        }
        XCTAssertEqual(SportText.season(try at("2026-12-08T11:00:00Z")), "Lifts usually run until 16:30.")
        XCTAssertEqual(
            SportText.season(try at("2026-12-08T18:00:00Z")),
            "Lifts are usually closed now. They run from 08:30 to 16:30."
        )
        XCTAssertEqual(
            SportText.season(try at("2026-07-08T11:00:00Z")),
            "The ski season is usually from December to April."
        )
    }

    // MARK: Lift states

    @MainActor func testHowManyLiftsAreOpen() async throws {
        let suite = "outdoor-screens-tests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let answers = [
            "json/index.json": #"{"resorts":[{"id":"r1","country":"ch","location":{"lat":46.01,"lon":8.0}}]}"#,
            "json/ch/r1.json": #"{"details":"details/r1.json"}"#,
            "details/r1.json": #"{"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi","type":"gondola","status":"closed"},{"name":"Gant","type":"gondola","status":"open"}]}"#,
        ]
        let noon = try Date("2026-12-08T11:00:00Z", strategy: .iso8601)
        let states = LiftStates(defaults: defaults, now: { noon }) { url in
            Data(try XCTUnwrap(answers[String(url.absoluteString.dropFirst(LiftRadar.home.absoluteString.count))]).utf8)
        }
        let area = Out.area(lifts: [
            Out.lift("Furi", "gondola", [a, b]),
            Out.lift("Gant", "gondola", [b, c]),
            Out.lift("Other", "chair_lift", [a, c])
        ])
        XCTAssertNil(states.summary(area), "off: nothing is said")
        states.isOn = true
        XCTAssertFalse(states.answered.contains(area.id))
        await states.status(of: area)
        XCTAssertTrue(states.answered.contains(area.id))
        XCTAssertEqual(states.summary(area)?.text, "1 of 2 reported lifts open")
        XCTAssertEqual(states.isOpen(area.id, 0), false)
        XCTAssertEqual(states.isOpen(area.id, 1), true)
        XCTAssertNil(states.isOpen(area.id, 2))
        states.isOn = false
        XCTAssertTrue(states.answered.isEmpty)
    }

    // MARK: GPX export

    func testAHikeGoesOutAndComesBack() throws {
        let hike = Hike(
            id: "g:1",
            name: "Weg <3> & mehr",
            stretch: "Trub – Napf",
            points: [HikePoint(8, 46.5, 800), HikePoint(8.01, 46.51, 912.26), HikePoint(8.02, 46.52, nil)]
        )
        let file = GpxFile(hike)
        XCTAssertTrue(file.text.hasPrefix("<?xml"))
        XCTAssertTrue(file.text.contains("Weg &lt;3&gt; &amp; mehr (Trub - Napf)"))
        let back = try XCTUnwrap(Hike(gpx: Data(file.text.utf8), fileName: file.name, id: "2"))
        XCTAssertEqual(back.name, hike.name)
        XCTAssertEqual(back.points.map(\.at), hike.points.map(\.at))
        XCTAssertEqual(back.points.map(\.height), [800, 912.3, nil])
    }

    func testAHikeInPartsStaysAsLong() throws {
        func part(_ n: Int,
                  _ lat: Double) -> [HikePoint]
        {
            (0 ..< n).map { HikePoint(8, lat + Double($0) * 1e-4, 500) }
        }
        func gpx(_ parts: [[HikePoint]]) -> Data {
            Data(("<gpx><trk>" + parts
                    .map {
                        "<trkseg>" + $0.map { "<trkpt lat=\"\($0.at.lat)\" lon=\"\($0.at.lon)\"/>" }.joined() + "</trkseg>"
                    }
                    .joined() + "</trk></gpx>").utf8)
        }
        // whole, and one so long that it is thinned (a part of two points goes)
        for parts in [
            [part(20, 47), part(2, 47.1), part(1, 47.15), part(30, 47.2)],
            [part(3000, 47), part(2, 47.5), part(3000, 47.6)]
        ] {
            let hike = try XCTUnwrap(Hike(gpx: gpx(parts), fileName: "a.gpx", id: "1"))
            XCTAssertEqual(hike.km, parts.map { Hike.km($0) }.reduce(0, +), accuracy: 0.05)
            for h in [hike, hike.reversed] {
                let file = GpxFile(h)
                XCTAssertEqual(file.text.components(separatedBy: "<trkseg>").count - 1, h.starts.count + 1)
                let back = try XCTUnwrap(Hike(gpx: Data(file.text.utf8), fileName: file.name, id: "1"))
                XCTAssertEqual(back.points.map(\.at), h.points.map(\.at))
                XCTAssertEqual(back.starts, h.starts)
                XCTAssertEqual(back.km, h.km, accuracy: 0.05)
                XCTAssertEqual(Hike.list(try JSONEncoder().encode([h])).hikes, [h])
            }
            XCTAssertEqual(hike.reversed.reversed, hike)
        }
        XCTAssertEqual(
            try XCTUnwrap(Hike(gpx: gpx([part(20, 47), part(1, 47.15), part(30, 47.2)]), fileName: "a", id: "1"))
                .starts,
            [20, 21]
        )
    }

    /// Kept before the app wrote where a part begins, or damaged: one line, as it was.
    func testAnOldHikeHasOnePart() throws {
        for starts in ["", #","starts":[0]"#, #","starts":[2,1]"#, #","starts":[3]"#] {
            let old = #"[{"id":"g:1","name":"A","stretch":"","gapKm":1.5,"points":[[8,47],[8,47.1],[8,47.2]]\#(starts)}]"#
            let hike = try XCTUnwrap(Hike.list(Data(old.utf8)).hikes.first)
            XCTAssertEqual(hike.gapKm, 1.5)
            XCTAssertEqual(hike.parts.map(\.count), [3])
        }
    }

    func testNoControlCharacterBreaksTheFile() {
        XCTAssertEqual(GpxFile.escaped("a\u{0}\u{8}b\nc"), "abc")
    }

    func testAFileName() {
        XCTAssertEqual(GpxFile.fileName("Weg 3: Bern/Thun"), "Weg 3 Bern Thun.gpx")
        XCTAssertFalse(GpxFile.fileName("../../etc").contains("/"))
        XCTAssertFalse(GpxFile.fileName("..").hasPrefix("."))
        XCTAssertEqual(GpxFile.fileName("???"), "Hike.gpx")
        XCTAssertLessThanOrEqual(GpxFile.fileName(String(repeating: "x", count: 500)).count, 64)
    }

    // MARK: Services

    func testAnyAnswerThatIsNoFailureCounts() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org"))
        func isOK(_ code: Int) -> Bool {
            HTTPURLResponse(
                url: url,
                statusCode: code,
                httpVersion: nil,
                headerFields: nil
            )?.isOK == true
        }
        XCTAssertTrue(isOK(200))
        XCTAssertTrue(isOK(203), "swisstopo's heights")
        for code in [304, 404, 500] { XCTAssertFalse(isOK(code)) }
        XCTAssertFalse(URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil).isOK)
    }

    // MARK: Search

    func testHikesAreACategoryWhileTheAddonIsOn() {
        XCTAssertEqual(SearchCategories.forText("wandern", hiking: true)?.key, "hikes")
        XCTAssertNotEqual(SearchCategories.forText("wandern")?.key, "hikes")
        XCTAssertTrue(SearchCategories.forYou(newcomer: false, hiking: true).nearby.contains { $0.opensHikes })
        XCTAssertFalse(SearchCategories.forYou(newcomer: false).nearby.contains { $0.opensHikes })
    }

    func testSkiDayIsACategoryWhileTheAddonIsOn() {
        for text in [
            "ski day",
            "Ski",
            "Skitag",
            "skigebiet",
            "Journée de ski",
            "journee de ski",
            "domaine skiable",
            "Giornata sugli sci",
            "sciare"
        ] {
            XCTAssertEqual(SearchCategories.forText(text, hiking: true, skiing: true)?.key, "skiday", text)
            XCTAssertNotEqual(SearchCategories.forText(text, hiking: true)?.key, "skiday", text)
        }
        for text in ["Skilift", "Station", "Journal", "Science"] { XCTAssertNotEqual(
            SearchCategories.forText(text, skiing: true)?.key,
            "skiday",
            text
        ) }
        XCTAssertTrue(SearchCategories.forYou(newcomer: false, skiing: true).nearby.contains { $0.opensSkiDay })
        XCTAssertFalse(SearchCategories.forYou(newcomer: false, hiking: true).nearby.contains { $0.opensSkiDay })
        XCTAssertEqual(SearchCategories.fromHistory(.init(key: "skiday", label: "Ski day"))?.opensSkiDay, true)
    }
}
