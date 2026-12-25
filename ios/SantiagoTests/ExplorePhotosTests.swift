// LOGIC_TEST
import ImageIO
import os
import XCTest
@testable import Santiago

/// Which photo a suggestion has, whose it is, and that white words can be read on it.
final class ExplorePhotosTests: XCTestCase {
    private func at(_ s: String) -> Date { AppClock.parse(s)! }
    private var winter: Date { at("2027-01-14T09:00") }
    private var summer: Date { at("2027-07-15T09:00") }

    private func photo(_ file: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["file": file, "commons": "File:\(file)", "source": "https://commons.wikimedia.org/wiki/File:\(file)", "author": "Ann", "licence": "CC BY 4.0", "focus": [0.3, 0.4], "tone": "#5A7F9C", "bundled": true]
            .merging(more) { $1 }
    }
    private func photos(activities: [String: Any] = [:], places: [String: Any] = [:]) throws -> ExplorePhotos {
        try JSONDecoder().decode(ExplorePhotos.self, from: JSONSerialization.data(withJSONObject: ["activities": activities, "places": places]))
    }
    private func suggestion(_ id: String, _ why: Suggestion.Why, day: Date? = nil, travel: ExploreTravel? = nil) -> Suggestion {
        Suggestion(id: id, kind: Suggestion.Kind(rawValue: String(id.split(separator: ":")[0]))!, name: "Name", why: why, at: SportPoint(7.4, 46.9), km: 12, travel: travel, day: day)
    }

    // MARK: Which

    func testThePhotoOfThePlaceBeforeOneOfItsKind() throws {
        let p = try photos(activities: ["ski": [photo("kind.jpg")], "castle": [photo("castle.jpg")], "trip": [photo("trip.jpg")]],
                           places: ["ski/murren": photo("murren.jpg"), "sights/isos/1": photo("aarau.jpg")])
        let ski = suggestion("ski:murren", .lifts(open: nil, all: 17)), other = suggestion("ski:elm", .lifts(open: nil, all: 5)), town = suggestion("trip:isos/1", .sight(kind: "town"))
        let castle = suggestion("trip:node/7", .visit(kind: "castle", from: nil, until: "17:00")), attraction = suggestion("trip:node/8", .check(kind: "attraction"))
        let got = p.picks(for: [ski, other, town, castle, attraction], now: winter)
        XCTAssertEqual(got[ski.id].map { [$0.photo.file, "\($0.isOfPlace)"] }, ["murren.jpg", "true"])
        XCTAssertEqual(got[other.id].map { [$0.photo.file, "\($0.isOfPlace)"] }, ["kind.jpg", "false"])
        XCTAssertEqual(got[town.id]?.photo.file, "aarau.jpg")
        XCTAssertEqual(got[castle.id]?.photo.file, "castle.jpg")
        XCTAssertEqual(got[attraction.id]?.photo.file, "trip.jpg")
        XCTAssertNil(p.picks(for: [suggestion("hike:1.01", .hike(minutes: 60, light: winter))], now: winter)["hike:1.01"], "nothing: its tone is shown")
    }

    func testTheSeason() throws {
        let p = try photos(activities: ["hike": [photo("meadow.jpg", ["season": "summer"]), photo("snow.jpg", ["season": "winter"]), photo("any.jpg")]],
                           places: ["hikes/1.01": ["winter": photo("w.jpg"), "summer": photo("s.jpg")], "hikes/1.02": photo("only.jpg", ["season": "summer"])])
        XCTAssertEqual(p.ofPlace(["hikes/1.01"], winter)?.file, "w.jpg")
        XCTAssertEqual(p.ofPlace(["hikes/1.01"], summer)?.file, "s.jpg")
        XCTAssertEqual(p.ofPlace(["hikes/1.02"], winter)?.file, "only.jpg", "the place itself, in another season, before any other place")
        XCTAssertEqual(Set((0..<4).compactMap { p.ofKind(["hike"], winter, turn: $0)?.file }), ["snow.jpg", "any.jpg"])
        XCTAssertEqual(Set((0..<4).compactMap { p.ofKind(["hike"], summer, turn: $0)?.file }), ["meadow.jpg", "any.jpg"])
        // for Saturday the season of Saturday
        let hike = suggestion("hike:1.01", .hike(minutes: 60, light: winter), day: summer)
        XCTAssertEqual(p.picks(for: [hike], now: winter)[hike.id]?.photo.file, "s.jpg")
    }

