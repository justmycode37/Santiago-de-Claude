// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// GPX files, against the web's cases (apps/web/tests/test_extensions.mts).
final class OutdoorsGpxTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let two = #"<trkpt lat="47" lon="8"/><trkpt lat="47.01" lon="8.01"/>"#
    private func gpx(_ body: String) -> Gpx? {
        Gpx(text: "<gpx>\(body)</gpx>")
    }

    /// The time this thread had of the processor, not the clock's: a busy Mac does not make the reading slower.
    private func now() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
    }

    func testANameThatNeverEndsIsQuick() {
        let two = #"<trkpt lat="47" lon="8"/><trkpt lat="47.1" lon="8.1"/>"#
        let started = now()
        for piece in ["<name>", "<link ", "<link>", "<author><name>", "</link ", "<name ", "&#", "(", " - ", " "] {
            let many = String(repeating: piece, count: 20_000 / piece.count)
            _ = Gpx(text: "<gpx><trk>\(many)<trkseg>\(two)</trkseg></trk></gpx>")
            _ = HikeRow.split("A (b - c\(many)d)")
        }
        XCTAssertLessThan(now() - started, 3)
        XCTAssertEqual(
            Gpx(
                text: "<gpx><trk><link href=\"x\"><text>no</text></link ><author/><extensions><name>no</name></extensions><name>Yes</name ><trkseg>\(two)</trkseg></trk></gpx>"
            )?
                .name,
            "Yes"
        )
        XCTAssertEqual(HikeRow.split("N (A  -  B - C-D - )").stretch, "A – B – C-D – ")
    }

    func testTracksAndRoutes() throws {
        let t = try XCTUnwrap(
            Gpx(text: "<?xml version=\"1.0\"?><gpx><metadata><name>File</name></metadata><trk><name>Gurten &amp; back</name>"
                + "<trkseg><trkpt lat=\"46.919\" lon=\"7.439\"><ele>560.5</ele></trkpt><trkpt lon='7.440' lat='46.920'/></trkseg>"
                +
                "<trkseg><trkpt lat=\"46.921\" lon=\"7.441\"><ele>600</ele><time>x</time></trkpt></trkseg></trk></gpx>")
        )
        XCTAssertEqual(t.name, "Gurten & back")
        XCTAssertEqual(t.points.map(\.height), [560.5, nil, 600])
        XCTAssertEqual(t.points[1].at, Out.p(7.44, 46.92))
        let r =
            try XCTUnwrap(
                gpx(
                    #"<metadata><name><![CDATA[Rundweg]]></name></metadata><rte><rtept lat="47" lon="8"/><rtept lat="47.01" lon="8.01"/></rte>"#
                )
            )
        XCTAssertEqual(r.name, "Rundweg")
        XCTAssertEqual(r.points.count, 2)
        XCTAssertEqual(
            gpx(
                #"<trk><name>Rec</name><trkseg/></trk><rte><name>Plan</name><rtept lat="47" lon="8"/><rtept lat="47.1" lon="8.1"/></rte>"#
            )?
                .name,
            "Plan"
        )
        for none in [#"<wpt lat="47" lon="8"/>"#, #"<trkpt lat="91" lon="8"/><trkpt lat="x" lon="8"/>"#, ""] {
            XCTAssertNil(gpx(none))
        }
        XCTAssertNil(Gpx(text: "not xml"))
    }

    func testCommentsCdataAndPrefixes() throws {
        let c =
            try XCTUnwrap(
                gpx(
                    #"<!-- <name>Old</name> <trkpt lat="10" lon="10"/> --><trk><name>Real</name><trkseg>\#(two)</trkseg></trk>"#
                )
            )
        XCTAssertEqual(c.name, "Real")
        XCTAssertEqual(c.points.count, 2)
        let p =
            try XCTUnwrap(
                Gpx(
                    text: #"<gpx:gpx xmlns:gpx="x"><gpx:trk><gpx:name><![CDATA[A &amp; B]]></gpx:name><gpx:trkseg><gpx:trkpt lat="47" lon="8"><gpx:ele >1000,5</gpx:ele ></gpx:trkpt ><gpx:trkpt lat="0" lon="0"/><gpx:trkpt lat="47.1" lon="8.1"/></gpx:trkseg></gpx:trk></gpx:gpx>"#
                )
            )
        XCTAssertEqual(p.points.map(\.height), [1000.5, nil])
        XCTAssertEqual(p.name, "A &amp; B")
        // CDATA with points in it, and a file cut off inside one
        let d = try XCTUnwrap(
            Gpx(text: #"<gpx><metadata><desc><![CDATA[<trkpt lat="10" lon="10"/>]]></desc></metadata><trk><name><![CDATA[Real]]></name><trkseg>"#
                + #"<trkpt lat="47" lon="8"><desc><![CDATA[<p>see <trkpt lat="40" lon="2"></trkpt></p>]]></desc></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>"#
                + #"<extensions><![CDATA[<trkpt lat="45" lon="5"/><trkpt lat="45.1" lon="5.1"/>"#)
        )
        XCTAssertEqual(d.name, "Real")
        XCTAssertEqual(d.points.map(\.at.lat), [47, 47.01])
        let e =
            try XCTUnwrap(
                gpx(
                    #"<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata><trk><name>Real</name><trkseg><trkpt lat="47" lon="8"><ele>5<![CDATA[00]]></ele></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>"#
                )
            )
        XCTAssertEqual(e.name, "Real")
        XCTAssertEqual(e.points[0].height, 500)
        let n =
            try XCTUnwrap(
                gpx(
                    #"<trk><trkseg><trkpt lat="47" lon="8"><name>Bench</name></trkpt><trkpt lat="" lon=""/><trkpt lat="47.01" lon="8.01"/></trkseg></trk><metadata><name>A &#9999999; &toString; b</name></metadata>"#
                )
            )
        XCTAssertEqual(n.points.count, 2)
        XCTAssertEqual(n.name, "A &#9999999; &toString; b")
    }

    /// Text in CDATA is escaped, but that does not make a large file many times as large.
    func testALotOfCdata() throws {
        let many = String(repeating: "&<trkpt>", count: 200_000), started = now()
        let g =
            try XCTUnwrap(
                gpx(
                    "<metadata><name><![CDATA[Up & down]]></name><desc><![CDATA[\(many)]]></desc></metadata><trk><trkseg>\(two)</trkseg></trk>"
                )
            )
        XCTAssertEqual(g.name, "Up & down")
        XCTAssertEqual(g.points.count, 2)
        XCTAssertLessThan(now() - started, 5)
        let x = Array("<desc><![CDATA[\(many)]]></desc>".utf8)
        XCTAssertLessThan(Gpx.cleaned(x).count, x.count + 1_000_010)
    }

    func testNames() {
        for (body, want) in [
            ("<metadata><author><name>Max</name></author></metadata>", ""), (
                #"<metadata><link href="a"/><name>Gurten</name><link href="b"><text>B</text></link></metadata>"#,
                "Gurten"
            ),
            (#"<metadata/><wpt lat="47" lon="8"><name>Parking</name></wpt>"#, ""), (
                #"<metadata><time>t</time></metadata ><wpt lat="47" lon="8"><name>Parking</name></wpt>"#,
                ""
            ),
            ("<metadata><desc><![CDATA[Note <!-- unfinished]]></desc><name>Rigi</name></metadata>", "Rigi"), (
                "<metadata><name>Tour: <![CDATA[A & B]]> &amp; C</name></metadata>",
                "Tour: A & B & C"
            ),
            ("<metadata><x:name-en>Wrong</x:name-en><name>Right</name></metadata>", "Right"), (
                "<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata>",
                ""
            ),
        ] { XCTAssertEqual(gpx("\(body)<trk><trkseg>\(two)</trkseg></trk>")?.name, want, body) }
        XCTAssertEqual(
            gpx("<trk><extensions><x:c>M</x:c></extensions><name>Garmin</name><trkseg>\(two)</trkseg></trk>")?.name,
            "Garmin"
        )
        XCTAssertEqual(
            Gpx(text: #"<gpx version="1.0"><name>Napf</name><trk><trkseg>\#(two)</trkseg></trk></gpx>"#)?.name,
            "Napf"
        )
        XCTAssertEqual(
            Gpx(
                text: "<g:gpx><g:metadata><g:author><g:name>Max</g:name></g:author></g:metadata><g:trk><g:trkseg>\(two)</g:trkseg></g:trk></g:gpx>"
            )?
                .name,
            ""
        )
        XCTAssertEqual(
            Gpx(
                text: #"<g:gpx version="1.0"><g:wpt lat="47" lon="8"><g:name>Parking</g:name></g:wpt><g:trk><g:trkseg>\#(two)</g:trkseg></g:trk></g:gpx>"#
            )?
                .name,
            ""
        )
    }

    func testTheGapsAreNotWalked() {
        func pt(_ lat: Double, _ tag: String = "trkpt") -> String {
            "<\(tag) lat=\"\(lat)\" lon=\"8\"/>"
        }
        func seg(_ lats: Double...) -> String {
            "<trkseg>\(lats.map { pt($0) }.joined())</trkseg>"
        }
        for body in [
            "<trk>\(seg(47, 47.01))\(seg(47.11, 47.12))</trk>",
            "<trk>\(seg(47, 47.01))</trk><trk>\(seg(47.11, 47.12))</trk>",
            "<trk>\(seg(47, 47.01, 47.02))</trk>",
            "<trk>\(seg(47, 47.01))<trkseg><trkpt lat=\"0\" lon=\"0\"/>\(pt(47.11))\(pt(47.12))</trkseg></trk>",
            "<rte>\(pt(47, "rtept"))\(pt(47.02, "rtept"))</rte>"
        ] {
            XCTAssertEqual(gpx(body).map { Hike.km($0.points, gap: $0.gapKm) } ?? 0, 2.224, accuracy: 0.01, body)
        }
    }

    func testBrokenAndLongFilesAreReadInOnePass() {
        let start = now()
        XCTAssertNil(gpx("<trk><trkseg>" + String(repeating: "<trkpt ", count: 100_000) + "</trkseg></trk>"))
        XCTAssertNotNil(gpx(#"<trk><trkseg><trkpt lat="47" lon="8.1">"# + String(repeating: "<ele ", count: 100_000) +
                "</trkpt>\(two)</trkseg></trk>"))
        XCTAssertNil(gpx(String(repeating: #"<trkpt lat="47" lon="8">"#, count: 40_000)))
        let points = (0 ..< 4000)
            .map { "<!-- c \($0) --><trkpt lat=\"47.\($0)\" lon=\"8\"><desc><![CDATA[d]]></desc></trkpt>" }.joined()
        XCTAssertEqual(
            gpx("<trk><trkseg>\(points)\(String(repeating: "<!-- x -->", count: 60_000))</trkseg></trk>")?.points.count,
            4000
        )
        XCTAssertLessThan(now() - start, 10)
    }

    func testEncodings() {
        let s = "<gpx><trk><name>Grüebli</name></trk></gpx>",
            latin = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>" + s,
            lying = "<?xml version=\"1.0\" encoding=\"utf-16\"?>" + s
        XCTAssertEqual(Gpx.decode(Data([0xff, 0xfe] + s.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] })), s)
        XCTAssertEqual(Gpx.decode(Data([0xfe, 0xff] + s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] })), s)
        XCTAssertEqual(Gpx.decode(latin.data(using: .isoLatin1)!), latin)
        XCTAssertEqual(Gpx.decode(s.data(using: .isoLatin1)!), s)
        XCTAssertEqual(Gpx.decode(Data(s.utf8)), s)
        XCTAssertEqual(Gpx.decode(Data([0xef, 0xbb, 0xbf] + s.utf8)), s)
        XCTAssertEqual(Gpx.decode(Data(lying.utf8)), lying)
        XCTAssertNil(Gpx(Data()))
    }
}

