// LOGIC_TEST
import CoreLocation
import Darwin
import Foundation
import XCTest
@testable import Santiago

/// Alternating OLD-vs-NEW instruction-count (`proc_pid_rusage` `ri_instructions`) and CPU benchmarks for launch parsing,
/// search, journey planning, map selection and scrolling logic. Disabled unless `SANTIAGO_BENCH=1` is set in the environment.
final class PerfBenchTests: XCTestCase {
    private static var enabled: Bool { ProcessInfo.processInfo.environment["SANTIAGO_BENCH"] == "1" }

    private static var resourcesDir: String {
        ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Santiago/Resources/Data").path
    }

    override func tearDown() {
        PerfFlags.useOld = false
        super.tearDown()
    }

    private nonisolated static func rusage() -> rusage_info_v4 {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return info
    }

    private nonisolated static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        guard !s.isEmpty else { return 0 }
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    /// Runs `oldWork` and `newWork` alternating for `rounds` rounds (reversing order on odd/even rounds to cancel drift)
    /// and prints median `ri_instructions` (M), median thread CPU (ms), and speedup.
    private nonisolated func compareAB(
        _ name: String,
        rounds: Int = 10,
        oldWork: () -> Int,
        newWork: () -> Int
    ) {
        var sink = 0
        // 1 warmup each
        PerfFlags.useOld = true; sink &+= oldWork()
        PerfFlags.useOld = false; sink &+= newWork()

        var oldInsts: [Double] = [], newInsts: [Double] = []
        var oldCpus: [Double] = [], newCpus: [Double] = []
        oldInsts.reserveCapacity(rounds); newInsts.reserveCapacity(rounds)
        oldCpus.reserveCapacity(rounds); newCpus.reserveCapacity(rounds)

        for r in 0..<rounds {
            let order: [Bool] = r % 2 == 0 ? [true, false] : [false, true]
            for isOld in order {
                PerfFlags.useOld = isOld
                let r0 = Self.rusage()
                let t0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                sink &+= isOld ? oldWork() : newWork()
                let t1 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let r1 = Self.rusage()
                let instM = Double(r1.ri_instructions &- r0.ri_instructions) / 1e6
                let cpuMs = Double(t1 &- t0) / 1e6
                if isOld {
                    oldInsts.append(instM); oldCpus.append(cpuMs)
                } else {
                    newInsts.append(instM); newCpus.append(cpuMs)
                }
            }
        }
        PerfFlags.useOld = false
        let oI = Self.median(oldInsts), nI = Self.median(newInsts)
        let oC = Self.median(oldCpus), nC = Self.median(newCpus)
        let spI = nI > 0 ? oI / nI : 0
        let spC = nC > 0 ? oC / nC : 0
        print(String(
            format: "PERF_AB | %-32s | OLD %8.3f M (%6.2f ms) | NEW %8.3f M (%6.2f ms) | %6.2fx inst | %6.2fx cpu | sink=%d",
            (name as NSString).utf8String!, oI, oC, nI, nC, spI, spC, sink
        ))
    }