    func testNoPhotoTwiceWhileThereAreOthers() throws {
        let p = try photos(activities: ["ski": [photo("a.jpg"), photo("b.jpg"), photo("c.jpg")]])
        let list = (1...4).map { suggestion("ski:\($0)", .lifts(open: nil, all: 4)) }
        let got = p.picks(for: list, now: winter, without: ["a.jpg"])
        XCTAssertEqual(list.prefix(2).compactMap { got[$0.id]?.photo.file }, ["b.jpg", "c.jpg"])
        XCTAssertNotNil(got["ski:4"], "then one again")
        // the first two go: the others do not change under one's eyes
        let next = p.picks(for: [list[2], suggestion("ski:9", .lifts(open: nil, all: 4))], now: winter, before: p.picks(for: Array(list.prefix(3)), now: winter))
        XCTAssertEqual(next["ski:3"]?.photo.file, "c.jpg")
        XCTAssertEqual(next["ski:9"]?.photo.file, "a.jpg")
        // the photo of a place on the page does not stand for another one there
        let towns = try photos(activities: ["town": [photo("zug.jpg"), photo("other.jpg")]], places: ["trips/zug": photo("zug.jpg")]), both = [suggestion("trip:baar", .sight(kind: "town")), suggestion("trip:zug", .sight(kind: "town"))]
        XCTAssertEqual(both.compactMap { towns.picks(for: both, now: winter)[$0.id]?.photo.file }, ["other.jpg", "zug.jpg"])
    }

    /// Offline: what cannot be loaded gives way to the next best, last to a photo of the kind, which is said to be one.
    func testWhatCannotBeLoaded() throws {
        let p = try photos(activities: ["ski": [photo("a.jpg"), photo("b.jpg")]], places: ["ski/1": ["winter": photo("w.jpg"), "summer": photo("s.jpg")]])
        let ski = suggestion("ski:1", .lifts(open: nil, all: 4))
        func file(_ missing: Set<String>) -> [String]? { p.picks(for: [ski], now: winter, missing: missing)[ski.id].map { [$0.photo.file, "\($0.isOfPlace)"] } }
        XCTAssertEqual(file([]), ["w.jpg", "true"])
        XCTAssertEqual(file(["w.jpg"]), ["s.jpg", "true"])
        XCTAssertEqual(file(["w.jpg", "s.jpg"]), ["a.jpg", "false"])
        XCTAssertEqual(file(["w.jpg", "s.jpg", "a.jpg"]), ["b.jpg", "false"])
        XCTAssertNil(file(["w.jpg", "s.jpg", "a.jpg", "b.jpg"]))
    }

