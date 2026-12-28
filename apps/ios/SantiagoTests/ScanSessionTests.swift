// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Scan's answers. The signs are what the web's reader read on 162 photos of Swiss stop signs (tools/scan-ocr-bench) and which stop the shared
/// rules take from it (shared/ar-cases/README.md).
final class ScanSessionTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    /// (one for all: the country is told once)
    private static let matcher = SignMatcher()

    static let pack: PlatformPack? = (try? RepoFiles.data("apps/ios/Santiago/Resources/Data/Stops/platforms.bin"))
        .flatMap(PlatformStore.unpack)
    static let index: StopImagesIndex? = (try? RepoFiles.data("data/stop-images/index.js"))
        .flatMap(StopImagesIndex.init(script:))

    private static var packs: [String: [StopImagesTile]] = [:]

    struct Sign: Decodable {
        let id: String, uic: Int, gps: [Double], width: Double, height: Double, recognised: [Int], stop: Bool,
            edge: String?, why: String?
        let lines: [SeenText]
    }

    /// A session at a place, with the timetable lines of the stops around as on the site.
    static func session(at c: CLLocationCoordinate2D, accuracy: Double = 15) throws -> ScanSession {
        let s = ScanSession(matcher: matcher)
        s.pack = try XCTUnwrap(pack)
        s.position = { ScanPosition(coordinate: c, accuracy: accuracy, age: 0) }
        if let index {
            let d = (ScanSession.reach(accuracy) + 300) / 111_195, dx = d / cos(c.latitude * .pi / 180)
            var tiles: [StopImagesTile] = []
            for p in Set(index.tiles(
                west: c.longitude - dx,
                south: c.latitude - d,
                east: c.longitude + dx,
                north: c.latitude + d
            ).map(\.pack)) {
                if packs[p] ==
                    nil
                {
                    packs[p] = Array(StopImagesIndex.tiles(pack: try RepoFiles.data("data/stop-images/p/\(p).js"))
                        .values)
                }
                tiles += packs[p]!
            }
            s.linesOf = { uic in tiles.lazy.compactMap { $0.lines[uic] }.first }
            s.photosOf = { uic in tiles.lazy.compactMap { $0.photos[uic] }.first }
        }
        return s
    }

    /// Which stops are recognised from a reading, and the edge its own stop's sign gives.
    static func judge(_ lines: [SeenText], width: Double, height: Double, uic: Int,
                      at: CLLocationCoordinate2D) async throws -> (recognised: [Int], edge: String?)
    {
        let s = try session(at: at)
        s.findCandidates()
        await s.useText(lines, size: CGSize(width: width, height: height), tap: false, shotHeading: nil, now: 100)
        let edge = s.candidates.first { $0.uic == uic }.flatMap { c in
            s.edge(c, 100)
                .flatMap { e in
                    e.why == .platformRead || e
                        .why == .destinationRead ?
                        (c.stop.edges[e.index].key.isEmpty ? c.stop.edges[e.index].ref.isEmpty ? "#\(e.index)" : c.stop
                            .edges[e.index].ref : c.stop.edges[e.index].key) : nil
                }
        }
        return (s.candidates.filter { s.recognised($0, 100) == .sign }.map(\.uic), edge)
    }

    func testRecognisesTheStopsOfThePhotos() async throws {
        let signs: [Sign] = try RepoFiles.json("shared/ar-cases/signs.json")
        for p in signs {
            let r = try await Self.judge(
                p.lines,
                width: p.width,
                height: p.height,
                uic: p.uic,
                at: .init(latitude: p.gps[1], longitude: p.gps[0])
            )
            XCTAssertEqual(Set(r.recognised), Set(p.recognised), "photo \(p.id)")
            XCTAssertEqual(r.edge, p.edge, "photo \(p.id)")
        }
        XCTAssertGreaterThan(signs.filter(\.stop).count, signs.count / 2)
    }

    // MARK: One sign

    private func line(_ text: String, _ y: Double, _ h: Double = 0.05, x: Double = 0.2, w: Double = 0.4) -> SeenText {
        SeenText(text: text, box: TextBox(x, y, w, h), score: 0.95)
    }
    private func show(_ s: ScanSession, _ lines: [SeenText], tap: Bool = false, now: Double) async {
        await s.useText(lines, size: CGSize(width: 1000, height: 1500), tap: tap, shotHeading: nil, now: now)
    }
    private let aspholz = CLLocationCoordinate2D(latitude: 47.4243, longitude: 8.5060)

    private func aspholzStop() throws -> PlatformStop {
        let pack = try XCTUnwrap(Self.pack)
        return try XCTUnwrap((0 ..< pack.count).lazy.filter { pack.name(at: $0) == "Zürich, Aspholz" }
            .map { pack.stop(at: $0) }.first)
    }

    func testTheBigNameWinsOverDestinations() async throws {
        let st = try aspholzStop(), s = try Self.session(at: st.edges[0].coordinate)
        s.findCandidates()
        await show(s, [
            line("Aspholz", 0.2, 0.08),
            line("32 Holzerhurd", 0.32, 0.03),
            line("61 Schwamendingerplatz", 0.36, 0.03)
        ], now: 10)
        s.score(10)
        XCTAssertEqual(s.candidates.first?.uic, st.uic)
        XCTAssertEqual(s.recognised(s.candidates[0], 10), .sign)
        XCTAssertNil(s.recognised(s.candidates[0], 23), "a read stands for twelve seconds")
        XCTAssertEqual(s.highlight?.kind, .recognised)
        XCTAssertEqual(s.highlight?.label, "Aspholz")
        let sheet = s.sheet(now: 10, route: nil)
        XCTAssertEqual(sheet.state, "Recognised")
        XCTAssertEqual(sheet.tone, .good)
        XCTAssertTrue(sheet.chips.contains(.init(text: "Sign read “Aspholz”", strong: true)))
        XCTAssertEqual(sheet.note, "Loading departures…")
    }

    func testWithoutAPositionTheCountryIsSearched() async throws {
        let s = ScanSession(matcher: Self.matcher)
        s.pack = try XCTUnwrap(Self.pack)
        XCTAssertEqual(
            s.sheet(now: 0, route: nil).hint,
            "Location is off: point the camera at a stop sign and tap it to read the name."
        )
        await show(s, [line("Aspholz", 0.2, 0.08)], now: 10)
        s.score(10)
        XCTAssertEqual(s.candidates.first?.stop.name, "Zürich, Aspholz")
        XCTAssertEqual(s.sheet(now: 10, route: nil).tone, .good)
    }

    func testASignFarFromTheFixIsAConflict() async throws {
        let bern = CLLocationCoordinate2D(latitude: 46.9478, longitude: 7.4475), s = try Self.session(at: bern)
        s.findCandidates()
        await show(s, [line("Zürich Aspholz", 0.2, 0.08)], now: 10)
        s.score(10)
        XCTAssertEqual(s.conflict?.stop.name, "Zürich, Aspholz")
        XCTAssertEqual(s.highlight?.kind, .conflict)
        let sheet = s.sheet(now: 10, route: nil)
        XCTAssertEqual(sheet.state, "Check location")
        XCTAssertTrue(
            sheet.lines.first?.text
                .hasPrefix("Sign and location disagree: the sign says “Zürich, Aspholz”, 9") ?? false,
            sheet.lines.first?.text ?? ""
        )
    }

    func testATapSaysWhatItDidNotFind() async throws {
        let s = try Self.session(at: aspholz)
        var said: [String] = []
        s.say = { said.append($0) }
        s.findCandidates()
        await show(s, [], tap: true, now: 1)
        await show(s, [line("Betreten verboten", 0.2)], tap: true, now: 2)
        XCTAssertEqual(
            said,
            [
                "No text found there. Move closer to the sign.",
                "No stop nearby has the name read on that sign: “Betreten verboten”"
            ]
        )
    }

    /// A name that is not enough to say so stays a hint, and what was surely read is not made longer or shorter by a worse picture of it.
    func testAnUnsureReadIsOnlyAHint() async throws {
        let st = try aspholzStop(), s = try Self.session(at: st.edges[0].coordinate)
        s.findCandidates()
        let small = [line("Aspholz", 0.6, 0.02)] + (0 ..< 4)
            .map { line("Reisebüro Sonne", 0.1 + 0.1 * Double($0), 0.06) }
        await show(s, small, now: 1)
        s.score(1)
        let c = try XCTUnwrap(s.candidates.first { $0.uic == st.uic })
        XCTAssertNotNil(s.evidence(st.uic).ocr)
        XCTAssertNil(s.recognised(c, 1))
        await show(s, [line("Aspholz", 0.2, 0.08)], now: 2)
        XCTAssertEqual(s.recognised(c, 2), .sign)
        await show(s, small, now: 10)
        XCTAssertEqual(s.recognised(c, 13), .sign)
        XCTAssertNil(s.recognised(c, 14.1))
    }

    /// Without the engine's library there is no matching: the camera then names nothing.
    func testWithoutTheRulesNothingIsNamed() async throws {
        #if os(iOS)
            throw XCTSkip("they are always there in the app")
        #else
            let s = try Self.session(at: aspholz),
                own = ScanSession() // (with a matcher of its own: the others' keeps what it has told)
            own.pack = s.pack
            own.position = s.position
            Rules.$isShut.withValue(true) { own.findCandidates() }
            XCTAssertFalse(own.candidates.isEmpty, "what is near is still shown")
            await Rules.$isShut.withValue(true) { await show(own, [line("Aspholz", 0.2, 0.08)], now: 1) }
            own.score(1)
            XCTAssertTrue(own.candidates.allSatisfy { own.recognised($0, 1) == nil })
            XCTAssertNil(own.highlight)
        #endif
    }

    func testReadingOrderAndShortNames() {
        XCTAssertEqual(
            SeenText.inReadingOrder([line("Rüti", 0.31, x: 0.5), line("10", 0.3, x: 0.1), line("Zytglogge", 0.1)]),
            "Zytglogge\n10\nRüti"
        )
        XCTAssertEqual(StopName.short("Bern, Zytglogge"), "Zytglogge")
        XCTAssertEqual(StopName.short(nil), "")
    }

    func testSideOfTheRoad() throws {
        let st = try aspholzStop()
        XCTAssertEqual(st.edges.count, 2)
        for (i, e) in st.edges.enumerated() {
            let s = try Self.session(at: e.coordinate, accuracy: 3)
            s.findCandidates()
            let c = try XCTUnwrap(s.candidates.first { $0.uic == st.uic }), stand = try XCTUnwrap(s.standing(c, nil))
            XCTAssertEqual(stand.index, i)
            XCTAssertEqual(stand.other, 1 - i)
            let rough = try Self.session(at: e.coordinate, accuracy: 40)
            rough.findCandidates()
            XCTAssertEqual(
                rough.standing(try XCTUnwrap(rough.candidates.first { $0.uic == st.uic }), nil)?.unsure,
                true
            )
        }
    }

    func testYourRideAcrossTheRoad() async throws {
        // on the pavement behind the first edge
        let st = try aspholzStop(), a = st.edges[0], b = st.edges[1]
        let s = try Self.session(
            at: .init(latitude: a.latitude + (a.latitude - b.latitude) * 0.5,
                      longitude: a.longitude + (a.longitude - b.longitude) * 0.5),
            accuracy: 3
        )
        s.findCandidates()
        await show(s, [line("Aspholz", 0.2, 0.08)], now: 10)
        s.score(10)
        var route = ScanRoute(
            uic: st.uic,
            name: st.name,
            edge: 1,
            exact: true,
            line: "32",
            to: "Zürich, Holzerhurd",
            time: Date(timeIntervalSince1970: 1_800_000_000)
        )
        var text = s.sheet(now: 10, route: route).lines.last!
        XCTAssertEqual(text.kind, .warning)
        XCTAssertTrue(
            text.text.hasPrefix("Your 32 to Holzerhurd at 09:00 leaves from the other side of the road: ") && text.text
                .hasSuffix(". Cross over."),
            text.text
        )
        route.edge = 0
        text = s.sheet(now: 10, route: route).lines.last!
        XCTAssertTrue(text.good && text.text.contains("leaves from this side of the road: "), text.text)
        // the engine says which edge it leaves from now
        var due = Kante_V1_DueResponse(), d = Kante_V1_Due()
        d.line.name = "32"
        d.headsign = "Zürich, Holzerhurd"
        d.state = .approaching
        d.etaS = 170
        d.departBearing = Float(st.edges[1].bearing ?? 0)
        due.due = [d]
        s.checkRoute(route, due: due, now: 11)
        XCTAssertEqual(s.routeLive?.edge, 1)
        text = s.sheet(now: 11, route: route).lines.last!
        XCTAssertTrue(text.text.contains("(arriving in 3 min) leaves from the other side of the road"), text.text)
        XCTAssertFalse(s.needsRouteCheck(route, 50))
        XCTAssertTrue(s.needsRouteCheck(route, 57))
        route.uic = 1
        route.name = "Zürich, Zehntenhausplatz"
        XCTAssertEqual(
            s.sheet(now: 10, route: route).lines.last?.text,
            "Your 32 leaves from Zürich, Zehntenhausplatz, not from this stop."
        )
    }

    func testAnAnswerForTheLastPictureIsDropped() {
        let s = ScanSession(), asked = s.generation
        s.update(7, askedIn: asked) { $0.departuresBusy = true }
        XCTAssertTrue(s.evidence(7).departuresBusy)
        s.reset() // (a photo in place of the camera)
        s.update(7) { $0.departuresBusy = true }
        s.update(7, askedIn: asked) { ($0.departuresBusy, $0.departuresFailed) = (false, true) }
        XCTAssertTrue(s.evidence(7).departuresBusy, "its own request is still out")
        XCTAssertFalse(s.evidence(7).departuresFailed)
    }

    func testPhotosRecogniseAfterThreeClearPictures() throws {
        let s = try Self.session(at: .init(latitude: 46.9488, longitude: 7.4391), accuracy: 60)
        s.findCandidates()
        s.score(0)
        XCTAssertGreaterThan(s.candidates.count, 1)
        let top = s.candidates[0].uic
        func photo(_ ref: String, _ v: [Int8]) -> StopPhoto {
            StopPhoto(
                source: "commons",
                provenance: "wd",
                edge: nil,
                heading: nil,
                ref: ref,
                credit: "A",
                licence: "CC0",
                fingerprint: v
            )
        }
        s.photosOf = { $0 == top ? [photo("a", [100, 0, 0]), photo("both", [0, 0, 1])] : [
            photo("both", [0, 0, 1]),
            photo("b\($0)", [60, 80, 0])
        ] }
        for t in 1 ... 3 {
            XCTAssertNil(s.recognised(s.candidates[0], Double(t)))
            s.comparePhotos([1, 0, 0], now: Double(t))
        }
        XCTAssertEqual(s.evidence(top).visStreak, 3)
        XCTAssertTrue(s.candidates[0].geoTop, "clearly the nearest")
        XCTAssertEqual(s.recognised(s.candidates[0], 3), .photo)
        XCTAssertNil(s.recognised(s.candidates[0], 9.1), "not for longer than six seconds")
        XCTAssertEqual(s.sheet(now: 3, route: nil).photo?.credit, "Closest reference photo: A, CC0")
    }

    func testPhotoLinks() {
        let c = StopPhoto.links("c:1/11/Tram_X.jpg/500px-Tram_X.jpg")
        XCTAssertEqual(
            c.thumb?.absoluteString,
            "https://upload.wikimedia.org/wikipedia/commons/thumb/1/11/Tram_X.jpg/500px-Tram_X.jpg"
        )
        XCTAssertEqual(c.page?.absoluteString, "https://commons.wikimedia.org/wiki/File:Tram_X.jpg")
        let p = StopPhoto
            .links(
                "t:0123456789abcdef:p:https://panoramax.openstreetmap.fr/derivates/1e/ae/80/08/95e9-40ee-8daf-604716705981/sd.jpg"
            )
        XCTAssertEqual(p.thumb?.lastPathComponent, "0123456789abcdef.webp")
        XCTAssertEqual(
            p.page?.absoluteString,
            "https://api.panoramax.xyz/#focus=pic&pic=1eae8008-95e9-40ee-8daf-604716705981"
        )
        XCTAssertNil(
            StopPhoto
                .links("p:https://panoramax.openstreetmap.fr/derivates/1e/ae/80/08/95e9-40ee-8daf-604716705981/sd.jpg")
                .thumb,
            "never from its own server"
        )
        XCTAssertNil(StopPhoto.links("x:javascript:alert(1)").page)
    }

    func testTiles() throws {
        let index = try XCTUnwrap(Self.index)
        XCTAssertGreaterThan(index.tiles.count, 5000)
        let around = index.tiles(west: 8.49, south: 47.41, east: 8.52, north: 47.43)
        XCTAssertFalse(around.isEmpty)
        let tiles = StopImagesIndex.tiles(pack: try RepoFiles.data("data/stop-images/p/\(around[0].pack).js"))
        XCTAssertNotNil(tiles[around[0].key])
        XCTAssertTrue(tiles.values.flatMap(\.photos.values).joined().allSatisfy { $0.values.count == 128 })
        XCTAssertTrue(StopImagesIndex.tiles(pack: Data("STOP_IMAGES_TILE(\"1_2\",{broken".utf8)).isEmpty)
    }

    func testVehicleBoxes() {
        // two boxes of one bus, a car on it, a faint one
        let rows: [Float] = [224, 112, 64, 32, 0.9, 0.9, 0.1, 0.05, 226, 112, 64, 32, 0.8, 0.8, 0.1, 0.05,
                             100, 100, 50, 50, 0.9, 0.4, 0.1, 0.9, 300, 60, 50, 50, 0.5, 0.5, 0.1, 0.1]
        let got = rows.withUnsafeBufferPointer { VehicleBoxes.decode($0, width: 832, height: 416) }
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0].score, 0.81, accuracy: 1e-6)
        for (a, b) in zip(
            [got[0].box.x, got[0].box.y, got[0].box.w, got[0].box.h],
            [384.0 / 832, 192.0 / 416, 128.0 / 832, 64.0 / 416]
        ) { XCTAssertEqual(a, b, accuracy: 1e-6) }
    }
}
