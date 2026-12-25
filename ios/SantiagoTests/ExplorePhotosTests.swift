// LOGIC_TEST
import ImageIO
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
        XCTAssertEqual(p.address(width: 700)?.absoluteString, "https://commons.wikimedia.org/wiki/Special:FilePath/M%C3%BCrren_%26_Eiger_(1).jpg?width=960")
        XCTAssertEqual(p.address(width: 5000)?.query(), "width=1920")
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
            if photo.isBundled { XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: photo.file).path()), "\(photo.file) is not there") } else { XCTAssertNotNil(photo.address(width: 960), photo.file) }
        }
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
                XCTAssertLessThan(PhotoShade.contrast(l), contrast * 1.12, "and no darker")
            }
        }
        let blue = PhotoShade.needed([snow], hue: 0.58)
        XCTAssertGreaterThan(blue.blue, blue.red * 1.8, "snow gets a blue shadow, no grey")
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

    /// Every photo of the app, as each place on the page crops it, on a small and a large iPhone: worked out on the coarse picture as the
    /// app does, looked at on a finer one.
    func testWhiteIsReadOnEveryPhotoOfTheApp() throws {
        let (p, folder) = try own()
        let places: [(name: String, size: CGSize, words: CGRect)] = [
            ("cover", CGSize(width: 402, height: 634), CGRect(x: 0, y: 390, width: 402, height: 244)),
            ("cover, SE", CGSize(width: 375, height: 427), CGRect(x: 0, y: 190, width: 375, height: 237)),
            ("cover, large text", CGSize(width: 402, height: 690), CGRect(x: 0, y: 240, width: 402, height: 450)),
            ("weekend", CGSize(width: 300, height: 410), CGRect(x: 0, y: 220, width: 300, height: 190)),
            ("wide", CGSize(width: 362, height: 220), CGRect(x: 0, y: 0, width: 362, height: 62)), ("tile", CGSize(width: 175, height: 200), CGRect(x: 0, y: 0, width: 175, height: 62)),
            ("row", CGSize(width: 362, height: 190), CGRect(x: 0, y: 110, width: 362, height: 80)),
        ]
        var seen = Set<String>(), looked = 0
        for photo in p.activities.values.flatMap(\.self) + p.places.values.flatMap(\.self) where photo.isBundled && seen.insert(photo.file).inserted {
            let url = folder.appending(path: photo.file)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), photo.file)
            let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                                      kCGImageSourceThumbnailMaxPixelSize: 800] as CFDictionary), photo.file)
            let coarse = try XCTUnwrap(PhotoGround(image, side: PhotoGround.shown)), fine = try XCTUnwrap(PhotoGround(image, side: 240)), size = CGSize(width: image.width, height: image.height)
            for place in places {
                let part = PhotoCrop.part(of: size, focus: photo.focus, in: place.size, under: place.words)
                let s = PhotoShade.needed(coarse.pixels(in: part), hue: coarse.hue)
                let light = fine.pixels(in: part).map { PhotoShade.luminance($0.red * s.red, $0.green * s.green, $0.blue * s.blue) }.sorted()
                let bright = light[Int(Double(light.count - 1) * 0.98)]
                XCTAssertGreaterThanOrEqual(PhotoShade.contrast(bright), 4.5, "\(photo.file), \(place.name)")
                looked += 1
            }
        }
        XCTAssertGreaterThan(looked, 0)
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