    private func dataFile(_ rel: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: Self.resourcesDir + "/" + rel))
    }

    // MARK: 1. Launch-time parsing & data structures

    func testBenchLaunchParsing() throws {
        guard Self.enabled else { return }

        let platformsRaw = try dataFile("Stops/platforms.bin")
        var oldPack: PlatformPack?
        var newPack: PlatformPack?
        compareAB("launch.platformPack_cold", rounds: 10, oldWork: {
            let p = PlatformStore.unpack(platformsRaw)
            oldPack = p
            return p?.count ?? 0
        }, newWork: {
            let p = PlatformStore.unpack(platformsRaw)
            newPack = p
            return p?.count ?? 0
        })

        let packNew = try XCTUnwrap(newPack)
        let packOld = try XCTUnwrap(oldPack)
        let plm1Data = try XCTUnwrap(packNew.serializePLM1())
        compareAB("launch.platformPack_mmap", rounds: 10, oldWork: {
            PlatformStore.unpack(platformsRaw)?.count ?? 0
        }, newWork: {
            PlatformPack(plm1Data)?.count ?? 0
        })

        compareAB("launch.stopIndex_build", rounds: 10, oldWork: {
            StopIndex(packOld).entries.count
        }, newWork: {
            StopIndex(packNew).entries.count
        })

        let shelterJSON = try dataFile("Journey/journey-shelter.json")
        let shelterBin = try dataFile("Journey/journey-shelter.bin")
        compareAB("launch.shelter_parse", rounds: 10, oldWork: {
            (try? Shelter(json: shelterJSON))?.cover(of: "8507000") == nil ? 0 : 1
        }, newWork: {
            Shelter(binary: shelterBin)?.cover(of: "8507000") == nil ? 0 : 1
        })

        let lineColorsJSON = try dataFile("Journey/journey-line-colors.json")
        let lineColorsBin = try dataFile("Journey/journey-line-colors.bin")
        compareAB("launch.lineColors_parse", rounds: 10, oldWork: {
            ((try? JSONDecoder().decode(LineColors.Table.self, from: lineColorsJSON)) ?? [:]).count
        }, newWork: {
            (LineColors.decodeBinary(lineColorsBin) ?? [:]).count
        })

        let eventsJSON = try dataFile("Events/community-events.json")
        let eventsBin = try dataFile("Events/community-events.bin")
        var loadedEvents: [CommunityEvent] = []
        compareAB("launch.events_parse", rounds: 10, oldWork: {
            let e = (try? JSONDecoder().decode([CommunityEvent].self, from: eventsJSON)) ?? []
            return e.count
        }, newWork: {
            let e = CommunityEvent.decodeBinary(eventsBin) ?? []
            loadedEvents = e
            return e.count
        })

        let tunnelsText = try String(contentsOfFile: Self.resourcesDir + "/Map/rail-tunnels.txt", encoding: .utf8)
        let tunnelsBin = try dataFile("Map/rail-tunnels.bin")
        compareAB("launch.railTunnels_parse", rounds: 10, oldWork: {
            RailTunnels(text: tunnelsText).count
        }, newWork: {
            guard tunnelsBin.count > 8,
                  let raw = try? (tunnelsBin.dropFirst(8) as NSData).decompressed(using: .zlib) as Data else { return 0 }
            return RailTunnels(text: String(decoding: raw, as: UTF8.self)).count
        })

        let de = AppLanguage.of("de")!
        compareAB("launch.languages_of_1000x", rounds: 10, oldWork: {
            var n = 0
            for _ in 0..<1000 {
                n &+= AppLanguage.effective(nil, device: ["de-CH", "en-US"]).code.utf8.count
                n &+= AppLanguage.of("fr-CH")?.code.utf8.count ?? 0
            }
            return n
        }, newWork: {
            var n = 0
            for _ in 0..<1000 {
                n &+= AppLanguage.effective(nil, device: ["de-CH", "en-US"]).code.utf8.count
                n &+= AppLanguage.of("fr-CH")?.code.utf8.count ?? 0
            }
            return n
        })

        compareAB("launch.languages_all_search", rounds: 10, oldWork: {
            let matched = AppLanguage.matching("fran", in: de)
            return matched.count
        }, newWork: {
            let matched = AppLanguage.matching("fran", in: de)
            return matched.count
        })

        let now = Date(timeIntervalSince1970: 1_796_731_200)
        let sampleEvents = Array(loadedEvents.prefix(500))
        compareAB("events.dates_span_short_500", rounds: 10, oldWork: {
            var n = 0
            for e in sampleEvents {
                if EventDates.span(e.when) != nil { n &+= 1 }
                n &+= EventDates.short(e.when, now: now).utf8.count
            }
            return n
        }, newWork: {
            var n = 0
            for e in sampleEvents {
                if EventDates.span(e.when) != nil { n &+= 1 }
                n &+= EventDates.short(e.when, now: now).utf8.count
            }
            return n
        })
    }

    // MARK: 2. Search (first letter to results)

    func testBenchSearch() throws {
        guard Self.enabled else { return }

        let here = LatLon(lat: 46.948, lon: 7.4474)
        let queries = [
            "b", "be", "ber", "bern", "zur", "zürich hb", "pharma", "pharmacy",
            "restau", "restaurant near me", "kramgasse", "toilet", "closest wc",
            "apotheke", "coffe", "supermarkt", "bahnhof bern gleis 7", "migros", "coop", "post",
        ]

        compareAB("search.categories_20q_x50", rounds: 10, oldWork: {
            var n = 0
            for _ in 0..<50 {
                for q in queries {
                    if let c = SearchCategories.forText(q, events: true, hiking: true) { n &+= c.key.utf8.count }
                    if let p = PlaceCategory.match(q) { n &+= p.label.utf8.count }
                }
            }
            return n
        }, newWork: {
            var n = 0
            for _ in 0..<50 {
                for q in queries {
                    if let c = SearchCategories.forText(q, events: true, hiking: true) { n &+= c.key.utf8.count }
                    if let p = PlaceCategory.match(q) { n &+= p.label.utf8.count }
                }
            }
            return n
        })

        let kinds: [MapPlaceCategory] = [
            .init(group: "toilets", glyph: "toilet", rank: 1, label: "Public toilet"),
            .init(group: "toilets", glyph: "toilet", rank: 3, label: "Customer toilet"),
            .init(group: "health", glyph: "cross", rank: 2, label: "Pharmacy"),
            .init(group: "help", glyph: "mail", rank: 2, label: "Post office"),
            .init(group: "transit", glyph: "bike", rank: 4, label: "Bike parking"),
            .init(group: "water", glyph: "drop", rank: 2, label: "Drinking water"),
            .init(group: "food", glyph: "fork.knife", rank: 2, label: "Restaurant"),
            .init(group: "food", glyph: "cup.and.saucer", rank: 2, label: "Café"),
        ]
        let sampleNames = [
            "Zytglogge Apotheke", "Neue Apotheke am Zytglogge", "Bärenplatz Brunnen",
            "Restaurant Lötschberg", "Café Einstein au Belvédère", "Migros Marktgasse",
            "Coop City Ryfflihof", "Postfiliale 3011 Bern", "Kornhausbibliothek",
            "Bäckerei Reinhard", "Gelateria di Berna", "Spital Tiefenau",
        ]
        var places: [MapPlace] = []
        places.reserveCapacity(40_000)
        for i in 0..<40_000 {
            let name: String? = i % 2 == 0 ? "\(sampleNames[i % sampleNames.count]) \(i)" : nil
            var details = MapPlaceDetails()
            if i % 4 == 0 { details.a = "Marktgasse \(i % 80), 3011 Bern" }
            if i % 3 == 0 { details.h = i % 6 == 0 ? "Mo-Fr 08:00-18:30; Sa 09:00-17:00" : "24/7" }
            let row = PlaceRow(lon: here.lon + Double(i % 200 - 100) / 1000.0,
                               lat: here.lat + Double((i / 200) % 200 - 100) / 1000.0,
                               cat: i % kinds.count, name: name, details: details)
            places.append(MapPlace(tile: "t0", index: i, row: row, category: kinds[i % kinds.count]))
        }

        var oldTile: BundledPlaces.Tile?
        var newTile: BundledPlaces.Tile?
        compareAB("search.bundledTile_build_40k", rounds: 10, oldWork: {
            let t = BundledPlaces.Tile(places)
            oldTile = t
            return t.entries.count
        }, newWork: {
            let t = BundledPlaces.Tile(places)
            newTile = t
            return t.entries.count
        })

        let oldIdx = BundledPlaces.Index(kinds: kinds, tiles: [try XCTUnwrap(oldTile)])
        let newIdx = BundledPlaces.Index(kinds: kinds, tiles: [try XCTUnwrap(newTile)])
        let wall = OpeningHours.WallClock(year: 2026, month: 12, day: 8, hour: 12, minute: 0)
        let searchQs = ["zytglogge", "apotheke", "toilet", "restaurant", "einstein 1234", "migros", "brunnen", "nothinghere"]
        compareAB("search.bundledSearch_8q_40k", rounds: 10, oldWork: {
            var n = 0
            for q in searchQs {
                let m = BundledPlaces.search(q, in: oldIdx, from: here, now: wall)
                n &+= m.kinds.count &+ m.names.count
            }
            return n
        }, newWork: {
            var n = 0
            for q in searchQs {
                let m = BundledPlaces.search(q, in: newIdx, from: here, now: wall)
                n &+= m.kinds.count &+ m.names.count
            }
            return n
        })

        let hoursSamples = [
            "24/7",
            "Mo-Fr 08:00-18:30; Sa 09:00-17:00",
            "Mo-Sa 07:30-20:00; Su,PH off",
            "Tu-Fr 11:30-14:00, 17:30-23:00; Sa 17:30-23:30; Su,Mo off",
            "Mo-Th 09:00-23:00; Fr,Sa 09:00-02:00; Su 10:00-22:00",
            "Mo-Fr 08:00-12:00,13:30-18:00",
            "Mo-Su 06:00-22:00; PH 08:00-20:00",
            "Mo-Fr 08:00-17:00; PH -1 day 08:00-16:00",
        ]
        compareAB("search.openingHours_200", rounds: 10, oldWork: {
            var n = 0
            for i in 0..<200 {
                if let st = OpeningHours.openState(hoursSamples[i % hoursSamples.count], now: wall) {
                    n &+= st.text.utf8.count
                }
            }
            return n
        }, newWork: {
            var n = 0
            for i in 0..<200 {
                if let st = OpeningHours.openState(hoursSamples[i % hoursSamples.count], now: wall) {
                    n &+= st.text.utf8.count
                }
            }
            return n
        })

        var historyLog = HistoryLog()
        var savedLog = SavedLog()
        for i in 0..<40 {
            let p = HistoryPlace(title: "\(sampleNames[i % sampleNames.count]) \(i)", sub: "Restaurant · 120 m · Bern",
                                 kind: "food", origin: "kante", lat: here.lat + Double(i) * 0.001, lon: here.lon, kanteID: "poi:\(i)")
            historyLog.record(.place(p), now: 1_796_731_200_000 + Double(i) * 1000)
            if i < 20 { savedLog.addFav(p, now: 1_796_731_200_000 + Double(i) * 1000) }
        }
        compareAB("search.historySavedMatch_20q_x20", rounds: 10, oldWork: {
            var n = 0
            for _ in 0..<20 {
                for q in queries {
                    n &+= historyLog.matching(q, 10, now: 1_796_732_000_000).count
                    n &+= savedLog.matching(q, 10).count
                }
            }
            return n
        }, newWork: {
            var n = 0
            for _ in 0..<20 {
                for q in queries {
                    n &+= historyLog.matching(q, 10, now: 1_796_732_000_000).count
                    n &+= savedLog.matching(q, 10).count
                }
            }
            return n
        })

        let kantePlaces: [Kante_V1_Place] = (0..<25).map { i in
            var p = Kante_V1_Place()
            p.id = i % 3 == 0 ? "st:Parentch:1:sloid:\(7000 + i)" : "poi:\(i)"
            p.name = "\(sampleNames[i % sampleNames.count]) \(i)"
            p.kind = i % 3 == 0 ? .station : .poi
            p.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: here.lat + Double(i) * 0.002, longitude: here.lon + Double(i) * 0.002))
            p.detail = i % 3 == 0 ? "" : "Restaurant · Marktgasse \(i), 3011 Bern"
            p.modes = [.rail, .tram, .bus]
            p.distM = UInt32(100 + i * 40)
            p.info.openingHours = hoursSamples[i % hoursSamples.count]
            p.info.cuisine = "italian, swiss"
            return p
        }
        let swissAnswer = SwisstopoSearch.Answer(results: (0..<15).map { i in
            let origin: String = i % 3 == 0 ? "address" : (i % 3 == 1 ? "gazetteer" : "gg25")
            let lon = here.lon + Double(i) * 0.001
            let lat = here.lat + Double(i) * 0.001
            return .init(attrs: .init(label: "Kramgasse \(i + 1) <b>3011 Bern</b>", origin: origin,
                                      lon: lon, lat: lat, objectclass: "TLM_SIEDLUNGSNAME"))
        })
        compareAB("search.kanteSwissRank_x20", rounds: 10, oldWork: {
            var n = 0
            for _ in 0..<20 {
                let kRows = kantePlaces.map(KanteSearch.result)
                let sRows = SwisstopoSearch.results(swissAnswer)
                let combined = SearchRank.combine(text: "apotheke", .init(swisstopo: sRows, online: nil, local: .init(), kante: kRows))
                let nudged = SearchRank.nudgeNearYou(text: "apotheke", list: combined.results, nearestFirst: false, here: here)
                n &+= nudged.count
            }
            return n
        }, newWork: {
            var n = 0
            for _ in 0..<20 {
                let kRows = kantePlaces.map(KanteSearch.result)
                let sRows = SwisstopoSearch.results(swissAnswer)
                let combined = SearchRank.combine(text: "apotheke", .init(swisstopo: sRows, online: nil, local: .init(), kante: kRows))
                let nudged = SearchRank.nudgeNearYou(text: "apotheke", list: combined.results, nearestFirst: false, here: here)
                n &+= nudged.count
            }
            return n
        })

        let platformsRaw = try dataFile("Stops/platforms.bin")
        PerfFlags.useOld = true; let oldPack = try XCTUnwrap(PlatformStore.unpack(platformsRaw))
        PerfFlags.useOld = false; let newPack = try XCTUnwrap(PlatformStore.unpack(platformsRaw))
        compareAB("search.platformStopsNear_20x", rounds: 10, oldWork: {
            var n = 0
            for i in 0..<20 {
                let c = CLLocationCoordinate2D(latitude: 46.9488 + Double(i) * 0.01, longitude: 7.4391 + Double(i) * 0.01)
                n &+= oldPack.stops(near: c, within: 1000).count
            }
            return n
        }, newWork: {
            var n = 0
            for i in 0..<20 {
                let c = CLLocationCoordinate2D(latitude: 46.9488 + Double(i) * 0.01, longitude: 7.4391 + Double(i) * 0.01)
                n &+= newPack.stops(near: c, within: 1000).count
            }
            return n
        })
    }

    // MARK: 3. Journey Planning & Connections

    func testBenchJourneyPlanning() throws {
        guard Self.enabled else { return }

        let shelterJSON = try dataFile("Journey/journey-shelter.json")
        let shelterBin = try dataFile("Journey/journey-shelter.bin")
        PerfFlags.useOld = true; let oldShelter = try Shelter(json: shelterJSON)
        PerfFlags.useOld = false; let newShelter = try XCTUnwrap(Shelter(binary: shelterBin))

        let walkPoly = Polyline.encode((0..<25).map { i in
            CLLocationCoordinate2D(latitude: 46.9480 + Double(i) * 0.0002, longitude: 7.4391 + Double(i) * 0.0003)
        })
        let ridePoly = Polyline.encode((0..<80).map { i in
            CLLocationCoordinate2D(latitude: 46.9488 + Double(i) * 0.005, longitude: 7.4391 + Double(i) * 0.013)
        })

        func makeJourney(_ idx: Int) -> Kante_V1_Journey {
            let dep = Fx.at(idx * 15)
            var w1 = Fx.walk(.access, dep: dep, arr: dep + 300, metres: 350)
            w1.walk.geometry = walkPoly
            var r1 = Fx.ride("t1-\(idx)", line: Fx.ic, headsign: "Zürich HB",
                             from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "7", dep: dep + 360),
                             to: Fx.call(2, "Olten", id: "st:Parentch:1:sloid:204", label: "10", arr: dep + 2040))
            r1.ride.path = ridePoly
            r1.ride.pathAt = [0, 79]
            var w2 = Fx.walk(.transfer, dep: dep + 2040, arr: dep + 2220, metres: 180)
            w2.walk.geometry = walkPoly
            var r2 = Fx.ride("t2-\(idx)", line: Fx.s3, headsign: "Zürich HB",
                             from: Fx.call(1, "Olten", id: "st:Parentch:1:sloid:204", label: "12", dep: dep + 2400),
                             to: Fx.call(2, "Zürich HB", id: "st:Parentch:1:sloid:3000", label: "41", arr: dep + 4200))
            r2.ride.path = ridePoly
            r2.ride.pathAt = [0, 79]
            var w3 = Fx.walk(.egress, dep: dep + 4200, arr: dep + 4500, metres: 300)
            w3.walk.geometry = walkPoly
            return Fx.journey("j-\(idx)", [w1, r1, w2, r2, w3])
        }

        var response = Kante_V1_PlanResponse()
        response.journeys = (0..<12).map(makeJourney)
        let req = JourneyPlanning.request(from: .init(latitude: 46.948, longitude: 7.439), to: .init(latitude: 47.378, longitude: 8.540),
                                          toKanteID: "st:Parentch:1:sloid:3000", at: nil, arriveBy: false, options: Kante_V1_PlanOptions())

        var planResult: PlanResult?
        compareAB("journey.planResult_12j", rounds: 10, oldWork: {
            JourneyPlanning.result(answer: response, extra: nil, request: req, lessOutside: true, shelter: oldShelter)?.list.count ?? 0
        }, newWork: {
            let r = JourneyPlanning.result(answer: response, extra: nil, request: req, lessOutside: true, shelter: newShelter)
            planResult = r
            return r?.list.count ?? 0
        })

        let journeys = try XCTUnwrap(planResult?.list)
        let timelines = journeys.map { JourneyTimeline($0, destination: "Zürich HB", via: nil, extraMin: 0) }
        let oldCtx = SheetContext(now: Double(Fx.noon), stepFree: false, lessOutside: true, maxWalkMin: 20, shelter: oldShelter)
        let newCtx = SheetContext(now: Double(Fx.noon), stepFree: false, lessOutside: true, maxWalkMin: 20, shelter: newShelter)

        compareAB("journey.listRows_12j_x10ticks", rounds: 10, oldWork: {
            var n = 0
            for t in 0..<10 {
                var c = oldCtx; c.now += Double(t * 10)
                let rows = JourneyListModel.rows(timelines, c)
                for row in rows.rows { n &+= row.spoken.utf8.count }
            }
            return n
        }, newWork: {
            var n = 0
            for t in 0..<10 {
                var c = newCtx; c.now += Double(t * 10)
                let rows = JourneyListModel.rows(timelines, c)
                for row in rows.rows { n &+= row.spoken.utf8.count }
            }
            return n
        })

        compareAB("journey.detailItems_12j", rounds: 10, oldWork: {
            var n = 0; for t in timelines { n &+= t.items(oldCtx, open: []).count }; return n
        }, newWork: {
            var n = 0; for t in timelines { n &+= t.items(newCtx, open: []).count }; return n
        })

        var depRes = Kante_V1_DeparturesResponse()
        depRes.quays = (1...12).map { k in
            var q = Kante_V1_Quay()
            q.id = "q:\(k)"; q.label = "\(k)"; q.precision = .edge
            return q
        }
        depRes.departures = (0..<200).map { i in
            var d = Kante_V1_Departure()
            d.tripID = "trip-\(i)"; d.serviceDate = "2026-12-08"; d.seq = 1
            d.dep = Fx.at(i * 2); d.aimedDep = Fx.at(i * 2) - 60; d.live = true
            d.quayID = "q:\((i % 12) + 1)"; d.headsign = "Zürich HB \(i % 10)"
            d.line = i % 2 == 0 ? Fx.ic : Fx.s3
            return d
        }
        let boardNow = Date(kante: Fx.noon)
        compareAB("journey.departureBoard_200", rounds: 10, oldWork: {
            let b = DepartureBoard.board(depRes)
            let s = DepartureBoard.services(b, now: boardNow)
            let l = DepartureList(b, edge: nil, now: boardNow, limit: 20)
            return b.count &+ s.count &+ l.rows.count
        }, newWork: {
            let b = DepartureBoard.board(depRes)
            let s = DepartureBoard.services(b, now: boardNow)
            let l = DepartureList(b, edge: nil, now: boardNow, limit: 20)
            return b.count &+ s.count &+ l.rows.count
        })

        compareAB("journey.swissTime_5000x", rounds: 10, oldWork: {
            var n = 0
            let base = Fx.noon, nowDate = Date(kante: base)
            for i in 0..<5000 {
                let s = base + UInt32(i * 60)
                n &+= SwissTime.clock(s).utf8.count
                if i % 5 == 0 {
                    let d = Date(kante: s)
                    n &+= SwissTime.dayLabel(d, now: nowDate).utf8.count
                    n &+= SwissTime.date(d).utf8.count
                }
            }
            return n
        }, newWork: {
            var n = 0
            let base = Fx.noon, nowDate = Date(kante: base)
            for i in 0..<5000 {
                let s = base + UInt32(i * 60)
                n &+= SwissTime.clock(s).utf8.count
                if i % 5 == 0 {
                    let d = Date(kante: s)
                    n &+= SwissTime.dayLabel(d, now: nowDate).utf8.count
                    n &+= SwissTime.date(d).utf8.count
                }
            }
            return n
        })

        let lines = [
            ShownLine(category: "IC", number: "8", operator: "SBB", to: "Zürich HB"),
            ShownLine(category: "S", number: "3", operator: "BLS", to: "Biel/Bienne"),
            ShownLine(category: "T", number: "9", operator: "BERNMOBIL", to: "Wabern"),
            ShownLine(category: "T", number: "10", operator: "Verkehrsbetriebe Zürich", to: "Flughafen"),
            ShownLine(category: "B", number: "12", operator: "BERNMOBIL", to: "Länggasse"),
        ]
        let colorTable = try XCTUnwrap(LineColors.decodeBinary(dataFile("Journey/journey-line-colors.bin")))
        compareAB("journey.lineColors_2000x", rounds: 10, oldWork: {
            var n = 0
            for i in 0..<2000 { n &+= Int(LineColors.color(for: lines[i % lines.count], table: colorTable).bg) }
            return n
        }, newWork: {
            var n = 0
            for i in 0..<2000 { n &+= Int(LineColors.color(for: lines[i % lines.count], table: colorTable).bg) }
            return n
        })

        compareAB("journey.polylineDecode_500x", rounds: 10, oldWork: {
            var n = 0
            for _ in 0..<500 { n &+= Polyline.decode(ridePoly).count }
            return n
        }, newWork: {
            var n = 0
            for _ in 0..<500 { n &+= Polyline.decode(ridePoly).count }
            return n
        })
    }

    // MARK: 4. Map & Scrolling logic

    func testBenchMapAndScroll() throws {
        guard Self.enabled else { return }

        let platformsRaw = try dataFile("Stops/platforms.bin")
        PerfFlags.useOld = true
        let oldPack = try XCTUnwrap(PlatformStore.unpack(platformsRaw))
        let oldIndex = StopIndex(oldPack)
        PerfFlags.useOld = false
        let newPack = try XCTUnwrap(PlatformStore.unpack(platformsRaw))
        let newIndex = StopIndex(newPack)

        let boxes: [(GeoBox, Double)] = [
            (GeoBox(west: 7.35, south: 46.88, east: 7.55, north: 47.02), 10.5),
            (GeoBox(west: 7.40, south: 46.92, east: 7.48, north: 46.97), 13.5),
            (GeoBox(west: 7.42, south: 46.94, east: 7.46, north: 46.96), 15.5),
            (GeoBox(west: 7.43, south: 46.945, east: 7.45, north: 46.955), 16.5),
            (GeoBox(west: 8.53, south: 47.372, east: 8.55, north: 47.382), 17.5),
        ]
        compareAB("map.stopIndexSelect_25x", rounds: 10, oldWork: {
            var n = 0
            for _ in 0..<5 { for (box, z) in boxes { n &+= oldIndex.select(in: box, zoom: z).count } }
            return n
        }, newWork: {
            var n = 0
            for _ in 0..<5 { for (box, z) in boxes { n &+= newIndex.select(in: box, zoom: z).count } }
            return n
        })

        let kinds: [MapPlaceCategory] = [
            .init(group: "toilets", glyph: "toilet", rank: 1, label: "Public toilet"),
            .init(group: "water", glyph: "drop", rank: 2, label: "Drinking water"),
            .init(group: "health", glyph: "cross", rank: 2, label: "Pharmacy"),
        ]
        let places: [MapPlace] = (0..<15_000).map { i in
            MapPlace(tile: "t", index: i,
                     row: PlaceRow(lon: 7.40 + Double(i % 150) * 0.0006, lat: 46.92 + Double((i / 150) % 100) * 0.0005, cat: i % 3, name: "P\(i)"),
                     category: kinds[i % 3])
        }
        let placeBox = GeoBox(west: 7.42, south: 46.935, east: 7.46, north: 46.96)
        let groups: Set<MapGroup> = [.toilets, .water, .health]
        compareAB("map.placeLayoutSelect_15k_5x", rounds: 10, oldWork: {
            var n = 0
            for _ in 0..<5 { n &+= PlaceLayout.select(places, in: placeBox, groups: groups, zoom: 15.5).count }
            return n
        }, newWork: {
            var n = 0
            for _ in 0..<5 { n &+= PlaceLayout.select(places, in: placeBox, groups: groups, zoom: 15.5).count }
            return n
        })
    }
}
