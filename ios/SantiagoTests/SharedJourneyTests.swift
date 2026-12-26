// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

/// Ported from tools/test_shared_journey.mts and the saved journeys of tools/test_places_storage.mts.
final class SharedJourneyTests: XCTestCase {
    private let rides = "1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5 1.TA.31-6-j26-1.12.R|2026-12-02|14|22"
    private let at = 1_796_252_380 // 2 December 2026, 22:59:40 UTC
    private var full: SharedJourney {
        SharedJourney(from: JourneyEnd(title: "Bern, Bahnhof", latitude: 46.9488312, longitude: 7.4391346, kanteID: "st:8507000"),
                      to: JourneyEnd(title: "Café A&B #1 ~ (Nord)", subtitle: "Entrée · Zürich", latitude: 47.37806, longitude: 8.54021, kanteID: "st:test"),
                      arriveBy: false, at: at, rides: rides, description: "23:59 – 00:41 · IC 8 → Tram 6\n23:59 Bern → 00:56 Zürich HB · IC 8")
    }
    private let olten = JourneyVia(place: JourneyEnd(title: "Olten", subtitle: "Train", latitude: 47.3519353, longitude: 7.9077161, kanteID: "st:Parentch:1:sloid:2000"), stayS: 1800)

    private func with(_ s: SharedJourney, _ f: (inout SharedJourney) -> Void) -> SharedJourney { var s = s; f(&s); return s }
    private func kept(_ s: SharedJourney) throws -> SharedJourney? { SharedJourney(record: try Kante_V1_SharedJourney(serializedBytes: s.record.serializedData())) }
    private func fields(_ u: URL?) -> [String] { (u?.absoluteString.components(separatedBy: "#").last ?? "").components(separatedBy: "~") }
    private func read(_ u: URL?) -> SharedJourney? { u.flatMap(SharedJourney.init(link:)) }

    func testTheIdOfAShortLink() {
        func id(_ s: String) -> String? { SharedJourney.shareID(URL(string: s)!) }
        XCTAssertEqual(id("https://kante.omniroute.app/s/Ab3dE6fG9h"), "Ab3dE6fG9h")
        XCTAssertEqual(id("https://justmycode37.github.io/Santiago-de-Claude/#s=Ab3dE6fG9h"), "Ab3dE6fG9h")
        for bad in ["#s=", "#s=Ab3dE6fG9", "#s=Ab3dE6fG9h1", "#s=Ab3dE6fG9/", "#r=Ab3dE6fG9h", "s/Ab3dE6fG9", "x/Ab3dE6fG9h"] { XCTAssertNil(id("https://app.test/" + bad), bad) }
        XCTAssertTrue(SharedJourney.isLink(URL(string: "https://app.test/#s=Ab3")!), "a damaged link is still one")
        XCTAssertFalse(SharedJourney.isLink(URL(string: "https://app.test/#settings")!))
    }

    func testTheEnginesRecordGivesTheSameJourneyBack() throws {
        XCTAssertEqual(try kept(full), full)
        let via = with(full) { $0.vias = [olten]; $0.core = String(rides.split(separator: " ")[1]); $0.options = .with { $0.walkSpeed = 1.5; $0.modes = [.rail] } }
        XCTAssertEqual(try kept(via), via)
        XCTAssertNil(try kept(full)?.options)
        XCTAssertNil(SharedJourney(record: Kante_V1_SharedJourney()))
        var r = full.record
        r.mode = .unspecified
        XCTAssertNil(SharedJourney(record: r))
        r = full.record
        r.clearTo()
        XCTAssertNil(SharedJourney(record: r))
        r = full.record
        r.to.pos.latE7 = 950_000_000
        XCTAssertNil(SharedJourney(record: r))
    }