/// Hikes, their figures, and swisstopo's answers.
final class OutdoorsHikeTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private func line(_ n: Int, _ lat: Double) -> [HikePoint] {
        (0 ..< n).map { HikePoint(8, lat + Double($0) / 1e5) }
    }

    func testSignsAndTitles() {
        XCTAssertEqual(HikeRow.Sign("s:2.09")?.label, "National route 2")
        XCTAssertEqual(HikeRow.Sign("s:38.01")?.kind, .regional)
        XCTAssertEqual(HikeRow.Sign("s:379.00")?.kind, .local)
        XCTAssertNil(HikeRow.Sign("g:abc"))
        XCTAssertNil(HikeRow.Sign("s:x"))
        for (label, name, stretch) in [
            ("Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)", "Gantrisch-Panoramaweg",
             "Plaffeien (Zollhaus) – Gurnigelbad"),
            ("Aareweg", "Aareweg", ""),
            ("(Only brackets)", "(Only brackets)", ""),
            ("Säntis (2502 m)", "Säntis (2502 m)", ""),
            ("Track (1)", "Track (1)", "")
        ] {
            XCTAssertEqual(HikeRow.split(label).name, name)
            XCTAssertEqual(HikeRow.split(label).stretch, stretch)
        }
    }

    func testThinning() {
        let few = Hike.thin(Array(0 ..< 1000), 10)
        XCTAssertTrue(few.count == 10 && few.first == 0 && few.last == 999)
        XCTAssertEqual(Hike.thin([1, 2], 10), [1, 2])
        XCTAssertEqual(Hike.thinned(line(2, 47), 1).count, 1)
        XCTAssertTrue(Hike.thinned(line(1, 47), 0).isEmpty)
        let points = (0 ..< 8995).map { (i: Int) -> HikePoint in HikePoint(
            8,
            47 + Double(i) / 1e5,
            i % 6 == 0 ? nil : 500 + Double(i) / 10
        ) }, kept = Hike.thinned(points, 1500)
        XCTAssertEqual(kept.count, 1500)
        XCTAssertEqual(kept.first?.at, points.first?.at)
        XCTAssertEqual(kept.last?.at, points.last?.at)
        for p in kept {
            let want: Double = 500 + (p.at.lat - 47) * 1e4
            XCTAssertEqual(p.height ?? 0, want, accuracy: 1, "a height from beside it")
        }
        XCTAssertTrue(Hike.thinned(line(3000, 47), 1500).allSatisfy { $0.height == nil })
        // a long part, then a short one far off, which thinning drops or cuts
        let files: [[[HikePoint]]] = [
            [line(3000, 47), line(3, 47.5)],
            [line(3000, 47), line(2, 47.5), line(3000, 47.03)],
            [line(2, 47.5), line(3000, 47)]
        ]
        for parts in files {
            let all: [HikePoint] = Array(parts.joined())
            let walked: Double = parts.map { Hike.km($0) }.reduce(0, +)
            let gap: Double = Hike.km(all) - walked
            for max in [1500, 7] {
                let kept = Hike.thinned(all, max)
                XCTAssertEqual(Hike.km(kept, gap: Hike.keptGap(all, gap: gap, kept: kept)), walked, accuracy: 0.05)
            }
        }
        XCTAssertEqual(Hike.keptGap(line(9, 47), gap: 0, kept: line(3, 47)), 0)
    }

    func testJoinsTheParts() {
        func join(_ parts: [[Double]]) -> [Double] {
            Hike.join(parts.map { $0.map { SportPoint($0, 0) } }).map(\.lon)
        }
        XCTAssertEqual(join([[0, 1], [2, 1], [-1, 0]]), [-1, 0, 0, 1, 1, 2])
        XCTAssertEqual(join([[0, 1], [2, 3], [1, 2]]), [0, 1, 1, 2, 2, 3])
        XCTAssertEqual(join([]), [])
    }

    func testFigures() {
        func climb(_ h: [Double]) -> [Int] {
            let c = Hike.climb(h); return [c.up, c.down]
        }
        XCTAssertEqual(climb([500, 501, 500, 501, 500]), [0, 0])
        XCTAssertEqual(climb([500, 600, 550, .nan, 700]), [250, 50])
        XCTAssertEqual(Hike.minutes(km: 8, up: 0, down: 0), 120)
        XCTAssertEqual(Hike.minutes(km: 4, up: 600, down: 0), 150)
        XCTAssertEqual([152, 120, 2].map(Hike.duration), ["2 h 30 min", "2 h", "5 min"])
        XCTAssertEqual(Hike.km([HikePoint(7.44, 46.95), HikePoint(7.44, 46.96)]), 1.112, accuracy: 0.01)
        let c = Wanderland.lv95(Out.p(7.438632495, 46.951082877))
        XCTAssertEqual(c.e, 2_600_000, accuracy: 2)
        XCTAssertEqual(c.n, 1_200_000, accuracy: 2)
    }

    private func hike(_ heights: [Double?]) -> Hike {
        Hike(
            id: "g:a",
            name: "A",
            stretch: "X – Y",
            points: heights.enumerated().map { HikePoint(8, 47 + Double($0) / 1e3, $1) }
        )
    }

    func testProfile() throws {
        for none in [[0, 0, 0], [512, 512], []] as [[Double?]] { XCTAssertNil(
            HikeProfile.own(hike(none)),
            "heights all the same are no heights"
        ) }
        let p = try XCTUnwrap(HikeProfile.own(hike([0, 0, nil, 5])))
        XCTAssertEqual(p.samples.map(\.height), [0, 0, 5])
        XCTAssertEqual(p.samples[2].km, 0.3336, accuracy: 0.001)
        XCTAssertEqual(p.nearest(km: 0.3)?.at.lat, 47.003)
        XCTAssertEqual(p.reversed.samples.map(\.height), [5, 0, 0])
        XCTAssertEqual(p.reversed.samples.map(\.km)[1], 0.2224, accuracy: 0.001)
        let holes = (0 ..< 1496).map { (i: Int) -> Double? in i > 0 && i % 5 == 0 ? nil : 500 + Double(i) }
        XCTAssertEqual(HikeProfile.own(hike(holes))?.samples.count, 300)
        XCTAssertTrue(HikeProfile.isEnough(hike([1, 2, 3, 4, 5, nil])))
        XCTAssertFalse(HikeProfile.isEnough(hike([1, 2, 3, 4, nil])))
        let m = try XCTUnwrap(HikeProfile.measured([(0, 500), (0.5, 520), (1, 510)], along: hike([nil, nil, nil])))
        XCTAssertEqual(m.samples[1].at.lat, 47.001, accuracy: 1e-6)
        XCTAssertEqual(m.label, "Height profile from 500 m to 520 m")
        XCTAssertNil(HikeProfile.measured([(0, 500)], along: hike([nil, nil])))
    }

    /// A winding way of `count` points about 2.5 m apart.
    private func winding(_ count: Int) -> [HikePoint] {
        (0 ..< count).map { (i: Int) -> HikePoint in
            let n = Double(i)
            return HikePoint(8 + sin(n / 40) * 1e-3, 46.5 + n * 1e-5, 1000 + 200 * sin(n / 500))
        }
    }

    private func file(_ parts: [[HikePoint]]) -> Data {
        Data(("<gpx><trk>" + parts
                .map {
                    "<trkseg>" + $0
                        .map { "<trkpt lat=\"\($0.at.lat)\" lon=\"\($0.at.lon)\"><ele>\($0.height ?? 0)</ele></trkpt>" }
                        .joined() + "</trkseg>"
                }.joined() + "</trk></gpx>").utf8)
    }

    /// Pauses, each going on `gap` points further; and segments that go on where the last one ended (gap 0).
    func testAHikeWithManyPartsStaysAsLong() throws {
        for (count, size, gap) in [
            (61, 100, 8),
            (201, 40, 0),
            (201, 40, 8),
            (500, 40, 0),
            (500, 10, 8),
            (1920, 15, 0),
            (1920, 15, 4)
        ] {
            let way = winding(count * (size + gap) + 1)
            let last = gap == 0 ? size : size - 1
            let parts = (0 ..< count).map { (n: Int) -> [HikePoint] in
                let from = n * (size + gap)
                return Array(way[from ... (from + last)])
            }
            let walked: Double = parts.map { Hike.km(
                $0
            ) }.reduce(0, +), what = "\(count) parts of \(size), \(gap) apart"
            let hike = try XCTUnwrap(Hike(gpx: file(parts), fileName: "a", id: "1"))
            XCTAssertLessThanOrEqual(hike.points.count, Hike.maxPoints, what)
            XCTAssertEqual(hike.points.count, Hike.maxPoints, what)
            XCTAssertEqual(hike.km, walked, accuracy: walked * 0.01, what)
            XCTAssertEqual(hike.starts.count, gap == 0 ? 0 : min(count, 500) - 1, what)
            // (1920 parts are more than are kept: the smallest gaps among them count as walked)
            let near = count == 1920 && gap > 0 ? 0.35 : 0.03
            XCTAssertEqual(hike.parts.map { Hike.km(Array($0)) }.reduce(0, +), walked, accuracy: walked * near, what)
            let back = try XCTUnwrap(Hike(gpx: Data(GpxFile(hike).text.utf8), fileName: "a", id: "1"))
            XCTAssertEqual(back.km, walked, accuracy: walked * near, "exported: \(what)")
            let profile = try XCTUnwrap(HikeProfile.own(hike))
            XCTAssertLessThanOrEqual(profile.samples.count, 300)
            XCTAssertEqual(profile.samples.last?.km ?? 0, walked, accuracy: walked * near, "profile: \(what)")
        }
    }

    func testThePartsShareThePoints() {
        // the first and last of each stay; the longer one gets more, a short one no more than it has
        let parts = [line(3000, 47), line(3, 47.5), line(1000, 47.6), line(1, 47.8)], all = Array(parts.joined())
        let few = Hike.thinInParts(all, starts: [3000, 3003, 4003], 100, at: \.at.coordinate)
        let ends = zip([0] + few.starts, few.starts + [few.all.count]).map { [few.all[$0], few.all[$1 - 1]] }
        XCTAssertEqual(ends, parts.map { [$0[0], $0[$0.count - 1]] })
        XCTAssertEqual(few.all.count, 100)
        XCTAssertEqual(few.starts[1] - few.starts[0], 2)
        XCTAssertGreaterThan(few.starts[0], 2 * (few.starts[2] - few.starts[1]))
        // too many parts: the widest gaps stay
        XCTAssertEqual(Hike.thinInParts(all, starts: [3000, 3003, 4003], 9, at: \.at.coordinate).starts.count, 2)
        // all in one place
        let still = Array(repeating: HikePoint(8, 47), count: 50)
        XCTAssertEqual(Hike.thinInParts(still, starts: [20], 10, at: \.at.coordinate).all.count, 10)
        XCTAssertEqual(
            Hike.thinInParts(line(1, 47) + line(1, 48) + line(1, 49), starts: [1, 2], 1, at: \.at.coordinate).all.count,
            1
        )
    }

    /// 1 km straight in 2 points, then 1 km of bends in 598 that the line swisstopo is asked along cuts short.
    func testHeightsAreWhereTheyWereMeasured() throws {
        let bends = (0 ..< 598).map { i in
            let at = LiveGeo.offset(
                CLLocationCoordinate2D(latitude: 47, longitude: 8),
                east: i % 2 == 1 ? 1.5 : 0,
                north: 1000 + Double(i) * 0.7
            )
            return HikePoint(at.longitude, at.latitude, 500 + Double(i))
        }
        let hike = Hike(id: "g:1", name: "", stretch: "", points: [HikePoint(8, 47)] + bends), all = 1000 + 597 * 0.7
        let p = try XCTUnwrap(HikeProfile.measured([0, 500, 1000, all].map { ($0 / all, 500) }, along: hike)),
            own = try XCTUnwrap(HikeProfile.own(hike))
        XCTAssertGreaterThan(hike.km, 1.9)
        for (sample, want) in zip(p.samples, [0, 0.5, 1, hike.km]) { XCTAssertEqual(sample.km, want, accuracy: 0.02) }
        XCTAssertEqual(p.samples[3].km, hike.km, accuracy: 1e-9)
        XCTAssertEqual(own.samples[0].km, 1, accuracy: 0.01)
        XCTAssertEqual(own.samples.last?.km ?? 0, hike.km, accuracy: 1e-9)
    }

    /// Two parts of 10 km, 30 km and 500 m of height apart.
    func testAGapIsNotInTheProfile() throws {
        func part(_ lat: Double, _ height: Double) -> [HikePoint] {
            (0 ... 100).map { HikePoint(
                8,
                lat + Double($0) * 9e-4,
                height + Double($0)
            ) }
        }
        let hike = try XCTUnwrap(Hike(gpx: file([part(46, 500), part(46.36, 1100)]), fileName: "a", id: "1"))
        XCTAssertEqual(hike.km, 20, accuracy: 0.1)
        let own = try XCTUnwrap(HikeProfile.own(hike))
        let bare = Hike(
            id: "g:2",
            name: "",
            stretch: "",
            points: hike.points.map { HikePoint($0.at.lon, $0.at.lat) },
            gapKm: hike.gapKm,
            starts: hike.starts
        )
        // (as swisstopo answers: along the whole line, the gap too)
        let shares = (0 ..< 300).map { (i: Int) -> (share: Double, height: Double) in
            let share = Double(i) / 299
            if share < 0.2 { return (share, 500 + share * 500) }
            return (share, share > 0.8 ? 1100 + (share - 0.8) * 500 : 3000)
        }
        let measured = try XCTUnwrap(HikeProfile.measured(shares, along: bare))
        for p in [own, own.reversed, measured, measured.reversed] {
            XCTAssertEqual(p.samples.last?.km ?? 0, 20, accuracy: 0.3)
            XCTAssertEqual(p.climb.up + p.climb.down, 200, accuracy: 12)
            XCTAssertEqual(min(p.climb.up, p.climb.down), 0)
            XCTAssertEqual(p.parts.count, 2)
            XCTAssertLessThan(p.high, 1201)
            XCTAssertTrue(zip(p.samples, p.samples.dropFirst()).allSatisfy { $0.km <= $1.km })
            XCTAssertEqual(p.nearest(km: 5)?.at.lat ?? 0, p.samples[0].at.lat < 46.2 ? 46.045 : 46.405, accuracy: 0.002)
        }
        XCTAssertEqual(own.reversed.reversed.starts, own.starts)
        // (kept before the app wrote where the parts begin: as before)
        var old = hike
        old.starts = []
        XCTAssertEqual(HikeProfile.own(old)?.samples.last?.km ?? 0, 50, accuracy: 0.2)
        XCTAssertGreaterThan(HikeProfile.own(old)?.climb.up ?? 0, 600)
    }

    /// Many short pauses do not eat the climb: what is less than the noise goes on into the next part.
    func testPausesKeepTheClimb() {
        let samples = (0 ..< 200).map { HikeProfile.Sample(
            km: Double($0) / 100,
            height: 500 + Double($0),
            at: SportPoint(8, 47 + Double($0) / 1e4)
        ) }
        let whole = HikeProfile(samples: samples), paused = HikeProfile(
            samples: samples,
            starts: Array(stride(from: 2, to: 200, by: 2))
        )
        XCTAssertEqual(whole.climb.up, 198, accuracy: 2)
        // (each of the 99 pauses hides one metre)
        XCTAssertEqual(paused.climb.up, 99, accuracy: 3)
    }

    /// Heights there are not on Earth are none: they would not fit the figures, and the hike is kept before it is shown.
    func testHeightsOffTheEarth() throws {
        for odd in ["1e20", "-1e20", "1e308", "-1e308", "1e400", "10000.1", "-501"] {
            let points = [("47", odd), ("47.01", "500"), ("47.02", "650"), ("47.03", odd)]
                .map { "<trkpt lat=\"\($0.0)\" lon=\"8\"><ele>\($0.1)</ele></trkpt>" }.joined()
            let h = try XCTUnwrap(
                Hike(gpx: Data("<gpx><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8), fileName: "x.gpx", id: "1"),
                odd
            )
            XCTAssertEqual(h.points.map(\.height), [nil, 500, 650, nil], odd)
            let p = try XCTUnwrap(HikeProfile.own(h), odd)
            XCTAssertEqual([p.climb.up, p.climb.down, Int(p.low), Int(p.high)], [150, 0, 500, 650], odd)
            XCTAssertFalse(p.label.isEmpty)
        }
        // one kept by a version that let them in
        for odd in ["1e20", "-1e308", "1e308"] {
            let kept = Hike
                .list(
                    Data(#"[{"id":"g:1","name":"A","stretch":"","gapKm":-1e300,"points":[[8,47,\#(odd)],[8,47.01,500],[8,47.02,650]]}]"#
                        .utf8)
                )
            XCTAssertTrue(kept.isWhole, "nothing to set aside")
            let h = try XCTUnwrap(kept.hikes.first)
            XCTAssertEqual(h.points.map(\.height), [nil, 500, 650])
            XCTAssertEqual(HikeProfile.own(h)?.climb.up, 150)
            XCTAssertEqual(Hike.minutes(km: h.km, up: 0, down: 0), 33)
        }
        let answer = Data(#"[{"alts":{"COMB":1e20},"dist":0},{"alts":{"COMB":500},"dist":10},{"alts":{"DTM2":-1e308},"dist":20}]"#
            .utf8)
        XCTAssertEqual(try Wanderland.heights(answer).map(\.height), [500])
    }

    func testImportsAndKeeps() throws {
        let xml = #"<gpx><trk><name>Napf (Trub - Napf)</name><trkseg><trkpt lat="47.00000049" lon="8"><ele>800.04</ele></trkpt><trkpt lat="47.01" lon="8"/></trkseg><trkseg><trkpt lat="47.02" lon="8"/><trkpt lat="47.03" lon="8"/></trkseg></trk></gpx>"#
        let h = try XCTUnwrap(Hike(gpx: Data(xml.utf8), fileName: "x.gpx", id: "1"))
        XCTAssertEqual([h.id, h.name, h.stretch], ["g:1", "Napf", "Trub – Napf"])
        XCTAssertEqual(h.points[0], HikePoint(8, 47, 800))
        XCTAssertEqual(h.gapKm, 1.112, accuracy: 0.001)
        XCTAssertEqual(h.line, "Trub – Napf · 2.2 km")
        XCTAssertEqual(h.reversed.stretch, "Napf – Trub")
        XCTAssertEqual(h.reversed.points.first?.at.lat, 47.03)
        XCTAssertEqual(
            Hike(gpx: Data(xml.replacingOccurrences(of: "Napf (Trub - Napf)", with: "").utf8), fileName: "Sunday.GPX",
                 id: "1")?.name,
            "Sunday"
        )
        XCTAssertEqual(Hike.list(try JSONEncoder().encode([h])).hikes, [h])
        let damaged = #"[{"id":"g:1","name":"A","stretch":"","points":[[8,47],[8,47.1,500]]},{"id":"s:1","name":"A","stretch":"","points":[[8,47],[8,47.1]]},{"id":"g:2","name":"A","stretch":"","points":[[8,97],[8,47.1]]},5]"#
        XCTAssertEqual(Hike.list(Data(damaged.utf8)).hikes.map(\.id), ["g:1"])
        XCTAssertFalse(Hike.list(Data(damaged.utf8)).isWhole)
        XCTAssertEqual(Hike.list(Data("{}".utf8)).hikes, [])
    }

    func testSwisstopo() throws {
        let view = Wanderland.inView(SportBox(7.4, 46.7, 7.5, 46.8), width: 400, height: 800).absoluteString
        XCTAssertTrue(
            view
                .hasPrefix(
                    "https://api3.geo.admin.ch/rest/services/api/MapServer/identify?geometry=7.40000,46.70000,7.50000,46.80000&"
                ),
            view
        )
        XCTAssertTrue(Wanderland.search("Säntis & co").absoluteString.contains("searchText=S%C3%A4ntis%20%26%20co"))
        XCTAssertTrue(Wanderland.route("4.12").absoluteString
            .contains("/api/MapServer/ch.astra.wanderland/4.12?geometryFormat=geojson"))
        let request = Wanderland.heights(hike([nil, nil]))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(String(decoding: request.httpBody ?? Data(), as: UTF8.self).hasPrefix("geom=%7B%22type%22"))
        XCTAssertEqual(
            try Wanderland
                .rowsInView(
                    Data(#"{"results":[{"featureId":"4.12","attributes":{"label":"ViaJacobi (Wattenwil - Schwarzenburg)"}},{"featureId":"4.12","attributes":{"label":"x"}}]}"#
                        .utf8)
                ),
            [HikeRow(id: "s:4.12", name: "ViaJacobi", stretch: "Wattenwil – Schwarzenburg")]
        )
        XCTAssertEqual(
            try Wanderland
                .rowsFound(Data(#"{"results":[{"attrs":{"featureId":"38.01","label":"<b>Aareweg</b>"}}]}"#.utf8))
                .map(\.name),
            ["Aareweg"]
        )
        let route = try Wanderland.hike(
            Data(#"{"feature":{"geometry":{"type":"MultiLineString","coordinates":[[[8,47],[8,47.1]],[[8,47.2,5],[8,47.1,5]]]},"properties":{"label":"A (B - C)"}}}"#
                .utf8),
            featureID: "1.01"
        )
        XCTAssertEqual(route.points.map(\.at.lat), [47, 47.1, 47.1, 47.2])
        XCTAssertEqual(route.id, "s:1.01")
        XCTAssertThrowsError(try Wanderland.hike(
            Data(#"{"feature":{"geometry":{"type":"LineString","coordinates":[]},"properties":{"label":"A"}}}"#.utf8),
            featureID: "1"
        ))
        let heights = try Wanderland
            .heights(
                Data(#"[{"alts":{"COMB":555.5},"dist":0},{"alts":{"DTM25":497.5},"dist":500},{"alts":{},"dist":700},{"alts":{"COMB":559.6},"dist":1000}]"#
                    .utf8)
            )
        XCTAssertEqual(heights.map(\.share), [0, 0.5, 1])
        XCTAssertEqual(heights.map(\.height), [555.5, 497.5, 559.6])
    }
}
