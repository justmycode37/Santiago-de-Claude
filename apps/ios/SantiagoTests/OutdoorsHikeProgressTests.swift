// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The iPhone adapter and store. The route replays run once against the same rule in apps/web/tests/test_hiking.mts.
final class OutdoorsHikeProgressTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private static let origin = CLLocationCoordinate2D(latitude: 47, longitude: 8)
    private let noon = SwissTime.moment(date: "2026-07-04", time: "12:00")!

    private func place(_ hike: Hike, _ km: Double) -> CLLocationCoordinate2D {
        LiveGeo.pointAt(hike.coordinates, hike.walkedKm, km: km)
    }

    /// 1 km to the east, 2 km that nobody walked, 1 km on; 100 m up in each part and 500 m in the gap.
    private var parts: Hike {
        func part(_ from: Double, _ low: Double) -> [HikePoint] {
            (0 ... 50).map { i in
                let c = LiveGeo.offset(Self.origin, east: from + Double(i) * 20, north: 0)
                return HikePoint(c.longitude, c.latitude, low + Double(i) * 2)
            }
        }
        return Hike(
            id: "g:parts",
            name: "Parts",
            stretch: "",
            points: part(0, 500) + part(3000, 1100),
            gapKm: 2,
            starts: [51]
        )
    }

    private func reading(
        _ hike: Hike,
        from: Double,
        to: Double,
        at: Date,
        speed: Double = 4.7
    ) -> HikeNow? {
        var walk = HikeWalk(hike)
        let ms = at.timeIntervalSince1970 * 1000
        let recent = [
            LiveFix(coordinate: place(hike, from), accuracy: 10, time: ms - 200_000),
            LiveFix(coordinate: place(hike, to), accuracy: 10, time: ms)
        ]
        return walk.update(recent: recent, profile: HikeProfile.own(hike), walkKmh: speed, now: at)
    }

    func testAGapIsNotWalked() throws {
        let hike = parts, profile = try XCTUnwrap(HikeProfile.own(hike))
        let second = profile.samples[try XCTUnwrap(profile.starts.first)].km
        XCTAssertEqual(try XCTUnwrap(profile.sample(at: second)).height, 1100)
        XCTAssertEqual(try XCTUnwrap(profile.sample(at: 0.505)).height, 550.5, accuracy: 0.1)
        for (from, to, up, down) in [
            (0.1, 0.5, 150, 0), (1.9, 1.5, 0, 150),
            (0.6, second, 100, 0), (1.4, second, 0, 100)
        ] {
            let ahead = try XCTUnwrap(reading(hike, from: from, to: to, at: noon)?.ahead)
            XCTAssertEqual(Double(try XCTUnwrap(ahead.up)), Double(up), accuracy: 3)
            XCTAssertEqual(Double(try XCTUnwrap(ahead.down)), Double(down), accuracy: 3)
        }
        var legacy = hike
        legacy.starts = []
        XCTAssertNil(reading(legacy, from: 0.1, to: 0.5, at: noon))
        legacy.gapKm = 0.1
        XCTAssertNotNil(reading(legacy, from: 0.1, to: 0.5, at: noon)?.ahead)
    }

    func testWhatThePageSays() throws {
        let hike = parts
        let ahead = try XCTUnwrap(reading(hike, from: 0.2, to: 0.6, at: noon)?.ahead)
        XCTAssertEqual(ahead.km, 1.4, accuracy: 0.02)
        XCTAssertEqual(ahead.gone, 0.6, accuracy: 0.02)
        XCTAssertTrue(ahead.isToEnd && !ahead.isOff)
        XCTAssertEqual(ahead.arrival.map(SwissTime.clock), "12:40")
        let slow = try XCTUnwrap(reading(hike, from: 0.2, to: 0.6, at: noon, speed: 2.35)?.ahead)
        XCTAssertEqual(Double(try XCTUnwrap(slow.minutes)), 77, accuracy: 2)
        let late = try XCTUnwrap(SwissTime.moment(date: "2026-07-04", time: "23:40"))
        let home = try XCTUnwrap(reading(hike, from: 1.9, to: 1.5, at: late)?.ahead)
        XCTAssertFalse(home.isToEnd)
        XCTAssertNotNil(home.minutes)
        XCTAssertNil(home.arrival)
    }

    func testProfileArrivesAfterTheFix() throws {
        let hike = parts, ms = noon.timeIntervalSince1970 * 1000
        var walk = HikeWalk(hike)
        let start = LiveFix(coordinate: place(hike, 0), accuracy: 10, time: ms)
        let flat = try XCTUnwrap(walk.update(fix: start, profile: nil, walkKmh: 4.7, now: noon)?.ahead)
        XCTAssertNil(flat.arrival)
        XCTAssertNil(flat.up)
        let loaded = walk.update(profile: HikeProfile.own(hike), walkKmh: 4.7, now: noon)
        XCTAssertEqual(loaded?.ahead?.up, 200)
        let beside = LiveFix(
            coordinate: LiveGeo.offset(start.coordinate, east: 0, north: 100),
            accuracy: 10,
            time: ms + 25_000
        )
        let off = walk.update(fix: beside, profile: nil, walkKmh: 4.7, now: noon.addingTimeInterval(25))
        XCTAssertEqual(off?.ahead?.isOff, true)
    }

    // MARK: The store

    func testTheStoreFollows() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hike = parts
        try JSONEncoder().encode([hike]).write(to: folder.appending(path: "hikes.json"))
        let store = HikeStore(folder: folder, inbox: folder) { _ in throw URLError(.notConnectedToInternet) }
        func fix(_ km: Double, _ s: Double) -> LiveFix {
            LiveFix(
                coordinate: place(hike, km),
                accuracy: 10,
                time: (noon.timeIntervalSince1970 + s) * 1000
            )
        }
        var time = noon
        store.now = { time }
        store.position(fix(0.2, -200))
        XCTAssertNil(store.underway, "no hike is open")
        // opened on the trail, the fixes of the last minutes say at once how far it is
        store.recentFixes = { (0 ... 10).map { fix(0.5 + Double($0) * 0.01, Double($0 - 10) * 10) } }
        store.open(hike.id)
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 1.4, accuracy: 0.03)
        XCTAssertNotNil(store.underway?.ahead?.arrival)
        XCTAssertTrue(store.isAround, "the exact position is wanted")
        store.recentFixes = { [] }
        store.position(fix(0.65, 60))
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 1.35, accuracy: 0.03)
        // closed and opened again it goes on
        store.close()
        XCTAssertNil(store.underway)
        XCTAssertFalse(store.isAround, "nobody looks at it")
        store.open(hike.id)
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 1.35, accuracy: 0.03)
        XCTAssertFalse(store.look(at: noon.addingTimeInterval(120)))
        time = noon.addingTimeInterval(600)
        XCTAssertTrue(store.look(at: time), "a fix is missing")
        XCTAssertEqual(store.underway, .waiting)
        // the other way: another walk
        store.reverse()
        XCTAssertNil(store.underway)
        store.position(fix(0.65, 600))
        store.position(fix(0.6, 645))
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 0.6, accuracy: 0.03)
        XCTAssertEqual(store.underway?.ahead?.isToEnd, true)
        XCTAssertTrue(store.isAround)
        store.position(LiveFix(
            coordinate: LiveGeo.offset(place(hike, 0), east: -5000, north: 0),
            accuracy: 10,
            time: (noon.timeIntervalSince1970 + 4000) * 1000
        ))
        XCTAssertFalse(store.isAround, "far from it the usual one is enough, for the battery")
    }

    /// The permission or the exact position taken away: what was known of the walk is gone, and does not come back with the last minutes' fixes.
    func testTheWalkIsForgotten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hike = parts
        try JSONEncoder().encode([hike]).write(to: folder.appending(path: "hikes.json"))
        let store = HikeStore(folder: folder, inbox: folder) { _ in throw URLError(.notConnectedToInternet) }
        store.now = { self.noon }
        func fix(_ i: Int) -> LiveFix {
            LiveFix(
                coordinate: place(hike, 0.6 + Double(i) * 0.01),
                accuracy: 10,
                time: (noon.timeIntervalSince1970 + Double(i) * 10) * 1000
            )
        }
        store.recentFixes = { (-10 ... 0).map(fix) }
        store.open(hike.id)
        XCTAssertNotNil(store.underway?.ahead)
        store.know(false)
        XCTAssertNil(store.underway)
        XCTAssertFalse(store.isAround)
        XCTAssertFalse(store.look(at: noon.addingTimeInterval(200)), "no GPS is waited for")
        store.position(fix(1))
        XCTAssertNil(store.underway)
        store.close()
        store.open(hike.id)
        XCTAssertNil(store.underway)
        store.know(true)
        store.position(fix(1))
        store.position(fix(4))
        XCTAssertNotNil(store.underway)
    }

    /// 1500 points and a fix a second while you walk, on the main thread.
    func testIsQuick() {
        let points = (0 ..< 1500).map { i in
            let c = LiveGeo.offset(Self.origin, east: Double(i) * 13, north: Double(i % 7) * 9)
            return HikePoint(c.longitude, c.latitude)
        }
        let hike = Hike(id: "g:long", name: "Long", stretch: "", points: points)
        var walk = HikeWalk(hike), last: HikeNow?
        let fixes = (0 ..< 200).map { i in
            LiveFix(coordinate: place(hike, Double(i) * 0.05), accuracy: 10, time: 1e12 + Double(i) * 40_000)
        }
        let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for fix in fixes {
            let time = Date(timeIntervalSince1970: fix.time / 1000)
            last = walk.update(fix: fix, profile: nil, walkKmh: 4.7, now: time)
        }
        XCTAssertNotNil(last?.ahead)
        XCTAssertLessThan(
            Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 200 / 1e6,
            5,
            "ms a fix, unoptimised"
        )
    }
}