    /// The record is kept on the server for over a year: no wheelchair, steps, escalators or hills in its bytes. A record that has them opens.
    func testALinkDoesNotSayHowItsSenderWalks() throws {
        let all = Kante_V1_PlanOptions.with {
            $0.walkSpeed = 0.9; $0.maxWalkMin = 25; $0.transferMarginS = 120; $0.modes = [.rail, .bus]
            $0.stairs = .never; $0.escalators = false; $0.wheelchair = true; $0.hills = .avoid; $0.flatterChanges = true; $0.maxTransfers = 3
        }
        let s = with(full) { $0.options = all }, sent = try Kante_V1_SharedJourney(serializedBytes: s.record.serializedData()).options
        XCTAssertEqual(sent, .with { $0.walkSpeed = 0.9; $0.maxWalkMin = 25; $0.transferMarginS = 120; $0.modes = [.rail, .bus] })
        XCTAssertFalse(sent.hasWheelchair || sent.hasEscalators || sent.hasFlatterChanges || sent.stairs != .unspecified || sent.hills != .unspecified)
        XCTAssertFalse(with(full) { $0.options = .with { $0.wheelchair = true } }.record.hasOptions)
        XCTAssertEqual(JourneyPlanner.pace(of: sent, over: .init()), JourneyPlanner.pace(of: all, over: .init()), "found as with all of them")
        XCTAssertEqual(s.link(), full.link(), "the long link has none of it")
        // (the web app's have them)
        var web = full.record
        web.options = all
        XCTAssertEqual(SharedJourney(record: web)?.options, all)
    }

    func testWhatIsNoJourney() {
        XCTAssertNotNil(with(full) { $0.vias = [olten] }.validated())
        for stay in [-60, 43_260] { XCTAssertNil(with(full) { $0.vias = [olten]; $0.vias[0].stayS = stay }.validated()) }
        XCTAssertNil(with(full) { $0.vias = [olten]; $0.vias[0].place.title = " " }.validated())
        XCTAssertNil(with(full) { $0.to.latitude = 95 }.validated())
        XCTAssertNil(with(full) { $0.to.longitude = .nan }.validated())
        XCTAssertNil(with(full) { $0.at = -1 }.validated())
    }

    func testTheTimeALinkAsksFor() {
        func q(_ s: SharedJourney, _ shift: Int = 0) -> String { let d = s.query(shiftMin: shift).date!; return SwissTime.date(d) + " " + SwissTime.clock(d.kanteSeconds) }
        XCTAssertEqual(q(full), "2026-12-02 23:59")
        XCTAssertEqual(q(full, 10), "2026-12-02 23:49")
        let arr = with(full) { $0.arriveBy = true }
        XCTAssertEqual(q(arr), "2026-12-03 00:00")
        XCTAssertEqual(q(arr, 30), "2026-12-03 00:30")
        XCTAssertTrue(arr.query().arriveBy)
    }

