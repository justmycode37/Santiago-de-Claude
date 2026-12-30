// LOGIC_TEST
import XCTest
@testable import Santiago

/// The stores of the ski, bike and hiking add-ons, with made-up files and answers.
final class OutdoorsStoresTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private var defaults = UserDefaults.standard
    private let suite = "outdoors-tests"

    override func setUp() async throws {
        try RulesDoor.open()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("outdoors-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    // One lift north from the valley (8, 46) to the top (8, 46.0178); a red run down past a hut to the east, a black one straight down.
    private static let valley = SportPoint(8, 46), top = SportPoint(8, 46.0178), hut = SportPoint(8.012, 46.009),
                       away = SportPoint(
                           7.44,
                           46.95
                       )
    private static let ski: [String: String] = [
        "ski/areas.json": #"[{"id":"test","n":"Test / Elsewhere","b":[7.99,46,8.02,46.02]}]"#,
        "ski/maps.json": #"{"test":{"url":"https://example.org/map.html"}}"#,
        "ski/test.json": """
        {"n":"Test / Elsewhere","b":[7.99,46,8.02,46.02],"places":[{"n":"Hut","k":"restaurant","c":[8.012,46.009]}],
         "lifts":[{"n":"Furi","k":"gondola","c":[[8,46],[8,46.009],[8,46.0178]]}],
         "pistes":[{"n":"Red","d":"intermediate","c":[[8.0003,46.018],[8.012,46.018],[8.012,46.0135],[8.012,46.009],[8.012,46.0045],[8.0003,46.0001]]},
                   {"n":"Black","d":"advanced","c":[[7.9997,46.018],[7.999,46.018],[7.999,46.009],[7.9997,46.0001]]}]}
        """,
    ]
    private static let hutEnd = SportStore.End(title: "Hut", point: hut, area: "test")
    /// 2026-12-08 12:00 in Switzerland: the lifts run.
    private static let noon = Date(kante: Fx.noon)

    private final class Here { var at: SportPoint?; init(_ p: SportPoint?) {
        at = p
    } }

    private func store(
        _ files: [String: String]? = nil,
        here: Here,
        lifts: LiftStates? = nil,
        patience: SportWatch.Patience = .init()
    ) async -> SportStore {
        let files = files ?? Self.ski
        let s = SportStore(
            .ski,
            recorder: SportRecorder(.ski, defaults: defaults, folder: folder),
            lifts: lifts ?? LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            files: SiteFiles { files[$0].map { Data($0.utf8) } },
            patience: patience,
            now: { Self.noon },
            you: { here.at }
        )
        s.setOn(true)
        await s.ready()
        return s
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0 ..< 500 {
            if done() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("still waiting: \(what)")
    }

    private func way(_ s: SportStore) async -> SportStore.Way? {
        await wait("the way") { s.way?.isLoading == false }
        return s.way
    }

    /// Switched on without a network, with a mountain on the map: once that is back it starts by itself, with the app in front all the time.
    func testItStartsOnceTheNetworkIsBack() async throws {
        nonisolated final class Net: @unchecked Sendable { var gone: Set<String> = [] }
        let net = Net(), all = Self.ski, here = Here(Self.valley)
        net.gone = Set(all.keys)
        let s = SportStore(
            .ski,
            recorder: SportRecorder(.ski, defaults: defaults, folder: folder),
            lifts: LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            files: SiteFiles { path in net.gone.contains(path) ? nil : all[path].map { Data($0.utf8) } },
            now: { Self.noon },
            you: { here.at }
        )
        s.setOn(true)
        s.show(SportBox(7.99, 46, 8.02, 46.02), zoom: 13)
        await s.ready()
        XCTAssertTrue(s.areas.isEmpty)
        // it comes back, but not for every file
        net.gone = ["ski/maps.json", "ski/test.json"]
        await s.readAgain()
        XCTAssertEqual(s.areas.map(\.id), ["test"])
        XCTAssertTrue(s.inView.isEmpty && s.pisteMaps("test").isEmpty)
        net.gone = []
        await s.readAgain()
        XCTAssertEqual(s.inView.map(\.id), ["test"])
        XCTAssertEqual(s.pisteMaps("test").count, 1)
        XCTAssertEqual(s.pisteMap?.area, "test")
        s.setOn(false)
        await s.readAgain()
        XCTAssertTrue(s.areas.isEmpty, "switched off it asks for nothing")
    }

    // MARK: Files

    func testFilesAreKept() async throws {
        nonisolated final class Site: @unchecked Sendable { var asked = 0; var answer: String? = "[1]" }
        let site = Site(), later = Date() + 2 * SiteFiles.freshS
        func files(_ now: Date) -> SiteFiles {
            SiteFiles.site(folder: folder, now: { now }) { request in
                XCTAssertEqual(
                    request.url?.absoluteString,
                    "https://justmycode37.github.io/Santiago-de-Claude/ski/areas.json"
                )
                site.asked += 1
                guard let a = site.answer else { throw URLError(.notConnectedToInternet) }
                return Data(a.utf8)
            }
        }
        func read(_ now: Date) async -> String? {
            await files(now).load("ski/areas.json").map { String(
                decoding: $0,
                as: UTF8.self
            ) }
        }
        site.answer = nil
        let nothing = await read(Date())
        XCTAssertNil(nothing)
        site.answer = "[1]"
        let first = await read(Date())
        site.answer = "[2]"
        let fresh = await read(Date()), asked = site.asked
        XCTAssertEqual([first, fresh], ["[1]", "[1]"])
        XCTAssertEqual(asked, 2)
        let old = await read(later)
        XCTAssertEqual(old, "[2]")
        site.answer = "<html>"
        let broken = await read(later)
        site.answer = nil
        let offline = await read(later)
        XCTAssertEqual([broken, offline], ["[2]", "[2]"])
    }

    // MARK: Areas and ways

    func testTheMapShowsTheAreasInView() async {
        let s = await store(here: Here(nil)), box = SportBox(7.9, 45.9, 8.1, 46.1)
        s.show(box, zoom: 9)
        s.show(SportBox(9, 46, 9.1, 46.1), zoom: 12)
        XCTAssertEqual(s.inView.count, 0)
        s.show(box, zoom: 12)
        await wait("the area in view") { !s.inView.isEmpty }
        XCTAssertEqual(s.inView.map(\.shortName), ["Test"])
        s.setOn(false)
        XCTAssertTrue(s.inView.isEmpty && s.areas.isEmpty && s.loaded.isEmpty)
    }

    func testAWayFromWhereYouAre() async throws {
        // (a chair lift takes nobody down)
        let here = Here(Self.top), s = await store(
            Self.ski.mapValues { $0.replacing("gondola", with: "chair_lift") },
            here: here
        )
        s.go(to: .init(title: "Valley", point: Self.valley))
        var w = await way(s)
        XCTAssertTrue(s.isShown)
        XCTAssertEqual(w?.from, .you(Self.top))
        XCTAssertEqual(w?.options.last.map(Out.kinds), "way:Black")
        XCTAssertEqual(w?.options.count, 2)
        XCTAssertEqual(w?.chosen, 1)
        XCTAssertNil(w?.message)
        XCTAssertNil(s.closedNote)
        // another pace keeps the difficulty chosen
        s.choose(0)
        let easier = s.way?.route?.hardest, fit = s.way?.fit, slow = s.way?.route?.seconds ?? 0
        s.pace = SportPace.presets(.ski)[2]
        w = await way(s)
        XCTAssertEqual(w?.route?.hardest, easier)
        XCTAssertEqual(w?.fit, fit)
        XCTAssertLessThan(w?.route?.seconds ?? .infinity, slow + 1)
        XCTAssertEqual(defaults.string(forKey: "santiago.ski.pace"), "Fast")
        // from a start of its own
        s.start(at: "Lift, top", Self.top)
        here.at = Self.away
        w = await way(s)
        XCTAssertEqual(w?.from?.title, "Lift, top")
        s.close()
        XCTAssertNil(s.way)
        XCTAssertFalse(s.isShown)
    }

    func testWhyThereIsNoWay() async {
        let here = Here(Self.away), s = await store(here: here)
        s.go(to: Self.hutEnd)
        var w = await way(s)
        XCTAssertEqual(
            w?.message,
            "You are not in Test. Tap a lift or a restaurant there and choose Start, or hold a spot on its slopes."
        )
        // you come to the area: the way is there
        here.at = Self.top
        s.position(Out.fix(Self.top, seconds: 0), simulated: false)
        await wait("the way from here") { s.way?.route != nil }
        XCTAssertNil(s.way?.message)
        here.at = nil
        s.go(to: Self.hutEnd)
        w = await way(s)
        XCTAssertEqual(w?.message, Sport.ski.howToStart(area: nil))
        s.go(to: .init(title: "Bern", point: Self.away))
        w = await way(s)
        XCTAssertEqual(w?.message, "That place is not in a ski area.")

        let offline = await store([:], here: Here(Self.top))
        offline.go(to: Self.hutEnd)
        w = await way(offline)
        XCTAssertEqual(w?.message, "The ski area could not be loaded. Check your connection.")
    }

    func testOfflineNotEveryFixAsks() async {
        nonisolated final class Site: @unchecked Sendable { var asked = 0; var isUp = false }
        final class Clock { var now = OutdoorsStoresTests.noon }
        let site = Site(), clock = Clock(), files = Self.ski
        let s = SportStore(
            .ski,
            recorder: SportRecorder(.ski, defaults: defaults, folder: folder),
            lifts: LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            files: SiteFiles { path in
                guard path == "ski/test.json" else { return files[path].map { Data($0.utf8) } }
                site.asked += 1
                return site.isUp ? files[path].map { Data($0.utf8) } : nil
            },
            now: { clock.now },
            you: { Self.top }
        )
        s.setOn(true)
        s.go(to: Self.hutEnd)
        let w = await way(s)
        XCTAssertEqual(w?.message, "The ski area could not be loaded. Check your connection.")
        for i in 0 ..< 20 {
            s.position(Out.fix(Self.top, seconds: Double(i)), simulated: false)
            _ = await way(s)
        }
        XCTAssertLessThanOrEqual(site.asked, 2, "the way, and being there")
        // a minute later it is tried again
        site.isUp = true
        clock.now += SportStore.retryS
        s.position(Out.fix(Self.top, seconds: 60), simulated: false)
        await wait("the way from here") { s.way?.route != nil }
    }

    func testAStartIsPickedFirst() async {
        let s = await store(here: Here(Self.away))
        s.start(at: "Lift, top", Self.top)
        XCTAssertEqual(s.picked?.title, "Lift, top")
        XCTAssertTrue(s.canStart(for: Self.hutEnd, tripStart: nil))
        s.go(to: Self.hutEnd)
        let w = await way(s)
        XCTAssertNil(s.picked)
        XCTAssertEqual(w?.route.map(Out.kinds), "way:Red")
        s.close()
        XCTAssertFalse(s.canStart(for: Self.hutEnd, tripStart: nil))
    }

    func testHoldingASpot() async {
        let here = Here(Self.top), s = await store(here: here)
        _ = await s.load("test")
        XCTAssertEqual(s.press(Self.hut, tripStart: nil)?.area, "test")
        XCTAssertEqual(s.press(Self.hut, tripStart: nil)?.outside, false)
        XCTAssertNil(s.press(Self.away, tripStart: nil))
        here.at = Self.away
        XCTAssertEqual(s.press(Self.hut, tripStart: nil)?.outside, true)
    }

    func testWelcomeAndSpeed() async {
        let s = await store(here: Here(nil))
        s.recorder.isOn = true
        let run = Out.fixes(SportPoint(8.012, 46.0171), SportPoint(8.012, 46.0063), 10)
        s.position(run[0], simulated: false)
        await wait("the welcome") { s.welcome != nil }
        XCTAssertEqual(s.welcome, "Test: runs and lifts are on the map.")
        XCTAssertEqual(s.pisteMap?.map.url.absoluteString, "https://example.org/map.html")
        s.welcome = nil
        for f in run { s.position(f, simulated: false) }
        XCTAssertNil(s.welcome)
        let day = s.recorder.history.tally()["intermediate"]
        XCTAssertEqual(day?.m ?? 0, 1200, accuracy: 25)
        s.recorder.save()
        XCTAssertEqual(SportRecorder(.ski, defaults: defaults, folder: folder).history, s.recorder.history)
        s.deleteHistory()
        XCTAssertTrue(SportRecorder(.ski, defaults: defaults, folder: folder).history.isEmpty)
        XCTAssertTrue(s.recorder.isOn)
        // switched off, what was measured is written at once
        for f in Out.fixes(SportPoint(8.012, 46.0171), SportPoint(8.012, 46.0063), 10) { s.recorder.record(
            f,
            in: s.loaded["test"],
            simulated: false
        ) }
        XCTAssertFalse(s.recorder.history.isEmpty)
        XCTAssertTrue(SportRecorder(.ski, defaults: defaults, folder: folder).history.isEmpty)
        s.recorder.isOn = false
        XCTAssertEqual(SportRecorder(.ski, defaults: defaults, folder: folder).history, s.recorder.history)
    }

    /// A history that cannot be read is not an empty one: it is put aside before a new one is written, and goes with "Delete".
    func testAHistoryThatCannotBeReadIsPutAside() async throws {
        let s = await store(here: Here(nil)), file = folder.appendingPathComponent("ski-history.json"),
            bad = Data("nonsense".utf8)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bad.write(to: file)
        s.position(Out.fix(Self.top, seconds: 0), simulated: false)
        await wait("the area") { s.loaded["test"] != nil }
        let r = SportRecorder(.ski, defaults: defaults, folder: folder)
        r.isOn = true
        XCTAssertTrue(r.history.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), bad)
        for f in Out.fixes(SportPoint(8.012, 46.0171), SportPoint(8.012, 46.0063), 10) { r.record(
            f,
            in: s.loaded["test"],
            simulated: false
        ) }
        r.save()
        XCTAssertFalse(r.history.isEmpty)
        XCTAssertEqual(SportRecorder(.ski, defaults: defaults, folder: folder).history, r.history)
        func aside() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil
            ).filter { $0.lastPathComponent.hasPrefix("ski-history-damaged-") }
        }
        XCTAssertEqual(try aside().map { try Data(contentsOf: $0) }, [bad])
        r.delete()
        XCTAssertEqual(try aside(), [])
    }

    /// Only near a run or lift, only while the switch is on; and again as you come back.
    func testTheDayIsMeasuredWhereThereAreRuns() async {
        let s = await store(here: Here(nil)), hill = SportPoint(8.012, 46.009), south = SportPoint(8, 45.985)
        func at(_ p: SportPoint, _ t: Double) {
            s.position(Out.fix(p, seconds: t), simulated: false)
        }
        at(hill, 0)
        await wait("the area") { s.loaded["test"] != nil }
        at(hill, 1)
        XCTAssertEqual(s.watching, .off, "the switch is off")
        s.recorder.isOn = true
        s.wake()
        XCTAssertEqual(s.watching, .measure)
        at(south, 200) // (1.7 km from the valley station: not yet over)
        XCTAssertEqual(s.watching, .measure)
        at(Self.away, 3000)
        at(Self.away, 3100)
        XCTAssertEqual(s.watching, .off)
        at(south, 8000)
        XCTAssertEqual(s.watching, .off, "not near enough to begin")
        at(hill, 8200)
        XCTAssertEqual(s.watching, .measure)
        s.recorder.isOn = false
        s.wake()
        XCTAssertEqual(s.watching, .off)
        s.recorder.isOn = true
        s.wake()
        s.setOn(false)
        XCTAssertEqual(s.watching, .off)
    }

    /// Asleep in the hotel: no fix comes any more, and it ends all the same.
    func testTheDayEndsWithoutAFix() async {
        let s = await store(here: Here(nil), patience: .init(first: 660.2, later: 0))
        var told: [SportWatch.Level] = []
        s.onWatching = { told.append(s.watching) }
        s.recorder.isOn = true
        s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
        await wait("the area") { s.loaded["test"] != nil }
        s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
        s.position(Out.fix(Self.hut, seconds: 660), simulated: false)
        XCTAssertEqual(s.watching, .rest)
        await wait("the end") { s.watching == .off }
        XCTAssertTrue(s.hasEnded)
        XCTAssertEqual(told, [.measure, .rest, .off], "whoever asks for the position hears of it")
        s.wake()
        XCTAssertTrue(s.watching != .off && !s.hasEnded, "the app is opened")
    }

    /// The app was only put away, and is opened the next day at home: where you were is not where you are.
    func testYesterdaysPlace() async {
        final class Clock { var now = OutdoorsStoresTests.noon }
        let clock = Clock(), files = Self.ski
        let s = SportStore(
            .ski,
            recorder: SportRecorder(.ski, defaults: defaults, folder: folder),
            lifts: LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            files: SiteFiles { files[$0].map { Data($0.utf8) } },
            now: { clock.now },
            you: { nil }
        )
        s.setOn(true)
        await s.ready()
        _ = await s.load("test")
        s.recorder.isOn = true
        s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
        XCTAssertEqual(s.watching, .measure)
        s.recorder.isOn = false
        s.wake()
        s.recorder.isOn = true
        clock.now += SportWatch.oldS - 1
        s.wake()
        XCTAssertEqual(s.watching, .measure, "just now you were")
        s.recorder.isOn = false
        s.wake()
        s.recorder.isOn = true
        clock.now += 86_400
        s.wake()
        XCTAssertEqual(s.watching, .off)
        // (an old fix is no newer for having come now)
        s.position(Out.fix(Self.hut, seconds: 86_400), ageS: 50, simulated: false)
        XCTAssertEqual(s.watching, .measure)
        s.recorder.isOn = false
        s.wake()
        s.recorder.isOn = true
        clock.now += 11
        s.wake()
        XCTAssertEqual(s.watching, .off)
    }

    /// Three hours in a hut, a fix every second: one in half a minute is looked at, and the one with which you go on.
    func testFewFixesAreLookedAtInAHut() async {
        let s = await store(here: Here(nil))
        _ = await s.load("test")
        s.recorder.isOn = true
        var looked = 0, last: Double?
        func at(_ p: SportPoint, _ t: Double) {
            s.position(Out.fix(p, seconds: t), simulated: false)
            if s.seen?.time != last { (looked, last) = (looked + 1, s.seen?.time) }
        }
        for t in 0 ... 600 { at(Self.hut, Double(t)) }
        XCTAssertEqual(looked, 601, "each, while you may only be waiting for somebody")
        at(Self.hut, 601)
        XCTAssertEqual(s.watching, .rest)
        looked = 0
        for t in 602 ... 2990 { at(Self.hut, Double(t)) }
        XCTAssertEqual(looked, 79)
        at(SportPoint(8.012, 46.0094), 2991)
        XCTAssertEqual(looked, 79, "44 m: to the bar")
        at(SportPoint(8.012, 46.0105), 2992)
        XCTAssertEqual(looked, 80)
        XCTAssertEqual(s.watching, .measure, "167 m: on you go")
        for t in 2993 ... 3000 { at(SportPoint(8.012, 46.0105), Double(t)) }
        XCTAssertEqual(looked, 88)
        // for the map only, no more is needed either
        s.recorder.isOn = false
        s.wake()
        looked = 0
        for t in 3001 ... 3090 { at(SportPoint(8.012, 46.0105), Double(t)) }
        XCTAssertEqual(looked, 3)
    }

    /// One fix from a mast far off, in a hut: only a good one says that you left.
    func testARoughFixIsNoWayOut() async {
        let s = await store(here: Here(nil)), far = SportPoint(8, 45.979) // (2.3 km from the valley station)
        s.recorder.isOn = true
        s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
        await wait("the area") { s.loaded["test"] != nil }
        s.position(Out.fix(Self.hut, seconds: 1), simulated: false)
        s.position(Out.fix(Self.away, seconds: 60, accuracy: 1500), simulated: false)
        XCTAssertEqual(s.watching, .measure)
        s.position(Out.fix(far, seconds: 120, accuracy: 450), simulated: false)
        XCTAssertEqual(s.watching, .measure)
        s.position(Out.fix(far, seconds: 180), simulated: false)
        XCTAssertEqual(s.watching, .measure, "one that claims to be good may be wrong too")
        s.position(Out.fix(far, seconds: 230), simulated: false)
        XCTAssertEqual(s.watching, .measure)
        s.position(Out.fix(far, seconds: 240), simulated: false)
        XCTAssertEqual(s.watching, .off)
    }

    /// Breakfast in the village, the app opened at the lift: the first fix iOS gives is from breakfast.
    func testTheFirstFixMayBeOld() async {
        let s = await store(here: Here(Self.hut))
        s.recorder.isOn = true
        s.wake()
        await wait("the day") { s.watching == .measure }
        s.position(Out.fix(Self.hut, seconds: -90 * 60), ageS: 90 * 60, simulated: false)
        s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
        XCTAssertEqual(s.watching, .measure)
        s.position(Out.fix(Self.hut, seconds: 50 * 60), simulated: false)
        XCTAssertNotEqual(s.watching, .off, "the hour runs from now")
        s.position(Out.fix(Self.away, seconds: 51 * 60), ageS: 25 * 60, simulated: false)
        s.position(Out.fix(Self.away, seconds: 53 * 60), ageS: 25 * 60, simulated: false)
        XCTAssertNotEqual(s.watching, .off)
    }

    /// Within about 200 m of the saved Home, the time is short.
    func testHomeIsNotFarAway() async {
        for (north, minutes, goesOn) in [(150.0, 25.0, false), (400, 25, true), (400, 65, false)] {
            let s = await store(here: Here(Self.hut))
            s.home = { SportPoint(Self.hut.lon, Self.hut.lat + north * Out.degree) }
            s.recorder.isOn = true
            _ = await s.load("test")
            s.wake()
            s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
            XCTAssertNotEqual(s.watching, .off)
            s.position(Out.fix(Self.hut, seconds: minutes * 60), simulated: false)
            XCTAssertEqual(s.watching != .off, goesOn, "\(north) m, \(minutes) min")
        }
    }

    /// No reception in the car park: the area comes when the app is opened again.
    func testTheAreaIsAskedForAgain() async {
        nonisolated final class Net: @unchecked Sendable { var isUp = false, list = false }
        let net = Net(), all = Self.ski
        let s = SportStore(
            .ski,
            recorder: SportRecorder(.ski, defaults: defaults, folder: folder),
            lifts: LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            files: SiteFiles { path in
                net.isUp || (net.list && path != "ski/test.json") ? all[path].map { Data($0.utf8) } : nil
            },
            now: { Self.noon },
            you: { Self.hut }
        )
        s.recorder.isOn = true
        s.setOn(true)
        await s.ready()
        XCTAssertTrue(s.areas.isEmpty)
        net.list = true
        s.wake()
        await wait("the list") { !s.areas.isEmpty }
        _ = await s.load("test")
        s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
        XCTAssertEqual(s.watching, .off)
        net.isUp = true
        try? await Task.sleep(for: .milliseconds(50))
        s.wake()
        await wait("the day") { s.watching == .measure }
    }

    /// Not on a train past the runs, nor at night beside one; but what goes on goes on, and what is asked for begins.
    func testWhenItMayBegin() async {
        final class Clock { var now = Date(); var isAboard = false }
        let clock = Clock(), files = Self.ski
        let s = SportStore(
            .ski,
            recorder: SportRecorder(.ski, defaults: defaults, folder: folder),
            lifts: LiftStates(defaults: defaults, fetch: { _ in throw URLError(.notConnectedToInternet) }),
            files: SiteFiles { files[$0].map { Data($0.utf8) } },
            now: { clock.now },
            you: { Self.hut }
        )
        func at(_ hour: Double) {
            clock.now = Self.noon.addingTimeInterval((hour - 12) * 3600)
        }
        s.isAboard = { clock.isAboard }
        s.setOn(true)
        await s.ready()
        _ = await s.load("test")
        s.recorder.isOn = true
        for (hour, isAboard, begins) in [
            (12.0, false, true),
            (12, true, false),
            (22.9, false, true),
            (23, false, false),
            (27, false, false),
            (29.9, false, false),
            (30.1, false, true)
        ] {
            at(hour)
            clock.isAboard = isAboard
            s.wake()
            XCTAssertEqual(s.watching != .off, begins, "\(hour) \(isAboard)")
            s.recorder.isOn = false
            s.wake()
            s.recorder.isOn = true
        }
        at(22)
        s.wake()
        at(23.5)
        s.position(Out.fix(Self.hut, seconds: 0), simulated: false)
        XCTAssertNotEqual(s.watching, .off, "sledging at night")
        s.stopMeasuring()
        XCTAssertEqual(s.watching, .off)
        s.measureAgain()
        XCTAssertNotEqual(s.watching, .off)
    }

    /// "Stop measuring" holds for the day, however often the app is opened.
    func testStoppedForToday() async {
        let s = await store(here: Here(Self.hut)), run = Out.fixes(
            SportPoint(8.012, 46.0171),
            SportPoint(8.012, 46.0063),
            10
        )
        s.recorder.isOn = true
        s.position(run[0], simulated: false)
        await wait("the day") { s.watching == .measure }
        s.stopMeasuring()
        XCTAssertEqual(s.watching, .off)
        s.wake()
        for f in run { s.position(f, simulated: false) }
        XCTAssertTrue(s.watching == .off && s.isStoppedToday && s.recorder.history.isEmpty)
        XCTAssertEqual(SportRecorder(.ski, defaults: defaults, folder: folder).stoppedOn, s.recorder.stoppedOn)
        s.recorder.stoppedOn = "2026-12-07"
        s.wake()
        XCTAssertTrue(s.watching == .measure && !s.isStoppedToday, "a new day")
        s.stopMeasuring()
        s.measureAgain()
        XCTAssertEqual(s.watching, .measure)
        s.stopMeasuring()
        s.recorder.isOn = false
        s.recorder.isOn = true
        XCTAssertFalse(s.isStoppedToday, "switched on again, it is wanted")
    }

    func testTheMapShowsYouInAnArea() async {
        let s = await store(here: Here(Self.hut)), box = SportBox(7.9, 45.9, 8.1, 46.1)
        XCTAssertFalse(s.showsYou)
        s.show(box, zoom: 8)
        XCTAssertFalse(s.showsYou, "no runs are drawn so far out")
        s.show(box, zoom: 12)
        XCTAssertTrue(s.showsYou)
        s.show(SportBox(9, 46, 9.1, 46.1), zoom: 12)
        XCTAssertFalse(s.showsYou, "you are not on it")
        s.show(box, zoom: 12)
        s.position(Out.fix(Self.away, seconds: 0), simulated: false)
        XCTAssertFalse(s.showsYou)
    }

    // MARK: The lifts' states

    func testClosedLiftsAreLeftOut() async throws {
        final class Asked: @unchecked Sendable { var urls: [String] = [] }
        let asked = Asked()
        let answers = [
            "json/index.json": #"{"resorts":[{"id":"r1","country":"ch","location":{"lat":46.01,"lon":8.0}},{"id":"far","country":"ch","location":{"lat":47,"lon":9}}]}"#,
            "json/ch/r1.json": #"{"details":"details/r1.json"}"#,
            "details/r1.json": #"{"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi (Gondelbahn)","type":"gondola","status":"closed"}]}"#,
        ]
        let lifts = LiftStates(defaults: defaults, now: { Self.noon }) { url in
            let path = String(url.absoluteString.dropFirst(LiftRadar.home.absoluteString.count))
            asked.urls.append(path)
            guard let a = answers[path] else { throw URLError(.badServerResponse) }
            return Data(a.utf8)
        }
        let s = await store(here: Here(Self.valley), lifts: lifts), end = SportStore.End(title: "Top", point: Self.top)
        s.go(to: end)
        var w = await way(s)
        XCTAssertEqual(w?.route.map(Out.kinds), "lift:Furi")
        XCTAssertEqual(asked.urls, [], "off: nothing is asked")
        s.setLiftStates(true)
        w = await way(s)
        XCTAssertEqual(asked.urls, ["json/index.json", "json/ch/r1.json", "details/r1.json"])
        XCTAssertNil(w?.route)
        XCTAssertEqual(w?.message, "No way there on skis from your position.")
        XCTAssertTrue(lifts.isClosed("test", 0))
        let area = try XCTUnwrap(s.loaded["test"])
        XCTAssertEqual(lifts.line(area, 0)?.text, "Closed")
        s.setLiftStates(false)
        w = await way(s)
        XCTAssertNotNil(w?.route)
        XCTAssertTrue(lifts.known.isEmpty)
        XCTAssertEqual(asked.urls.count, 3)
    }

    /// A lift that is on both maps is closed on both, though its number and its area are others there; what the ski map does not know stays as it is.
    func testTheBikeMapKnowsTheSkiMapsClosedLifts() async throws {
        let answers = [
            "json/index.json": #"{"resorts":[{"id":"r1","country":"ch","location":{"lat":46.01,"lon":8.0}}]}"#,
            "json/ch/r1.json": #"{"details":"details/r1.json"}"#,
            "details/r1.json": #"{"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi","type":"gondola","status":"closed"}]}"#,
        ]
        let lifts = LiftStates(defaults: defaults, now: { Self.noon }) { url in
            guard let a = answers[String(url.absoluteString.dropFirst(LiftRadar.home.absoluteString.count))]
            else { throw URLError(.badServerResponse) }
            return Data(a.utf8)
        }
        let s = await store(here: Here(nil), lifts: lifts), loaded = await s.load("test"), area = try XCTUnwrap(loaded),
            furi = area.lifts[0]
        func bikes(_ box: SportBox = SportBox(7.98, 45.99, 8.01, 46.03)) -> SportArea {
            var back = furi, other = furi
            back.path.reverse()
            other.path[1].lon += 0.001
            return SportArea(id: "bikes", name: "Bikes", box: box, lifts: [other, back, furi], ways: [])
        }
        func closed(_ a: SportArea) -> Set<Int> {
            lifts.closed(in: a, asOf: s.loaded.values)
        }
        XCTAssertEqual(closed(bikes()), [], "off: nothing is known")
        lifts.isOn = true
        XCTAssertEqual(closed(bikes()), [], "nothing is known yet")
        await lifts.status(of: area)
        XCTAssertTrue(lifts.isClosed("test", 0))
        XCTAssertEqual(closed(bikes()), [2], "the one that goes the same way")
        XCTAssertEqual(closed(bikes(SportBox(9, 46, 9.1, 46.1))), [], "an area elsewhere")
        s.setOn(false)
        XCTAssertEqual(closed(bikes()), [], "the ski map is off")
    }

    /// Switched off while the first question is on its way, and on again: what was cut short is not taken for an answer.
    func testOffAndOnAsksAgain() async throws {
        nonisolated final class Site: @unchecked Sendable { var asked = 0 }
        let site = Site()
        let lifts = LiftStates(defaults: defaults, now: { Self.noon }) { url in
            guard url.lastPathComponent == "index.json" else {
                return Data((url.path
                        .contains("details") ?
                        #"{"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi","type":"gondola","status":"closed"}]}"# :
                        #"{"details":"details/r1.json"}"#).utf8)
            }
            site.asked += 1
            // (the first one ends as it is cancelled, the second a little later than that)
            try await Task.sleep(for: site.asked == 1 ? .seconds(60) : .milliseconds(100))
            return Data(#"{"resorts":[{"id":"r1","country":"ch","location":{"lat":46.01,"lon":8.0}}]}"#.utf8)
        }
        let s = await store(here: Here(nil), lifts: lifts), loaded = await s.load("test"), area = try XCTUnwrap(loaded)
        lifts.isOn = true
        let first = Task { await lifts.status(of: area) }
        await wait("the first question") { site.asked == 1 }
        lifts.isOn = false
        lifts.isOn = true
        let second = Task { await lifts.status(of: area) }
        let cut = await first.value
        XCTAssertNil(cut)
        XCTAssertFalse(lifts.answered.contains("test"))
        let status = await second.value
        XCTAssertEqual(status?.open, [false])
        XCTAssertTrue(lifts.isClosed("test", 0))
        XCTAssertEqual(site.asked, 2)
    }

    func testOldStatesAreNotUsed() async throws {
        final class Clock { var now = OutdoorsStoresTests.noon }
        let clock = Clock()
        let answers = [
            "json/index.json": #"{"resorts":[{"id":"r1","country":"ch","location":{"lat":46.01,"lon":8.0}}]}"#,
            "json/ch/r1.json": #"{"details":"details/r1.json"}"#,
            "details/r1.json": #"{"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi","type":"gondola","status":"closed"}]}"#,
        ]
        let lifts = LiftStates(defaults: defaults, now: { clock.now }) { url in
            Data(try XCTUnwrap(answers[String(url.absoluteString.dropFirst(LiftRadar.home.absoluteString.count))]).utf8)
        }
        let s = await store(here: Here(nil), lifts: lifts)
        lifts.isOn = true
        let loaded = await s.load("test"), area = try XCTUnwrap(loaded)
        _ = await lifts.status(of: area)
        XCTAssertEqual(lifts.waits(area), [.infinity])
        XCTAssertEqual(lifts.line(area, 0)?.text, "Closed")
        clock.now += 12 * 3600
        XCTAssertNotEqual(lifts.waits(area), [.infinity])
        XCTAssertNotEqual(lifts.line(area, 0)?.text, "Closed")
        XCTAssertNil(lifts.line(area, 0)?.source)
        XCTAssertFalse(lifts.isClosed("test", 0))
    }

    /// Two resorts tell of the same lift, and the one that has it open answers first.
    func testAClosedLiftIsClosedWhoeverAnswersFirst() async throws {
        let answers = [
            "json/index.json": #"{"resorts":[{"id":"r1","country":"ch","location":{"lat":46.01,"lon":8.0}},{"id":"r2","country":"ch","location":{"lat":46.01,"lon":8.0}}]}"#,
            "json/ch/r1.json": #"{"details":"details/r1.json"}"#, "json/ch/r2.json": #"{"details":"details/r2.json"}"#,
            "details/r1.json": #"{"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi","type":"gondola","status":"closed"}]}"#,
            "details/r2.json": #"{"updated_at":"2026-12-08T10:00:00Z","lifts":[{"name":"Furi (Gondelbahn)","type":"gondola","status":"open"}]}"#,
        ]
        for slow in ["r1", "r2"] {
            let lifts = LiftStates(defaults: defaults, now: { Self.noon }) { url in
                if url.lastPathComponent == slow + ".json" { try await Task.sleep(for: .milliseconds(50)) }
                return Data(try XCTUnwrap(answers[String(url.absoluteString
                        .dropFirst(LiftRadar.home.absoluteString.count))]).utf8)
            }
            let s = await store(here: Here(nil), lifts: lifts)
            lifts.isOn = true
            let loaded = await s.load("test"), status = await lifts.status(of: try XCTUnwrap(loaded))
            XCTAssertEqual(status?.open, [false], "\(slow) answers last")
        }
        // another lift of that name in one report stays as it is
        let two = [
            LiftRadar.Lift(name: "Furi", type: "gondola", status: "open"),
            .init(name: "Furi", type: "drag_lift", status: "closed")
        ]
        XCTAssertEqual(
            LiftRadar.agreed([two, [.init(name: "Lift", type: "gondola", status: "closed")]]).map(\.status),
            ["open", "closed", "closed"]
        )
    }

    // MARK: With a journey

    private static func place(_ name: String, _ p: SportPoint, id: String? = nil) -> AppPlace {
        AppPlace(id: name, name: name, coordinate: p.coordinate, kind: .pin, kanteID: id)
    }

    private static func ride(
        _ id: String,
        category: String,
        _ mode: Kante_V1_Mode,
        _ from: (String, SportPoint),
        _ to: (String, SportPoint),
        dep: Int,
        mins: Int,
        then walk: Int? = nil
    ) -> Journey {
        var legs = [Fx.ride(id, line: Fx.line("1", category: category, mode: mode), headsign: to.0,
                            from: Fx.call(1, from.0, id: "st:" + from.0, dep: Fx.at(dep), pos: from.1.coordinate),
                            to: Fx.call(2, to.0, id: "st:" + to.0, arr: Fx.at(dep + mins), pos: to.1.coordinate))]
        if let walk { legs.append(Fx.walk(.egress, dep: Fx.at(dep + mins), arr: Fx.at(dep + mins + walk))) }
        return Journey(Fx.journey(id, legs))
    }
    private static func times(_ j: Journey) -> (start: Date, end: Date) {
        (j.departure, j.arrival)
    }
    private static func plans(_ js: Journey...) -> SportPlans {
        SportPlans(journeys: js, walk: nil, best: js[0])
    }

    func testSkiDown() async throws {
        let s = await store(here: Here(Self.top))
        let down = Self.ride(
            "PB",
            category: "PB",
            .cableway,
            ("Top", Self.top),
            ("Valley", Self.valley),
            dep: 5,
            mins: 8
        )
        let train = Self.ride(
            "IC",
            category: "IC",
            .rail,
            ("Valley", Self.valley),
            ("Bern", Self.away),
            dep: 30,
            mins: 60
        )
        var asked: [(from: SportTripPlace, date: Date?)] = [], detours: [TripDetour?] = []
        let trips = SportTripPlanner(store: s, now: { Self.noon }, plan: { from, _, q, _ in
            asked.append((from, q.date))
            return Self.plans(train)
        }, onDetour: { $0.id == train.id ? Self.times($0) : nil }, take: { detours.append($0) })
        let trip = SportTripPlanner.Trip(
            from: .currentLocation(Self.top.coordinate),
            to: Self.place("Bern", Self.away),
            query: JourneyTimeQuery(),
            plans: Self.plans(down)
        )
        trips.update(trip, detour: nil, otherIsOn: false)
        await trips.settled()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.from.point, Self.valley)
        XCTAssertNil(asked.first?.from.id)
        let offer = try XCTUnwrap(trips.offers(now: Self.noon).first)
        XCTAssertEqual(offer.title, "Ski down to Valley")
        XCTAssertEqual(offer.lines.map(\.label), ["IC 1"])
        XCTAssertTrue(offer.before.hasPrefix("About ") && offer.before.hasSuffix(" min on skis, then "), offer.before)
        XCTAssertEqual(offer.after, " · arrive 13:30")
        // later the train is gone; with bikes on too, it is winter
        XCTAssertTrue(trips.offers(now: Self.noon + 1700).isEmpty)
        trips.update(trip, detour: nil, otherIsOn: true)
        XCTAssertEqual(trips.offers(now: Self.noon).count, 1)

        offer.take()
        let detour = try XCTUnwrap(detours.last ?? nil)
        XCTAssertEqual(detour.from?.name, "Valley")
        XCTAssertEqual(asked.first?.date, detour.leaving)
        XCTAssertEqual(
            detour.leaves(now: Self.noon + 1800),
            try XCTUnwrap(detour.leaving) + 1800,
            "Leave now, planned again later"
        )
        trips.update(nil, detour: detour, otherIsOn: false)
        XCTAssertTrue(trips.offers(now: Self.noon).isEmpty)
        let w = await way(s)
        let route = try XCTUnwrap(w?.route)
        XCTAssertFalse(s.isShown)
        XCTAssertEqual(route.liftCount, 0)
        let part = try XCTUnwrap(trips.part(.start, of: train))
        XCTAssertEqual(part.title, "Ski down to Valley")
        XCTAssertEqual(part.place?.name, "My location")
        XCTAssertEqual(part.place?.time, train.departure - SportTrip.downS(route.seconds, .ski))
        XCTAssertEqual(trips.time(.start, of: train), part.place?.time)
        XCTAssertNil(trips.part(.end, of: train))
        // journeys from before, or from on board, have no way down
        XCTAssertNil(trips.part(.start, of: down))
        XCTAssertNil(trips.time(.start, of: down))
        // an easier, slower way: the journeys start later
        s.choose(0)
        trips.follow()
        XCTAssertGreaterThan(s.way?.options.count ?? 0, 1)
        XCTAssertGreaterThan((detours.last ?? nil)?.leaving ?? .distantPast, detour.leaving ?? .distantFuture)
        // the trip is another one: the way goes with it
        trips.update(nil, detour: nil, otherIsOn: false)
        XCTAssertNil(s.way)
        XCTAssertNil(trips.part(.start, of: train))
    }

    func testNoSkiingDownAtNight() async {
        let s = await store(here: Here(Self.top))
        let down = Self.ride(
            "PB",
            category: "PB",
            .cableway,
            ("Top", Self.top),
            ("Valley", Self.valley),
            dep: 5,
            mins: 8
        )
        let train = Self.ride(
            "IC",
            category: "IC",
            .rail,
            ("Valley", Self.valley),
            ("Bern", Self.away),
            dep: 500,
            mins: 60
        )
        var asked = 0
        let trips = SportTripPlanner(
            store: s,
            now: { Self.noon },
            plan: { _, _, _, _ in asked += 1; return Self.plans(train) },
            onDetour: Self.times,
            take: { _ in }
        )
        func trip(_ at: Date) -> SportTripPlanner.Trip {
            .init(
                from: .currentLocation(Self.top.coordinate),
                to: Self.place("Bern", Self.away),
                query: JourneyTimeQuery(date: at),
                plans: Self.plans(down)
            )
        }
        trips.update(trip(Self.noon + 7 * 3600), detour: nil, otherIsOn: false)
        await trips.settled()
        XCTAssertTrue(trips.offers(now: Self.noon).isEmpty)
        XCTAssertEqual(asked, 0)
        // the same by day
        trips.update(trip(Self.noon + 3600), detour: nil, otherIsOn: false)
        await trips.settled()
        XCTAssertEqual(trips.offers(now: Self.noon).count, 1)
        XCTAssertEqual(asked, 1)
    }

    func testTheAddonIsSwitchedOffDuringAJourney() async throws {
        let s = await store(here: Here(Self.top))
        let down = Self.ride(
            "PB",
            category: "PB",
            .cableway,
            ("Top", Self.top),
            ("Valley", Self.valley),
            dep: 5,
            mins: 8
        )
        let train = Self.ride(
            "IC",
            category: "IC",
            .rail,
            ("Valley", Self.valley),
            ("Bern", Self.away),
            dep: 30,
            mins: 60
        )
        var detours: [TripDetour?] = []
        let trips = SportTripPlanner(
            store: s,
            now: { Self.noon },
            plan: { _, _, _, _ in Self.plans(train) },
            onDetour: Self.times,
            take: { detours.append($0) }
        )
        let trip = SportTripPlanner.Trip(
            from: .currentLocation(Self.top.coordinate),
            to: Self.place("Bern", Self.away),
            query: JourneyTimeQuery(),
            plans: Self.plans(down)
        )
        trips.update(trip, detour: nil, otherIsOn: false)
        await trips.settled()
        try XCTUnwrap(trips.offers(now: Self.noon).first).take()
        _ = await way(s)
        XCTAssertNotNil(trips.part(.start, of: train))
        s.setOn(false)
        trips.follow()
        XCTAssertEqual(detours.count, 2)
        XCTAssertEqual(detours.last, .some(nil), "the whole trip again")
        XCTAssertNil(trips.part(.start, of: train))
        XCTAssertNil(trips.time(.start, of: train))
        trips.update(trip, detour: nil, otherIsOn: false)
        await trips.settled()
        XCTAssertTrue(trips.offers(now: Self.noon).isEmpty)
    }

    /// Two areas over one another: the one whose runs are nearer is tried first, once they are loaded.
    func testOverlappingAreasAreSortedOnceLoaded() async throws {
        var files = Self.ski
        files["ski/areas.json"] = #"[{"id":"small","n":"Small","b":[7.995,46,8.015,46.019]},{"id":"test","n":"Test","b":[7.99,46,8.02,46.02]}]"#
        // (its lift is further off, and its run a long way round)
        files["ski/small.json"] = """
        {"n":"Small","b":[7.995,46,8.015,46.019],"places":[],"lifts":[],
         "pistes":[{"n":"Far","d":"easy","c":[[8.0015,46.0178],[8.014,46.0178],[8.014,46.0005],[8.0015,46.0002]]}]}
        """
        let s = await store(files, here: Here(Self.top))
        XCTAssertEqual(s.areas(at: Self.top).map(\.id), ["small", "test"])
        let down = Self.ride(
            "PB",
            category: "PB",
            .cableway,
            ("Top", Self.top),
            ("Valley", Self.valley),
            dep: 5,
            mins: 8
        )
        let train = Self.ride(
            "IC",
            category: "IC",
            .rail,
            ("Valley", Self.valley),
            ("Bern", Self.away),
            dep: 40,
            mins: 60
        )
        let trips = SportTripPlanner(
            store: s,
            now: { Self.noon },
            plan: { _, _, _, _ in Self.plans(train) },
            onDetour: Self.times,
            take: { _ in }
        )
        trips.update(
            .init(from: .currentLocation(Self.top.coordinate), to: Self.place("Bern", Self.away),
                  query: JourneyTimeQuery(), plans: Self.plans(down)),
            detour: nil,
            otherIsOn: false
        )
        await trips.settled()
        try XCTUnwrap(trips.offers(now: Self.noon).first).take()
        XCTAssertEqual(s.areas(at: Self.top).map(\.id), ["test", "small"])
        XCTAssertEqual(s.way?.to.area, "test")
    }

    func testSkiThere() async throws {
        let s = await store(here: Here(Self.away))
        let direct = Self.ride(
            "B",
            category: "B",
            .bus,
            ("Bern", Self.away),
            ("Valley", Self.valley),
            dep: 10,
            mins: 60,
            then: 40
        )
        let up = Self.ride("GB", category: "GB", .cableway, ("Bern", Self.away), ("Top", Self.top), dep: 10, mins: 70)
        var detours: [TripDetour?] = []
        let trips = SportTripPlanner(
            store: s,
            now: { Self.noon },
            plan: { _, to, _, _ in to.point == Self.top ? Self.plans(up) : nil },
            onDetour: { $0.id == up.id ? Self.times($0) : nil },
            take: { detours.append($0) }
        )
        func offers(_ to: AppPlace, _ plans: SportPlans,
                    _ q: JourneyTimeQuery = JourneyTimeQuery()) async -> [TripOffer]
        {
            trips.update(
                .init(from: Self.place("Bern", Self.away), to: to, query: q, plans: plans),
                detour: nil,
                otherIsOn: false
            )
            await trips.settled()
            return trips.offers(now: Self.noon)
        }
        let hut = Self.place("Hut", Self.hut)
        // not to a station, not where the walk is short, not for "arrive by"
        var got = await offers(Self.place("Hut", Self.hut, id: "st:hut"), Self.plans(direct))
        XCTAssertTrue(got.isEmpty)
        got = await offers(
            hut,
            Self.plans(Self.ride(
                "B",
                category: "B",
                .bus,
                ("Bern", Self.away),
                ("Valley", Self.valley),
                dep: 10,
                mins: 60,
                then: 5
            ))
        )
        XCTAssertTrue(got.isEmpty)
        got = await offers(hut, Self.plans(direct), JourneyTimeQuery(arriveBy: true, date: Self.noon + 7200))
        XCTAssertTrue(got.isEmpty)
        got = await offers(hut, Self.plans(direct))
        let offer = try XCTUnwrap(got.first)
        XCTAssertEqual(offer.title, "Ski there from Top")
        XCTAssertTrue(
            offer.after.hasPrefix(", then about ") && offer.after.contains(" min on skis · arrive 13:2"),
            offer.after
        )

        offer.take()
        let detour = try XCTUnwrap(detours.last ?? nil)
        XCTAssertEqual(detour.to?.name, "Top")
        XCTAssertNil(detour.leaving)
        trips.update(nil, detour: detour, otherIsOn: false)
        let w = await way(s)
        XCTAssertEqual(w?.from?.title, "Top")
        let part = try XCTUnwrap(trips.part(.end, of: up))
        XCTAssertEqual(part.title, "Ski to Hut")
        XCTAssertEqual(part.detail, "With red")
        XCTAssertEqual(part.steps.map(\.title), ["Red"])
        XCTAssertEqual(part.place?.name, "Hut")
        // closing the way on its card ends it: the whole trip is planned again
        s.close()
        trips.follow()
        XCTAssertEqual(detours.count, 2)
        XCTAssertEqual(detours.last, .some(nil))
        XCTAssertNil(trips.part(.end, of: up))
    }

    // MARK: Hikes

    private func hikes(_ answer: @escaping @Sendable (URL) throws -> String = { _ in
        throw URLError(.notConnectedToInternet)
    }) -> HikeStore {
        HikeStore(folder: folder) { request in Data(try answer(request.url!).utf8) }
    }

    private func gpx(_ name: String, _ body: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(body.utf8).write(to: url)
        return url
    }

    func testAHikeOfYours() async throws {
        let track = "<gpx><trk><name>Panorama (Alp - Tal)</name><trkseg><trkpt lat=\"46.9\" lon=\"7.4\"><ele>1200</ele></trkpt>"
            + "<trkpt lat=\"46.91\" lon=\"7.4\"><ele>1500</ele></trkpt><trkpt lat=\"46.92\" lon=\"7.4\"><ele>600</ele></trkpt></trkseg></trk></gpx>"
        let s = hikes()
        await s.importFile(try gpx("bad.gpx", "<gpx></gpx>"))
        XCTAssertEqual(s.message, "No track found in that file.")
        // no more is read than a hike may be, whatever size the system tells
        let large = try gpx("large.gpx", track), handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(Hike.maxFileBytes) + 10)
        try handle.close()
        XCTAssertEqual(try HikeStore.firstBytes(of: large, 1000).count, 1000)
        await s.importFile(large)
        XCTAssertEqual(s.message, "That file is too big for a hike.")
        XCTAssertTrue(s.mine.isEmpty)
        let file = try gpx("Tour.gpx", track)
        XCTAssertEqual(try HikeStore.firstBytes(of: file, 5000), Data(track.utf8))
        // while the add-on is off, a file waits
        await s.receive(file, isOn: false)
        XCTAssertTrue(s.mine.isEmpty)
        await s.readWaiting()
        let hike = try XCTUnwrap(s.shown)
        XCTAssertEqual(hike.name, "Panorama")
        XCTAssertEqual(hike.stretch, "Alp – Tal")
        XCTAssertEqual(s.climb?.up, 300)
        XCTAssertEqual(s.climb?.down, 900)
        XCTAssertEqual(s.start(of: hike).name, "Start of hike")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "your file stays")
        s.reverse()
        XCTAssertEqual(s.climb?.up, 900)
        XCTAssertEqual(hikes().mine.map(\.stretch), ["Tal – Alp"])
        s.close()
        s.query = "nowhere"
        XCTAssertTrue(s.yours.isEmpty)
        s.query = "PANO"
        XCTAssertEqual(s.yours.count, 1)
        s.delete(try XCTUnwrap(s.mine.first))
        XCTAssertTrue(hikes().mine.isEmpty)
    }

    private static let track = "<gpx><trk><trkseg><trkpt lat=\"46.9\" lon=\"7.4\"/><trkpt lat=\"46.91\" lon=\"7.4\"/></trkseg></trk></gpx>"

    func testImportedHikeWithoutHeightsStaysLocal() async throws {
        let store = hikes { _ in
            XCTFail("An imported track must stay on the device")
            throw URLError(.notConnectedToInternet)
        }
        await store.importFile(try gpx("Private.gpx", Self.track))
        let hike = try XCTUnwrap(store.shown)
        XCTAssertTrue(hike.isYours)
        XCTAssertEqual(store.heights, .none)
        store.reverse()
        XCTAssertEqual(store.heights, .none)
        store.close()
        store.open(hike.id)
        XCTAssertEqual(store.heights, .none)
    }

    func testOnlyCopiesInOurInboxAreDeleted() async throws {
        let ours = folder.appendingPathComponent("Documents/Inbox"),
            theirs = folder.appendingPathComponent("Drive/Inbox"), files = FileManager.default
        for f in [ours, theirs] { try files.createDirectory(at: f, withIntermediateDirectories: true) }
        // (the same folder by another path, as /var and /private/var are)
        let link = folder.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("Documents"))
        let s = HikeStore(folder: folder, inbox: link.appendingPathComponent("Inbox")) { _ in
            throw URLError(.notConnectedToInternet)
        }
        for (folder, stays) in [(ours, false), (theirs, true)] {
            for (name, body) in [("good.gpx", Self.track), ("bad.gpx", "<gpx></gpx>")] {
                let url = folder.appendingPathComponent(name)
                try Data(body.utf8).write(to: url)
                await s.importFile(url)
                XCTAssertEqual(files.fileExists(atPath: url.path), stays, url.path)
            }
        }
        XCTAssertEqual(s.mine.count, 2)
    }

    func testDamagedHikesAreSetAside() async throws {
        let file = folder.appendingPathComponent("hikes.json")
        func aside() throws -> [Data] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("hikes-damaged") }.map { try Data(contentsOf: $0) }
        }
        let track = try gpx("Tour.gpx", Self.track)
        await hikes().importFile(track)
        XCTAssertEqual(try aside(), [])
        let whole = try Data(contentsOf: file), cut = whole.dropLast(5)
        try cut.write(to: file)
        let s = hikes()
        XCTAssertTrue(s.mine.isEmpty)
        await s.importFile(track)
        XCTAssertEqual(s.mine.count, 1)
        XCTAssertEqual(try aside(), [Data(cut)])
        XCTAssertEqual(hikes().mine.count, 1)
        // one hike of the list is damaged: the others are there
        let partly = Data((String(decoding: try Data(contentsOf: file), as: UTF8.self).dropLast() + ",{}]").utf8)
        try partly.write(to: file)
        XCTAssertEqual(hikes().mine.count, 1)
        XCTAssertEqual(try aside().count, 2)
        XCTAssertEqual(hikes().mine.count, 1)
        XCTAssertEqual(try aside().count, 2, "set aside once")
    }

    /// They are read with the first question or a moment after the start, whichever comes first, and once.
    func testHikesAreReadAfterTheStart() async throws {
        await hikes().importFile(try gpx("Tour.gpx", Self.track))
        let file = folder.appendingPathComponent("hikes.json"), asked = hikes(), waits = hikes()
        XCTAssertEqual(asked.mine.count, 1)
        try await Task.sleep(for: .seconds(4))
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(asked.mine.count, 1)
        XCTAssertEqual(waits.mine.count, 1, "nobody asked before the file went")
    }

    func testSignedRoutes() async throws {
        let s = hikes { url in
            if url.path
                .hasSuffix("SearchServer")
            {
                return #"{"results":[{"attrs":{"featureId":"38.01","label":"<b>Gantrisch</b> (Plaffeien - Gurnigelbad)"}}]}"#
            }
            if url.path.hasSuffix("identify") { return #"{"results":[]}"# }
            if url.path.hasSuffix("38.01") {
                return #"{"feature":{"geometry":{"type":"LineString","coordinates":[[7.3,46.7],[7.31,46.71]]},"properties":{"label":"Gantrisch (Plaffeien - Gurnigelbad)"}}}"#
            }
            throw URLError(.badServerResponse)
        }
        s.openList()
        await wait("the note to zoom in") { s.emptyNote != nil }
        XCTAssertEqual(s.emptyNote, "Zoom in to see the hiking routes here, or search for one.")
        s.show(SportBox(7, 46, 8, 47), zoom: 10, width: 390, height: 800)
        await wait("none here") { s.emptyNote?.hasPrefix("No signed") == true }
        XCTAssertFalse(s.isSearch)
        s.query = "gantrisch"
        await wait("the route") { !s.found.isEmpty }
        XCTAssertTrue(s.isSearch)
        XCTAssertEqual(s.found.first?.sign?.label, "Regional route 38")
        s.open("s:38.01")
        XCTAssertTrue(s.isLoading)
        await wait("the hike") { s.shown != nil }
        await wait("no heights") { s.heights == .none }
        XCTAssertEqual(s.minutes, Hike.minutes(km: s.shown?.km ?? 0, up: 0, down: 0))
        s.close()
        s.open("s:1.01")
        await wait("the failure") { s.failed != nil }
        XCTAssertEqual(s.failed, "s:1.01")

        let offline = hikes()
        offline.query = "x"
        offline.openList()
        await wait("the failure") { offline.emptyNote != nil }
        XCTAssertEqual(offline.emptyNote, "Could not reach swisstopo. Check the connection and try again.")
    }
}
