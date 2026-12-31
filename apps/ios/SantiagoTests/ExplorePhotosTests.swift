// LOGIC_TEST
import ImageIO
import os
import XCTest
@testable import Santiago

/// Which photo a suggestion has, whose it is, and that white words can be read on it.
final class ExplorePhotosTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private func at(_ s: String) -> Date {
        AppClock.parse(s)!
    }
    private var winter: Date { at("2027-01-14T09:00") }
    private var summer: Date { at("2027-07-15T09:00") }

    private func photo(_ file: String, _ more: [String: Any] = [:]) -> [String: Any] {
        [
            "file": file,
            "commons": "File:\(file)",
            "source": "https://commons.wikimedia.org/wiki/File:\(file)",
            "author": "Ann",
            "licence": "CC BY 4.0",
            "licenceURL": "https://creativecommons.org/licenses/by/4.0",
            "focus": [0.3, 0.4],
            "tone": "#5A7F9C",
            "bundled": true
        ]
        .merging(more) { $1 }
    }
    private func photos(activities: [String: Any] = [:], places: [String: Any] = [:]) throws -> ExplorePhotos {
        try JSONDecoder().decode(
            ExplorePhotos.self,
            from: JSONSerialization.data(withJSONObject: ["activities": activities, "places": places])
        )
    }
    private func suggestion(_ id: String, _ why: Suggestion.Why, day: Date? = nil,
                            travel: ExploreTravel? = nil) -> Suggestion
    {
        Suggestion(
            id: id,
            kind: Suggestion.Kind(rawValue: String(id.split(separator: ":")[0]))!,
            name: "Name",
            why: why,
            at: SportPoint(7.4, 46.9),
            km: 12,
            travel: travel,
            day: day
        )
    }

    // MARK: Which

    /// A named place never has the photo of another one. Only what one does there has an example, and that says so.
    func testANamedPlaceHasItsOwnPhotoOrNone() throws {
        let p = try photos(
            activities: [
                "ski": [photo("skier.jpg")],
                "event": [photo("concert.jpg")],
                "castle": [photo("castle.jpg")],
                "town": [photo("town.jpg")],
                "trip": [photo("trip.jpg")]
            ],
            places: [
                "ski/murren": photo("murren.jpg"),
                "sights/isos/1": photo("aarau.jpg"),
                "sights/isos/2": photo("zug.jpg", ["bundled": false, "line": ["en": "By the lake"]])
            ]
        )
        let ski = suggestion("ski:murren", .lifts(open: nil, all: 17)), other = suggestion(
            "ski:elm",
            .lifts(open: nil, all: 5)
        ), event = suggestion("event:1", .event(start: winter, end: nil, venue: ""))
        let town = suggestion("trip:isos/1", .sight(kind: "town")), away = suggestion(
            "trip:isos/2",
            .sight(kind: "town")
        ), castle = suggestion("trip:node/7", .visit(kind: "castle", from: nil, until: "17:00"))
        let got = p.picks(for: [ski, other, event, town, away, castle], now: winter, there: [])
        func see(_ s: Suggestion) -> [String?]? {
            got[s.id].map { [
                $0.photo?.file,
                "\($0.isOfPlace)",
                "\($0.isExample)",
                $0.next?.file
            ] }
        }
        XCTAssertEqual(see(ski), ["murren.jpg", "true", "false", nil])
        XCTAssertEqual(see(other), ["skier.jpg", "false", "true", nil])
        XCTAssertEqual(see(event), ["concert.jpg", "false", "true", nil])
        XCTAssertEqual(see(town), ["aarau.jpg", "true", "false", nil])
        XCTAssertEqual(see(away), [nil, "false", "false", "zug.jpg"], "a plain card until its own has come")
        XCTAssertEqual(got[away.id]?.tone?.file, "zug.jpg", "in its colour")
        XCTAssertNil(see(castle))
        XCTAssertNil(
            p.picks(for: [suggestion("hike:1.01", .hike(minutes: 60, light: winter))], now: winter)["hike:1.01"],
            "nothing: its tone is shown"
        )
        // offline the same, and in the list
        XCTAssertNil(p.picks(for: [away], now: winter, missing: ["zug.jpg"], there: [])[away.id]?.photo)
        let row = ExploreRow(
            id: "isos/2",
            title: "Zug",
            line: "",
            place: .init(
                id: "isos/2",
                kind: "town",
                name: "Zug",
                town: "",
                hours: "",
                website: "",
                wheelchair: "",
                at: SportPoint(8.5, 47.2)
            )
        )
        for missing: Set<String> in [[], ["zug.jpg"]] {
            let pick = try XCTUnwrap(p.pick(for: row, of: .trips, winter, missing: missing, there: []))
            XCTAssertNil(pick.photo)
            XCTAssertNil(pick.line)
        }
    }

    func testTheSeason() throws {
        let p = try photos(
            activities: ["hike": [
                photo("meadow.jpg", ["season": "summer"]),
                photo("snow.jpg", ["season": "winter"]),
                photo("any.jpg")
            ]],
            places: [
                "hikes/1.01": ["winter": photo("w.jpg"), "summer": photo("s.jpg")],
                "hikes/1.02": photo("only.jpg", ["season": "summer"]),
                "sights/node/1": photo("peak.jpg", ["season": "summer"]),
                "sights/isos/1": photo("town.jpg", ["season": "summer"])
            ]
        )
        XCTAssertEqual(p.ofPlace(["hikes/1.01"], winter)?.file, "w.jpg")
        XCTAssertEqual(p.ofPlace(["hikes/1.01"], summer)?.file, "s.jpg")
        XCTAssertEqual(
            Set((0 ..< 4).compactMap { p.ofKind(["hike"], winter, turn: $0)?.file }),
            ["snow.jpg", "any.jpg"]
        )
        XCTAssertEqual(
            Set((0 ..< 4).compactMap { p.ofKind(["hike"], summer, turn: $0)?.file }),
            ["meadow.jpg", "any.jpg"]
        )
        // for Saturday the season of Saturday
        let hike = suggestion("hike:1.01", .hike(minutes: 60, light: winter), day: summer)
        XCTAssertEqual(p.picks(for: [hike], now: winter)[hike.id]?.photo?.file, "s.jpg")
        // no meadow in the snow: an example in place of the hike's own, none for the viewpoint; a town is itself all year round
        let green = suggestion("hike:1.02", .hike(minutes: 60, light: winter)), peak = suggestion(
            "trip:node/1",
            .sight(kind: "viewpoint")
        ), town = suggestion("trip:isos/1", .sight(kind: "town"))
        let cold = p.picks(for: [green, peak, town], now: winter), warm = p.picks(for: [green, peak, town], now: summer)
        XCTAssertEqual(cold[green.id]?.isExample, true)
        XCTAssertNil(cold[green.id]?.next)
        XCTAssertNil(cold[peak.id])
        XCTAssertEqual(cold[town.id]?.photo?.file, "town.jpg")
        XCTAssertEqual([green, peak, town].map { warm[$0.id]?.photo?.file }, ["only.jpg", "peak.jpg", "town.jpg"])
        XCTAssertNil(p.pick(for: ExploreRow(id: "s:1.02", title: "", line: ""), of: .hikes, winter))
        XCTAssertNotNil(p.pick(for: ExploreRow(id: "s:1.02", title: "", line: ""), of: .hikes, summer))
    }

    func testNoPhotoTwiceWhileThereAreOthers() throws {
        let p = try photos(activities: ["ski": [photo("a.jpg"), photo("b.jpg"), photo("c.jpg")]])
        let list = (1 ... 4).map { suggestion("ski:\($0)", .lifts(open: nil, all: 4)) }
        let got = p.picks(for: list, now: winter, without: ["a.jpg"])
        XCTAssertEqual(list.prefix(2).compactMap { got[$0.id]?.photo?.file }, ["b.jpg", "c.jpg"])
        XCTAssertNotNil(got["ski:4"], "then one again")
        // the first two go: the others do not change under one's eyes
        let next = p.picks(
            for: [list[2], suggestion("ski:9", .lifts(open: nil, all: 4))],
            now: winter,
            before: p.picks(for: Array(list.prefix(3)), now: winter)
        )
        XCTAssertEqual(next["ski:3"]?.photo?.file, "c.jpg")
        XCTAssertEqual(next["ski:9"]?.photo?.file, "a.jpg")
        // the photo of a place on the page does not stand for another one there
        let two = try photos(
            activities: ["ski": [photo("elm.jpg"), photo("other.jpg")]],
            places: ["ski/elm": photo("elm.jpg")]
        ), both = ["ski:arosa", "ski:elm"].map { suggestion($0, .lifts(open: nil, all: 4)) }
        XCTAssertEqual(
            both.compactMap { two.picks(for: both, now: winter)[$0.id]?.photo?.file },
            ["other.jpg", "elm.jpg"]
        )
    }

    /// Offline: what cannot be loaded gives way to the next best, last to a photo of the kind, which is said to be one.
    func testWhatCannotBeLoaded() throws {
        let p = try photos(
            activities: ["ski": [photo("a.jpg"), photo("b.jpg")]],
            places: ["ski/1": ["winter": photo("w.jpg"), "summer": photo("s.jpg")]]
        )
        let ski = suggestion("ski:1", .lifts(open: nil, all: 4))
        func file(_ missing: Set<String>) -> [String]? {
            p.picks(for: [ski], now: winter, missing: missing)[ski.id]
                .flatMap { p in p.photo.map { [
                    $0.file,
                    "\(p.isOfPlace)"
                ] } }
        }
        XCTAssertEqual(file([]), ["w.jpg", "true"])
        XCTAssertEqual(file(["w.jpg"]), ["s.jpg", "true"])
        XCTAssertEqual(file(["w.jpg", "s.jpg"]), ["a.jpg", "false"])
        XCTAssertEqual(file(["w.jpg", "s.jpg", "a.jpg"]), ["b.jpg", "false"])
        XCTAssertNil(file(["w.jpg", "s.jpg", "a.jpg", "b.jpg"]))
    }

    /// Until the place's own is loaded an example of what one does there stands in, and the words say nothing that this one does not show.
    func testUntilItIsLoaded() throws {
        let line = ["line": ["en": "High above the valley"]]
        let p = try photos(activities: ["ski": [photo("a.jpg"), photo("b.jpg")], "castle": [photo("castle.jpg")]],
                           places: [
                               "ski/1": photo("own.jpg", ["bundled": false].merging(line) { $1 }),
                               "ski/2": photo("in.jpg")
                           ])
        let one = suggestion("ski:1", .lifts(open: nil, all: 4)), two = suggestion("ski:2", .lifts(open: nil, all: 4))
        func see(_ x: ExplorePhotos.Pick?) -> [String?] {
            [x?.photo?.file, x.map { "\($0.isOfPlace)" }, x?.next?.file]
        }
        let first = p.picks(for: [one, two], now: winter, there: [])
        XCTAssertEqual(see(first[one.id]), ["a.jpg", "false", "own.jpg"])
        XCTAssertEqual(see(first[two.id]), ["in.jpg", "true", nil], "what the app has is there")
        XCTAssertEqual(
            ExploreText.line(one, first[one.id], data: ExploreData(), now: winter),
            "4 ski lifts",
            "its own line belongs to its own photo"
        )
        // the same one stands there while it is loaded, though another would be free by now, and when it cannot be had
        let later = p.picks(for: [two, one], now: winter, before: first, without: ["b.jpg"], there: [])
        XCTAssertEqual(see(later[one.id]), ["a.jpg", "false", "own.jpg"])
        let never = p.picks(for: [one], now: winter, before: first, missing: ["own.jpg"], there: [])[one.id]
        XCTAssertEqual(see(never), ["a.jpg", "false", nil])
        let come = p.picks(for: [one], now: winter, before: first, there: ["own.jpg"])[one.id]
        XCTAssertEqual(see(come), ["own.jpg", "true", nil])
        XCTAssertEqual(come?.line?["en"], "High above the valley")

        // in a list the same, and without one of its own there is none
        let row = ExploreRow(id: "1", title: "Elm", line: "")
        XCTAssertEqual(p.pick(for: row, of: .ski, winter, there: [])?.next?.file, "own.jpg")
        XCTAssertEqual(p.pick(for: row, of: .ski, winter, there: []), p.pick(for: row, of: .ski, winter, there: []))
        XCTAssertEqual(see(p.pick(for: row, of: .ski, winter, missing: ["own.jpg"], there: [])).last, .some(nil))
        XCTAssertEqual(p.pick(for: row, of: .ski, winter, missing: ["own.jpg"], there: [])?.isOfPlace, false)
        XCTAssertEqual(see(p.pick(for: row, of: .ski, winter, there: ["own.jpg"])), ["own.jpg", "true", nil])
        XCTAssertNil(p.pick(for: ExploreRow(id: "9", title: "Elm", line: ""), of: .ski, winter))
    }

    /// Commons is asked for two at a time, for none twice at once, never for what has gone by, and not at all for a while after "too much".
    func testTheDoor() async throws {
        let door = PhotoDoor(), now = OSAllocatedUnfairLock(initialState: (
            inside: [String](),
            most: 0,
            twice: false,
            done: 0
        ))
        await withTaskGroup(of: Void.self) { group in
            for i in 0 ..< 12 {
                group.addTask {
                    let name = "\(i / 2)"
                    _ = await door.pass(name) {
                        now
                            .withLock {
                                $0.twice = $0.twice || $0.inside.contains(name); $0.inside.append(name); $0.most = max(
                                    $0.most,
                                    $0.inside.count
                                )
                            }
                        try? await Task.sleep(for: .milliseconds(5))
                        now.withLock { s in s.inside.remove(at: s.inside.firstIndex(of: name)!); s.done += 1 }
                        return i
                    }
                }
            }
        }
        XCTAssertEqual(now.withLock { [$0.most, $0.done] }, [2, 12])
        XCTAssertFalse(now.withLock { $0.twice })

        // two are in, a third waits and goes
        let open = AsyncStream.makeStream(of: Void.self), inside = AsyncStream.makeStream(of: Void.self)
        let two = ["a", "b"]
            .map { name in Task { await door.pass(name) { inside.continuation.yield(); for await _ in
                    open.stream { break }; return 1
            } } }
        var came = inside.stream.makeAsyncIterator()
        await came.next(); await came.next()
        let third = Task { await door.pass("c") { XCTFail("nobody waits for it"); return 1 } }
        third.cancel()
        let none = await third.value
        XCTAssertNil(none)
        open.continuation.finish()
        for t in two { let got = await t.value; XCTAssertEqual(got, 1) }

        let before = await door.isClosed
        await door.close(for: .seconds(60))
        let after = await door.isClosed
        XCTAssertEqual([before, after], [false, true])
        let closed = await door.pass("d") { XCTFail("it is closed"); return 1 }
        XCTAssertNil(closed)
        XCTAssertEqual(
            [nil, "120", "1", "9999", "Wed, 21 Oct"].map { PhotoDoor.pause($0) },
            [60, 120, 10, 600, 60].map { .seconds($0) }
        )
    }

    /// One that may still go again has no photo of its own yet.
    func testOneThatIsStillAskedAbout() throws {
        let p = try photos(activities: ["ski": [photo("kind.jpg")]], places: ["ski/1": photo("own.jpg")])
        var ski = suggestion("ski:1", .lifts(open: nil, all: 4))
        ski.isAsked = true
        XCTAssertEqual(p.picks(for: [ski], now: winter)[ski.id]?.photo?.file, "kind.jpg")
    }

    /// What the door did not let through is not missing: it comes as soon as the door is open again. And what was forgotten does not come back with
    /// a photo that was on its way.
    func testTheShelf() {
        var s = PhotoShelf(there: ["old"])
        s.came("a", era: 0)
        s.failed("b", isClosed: false, era: 0)
        s.failed("c", isClosed: true, era: 0)
        XCTAssertEqual([s.there, s.missing], [["old", "a"], ["b"]])
        s.retry()
        XCTAssertEqual(s.missing, [])
        XCTAssertEqual(s.turn, 1, "all that wait ask again")
        s.retry()
        XCTAssertEqual(s.turn, 1, "once")
        s.failed("c", isClosed: true, era: 0)
        s.retry()
        XCTAssertEqual(s.turn, 2, "also where none is missing")
        s.forget()
        s.came("late", era: 0)
        s.failed("late", isClosed: false, era: 0)
        XCTAssertEqual([s.there, s.missing], [[], []])
        s.came("new", era: s.era)
        XCTAssertEqual(s.there, ["new"])
    }

    func testTheFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "photos-\(UUID())"), files = PhotoFiles(
            folder: folder,
            most: 250
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        func age(_ name: String, _ s: TimeInterval) throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -s)],
                ofItemAtPath: folder.appending(path: name).path(percentEncoded: false)
            )
        }
        XCTAssertNotNil(files.keep(Data(count: 100), "a-b.jpg", width: 960, era: 0))
        XCTAssertNotNil(files.keep(Data(count: 100), "c.jpg", width: 500, era: 0))
        XCTAssertEqual(files.names(), ["a-b.jpg", "c.jpg"])
        XCTAssertEqual(files.find("a-b.jpg", width: 500)?.lastPathComponent, "960px-a-b.jpg", "a larger one does")
        XCTAssertNil(files.find("c.jpg", width: 960))
        XCTAssertEqual(files.find("c.jpg", width: 960, orSmaller: true)?.lastPathComponent, "500px-c.jpg")
        try age("960px-a-b.jpg", 60)
        XCTAssertEqual(files.keep(Data(count: 100), "d.jpg", width: 500, era: 0)?.gone, ["a-b.jpg"], "the oldest goes")
        // erased while one is loaded
        let era = files.era
        files.forget()
        XCTAssertNil(files.keep(Data(count: 100), "late.jpg", width: 500, era: era))
        XCTAssertEqual(files.names(), [])
        XCTAssertNotNil(files.keep(Data(count: 100), "new.jpg", width: 500, era: files.era))
    }

    /// The app keeps its pages alive: until Explore is opened there is one photo, and behind the map none once the memory was short.
    func testTheStage() {
        var s = PhotoStage()
        func makes() -> [Bool] {
            [s.makes(first: true), s.makes(first: false)]
        }
        XCTAssertEqual(makes(), [true, false])
        s.turn(inFront: true)
        XCTAssertEqual(makes(), [true, true])
        s.memoryIsShort()
        XCTAssertEqual(makes(), [true, true], "what one looks at stays")
        s.turn(inFront: false)
        XCTAssertEqual(makes(), [true, true], "at once there when one comes back")
        s.memoryIsShort()
        XCTAssertEqual(makes(), [false, false])
        XCTAssertTrue(s.makesNone)
        s.turn(inFront: true)
        XCTAssertEqual(makes(), [true, true])
        var never = PhotoStage()
        never.turn(inFront: false)
        XCTAssertEqual([never.makes(first: true), never.makes(first: false)], [true, false])
        never.memoryIsShort()
        XCTAssertFalse(never.makes(first: true))
    }

    // MARK: Whose, and where from

    /// Without author, licence or page a photo may not be shown; one that cannot be read takes no other with it.
    func testOnlyNamedPhotos() throws {
        let p = try photos(
            activities: [
                "ski": [
                    photo("a.jpg", ["author": ""]),
                    [:],
                    ["file": 7],
                    photo("b.jpg"),
                    photo("c.jpg", ["focus": "x"])
                ],
                "event": photo("e.jpg", ["licence": ""])
            ],
            places: [
                "ski/1": photo("d.jpg", ["source": "http://commons.wikimedia.org/x"]),
                "ski/2": ["winter": photo("w.jpg"), "summer": ["file": "s.jpg"]],
                "ski/3": "?",
                "ski/4": photo("f.jpg")
            ]
        )
        XCTAssertEqual(p.activities.mapValues { $0.map(\.file) }, ["ski": ["b.jpg"]])
        XCTAssertEqual(p.places.mapValues { $0.map(\.file) }, ["ski/2": ["w.jpg"], "ski/4": ["f.jpg"]])
    }

    func testWhereAPhotoMayComeFrom() {
        for (url, isRight) in [
            "https://thumb.wikimedia.org/a.jpg": true,
            "https://wikimedia.org/a": true,
            "HTTPS://Upload.Wikimedia.org/a": true,
            "http://upload.wikimedia.org/a": false,
            "https://evilwikimedia.org/a": false,
            "https://wikimedia.org.evil.com/a": false,
            "https://evil.com/wikimedia.org": false,
            "file:///a": false
        ] {
            XCTAssertEqual(ExplorePhoto.isWikimedia(URL(string: url)!), isRight, url)
        }
    }

    func testEveryPhotoIsNamedOnce() throws {
        let p = try photos(
            activities: ["ski": [photo("b_c.jpg"), photo("a.jpg")]],
            places: ["ski/1": photo("a.jpg"), "ski/2": photo("d.jpg", ["source": ""])]
        )
        XCTAssertEqual(p.credits.map(\.title), ["a", "b c"])
        XCTAssertEqual(
            p.credits.first.map { [$0.author, $0.licence, $0.terms?.absoluteString] },
            ["Ann", "CC BY 4.0", "https://creativecommons.org/licenses/by/4.0"]
        )
    }

    func testCreditAndAddress() throws {
        let p = try XCTUnwrap(photos(activities: ["ski": photo("x.jpg", ["commons": "File:Mürren & Eiger (1).jpg"])])
            .activities["ski"]?.first)
        XCTAssertEqual(p.credit, "Ann, CC BY 4.0")
        XCTAssertEqual(
            p.address(width: 700)?.absoluteString,
            "https://thumb.wikimedia.org/wikipedia/commons/thumb/b/b3/M%C3%BCrren_%26_Eiger_(1).jpg/960px-M%C3%BCrren_%26_Eiger_(1).jpg"
        )
        XCTAssertEqual(p.address(width: 5000)?.lastPathComponent.hasPrefix("1920px-"), true)
        let small = try XCTUnwrap(photos(activities: ["ski": photo(
            "x.jpg",
            ["commons": "File:A.jpg", "size": [1200, 800]]
        )]).activities["ski"]?.first)
        XCTAssertEqual(small.address(width: 1900)?.lastPathComponent, "960px-A.jpg", "no larger than it is")
        XCTAssertNil(try photos(activities: ["ski": photo("x.jpg", ["commons": "File:A.tif"])]).activities["ski"]?
            .first?.address(width: 500))
        XCTAssertNil(
            try photos(activities: ["ski": photo("x.jpg", ["commons": NSNull()])]).activities["ski"]?.first?
                .address(width: 500),
            "only in the app"
        )
    }

    /// The app's own: each names author, licence and page, and what says it is in the app is.
    func testTheAppsOwnPhotos() throws {
        let (p, folder) = try own()
        let all = (p.activities.values.flatMap(\.self) + p.places.values.flatMap(\.self))
        for photo in all {
            XCTAssertFalse(photo.author.isEmpty, photo.file)
            XCTAssertFalse(photo.licence.isEmpty, photo.file)
            XCTAssertNotNil(photo.page, photo.file)
            XCTAssertTrue(photo.licenceURL?.hasPrefix("https://") ?? false, photo.file)
            XCTAssertTrue((0 ... 1).contains(photo.focus.x) && (0 ... 1).contains(photo.focus.y), photo.file)
            if photo.isBundled { XCTAssertTrue(
                FileManager.default.fileExists(atPath: folder.appending(path: photo.file).path(percentEncoded: false)),
                "\(photo.file) is not there"
            ) } else { XCTAssertNotNil(photo.address(width: 960), photo.file) }
        }
        XCTAssertEqual(
            p.activities.values.flatMap(\.self).filter { !$0.isBundled }.map(\.file),
            [],
            "these stand in for those that are loaded"
        )
        for kind in ["ski", "hike", "mtb", "event", "trip"] { XCTAssertFalse(
            p.activities[kind]?.filter(\.isBundled).isEmpty ?? true,
            "no photo of \(kind) in the app"
        ) }
        let d = ExploreData { name in try? Data(contentsOf: folder.appending(path: "\(name).json")) }
        let known = Set(d.ski.map { "ski/\($0.id)" } + d.mtb.map { "mtb/\($0.id)" } + d.hikes
            .map { "hikes/\($0.id)" } + d.trips.map { "\($0.isOutside ? "sights" : "trips")/\($0.id)" })
        XCTAssertEqual(Set(p.places.keys).subtracting(known).sorted(), [], "photos of places that are not in the data")
    }

    private func own() throws -> (ExplorePhotos, URL) {
        let root = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            .map { URL(filePath: $0) } ?? URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Santiago/Resources/Data")
        let folder = root.appending(path: "Explore")
        return (ExplorePhotos.read(try Data(contentsOf: folder.appending(path: "photos.json"))), folder)
    }

    // MARK: White words

    func testAShadeAsDeepAsNeededAndOfThePhotosOwnColour() {
        let snow = PhotoGround.Pixel(red: 0.93, green: 0.95, blue: 0.98), forest = PhotoGround.Pixel(
            red: 0.05,
            green: 0.12,
            blue: 0.06
        ), lake = PhotoGround.Pixel(red: 0.2, green: 0.6, blue: 0.62)
        XCTAssertEqual(PhotoShade.needed([forest], hue: 0.35), .none, "dark enough as it is")
        XCTAssertEqual(PhotoShade.needed([PhotoGround.Pixel](), hue: 0), .none)
        for (p, hue) in [(snow, 0.58), (snow, 0.08), (snow, 0.3), (lake, 0.5)] {
            for contrast in [PhotoShade.words, PhotoShade.strong] {
                let s = PhotoShade.needed([p], hue: hue, contrast: contrast), l = PhotoShade.luminance(
                    p.red * s.red,
                    p.green * s.green,
                    p.blue * s.blue
                )
                XCTAssertGreaterThanOrEqual(PhotoShade.contrast(l), contrast)
                XCTAssertLessThan(PhotoShade.contrast(l), contrast * 1.16, "and no darker")
            }
        }
        let blue = PhotoShade.needed([snow], hue: 0.58)
        XCTAssertGreaterThan(blue.blue, blue.red * 1.8, "snow gets a blue shadow, no grey")
        for hue in [0, 0.08, 0.2, 0.35, 0.8] {
            let s = PhotoShade.needed([snow], hue: hue), all = [s.red, s.green, s.blue]
            XCTAssertLessThan(
                all.max()! - all.min()!,
                all.max()! * 0.2,
                "any other colour as strong as that looks like a filter"
            )
        }
    }

    /// The word on a tile is not written over a face, and in the first one the face lies above the strip.
    func testATileShowsItsSubject() throws {
        let p = try photos(activities: [
            "ski": [photo("left.jpg", ["focus": [0.28, 0.35]]), photo("right.jpg", ["focus": [0.6, 0.5]])],
            "trip": photo("only.jpg", ["focus": [0.1, 0.5]])
        ])
        XCTAssertEqual(p.ofTile("ski", winter, isTitleLeft: true)?.file, "right.jpg")
        XCTAssertEqual(p.ofTile("ski", winter, isTitleLeft: false)?.file, "left.jpg")
        XCTAssertEqual(p.ofTile("trip", winter, isTitleLeft: true)?.file, "only.jpg", "there is no other")
        XCTAssertNil(p.ofTile("mtb", winter, isTitleLeft: true))
        let place = CGSize(width: 362, height: 236), f = PhotoCrop.frame(
            of: CGSize(width: 1200, height: 1500),
            focus: CGPoint(x: 0.5, y: 0.5),
            in: place,
            height: 0.3
        )
        XCTAssertEqual(f.minY + f.height * 0.5, 236 * 0.3, accuracy: 0.01)
        XCTAssertEqual(
            PhotoCrop.frame(of: CGSize(width: 1200, height: 1500), focus: CGPoint(x: 0.5, y: 0), in: place, height: 0.3)
                .minY,
            0,
            "never an empty stripe"
        )
    }

    func testTheFocusStaysInSight() {
        let wide = CGSize(width: 1500, height: 1000), tall = CGSize(width: 400, height: 600)
        for x in [0.0, 0.1, 0.5, 0.9, 1] {
            let f = PhotoCrop.frame(of: wide, focus: CGPoint(x: x, y: 0.5), in: tall)
            XCTAssertLessThanOrEqual(f.minX, 0)
            XCTAssertGreaterThanOrEqual(f.maxX, tall.width - 0.01)
            XCTAssertEqual(f.height, 600, accuracy: 0.01)
            let spot = f.minX + f.width * x
            XCTAssertTrue((-0.01 ... 400.01).contains(spot), "\(x)")
        }
        let part = PhotoCrop.part(
            of: wide,
            focus: CGPoint(x: 0.5, y: 0.5),
            in: tall,
            under: CGRect(x: 0, y: 400, width: 400, height: 200)
        )
        XCTAssertEqual(part.minY, 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(part.width, 400.0 / 900, accuracy: 0.001)
    }

    /// A wide photo behind a tall card: only that part is kept, around its focus, never larger than the photo is.
    func testOnlyWhatIsShownIsKept() throws {
        let c = try XCTUnwrap(CGContext(
            data: nil,
            width: 300,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(
            x: 0,
            y: 0,
            width: 300,
            height: 200
        ))
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); c.fill(CGRect(
            x: 200,
            y: 0,
            width: 100,
            height: 200
        ))
        let data = NSMutableData(), to = try XCTUnwrap(CGImageDestinationCreateWithData(
            data,
            "public.png" as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(to, try XCTUnwrap(c.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(to))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
        let small = try XCTUnwrap(PhotoCrop.cut(
            source,
            focus: CGPoint(x: 0.9, y: 0.5),
            to: CGSize(width: 50, height: 100)
        ))
        XCTAssertEqual([small.width, small.height], [50, 100])
        XCTAssertGreaterThan(
            try XCTUnwrap(PhotoGround(small)).pixels(in: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)).map(\.blue)
                .min() ?? 0,
            0.9,
            "its right end"
        )
        let large = try XCTUnwrap(PhotoCrop.cut(
            source,
            focus: CGPoint(x: 0.1, y: 0.5),
            to: CGSize(width: 500, height: 1000)
        ))
        XCTAssertEqual([large.width, large.height], [100, 200])
        XCTAssertGreaterThan(
            try XCTUnwrap(PhotoGround(large)).pixels(in: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)).map(\.red)
                .min() ?? 0,
            0.9,
            "its left end"
        )
    }

    /// One is decoded at a time, and those nobody waits for any more not at all.
    func testOneAfterTheOther() async {
        let line = PhotoLine(), now = OSAllocatedUnfairLock(initialState: (running: 0, most: 0, done: 0))
        await withTaskGroup(of: Int?.self) { group in
            for i in 0 ..< 12 {
                group.addTask {
                    await line.turn {
                        now.withLock { $0.running += 1; $0.most = max($0.most, $0.running) }
                        Thread.sleep(forTimeInterval: 0.005)
                        now.withLock { $0.running -= 1; $0.done += 1 }
                        return i
                    }
                }
            }
            var got = Set<Int>()
            for await i in group { if let i { got.insert(i) } }
            XCTAssertEqual(got, Set(0 ..< 12))
        }
        XCTAssertEqual(now.withLock { $0.most }, 1)
        let gone = Task {
            withUnsafeCurrentTask { $0?.cancel() }; return await line.turn { XCTFail("nobody waits for it"); return 1 }
        }
        let none = await gone.value
        XCTAssertNil(none)
    }

    /// The same picture without anything to unpack.
    nonisolated private static func plain(_ file: CGImageSource) -> CGImageSource? {
        let data = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(file, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 8192,
        ] as CFDictionary), let to = CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(to, image, nil)
        return CGImageDestinationFinalize(to) ? CGImageSourceCreateWithData(data, nil) : nil
    }

    /// Every photo of the app, made ready for each place on the page, on a small and a large iPhone, on a white and a dark page: white is read
    /// on it wherever words stand, and its soft end is the page's own colour.
    func testWhiteIsReadOnEveryPhotoOfTheApp() throws {
        let (p, folder) = try own()
        let places: [(name: String, size: CGSize, words: CGFloat, isFromTop: Bool, end: CGFloat)] = [
            ("cover", CGSize(width: 402, height: 660), 380, false, 112), (
                "cover, SE",
                CGSize(width: 375, height: 470),
                300,
                false,
                84
            ),
            ("cover, large text", CGSize(width: 402, height: 874), 640, false, 124), (
                "opened",
                CGSize(width: 402, height: 520),
                250,
                false,
                92
            ),
            ("weekend", CGSize(width: 300, height: 400), 200, false, 0), (
                "wide",
                CGSize(width: 362, height: 236),
                62,
                true,
                0
            ),
            ("tile", CGSize(width: 175, height: 210), 62, true, 0), (
                "row",
                CGSize(width: 362, height: 204),
                80,
                false,
                0
            ),
        ]
        var names = Set<String>()
        let all = (p.activities.values.flatMap(\.self) + p.places.values.flatMap(\.self))
            .filter { $0.isBundled && names.insert($0.file).inserted }
        XCTAssertFalse(all.isEmpty)
        // (hundreds of pictures: four at a time; looked at more finely than the shade was worked out, or a white railing would slip through)
        let wrong = OSAllocatedUnfairLock(initialState: [String]())
        DispatchQueue.concurrentPerform(iterations: 4) { part in
            for (i, photo) in all.enumerated() where i % 4 == part {
                // (read once and kept as it is: each place would read it again)
                guard let file = CGImageSourceCreateWithURL(folder.appending(path: photo.file) as CFURL, nil),
                      let source = Self.plain(file)
                else { wrong.withLock { $0.append("\(photo.file) cannot be read") }; continue }
                for place in places {
                    let f = 400 / place.size.height, h = place.size.height
                    guard let cut = PhotoCrop.cut(
                              source,
                              focus: photo.focus,
                              to: CGSize(width: place.size.width * f, height: 400)
                          ),
                          let ground = PhotoGround(cut)
                    else { wrong.withLock { $0.append("\(photo.file), \(place.name): no picture") }; continue }
                    for (page, contrast) in place.end > 0 || place.isFromTop ? [
                        (1.0, PhotoShade.words),
                        (0.08, PhotoShade.strong)
                    ] : [(1.0, PhotoShade.words)] {
                        let end = place.end > 0 ? PhotoFinish.End(
                            length: place.end,
                            page: .init(red: page, green: page, blue: page)
                        ) : nil
                        let finish = PhotoFinish.of(
                            ground,
                            image: CGSize(width: cut.width, height: cut.height),
                            in: place.size,
                            words: place.words,
                            isFromTop: place.isFromTop,
                            clock: place.end > 0 ? 62 : 0,
                            contrast: contrast,
                            end: end
                        )
                        guard let made = finish.made(of: cut, in: place.size),
                              let seen = PhotoGround(made, side: 240)
                        else { wrong.withLock { $0.append("\(photo.file), \(place.name): not made") }; continue }
                        let words = place.isFromTop ? CGRect(x: 0, y: 0, width: 1, height: place.words / h) : CGRect(
                            x: 0,
                            y: 1 - place.words / h,
                            width: 1,
                            height: (place.words - place.end) / h
                        )
                        let all = seen.pixels(in: words)
                        // (one in three of some ten thousand)
                        let light = stride(from: 0, to: all.count, by: 3).map { all[$0] }
                            .map { PhotoShade.luminance($0.red, $0.green, $0.blue) }
                            .sorted(), got = PhotoShade.contrast(light[Int(Double(light.count - 1) * 0.98)])
                        if got <
                            contrast
                        {
                            wrong.withLock { $0.append("\(photo.file), \(place.name): \(got), not \(contrast)") }
                        }
                        if end != nil,
                           seen.pixels(in: CGRect(x: 0, y: 0.998, width: 1, height: 0.002))
                               .contains(where: { abs($0.green - page) > 0.02 })
                        {
                            wrong.withLock { $0.append("\(photo.file), \(place.name): a line at its foot") }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(wrong.withLock { $0 }.sorted(), [])
    }

    /// The end of a dark photo on a white page: light grows all the way down, no step in it, nothing grey between; blur only where it may be.
    func testTheSoftEnd() throws {
        let c = try XCTUnwrap(CGContext(
            data: nil,
            width: 60,
            height: 400,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        c.setFillColor(CGColor(srgbRed: 0.05, green: 0.14, blue: 0.06, alpha: 1)); c.fill(CGRect(
            x: 0,
            y: 0,
            width: 60,
            height: 400
        ))
        let forest = try XCTUnwrap(c.makeImage()), place = CGSize(width: 60, height: 400),
            ground = try XCTUnwrap(PhotoGround(forest))
        func rows(_ page: Double, blurred: Bool = true) throws -> [PhotoGround.Pixel] {
            let end = PhotoFinish.End(length: 120, page: .init(red: page, green: page, blue: page), isBlurred: blurred)
            let made = try XCTUnwrap(PhotoFinish.of(
                ground,
                image: place,
                in: place,
                words: 200,
                isFromTop: false,
                clock: 0,
                contrast: 4.5,
                end: end
            ).made(of: forest, in: place))
            let g = try XCTUnwrap(PhotoGround(made, side: 400))
            return (0 ..< g.height).map { y in
                let row = g.pixels[(y * g.width) ..< ((y + 1) * g.width)], n = Double(g.width)
                return .init(
                    red: row.reduce(0) { $0 + $1.red } / n,
                    green: row.reduce(0) { $0 + $1.green } / n,
                    blue: row.reduce(0) { $0 + $1.blue } / n
                )
            }
        }
        for blurred in [true, false] {
            let day = try rows(1, blurred: blurred)
            XCTAssertEqual(day[270].green, 0.14, accuracy: 0.01, "under the words nothing goes yet")
            for (a, b) in zip(day[275...], day[276...]) {
                XCTAssertGreaterThan(b.green - a.green, -0.004)
                XCTAssertLessThan(b.green - a.green, 0.03, "no line")
            }
            let half = try XCTUnwrap(day.first { $0.green > 0.55 })
            XCTAssertGreaterThan(half.green - half.red, 0.04, "in a breath of the forest's green, not in grey")
        }
        let night = try rows(0.08)
        XCTAssertLessThan(night[280...].map(\.green).max() ?? 1, 0.15, "into a dark page it only sinks")
        let end = PhotoFinish.End(length: 120, page: .init(red: 1, green: 1, blue: 1))
        XCTAssertEqual(end.blur(at: 200, of: 400), 0)
        XCTAssertEqual(end.blur(at: 399, of: 400), PhotoFinish.End.blur, accuracy: 0.5)
        var plain = end
        plain.isBlurred = false
        XCTAssertEqual(plain.blur(at: 399, of: 400), 0, "Reduce Transparency")
        XCTAssertEqual(plain.share(at: 400, of: 400), 1)
    }

    /// White is the last of the 256 numbers, and what stands behind it is read too (`vDSP_vlint`).
    func testAWhitePhoto() throws {
        var table = [Float](repeating: .nan, count: 257)
        PhotoFinish.fill(&table, by: 1, gain: 8, page: 1, gone: 0.5)
        XCTAssertEqual(table[256], table[255])
        XCTAssertFalse(table.contains(where: \.isNaN))
        let c = try XCTUnwrap(CGContext(
            data: nil,
            width: 1206,
            height: 1980,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(
            x: 0,
            y: 0,
            width: 1206,
            height: 1980
        ))
        let white = try XCTUnwrap(c.makeImage()), place = CGSize(width: 402, height: 660), end = PhotoFinish.End(
            length: 112,
            page: .init(red: 1, green: 1, blue: 1)
        )
        for isBlurred in [true, false] {
            var end = end
            end.isBlurred = isBlurred
            let made = try XCTUnwrap(PhotoFinish(shades: [], end: end).made(of: white, in: place))
            XCTAssertGreaterThan(
                try XCTUnwrap(PhotoGround(made)).pixels.map { min($0.red, $0.green, $0.blue) }.min() ?? 0,
                0.8,
                "white stays light, all the way into the page"
            )
        }
        for none in [CGSize.zero, CGSize(width: 402, height: 0)] { XCTAssertNil(PhotoFinish(shades: [], end: end).made(
            of: white,
            in: none
        )) }
        XCTAssertEqual(
            PhotoGround(width: 0, height: 0, pixels: []).pixels(in: CGRect(x: 0, y: 0, width: 1, height: 1)),
            []
        )
        XCTAssertEqual(
            PhotoGround(width: 1, height: 1, pixels: [.init(red: 1, green: 1, blue: 1)]).pixels(in: CGRect(
                x: CGFloat.nan,
                y: 0,
                width: 1,
                height: 1
            )),
            []
        )
    }

    /// A file of some kilobytes can say it is as large as a wall.
    func testNoPhotoLargerThanItMayBe() throws {
        func file(_ w: Int, _ h: Int) throws -> CGImageSource {
            let c = try XCTUnwrap(CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            let data = NSMutableData(), to = try XCTUnwrap(CGImageDestinationCreateWithData(
                data,
                "public.png" as CFString,
                1,
                nil
            ))
            CGImageDestinationAddImage(to, try XCTUnwrap(c.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(to))
            return try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
        }
        let place = CGSize(width: 100, height: 100), centre = CGPoint(x: 0.5, y: 0.5), right = try file(400, 300),
            wall = try file(
                41_000,
                1000
            )
        XCTAssertTrue(PhotoCrop.canBeMade(right))
        XCTAssertNotNil(PhotoCrop.cut(right, focus: centre, to: place))
        XCTAssertNil(PhotoCrop.cut(right, focus: centre, to: CGSize(width: CGFloat.infinity, height: 100)))
        XCTAssertFalse(PhotoCrop.canBeMade(wall))
        XCTAssertNil(PhotoCrop.cut(wall, focus: centre, to: place))
    }

    func testWhichPlacesHaveAPhoto() throws {
        func place(_ id: String, _ kind: String = "town") -> ExploreData.Trip {
            .init(
                id: id,
                kind: kind,
                name: id,
                town: "",
                hours: "",
                website: "",
                wheelchair: "",
                at: SportPoint(7.4, 46.9),
                isOutside: true
            )
        }
        let p = try photos(places: [
            "trips/own": photo("own.jpg"),
            "sights/web": photo("web.jpg", ["bundled": false]),
            "sights/green": photo("green.jpg", ["season": "summer"])
        ])
        let all = [place("own"), place("web"), place("green", "viewpoint"), place("none")],
            july = at("2027-07-15T09:00")
        var shelf = PhotoShelf()
        func with(_ day: Date, isOnline: Bool = true) -> Set<String> {
            p.pictured(
                all,
                day,
                shelf: shelf,
                isOnline: isOnline
            )
        }
        XCTAssertEqual(with(winter), ["trip:own", "trip:web"], "no green meadow in the snow")
        XCTAssertEqual(with(july), ["trip:own", "trip:web", "trip:green"])
        XCTAssertEqual(with(winter, isOnline: false), ["trip:own"])
        shelf.failed("web.jpg", isClosed: true, era: 0)
        XCTAssertEqual(with(winter), ["trip:own", "trip:web"], "not asked for yet")
        shelf.failed("web.jpg", isClosed: false, era: 0)
        XCTAssertEqual(with(winter), ["trip:own"])
        shelf.retry()
        XCTAssertEqual(with(winter), ["trip:own"], "Low Data Mode: another try is no photo yet")
        shelf.came("web.jpg", era: 0)
        XCTAssertEqual(with(winter, isOnline: false), ["trip:own", "trip:web"], "on this device")
    }

    /// White words can be read on every kind's colour, and the symbol leaves them their room.
    func testAPlaceWithoutAPhotoHasTheLookOfItsKind() {
        let d = ExploreData { name in
            try? Data(contentsOf: RepoFiles.root
                .appending(path: "apps/ios/Santiago/Resources/Data/Explore/\(name).json"))
        },
            kinds = Set(d.trips.map(\.kind))
        XCTAssertGreaterThan(kinds.count, 5)
        XCTAssertEqual(suggestion("trip:a", .sight(kind: "bridge")).plainLook, PlainLook(kind: "bridge"))
        XCTAssertNil(suggestion("ski:a", .lifts(open: nil, all: 3)).plainLook, "that has an example")
        for kind in kinds {
            let p = PlainLook(kind: kind).pixel, ground = PhotoGround(width: 1, height: 1, pixels: [p]),
                s = PhotoShade.needed(
                    [p],
                    hue: ground.hue,
                    contrast: PhotoShade.words
                )
            func linear(_ v: Double) -> Double {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            let light = 0.2126 * linear(p.red * s.red) + 0.7152 * linear(p.green * s.green) + 0.0722 *
                linear(p.blue * s.blue)
            XCTAssertGreaterThan(1.05 / (light + 0.05), 4.4, kind)
        }
        XCTAssertEqual(PlainLook.side(in: CGSize(width: 300, height: 280), words: 150, top: 18) ?? 0, 100, accuracy: 2)
        XCTAssertNil(PlainLook.side(in: CGSize(width: 300, height: 280), words: 230, top: 18), "the words need it")
    }

    func testWhatHasAPhotoOfItsOwn() throws {
        let p = try photos(places: [
            "trips/a": photo("a.jpg"),
            "ski/b": photo("b.jpg"),
            "mtb/c": photo("c.jpg", ["bundled": false]),
            "hikes/1.02": photo("d.jpg", ["season": "summer"]),
            "sights/isos/1": photo("e.jpg")
        ])
        let all = [
            ExploreData.Trip(
                id: "a",
                kind: "castle",
                name: "a",
                town: "",
                hours: "",
                website: "",
                wheelchair: "",
                at: SportPoint(7.4, 46.9)
            ),
            ExploreData.Trip(
                id: "isos/1",
                kind: "town",
                name: "e",
                town: "",
                hours: "",
                website: "",
                wheelchair: "",
                at: SportPoint(7.4, 46.9)
            )
        ]
        let shelf = PhotoShelf()
        XCTAssertEqual(
            p.own(all, winter, shelf: shelf, isOnline: true),
            ["trip:a", "trip:isos/1", "ski:b", "bike:c"],
            "a hike's green one is none in winter"
        )
        XCTAssertEqual(
            p.own(all, at("2027-07-15T09:00"), shelf: shelf, isOnline: false),
            ["trip:a", "trip:isos/1", "ski:b", "hike:1.02"]
        )
    }

    /// Of a place's two photos one could not be had: the other one counts, and is the one that is shown.
    func testTheOtherPhotoOfAPlace() throws {
        let p = try photos(places: ["trips/a": [
            photo("one.jpg", ["bundled": false]),
            photo("two.jpg", ["bundled": false])
        ]]), s = suggestion("trip:a", .visit(kind: "castle", from: nil, until: nil))
        let all = [ExploreData.Trip(
            id: "a",
            kind: "castle",
            name: "a",
            town: "",
            hours: "",
            website: "",
            wheelchair: "",
            at: SportPoint(7.4, 46.9)
        )]
        var shelf = PhotoShelf()
        func next() -> String? {
            p.picks(
                for: [s],
                now: winter,
                missing: shelf.missing,
                doubtful: shelf.doubtful,
                there: shelf.there
            )[s.id]?.next?.file
        }
        XCTAssertEqual(next(), "one.jpg")
        shelf.failed("one.jpg", isClosed: false, era: 0)
        shelf.retry()
        XCTAssertEqual(p.pictured(all, winter, shelf: shelf, isOnline: true), ["trip:a"])
        XCTAssertEqual(next(), "two.jpg")
        shelf.failed("two.jpg", isClosed: false, era: 0)
        shelf.retry()
        XCTAssertEqual(p.pictured(all, winter, shelf: shelf, isOnline: true), [])
        XCTAssertEqual(next(), "one.jpg", "another try all the same")
        // offline, or in Low Data Mode, the one on this device
        shelf.came("two.jpg", era: 0)
        XCTAssertEqual(p.pictured(all, winter, shelf: shelf, isOnline: false), ["trip:a"])
    }

    // MARK: The words on it

    func testKicker() {
        let now = at("2027-01-14T09:00") // (a Thursday)
        XCTAssertEqual(ExploreText.kicker(suggestion("ski:a", .lifts(open: nil, all: 4)), now: now), "Skiing · today")
        XCTAssertEqual(
            ExploreText
                .kicker(suggestion("hike:a", .hike(minutes: 60, light: now), day: at("2027-01-16T08:00")), now: now),
            "Hike · Saturday"
        )
        XCTAssertEqual(
            ExploreText.kicker(suggestion(
                "trip:a",
                .visit(kind: "museum", from: nil, until: nil),
                day: at("2027-01-15T08:00")
            ), now: now),
            "Museum · tomorrow"
        )
        XCTAssertEqual(
            ExploreText.kicker(suggestion("event:a", .event(start: now, end: nil, venue: "")), now: now),
            "Event · today"
        )
        XCTAssertEqual(
            ExploreText.kicker(suggestion("trip:b", .check(kind: "attraction")), now: now),
            "Day trip · today"
        )
    }

    func testTheLine() throws {
        var d = ExploreData()
        d.ski = [.init(id: "a", name: "A", lifts: 17, km: 41, door: nil)]
        let ski = suggestion("ski:a", .lifts(open: 13, all: 17))
        XCTAssertEqual(ExploreText.line(ski, nil, data: d, now: winter), "17 ski lifts · 41 km of runs")
        XCTAssertEqual(ExploreText.note(ski), "13 lifts open")
        let own = try XCTUnwrap(photos(places: ["ski/a": photo("a.jpg", ["line": ["en": "High above the valley"]])])
            .places["ski/a"]?.first)
        XCTAssertEqual(
            ExploreText.line(ski, .init(photo: own, isOfPlace: true), data: d, now: winter),
            "High above the valley"
        )
        XCTAssertEqual(
            ExploreText.line(ski, .init(photo: own, isOfPlace: false), data: d, now: winter),
            "17 ski lifts · 41 km of runs",
            "of another place it says nothing"
        )
        XCTAssertEqual(ExploreText.note(suggestion("trip:a", .check(kind: "castle"))), "check the opening hours")
    }

    func testThePromise() {
        func promise(_ t: ExploreTravel?, day: Date? = nil) -> [String?] {
            let p = ExploreText.promise(
                suggestion("ski:a", .lifts(open: nil, all: 4), day: day, travel: t),
                now: winter
            )
            return [p?.leave, p?.there]
        }
        XCTAssertEqual(
            promise(.takes(minutes: 86, arrival: winter, by: .train, leave: at("2027-01-14T13:01"))),
            ["Leave 13:01", "there in 1 h 26 min"]
        )
        XCTAssertEqual(promise(.takes(minutes: 8, arrival: winter, by: nil)), ["Leave now", "8 min walk"])
        XCTAssertEqual(
            promise(.takes(minutes: 86, arrival: winter, by: .train)),
            [nil, "1 h 26 min away"],
            "its time has gone by"
        )
        XCTAssertEqual(promise(nil), [nil, "12 km away"])
    }
}