    func testTheSameRidesAndOnesWithThemIn() {
        let key = SharedJourney.ridesKey(rides), other = rides.replacingOccurrences(of: "|14|", with: "|13|")
        XCTAssertTrue(SharedJourney.sameRides(rides, rides) && SharedJourney.sameRides(rides, key) && SharedJourney.sameRides("", ""))
        XCTAssertFalse(SharedJourney.sameRides(other, rides) || SharedJourney.sameRides(other, key) || SharedJourney.sameRides("", rides) || SharedJourney.sameRides(rides, ""))
        XCTAssertNotNil(key.wholeMatch(of: #/[0-9a-z]{1,7}/#))
        XCTAssertEqual(SharedJourney.ridesKey("a"), String(UInt32(0xe40c292c), radix: 36), "FNV-1a")
        let bus = "bus12|2026-12-02|1|9 " + rides
        XCTAssertTrue(SharedJourney.makesRides(bus, rides) && SharedJourney.makesRides(rides + " tram6|2026-12-02|2|5", rides))
        XCTAssertFalse(SharedJourney.makesRides(String(rides.split(separator: " ")[0]), rides))
        XCTAssertFalse(SharedJourney.makesRides(rides.split(separator: " ").reversed().joined(separator: " "), rides))
        XCTAssertFalse(SharedJourney.makesRides(bus, key))
    }

    func testTheLinkThatHoldsTheWholeJourney() throws {
        let url = try XCTUnwrap(full.link(page: "https://app.test/sub/?engine=off#settings"))
        XCTAssertTrue(url.absoluteString.hasPrefix("https://app.test/sub/#r=d"), url.absoluteString)
        XCTAssertTrue(url.absoluteString.last!.isNumber, "nothing at the end a messenger would cut off")
        XCTAssertEqual(fields(url)[4], "Caf%C3%A9+A%26B+%231+%7E+(Nord)")
        let trip = with(full) { $0.from.latitude = 46.948831; $0.from.longitude = 7.439135; $0.from.kanteID = nil; $0.rides = SharedJourney.ridesKey(rides); $0.description = nil }
        XCTAssertEqual(read(url), trip)
        XCTAssertEqual(read(url)?.link(page: "https://app.test/sub/"), url)
        let walk = read(with(full) { $0.arriveBy = true; $0.rides = "" }.link())
        XCTAssertEqual(walk?.rides, "")
        XCTAssertEqual(walk?.arriveBy, true)
        // "~" written as "%7E" by a messenger
        for mark in ["%7E", "%7e"] {
            let named = try XCTUnwrap(with(full) { $0.to.title = "Thun" }.link())
            XCTAssertEqual(read(URL(string: named.absoluteString.replacingOccurrences(of: "~", with: mark))), read(named))
        }
    }

    func testTheSendersDistancesStayWithTheSender() {
        let s = read(with(full) { $0.from.subtitle = "Train · 158.8 km"; $0.to.subtitle = "Restaurant · 620 m · Spitalgasse 4, Bern" }.link())
        XCTAssertEqual(s?.from.subtitle, "Train")
        XCTAssertEqual(s?.to.subtitle, "Restaurant · Spitalgasse 4, Bern")
        XCTAssertNil(SharedJourney.withoutDistance("1.2 km"))
    }

    func testTheViaInALink() throws {
        let url = with(full) { $0.vias = [olten] }.link(), f = fields(url)
        XCTAssertEqual(f.count, 16)
        XCTAssertEqual(read(url)?.vias.first?.stayS, 1800)
        XCTAssertEqual(read(url)?.vias.first?.place.kanteID, olten.place.kanteID)
        XCTAssertEqual(read(url)?.vias.first?.place.latitude, 47.351935)
        var bad = f
        bad[13] = "-1"
        XCTAssertNil(SharedJourney(fragment: bad.joined(separator: "~")))
        XCTAssertNil(SharedJourney(fragment: f.dropLast().joined(separator: "~")))
        // a place that is no station: by its position only
        let pin = JourneyVia(place: JourneyEnd(title: "Dropped pin", latitude: 46.4801, longitude: 7.5602, kanteID: "poi:1"), stayS: 3600)
        let g = fields(with(full) { $0.vias = [pin] }.link())
        XCTAssertEqual(g[12], "")
        XCTAssertNil(SharedJourney(fragment: g.joined(separator: "~"))?.vias.first?.place.kanteID)
    }

    private let pin = JourneyVia(place: JourneyEnd(title: "Pin", latitude: 47.1, longitude: 7.8), stayS: 600)

    /// Up to three, each with its own stay, in their order. An app from before there were several has one, as before.
    func testSeveralVias() throws {
        var bern = pin
        bern.place.title = "Bern ~ Matte"
        let three = with(full) { $0.vias = [olten, pin, bern] }, url = three.link()
        XCTAssertEqual(fields(url).count, 26)
        XCTAssertEqual(read(url)?.vias.map(\.stayS), [1800, 600, 600])
        XCTAssertEqual(read(url)?.vias.map(\.place.title), ["Olten", "Pin", "Bern ~ Matte"])
        XCTAssertEqual(try JSONDecoder().decode(SharedJourney.self, from: JSONEncoder().encode(three)), three)
        XCTAssertNotNil(three.validated())
        XCTAssertNil(with(three) { $0.vias.append(pin) }.validated(), "a fourth")
        XCTAssertNotNil(with(three) { $0.vias[1].stayS = 43_200 - 2400 }.validated())
        XCTAssertNil(with(three) { $0.vias[1].stayS = 43_200 - 2340 }.validated(), "12 h for all together")
    }

    /// What was kept by the app when a trip had one via.
    func testOneViaKeptByAnOlderVersion() throws {
        let s = with(full) { $0.vias = [olten] }
        var old = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        old["via"] = try XCTUnwrap((old["via"] as? [Any])?.first)
        XCTAssertEqual(try JSONDecoder().decode(SharedJourney.self, from: JSONSerialization.data(withJSONObject: old)), s)
        old["via"] = nil
        XCTAssertEqual(try JSONDecoder().decode(SharedJourney.self, from: JSONSerialization.data(withJSONObject: old)), full)
    }

    func testAViaIsAddedOrTakesThePlaceOfTheOnlyOne() {
        var vias: [JourneyVia] = []
        vias.put(olten.place)
        XCTAssertEqual(vias.map(\.stayS), [0])
        vias[0].stayS = 300
        vias.put(pin.place)
        XCTAssertEqual(vias, [JourneyVia(place: pin.place, stayS: 300)], "the stay is kept")
        vias.put(olten.place, isMore: true)
        vias.put(full.from)
        XCTAssertEqual(vias.map(\.place), [pin.place, olten.place, full.from])
        XCTAssertEqual(vias.map(\.stayS), [300, 0, 0])
        vias.put(full.to, isMore: true)
        XCTAssertEqual(vias.count, 3, "no room")
    }

    func testEveryViaInALink() async throws {
        let pin = JourneyVia(place: JourneyEnd(title: "Dropped pin", latitude: 46.4801, longitude: 7.5602), stayS: 3600)
        let lucerne = JourneyVia(place: JourneyEnd(title: "Luzern", latitude: 47.05, longitude: 8.31, kanteID: "st:lu"), stayS: 0)
        let first = JourneyVia(place: JourneyEnd(title: "Olten", latitude: 47.351935, longitude: 7.907716, kanteID: "st:Parentch:1:sloid:2000"), stayS: 1800)
        let three = JourneyVia.chain([first, pin, lucerne])!, near = JourneyEnd(title: "Luzern See", latitude: 47.05001, longitude: 8.31, kanteID: "st:see")
        for (s, n) in [(with(full) { $0.via = .chain([first, pin]) }, 21), (with(full) { $0.via = three }, 26), (with(full) { $0.from = near; $0.via = three }, 27)] {
            let u = s.link(), o = try XCTUnwrap(read(u))
            XCTAssertEqual(fields(u).count, n)
            XCTAssertEqual(o.via, s.via, "every via, in order, with its stay")
            XCTAssertEqual(o.from.kanteID, n == 27 ? "st:see" : nil)
            XCTAssertEqual(s.validated()?.via, s.via)
            XCTAssertNil(SharedJourney(fragment: fields(u).dropLast().joined(separator: "~")))
        }
        let four = with(full) { $0.via = .chain([first, first, pin, lucerne]) }
        XCTAssertNil(four.validated())
        XCTAssertNil(read(four.link()))
        // the engine's record holds one: a journey with several is never sent by a short link
        let sent = await with(full) { $0.via = three }.shareLink(save: { _ in XCTFail("not kept"); return .with { $0.id = "Ab3dE6fG9h" } }, engine: URL(string: "https://engine.test")!)
        XCTAssertEqual(sent?.short, false)
        XCTAssertEqual(sent.flatMap { read($0.url) }?.via, three)
        XCTAssertEqual(try JSONDecoder().decode(SharedJourney.self, from: JSONEncoder().encode(with(full) { $0.via = three })).via, three)
    }

    func testAStartBesideTheEndSaysWhichStationItIs() throws {
        let matte = JourneyEnd(title: "Bern Matte", latitude: 46.94643, longitude: 7.4512, kanteID: "st:matte")
        let muenster = JourneyEnd(title: "Bern Münsterplattform", latitude: 46.94648, longitude: 7.45137, kanteID: "st:muenster")
        XCTAssertFalse(matte.isSame(as: muenster))
        XCTAssertTrue({ var m = matte; m.kanteID = nil; return m }().isSame(as: muenster))
        for (s, n) in [(with(full) { $0.from = matte; $0.vias = [JourneyVia(place: muenster, stayS: 600)] }, 17), (with(full) { $0.from = matte; $0.to = muenster }, 12)] {
            let u = s.link(), f = fields(u), o = try XCTUnwrap(read(u))
            XCTAssertEqual(f.count, n)
            XCTAssertEqual(f[7], "st:matte")
            XCTAssertEqual(o.from.kanteID, "st:matte")
            XCTAssertFalse((o.vias.first?.place ?? o.to).isSame(as: o.from))
            XCTAssertEqual(o.link(), u)
        }
        XCTAssertEqual(fields(with(full) { $0.from = matte }.link()).count, 11)
        var twelve = fields(with(full) { $0.from = matte; $0.to = muenster }.link())
        twelve[7] = "poi:1"
        XCTAssertNil(SharedJourney(fragment: twelve.joined(separator: "~")))
    }

    func testYourLocationIsNotTheReaders() {
        let you = with(full) { $0.from.title = "Your location" }, stop = JourneyEnd(title: "Bern", latitude: 46.95, longitude: 7.44, kanteID: "st:1")
        XCTAssertEqual(you.namedForAll(board: stop, alight: stop), with(full) { $0.from = stop })
        XCTAssertEqual(you.namedForAll().from.title, "Shared start")
        XCTAssertEqual(with(full) { $0.to.title = "Map centre" }.namedForAll().to.title, "Shared destination")
        XCTAssertEqual(full.namedForAll(board: stop, alight: stop), full)
    }

    func testTheOldJSONLinkAndDamagedOnes() {
        let json = #"{"from":{"title":"Bern","lngLat":[7.44,46.95],"photo":"x.jpg"},"to":{"title":"Thun","lngLat":[7.63,46.75],"kanteId":"st:1"},"mode":"arr","at":1796252380,"rides":"","description":"text"}"#
        func old(_ s: String) -> SharedJourney? { SharedJourney(fragment: "journey=" + s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!) }
        XCTAssertEqual(old(json)?.to.title, "Thun")
        XCTAssertEqual(old(json)?.arriveBy, true)
        for bad in [json.replacingOccurrences(of: "46.95", with: "95.5"), json.replacingOccurrences(of: "\"arr\"", with: "\"x\""), "null", "{}", "7"] { XCTAssertNil(old(bad), bad) }
        let h = "r=" + fields(full.link()).joined(separator: "~").dropFirst(2)
        XCTAssertNotNil(SharedJourney(fragment: h))
        for bad in ["settings", "journey=%", "r=", "r=d1~a", String(h.dropLast(12)), h + "~1", h.replacingOccurrences(of: SharedJourney.ridesKey(rides), with: "X"),
                    h.replacingOccurrences(of: "Bern", with: "%ZZ"), h.replacingOccurrences(of: "8.54021", with: "1e2")] { XCTAssertNil(SharedJourney(fragment: bad), bad) }
    }

    func testAJourneyIsKeptOnTheDeviceAsItIs() throws {
        let s = with(full) { $0.vias = [olten]; $0.options = .with { $0.walkSpeed = 1.2 } }
        XCTAssertEqual(try JSONDecoder().decode(SharedJourney.self, from: JSONEncoder().encode(s)), s)
    }

    // MARK: Saved journeys

    private let t0 = Date(timeIntervalSince1970: 1_797_148_800) // 13 December 2026, 08:00 UTC
    private let hour = 3600
    private var s0: Int { Int(t0.timeIntervalSince1970) }
    private let bern = JourneyEnd(title: "Bern", latitude: 46.9490, longitude: 7.4391, kanteID: "st:8507000")
    private let zurich = JourneyEnd(title: "Zürich HB", latitude: 47.3779, longitude: 8.5402, kanteID: "st:8503000")
    private func trip(_ rides: String, _ dep: Int = 3600, to: JourneyEnd? = nil) -> SharedJourney {
        SharedJourney(from: bern, to: to ?? zurich, arriveBy: false, at: s0 + dep, rides: rides, description: "\(rides) · IC 8\n…")
    }
    @discardableResult private func add(_ log: inout SavedJourneyLog, _ rides: String, _ dep: Int = 3600, to: JourneyEnd? = nil) -> Bool {
        log.add(trip(rides, dep, to: to), dep: s0 + dep, arr: s0 + dep + hour, now: t0)
    }

    func testSavedJourneysByDepartureAndOncePerTrip() {
        var log = SavedJourneyLog()
        let basel = JourneyEnd(title: "Basel SBB", latitude: 47.5476, longitude: 7.5895)
        XCTAssertTrue(add(&log, "ic|1", 3 * hour) && add(&log, "ic|2") && add(&log, "ic|3", 2 * hour, to: basel))
        XCTAssertEqual(log.list(now: t0).map(\.j.rides), ["ic|2", "ic|3", "ic|1"])
        XCTAssertFalse(add(&log, "ic|2"), "saved already")
        XCTAssertNil(log.find(trip("ic|3", 2 * hour), now: t0), "another destination")
        // the same start: near it, or the same station
        XCTAssertNotNil(log.find(with(trip("ic|2")) { $0.from = JourneyEnd(title: "Your location", latitude: 46.94902, longitude: 7.43912) }, now: t0))
        let quay = with(trip("ic|2")) { $0.from.latitude = 46.9485; $0.from.longitude = 7.4395 }
        XCTAssertNotNil(log.find(quay, now: t0))
        XCTAssertNil(log.find(with(quay) { $0.from.kanteID = nil }, now: t0))
        log.remove(id: log.find(trip("ic|1", 3 * hour), now: t0)!.id, now: t0)
        XCTAssertEqual(log.list(now: t0).count, 2)
    }

    func testARemovedJourneyComesBackAsItWas() {
        var log = SavedJourneyLog()
        XCTAssertTrue(add(&log, "ic|1") && add(&log, "ic|2", 2 * hour))
        let before = log.list(now: t0), first = before[0]
        XCTAssertFalse(log.restore(first, now: t0), "it is there")
        log.remove(id: first.id, now: t0)
        XCTAssertFalse(log.restore(first, now: t0.addingTimeInterval(Double(6 * hour))), "over by then")
        XCTAssertTrue(log.restore(first, now: t0))
        XCTAssertEqual(log.list(now: t0), before)
        log.remove(id: first.id, now: t0)
        XCTAssertTrue(add(&log, "ic|1"))
        XCTAssertFalse(log.restore(first, now: t0), "saved again meanwhile")
    }

    func testAnotherViaIsAnotherJourney() {
        var log = SavedJourneyLog()
        add(&log, "ic|2")
        let via = { (stay: Int) in self.with(self.trip("ic|2")) { $0.vias = [self.olten]; $0.vias[0].stayS = stay } }
        XCTAssertNil(log.find(via(300), now: t0))
        XCTAssertTrue(log.add(via(300), dep: s0 + hour, arr: s0 + 2 * hour, now: t0))
        XCTAssertNotNil(log.find(with(via(300)) { $0.vias[0].place.latitude += 0.001 }, now: t0), "the same station")
        XCTAssertNil(log.find(via(1800), now: t0))
<<<<<<< HEAD
        XCTAssertNil(log.find(with(via(300)) { $0.via!.place.kanteID = nil }, now: t0))
        XCTAssertNil(log.find(with(via(300)) { $0.via = .chain([$0.via!, $0.via!]) }, now: t0), "by another one too")
||||||| parent of 3f1dd4d1c (Our work)
        XCTAssertNil(log.find(with(via(300)) { $0.via!.place.kanteID = nil }, now: t0))
=======
        XCTAssertNil(log.find(with(via(300)) { $0.vias[0].place.kanteID = nil }, now: t0))
        XCTAssertNil(log.find(with(via(300)) { $0.vias.append(pin) }, now: t0))
        XCTAssertTrue(log.add(with(via(300)) { $0.vias.append(pin) }, dep: s0 + hour, arr: s0 + 2 * hour, now: t0))
        XCTAssertNil(log.find(with(via(300)) { $0.vias.insert(pin, at: 0) }, now: t0), "the other way round")
>>>>>>> 3f1dd4d1c (Our work)
    }

    func testSavedJourneysGoTwoHoursAfterTheyArriveAndAtMostTwentyAreKept() {
        var log = SavedJourneyLog()
        XCTAssertFalse(add(&log, "ic|0", -3 * hour), "over")
        XCTAssertTrue(add(&log, "ic|1", -hour / 2) && add(&log, "ic|2", -2 * hour) && add(&log, "ic|3"))
        XCTAssertEqual(log.list(now: t0.addingTimeInterval(3600)).map(\.j.rides), ["ic|1", "ic|3"])
        let e = log.list(now: t0)[2]
        log.extend(id: e.id, arr: e.arr + 600, now: t0)
        XCTAssertEqual(log.list(now: t0)[2].arr, e.arr + 600)
        log.extend(id: e.id, arr: e.arr, now: t0)
        XCTAssertEqual(log.list(now: t0)[2].arr, e.arr + 600, "never shorter")
        log = SavedJourneyLog()
        for i in 0..<SavedJourneyLog.max { add(&log, "ic|\(i)", hour + i * 60) }
        XCTAssertEqual(log.list(now: t0).count, 20)
        XCTAssertFalse(add(&log, "ic|more"))
    }

    func testWhatCannotBeReadIsLeftOut() throws {
        var log = SavedJourneyLog()
        add(&log, "ic|1")
        let name = "santiago.tests.\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name)), aside = Stored.damaged(SavedJourneyLog.key)
        func read(_ data: Data?) -> SavedJourneyLog {
            d.set(data, forKey: SavedJourneyLog.key)
            return .read(d)
        }
        XCTAssertEqual(read(log.data).items, log.items)
        XCTAssertTrue(read(nil).items.isEmpty)
        let good = try XCTUnwrap(String(data: JSONEncoder().encode(log.items[0]), encoding: .utf8))
        let bad = good.replacingOccurrences(of: "\"arr\":", with: "\"arr\":-")
        XCTAssertEqual(read(Data("{\"v\":1,\"items\":[\(good),\(bad),null,7,{}]}".utf8)).items.count, 1)
        XCTAssertNil(d.data(forKey: aside))
        XCTAssertTrue(read(Data("nonsense".utf8)).items.isEmpty)
        XCTAssertEqual(d.data(forKey: aside), Data("nonsense".utf8), "put aside, not written over")
        XCTAssertFalse(log.add(trip(""), dep: s0, arr: s0 + 10, now: t0), "on foot only: nothing to keep")
    }

    func testTheRowOfASavedJourney() {
        let e = SavedJourney(id: "a", j: with(trip("ic|1")) { $0.vias = [olten] }, dep: s0 + hour, arr: s0 + 2 * hour, t: 1)
        XCTAssertEqual(e.title, "Bern → Olten → Zürich HB")
        XCTAssertEqual(e.subtitle(now: t0), "Today · Stay 30 min · ic|1 · IC 8")
        let two = SavedJourney(id: "b", j: with(e.j) { $0.vias.append(pin) }, dep: e.dep, arr: e.arr, t: 1)
        XCTAssertEqual(two.title, "Bern → Olten → Pin → Zürich HB")
    }
}