    /// Until the place's own is loaded one of its kind stands there, said to be an example, and the words are the place's from the start.
    func testUntilItIsLoaded() throws {
        let line = ["line": ["en": "High above the valley"]]
        let p = try photos(activities: ["ski": [photo("a.jpg"), photo("b.jpg")], "castle": [photo("castle.jpg")]],
                           places: ["ski/1": photo("own.jpg", ["bundled": false].merging(line) { $1 }), "ski/2": photo("in.jpg"), "trips/node/7": photo("chillon.jpg", ["bundled": false])])
        let one = suggestion("ski:1", .lifts(open: nil, all: 4)), two = suggestion("ski:2", .lifts(open: nil, all: 4))
        func see(_ x: ExplorePhotos.Pick?) -> [String?] { [x?.photo.file, x.map { "\($0.isOfPlace)" }, x?.next?.file] }
        let first = p.picks(for: [one, two], now: winter, there: [])
        XCTAssertEqual(see(first[one.id]), ["a.jpg", "false", "own.jpg"])
        XCTAssertEqual(see(first[two.id]), ["in.jpg", "true", nil], "what the app has is there")
        XCTAssertEqual(ExploreText.line(one, first[one.id], data: ExploreData(), now: winter), "High above the valley")
        // the same one stands there while it is loaded, though another would be free by now, and when it cannot be had
        let later = p.picks(for: [two, one], now: winter, before: first, without: ["b.jpg"], there: [])
        XCTAssertEqual(see(later[one.id]), ["a.jpg", "false", "own.jpg"])
        let never = p.picks(for: [one], now: winter, before: first, missing: ["own.jpg"], there: [])[one.id]
        XCTAssertEqual(see(never), ["a.jpg", "false", nil])
        XCTAssertEqual(never?.line?["en"], "High above the valley", "the place has not changed")
        XCTAssertEqual(see(p.picks(for: [one], now: winter, before: first, there: ["own.jpg"])[one.id]), ["own.jpg", "true", nil])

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
        let door = PhotoDoor(), now = OSAllocatedUnfairLock(initialState: (inside: [String](), most: 0, twice: false, done: 0))
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask {
                    let name = "\(i / 2)"
                    _ = await door.pass(name) {
                        now.withLock { $0.twice = $0.twice || $0.inside.contains(name); $0.inside.append(name); $0.most = max($0.most, $0.inside.count) }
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
        let two = ["a", "b"].map { name in Task { await door.pass(name) { inside.continuation.yield(); for await _ in open.stream { break }; return 1 } } }
        var came = inside.stream.makeAsyncIterator()
        await came.next(); await came.next()
        let third = Task { await door.pass("c") { XCTFail("nobody waits for it"); return 1 } }
        third.cancel()
        let none = await third.value
        XCTAssertNil(none)
        open.continuation.finish()
        for t in two { let got = await t.value; XCTAssertEqual(got, 1) }

        await door.close(for: .seconds(60))
        let closed = await door.pass("d") { XCTFail("it is closed"); return 1 }
        XCTAssertNil(closed)
        XCTAssertEqual([nil, "120", "1", "9999", "Wed, 21 Oct"].map { PhotoDoor.pause($0) }, [60, 120, 10, 600, 60].map { .seconds($0) })
    }

    /// One that may still go again has no photo of its own yet.
    func testOneThatIsStillAskedAbout() throws {
        let p = try photos(activities: ["ski": [photo("kind.jpg")]], places: ["ski/1": photo("own.jpg")])
        var ski = suggestion("ski:1", .lifts(open: nil, all: 4))
        ski.isAsked = true
        XCTAssertEqual(p.picks(for: [ski], now: winter)[ski.id]?.photo.file, "kind.jpg")
    }

    // MARK: Whose, and where from

    func testEveryPhotoIsNamedOnce() throws {
        let p = try photos(activities: ["ski": [photo("b_c.jpg"), photo("a.jpg")]], places: ["ski/1": photo("a.jpg"), "ski/2": photo("d.jpg", ["source": ""])])
        XCTAssertEqual(p.credits.map(\.title), ["a", "b c"])
        XCTAssertEqual(p.credits.first?.credit, "Ann, CC BY 4.0")
    }

    func testCreditAndAddress() throws {
        let p = try XCTUnwrap(photos(activities: ["ski": photo("x.jpg", ["commons": "File:Mürren & Eiger (1).jpg"])]).activities["ski"]?.first)
        XCTAssertEqual(p.credit, "Ann, CC BY 4.0")
        XCTAssertEqual(p.address(width: 700)?.absoluteString, "https://thumb.wikimedia.org/wikipedia/commons/thumb/b/b3/M%C3%BCrren_%26_Eiger_(1).jpg/960px-M%C3%BCrren_%26_Eiger_(1).jpg")
        XCTAssertEqual(p.address(width: 5000)?.lastPathComponent.hasPrefix("1920px-"), true)
        let small = try XCTUnwrap(photos(activities: ["ski": photo("x.jpg", ["commons": "File:A.jpg", "size": [1200, 800]])]).activities["ski"]?.first)
        XCTAssertEqual(small.address(width: 1900)?.lastPathComponent, "960px-A.jpg", "no larger than it is")
        XCTAssertNil(try photos(activities: ["ski": photo("x.jpg", ["commons": "File:A.tif"])]).activities["ski"]?.first?.address(width: 500))
        XCTAssertNil(try photos(activities: ["ski": photo("x.jpg", ["commons": NSNull()])]).activities["ski"]?.first?.address(width: 500), "only in the app")
    }

    /// The app's own: each names author, licence and page, and what says it is in the app is.
    func testTheAppsOwnPhotos() throws {
        let (p, folder) = try own()
        let all = (p.activities.values.flatMap(\.self) + p.places.values.flatMap(\.self))
        for photo in all {
            XCTAssertFalse(photo.author.isEmpty, photo.file)
            XCTAssertFalse(photo.licence.isEmpty, photo.file)
            XCTAssertNotNil(photo.page, photo.file)
            XCTAssertTrue((0...1).contains(photo.focus.x) && (0...1).contains(photo.focus.y), photo.file)
            if photo.isBundled { XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: photo.file).path(percentEncoded: false)), "\(photo.file) is not there") } else { XCTAssertNotNil(photo.address(width: 960), photo.file) }
        }
        XCTAssertEqual(p.activities.values.flatMap(\.self).filter { !$0.isBundled }.map(\.file), [], "these stand in for those that are loaded")
        for kind in ["ski", "hike", "mtb", "event", "trip"] { XCTAssertFalse(p.activities[kind]?.filter(\.isBundled).isEmpty ?? true, "no photo of \(kind) in the app") }
        let d = ExploreData { name in try? Data(contentsOf: folder.appending(path: "\(name).json")) }
        let known = Set(d.ski.map { "ski/\($0.id)" } + d.mtb.map { "mtb/\($0.id)" } + d.hikes.map { "hikes/\($0.id)" } + d.trips.map { "\($0.isOutside ? "sights" : "trips")/\($0.id)" })
        XCTAssertEqual(Set(p.places.keys).subtracting(known).sorted(), [], "photos of places that are not in the data")
    }

    private func own() throws -> (ExplorePhotos, URL) {
        let root = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { URL(filePath: $0) } ?? URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Santiago/Resources/Data")
        let folder = root.appending(path: "Explore")
        guard let data = try? Data(contentsOf: folder.appending(path: "photos.json")) else { throw XCTSkip("the photos have not come yet") }
        return (ExplorePhotos.read(data), folder)
    }

    // MARK: White words

    func testAShadeAsDeepAsNeededAndOfThePhotosOwnColour() {
        let snow = PhotoGround.Pixel(red: 0.93, green: 0.95, blue: 0.98), forest = PhotoGround.Pixel(red: 0.05, green: 0.12, blue: 0.06), lake = PhotoGround.Pixel(red: 0.2, green: 0.6, blue: 0.62)
        XCTAssertEqual(PhotoShade.needed([forest], hue: 0.35), .none, "dark enough as it is")
        XCTAssertEqual(PhotoShade.needed([PhotoGround.Pixel](), hue: 0), .none)
        for (p, hue) in [(snow, 0.58), (snow, 0.08), (snow, 0.3), (lake, 0.5)] {
            for contrast in [PhotoShade.words, PhotoShade.strong] {
                let s = PhotoShade.needed([p], hue: hue, contrast: contrast), l = PhotoShade.luminance(p.red * s.red, p.green * s.green, p.blue * s.blue)
                XCTAssertGreaterThanOrEqual(PhotoShade.contrast(l), contrast)
                XCTAssertLessThan(PhotoShade.contrast(l), contrast * 1.16, "and no darker")
            }
        }
        let blue = PhotoShade.needed([snow], hue: 0.58)
        XCTAssertGreaterThan(blue.blue, blue.red * 1.8, "snow gets a blue shadow, no grey")
    }

    /// The word on a tile is not written over a face, and in the first one the face lies above the strip.
    func testATileShowsItsSubject() throws {
        let p = try photos(activities: ["ski": [photo("left.jpg", ["focus": [0.28, 0.35]]), photo("right.jpg", ["focus": [0.6, 0.5]])], "trip": photo("only.jpg", ["focus": [0.1, 0.5]])])
        XCTAssertEqual(p.ofTile("ski", winter, isTitleLeft: true)?.file, "right.jpg")
        XCTAssertEqual(p.ofTile("ski", winter, isTitleLeft: false)?.file, "left.jpg")
        XCTAssertEqual(p.ofTile("trip", winter, isTitleLeft: true)?.file, "only.jpg", "there is no other")
        XCTAssertNil(p.ofTile("mtb", winter, isTitleLeft: true))
        let place = CGSize(width: 362, height: 236), f = PhotoCrop.frame(of: CGSize(width: 1200, height: 1500), focus: CGPoint(x: 0.5, y: 0.5), in: place, height: 0.3)
        XCTAssertEqual(f.minY + f.height * 0.5, 236 * 0.3, accuracy: 0.01)
        XCTAssertEqual(PhotoCrop.frame(of: CGSize(width: 1200, height: 1500), focus: CGPoint(x: 0.5, y: 0), in: place, height: 0.3).minY, 0, "never an empty stripe")
    }

    func testTheFocusStaysInSight() {
        let wide = CGSize(width: 1500, height: 1000), tall = CGSize(width: 400, height: 600)
        for x in [0.0, 0.1, 0.5, 0.9, 1] {
            let f = PhotoCrop.frame(of: wide, focus: CGPoint(x: x, y: 0.5), in: tall)
            XCTAssertLessThanOrEqual(f.minX, 0)
            XCTAssertGreaterThanOrEqual(f.maxX, tall.width - 0.01)
            XCTAssertEqual(f.height, 600, accuracy: 0.01)
            let spot = f.minX + f.width * x
            XCTAssertTrue((-0.01...400.01).contains(spot), "\(x)")
        }
        let part = PhotoCrop.part(of: wide, focus: CGPoint(x: 0.5, y: 0.5), in: tall, under: CGRect(x: 0, y: 400, width: 400, height: 200))
        XCTAssertEqual(part.minY, 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(part.width, 400.0 / 900, accuracy: 0.001)
    }

    /// A wide photo behind a tall card: only that part is kept, around its focus, never larger than the photo is.
    func testOnlyWhatIsShownIsKept() throws {
        let c = try XCTUnwrap(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); c.fill(CGRect(x: 200, y: 0, width: 100, height: 200))
        let data = NSMutableData(), to = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(to, try XCTUnwrap(c.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(to))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
        let small = try XCTUnwrap(PhotoCrop.cut(source, focus: CGPoint(x: 0.9, y: 0.5), to: CGSize(width: 50, height: 100)))
        XCTAssertEqual([small.width, small.height], [50, 100])
        XCTAssertGreaterThan(try XCTUnwrap(PhotoGround(small)).pixels(in: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)).map(\.blue).min() ?? 0, 0.9, "its right end")
        let large = try XCTUnwrap(PhotoCrop.cut(source, focus: CGPoint(x: 0.1, y: 0.5), to: CGSize(width: 500, height: 1000)))
        XCTAssertEqual([large.width, large.height], [100, 200])
        XCTAssertGreaterThan(try XCTUnwrap(PhotoGround(large)).pixels(in: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)).map(\.red).min() ?? 0, 0.9, "its left end")
    }

    /// One is decoded at a time, and those nobody waits for any more not at all.
    func testOneAfterTheOther() async {
        let line = PhotoLine(), now = OSAllocatedUnfairLock(initialState: (running: 0, most: 0, done: 0))
        await withTaskGroup(of: Int?.self) { group in
            for i in 0..<12 {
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
            XCTAssertEqual(got, Set(0..<12))
        }
        XCTAssertEqual(now.withLock { $0.most }, 1)
        let gone = Task { withUnsafeCurrentTask { $0?.cancel() }; return await line.turn { XCTFail("nobody waits for it"); return 1 } }
        let none = await gone.value
        XCTAssertNil(none)
    }

    /// Every photo of the app, made ready for each place on the page, on a small and a large iPhone, on a white and a dark page: white is read
    /// on it wherever words stand, and its soft end is the page's own colour.
    func testWhiteIsReadOnEveryPhotoOfTheApp() throws {
        let (p, folder) = try own()
        let places: [(name: String, size: CGSize, words: CGFloat, isFromTop: Bool, end: CGFloat)] = [
            ("cover", CGSize(width: 402, height: 660), 380, false, 112), ("cover, SE", CGSize(width: 375, height: 470), 300, false, 84),
            ("cover, large text", CGSize(width: 402, height: 874), 640, false, 124), ("opened", CGSize(width: 402, height: 520), 250, false, 92),
            ("weekend", CGSize(width: 300, height: 400), 200, false, 0), ("wide", CGSize(width: 362, height: 236), 62, true, 0),
            ("tile", CGSize(width: 175, height: 210), 62, true, 0), ("row", CGSize(width: 362, height: 204), 80, false, 0),
        ]
        var names = Set<String>()
        let all = (p.activities.values.flatMap(\.self) + p.places.values.flatMap(\.self)).filter { $0.isBundled && names.insert($0.file).inserted }
        XCTAssertFalse(all.isEmpty)
        // (hundreds of pictures: four at a time; looked at more finely than the shade was worked out, or a white railing would slip through)
        let wrong = OSAllocatedUnfairLock(initialState: [String]())
        DispatchQueue.concurrentPerform(iterations: 4) { part in
            for (i, photo) in all.enumerated() where i % 4 == part {
                guard let source = CGImageSourceCreateWithURL(folder.appending(path: photo.file) as CFURL, nil) else { wrong.withLock { $0.append("\(photo.file) cannot be read") }; continue }
                for place in places {
                    let f = 400 / place.size.height, h = place.size.height
                    guard let cut = PhotoCrop.cut(source, focus: photo.focus, to: CGSize(width: place.size.width * f, height: 400)), let ground = PhotoGround(cut) else { wrong.withLock { $0.append("\(photo.file), \(place.name): no picture") }; continue }
                    for (page, contrast) in place.end > 0 || place.isFromTop ? [(1.0, PhotoShade.words), (0.08, PhotoShade.strong)] : [(1.0, PhotoShade.words)] {
                        let end = place.end > 0 ? PhotoFinish.End(length: place.end, page: .init(red: page, green: page, blue: page)) : nil
                        let finish = PhotoFinish.of(ground, image: CGSize(width: cut.width, height: cut.height), in: place.size, words: place.words, isFromTop: place.isFromTop, clock: place.end > 0 ? 62 : 0, contrast: contrast, end: end)
                        guard let made = finish.made(of: cut, in: place.size), let seen = PhotoGround(made, side: 240) else { wrong.withLock { $0.append("\(photo.file), \(place.name): not made") }; continue }
                        let words = place.isFromTop ? CGRect(x: 0, y: 0, width: 1, height: place.words / h) : CGRect(x: 0, y: 1 - place.words / h, width: 1, height: (place.words - place.end) / h)
                        let light = seen.pixels(in: words).map { PhotoShade.luminance($0.red, $0.green, $0.blue) }.sorted(), got = PhotoShade.contrast(light[Int(Double(light.count - 1) * 0.98)])
                        if got < contrast { wrong.withLock { $0.append("\(photo.file), \(place.name): \(got), not \(contrast)") } }
                        if end != nil, seen.pixels(in: CGRect(x: 0, y: 0.998, width: 1, height: 0.002)).contains(where: { abs($0.green - page) > 0.02 }) { wrong.withLock { $0.append("\(photo.file), \(place.name): a line at its foot") } }
                    }
                }
            }
        }
        XCTAssertEqual(wrong.withLock { $0 }.sorted(), [])
    }

    /// The end of a dark photo on a white page: light grows all the way down, no step in it, nothing grey between; blur only where it may be.
    func testTheSoftEnd() throws {
        let c = try XCTUnwrap(CGContext(data: nil, width: 60, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(CGColor(srgbRed: 0.05, green: 0.14, blue: 0.06, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 60, height: 400))
        let forest = try XCTUnwrap(c.makeImage()), place = CGSize(width: 60, height: 400), ground = try XCTUnwrap(PhotoGround(forest))
        func rows(_ page: Double, blurred: Bool = true) throws -> [PhotoGround.Pixel] {
            let end = PhotoFinish.End(length: 120, page: .init(red: page, green: page, blue: page), isBlurred: blurred)
            let made = try XCTUnwrap(PhotoFinish.of(ground, image: place, in: place, words: 200, isFromTop: false, clock: 0, contrast: 4.5, end: end).made(of: forest, in: place))
            let g = try XCTUnwrap(PhotoGround(made, side: 400))
            return (0..<g.height).map { y in
                let row = g.pixels[(y * g.width)..<((y + 1) * g.width)], n = Double(g.width)
                return .init(red: row.reduce(0) { $0 + $1.red } / n, green: row.reduce(0) { $0 + $1.green } / n, blue: row.reduce(0) { $0 + $1.blue } / n)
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
            XCTAssertGreaterThan(half.green - half.red, 0.08, "in the forest's green, not in grey")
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

    // MARK: The words on it

    func testKicker() {
        let now = at("2027-01-14T09:00") // (a Thursday)
        XCTAssertEqual(ExploreText.kicker(suggestion("ski:a", .lifts(open: nil, all: 4)), now: now), "Skiing · today")
        XCTAssertEqual(ExploreText.kicker(suggestion("hike:a", .hike(minutes: 60, light: now), day: at("2027-01-16T08:00")), now: now), "Hike · Saturday")
        XCTAssertEqual(ExploreText.kicker(suggestion("trip:a", .visit(kind: "museum", from: nil, until: nil), day: at("2027-01-15T08:00")), now: now), "Museum · tomorrow")
        XCTAssertEqual(ExploreText.kicker(suggestion("event:a", .event(start: now, end: nil, venue: "")), now: now), "Event · today")
        XCTAssertEqual(ExploreText.kicker(suggestion("trip:b", .check(kind: "attraction")), now: now), "Day trip · today")
    }

    func testTheLine() throws {
        var d = ExploreData()
        d.ski = [.init(id: "a", name: "A", lifts: 17, km: 41, door: nil)]
        let ski = suggestion("ski:a", .lifts(open: 13, all: 17))
        XCTAssertEqual(ExploreText.line(ski, nil, data: d, now: winter), "17 ski lifts · 41 km of runs")
        XCTAssertEqual(ExploreText.note(ski), "13 lifts open")
        let own = try XCTUnwrap(photos(places: ["ski/a": photo("a.jpg", ["line": ["en": "High above the valley"]])]).places["ski/a"]?.first)
        XCTAssertEqual(ExploreText.line(ski, .init(photo: own, isOfPlace: true), data: d, now: winter), "High above the valley")
        XCTAssertEqual(ExploreText.line(ski, .init(photo: own, isOfPlace: false), data: d, now: winter), "17 ski lifts · 41 km of runs", "of another place it says nothing")
        XCTAssertEqual(ExploreText.note(suggestion("trip:a", .check(kind: "castle"))), "check the opening hours")
    }

    func testThePromise() {
        func promise(_ t: ExploreTravel?, day: Date? = nil) -> [String?] {
            let p = ExploreText.promise(suggestion("ski:a", .lifts(open: nil, all: 4), day: day, travel: t))
            return [p?.leave, p?.there]
        }
        XCTAssertEqual(promise(.takes(minutes: 86, arrival: winter, by: .train, leave: at("2027-01-14T13:01"))), ["Leave 13:01", "there in 1 h 26 min"])
        XCTAssertEqual(promise(.takes(minutes: 8, arrival: winter, by: nil)), ["Leave now", "8 min walk"])
        XCTAssertEqual(promise(.takes(minutes: 86, arrival: winter, by: .train)), [nil, "1 h 26 min away"], "its time has gone by")
        XCTAssertEqual(promise(nil), [nil, "12 km away"])
    }
}
