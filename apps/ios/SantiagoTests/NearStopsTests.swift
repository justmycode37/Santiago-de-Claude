// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The stops around the watch, from the list that comes with the app, and which position is good enough for them.
struct NearStopsTests {
    private static let pack: PlatformPack? = {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data").path
        return (try? Data(contentsOf: URL(fileURLWithPath: dir + "/Stops/platforms.bin"))).flatMap(PlatformStore.unpack)
    }()
    private func near(_ lat: Double, _ lon: Double, _ limit: Int = 6) throws -> [NearStop] {
        NearStops.find(at: .init(latitude: lat, longitude: lon), in: try #require(Self.pack), limit: limit)
    }

    @Test func inTownTheStationIsThere() throws {
        // On Bundesplatz in Bern nine stops are nearer than the station.
        let bern = try near(46.9471, 7.4441)
        #expect(bern.map(\.stop.name).starts(with: ["Bern, Bundesplatz", "Bern, Bärenplatz"]))
        #expect(bern.contains { $0.id == "8507000" && $0.mode == .train && (350 ... 450).contains($0.metres) })
        // In Zürich's main hall it is the station itself, not only the small railway's beside it.
        let zurich = try near(47.3779, 8.5403, 3).map(\.stop.name)
        #expect(zurich.contains("Zürich HB") && zurich.contains("Zürich, Bahnhofplatz/HB"))
        // At Bürkliplatz none is within 470 m, and the tram stops stay.
        #expect(try near(47.3665, 8.5410).prefix(2).map(\.stop.name) == [
            "Zürich, Bürkliplatz",
            "Zürich Bürkliplatz (See)"
        ])
    }

    @Test func inAVillageItIsWhatThereIs() throws {
        let a = try near(47.0215, 7.4500)
        #expect(a.first?.stop.name == "Münchenbuchsee, Kirche" && a.contains { $0.stop.name == "Münchenbuchsee" } && a
            .count == 6)
        #expect(try near(46.7755, 10.1500).map(\.stop.name) == [
            "Guarda, Pitschen",
            "Guarda, cumün",
            "Guarda, staziun",
            "Guarda"
        ])
        #expect(try near(46.5, 8.05).isEmpty) // (on the Aletsch glacier)
    }

    @Test func everywhereItKeepsItsWord() throws {
        let pack = try #require(Self.pack)
        for i in stride(from: 0, to: pack.count, by: 9) {
            let e = pack.stop(at: i).edges[0], c = CLLocationCoordinate2D(
                latitude: e.latitude + 0.0018,
                longitude: e.longitude
            )
            let all = NearStops.find(at: c, in: pack, limit: .max), few = NearStops.find(at: c, in: pack)
            #expect(few.count == min(6, all.count) && Set(few.map(\.id)).count == few.count)
            #expect(few.map(\.metres) == few.map(\.metres).sorted() && few
                .allSatisfy { $0.metres <= NearStops.withinM && !$0.stop.stations.isEmpty })
            #expect(few.isEmpty || few[0] == all[0] || few.contains { $0.mode == .train || $0.mode == .tram })
            // A station within 300 m is always one of them.
            if let station = all.first(where: { $0.mode == .train && $0.metres <= 300 }) { #expect(
                few.contains(station),
                "\(station)"
            ) }
        }
    }

    @Test func nowhereThereIsNone() throws {
        #expect(try near(.nan, 7).isEmpty && near(40, 7).isEmpty && near(46.9471, 7.4441, 0).isEmpty && near(
            46.9471,
            7.4441,
            -1
        ).isEmpty)
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func fix(_ metres: Double, age: Double = 0, lat: Double = 47) -> CLLocation {
        CLLocation(
            coordinate: .init(latitude: lat, longitude: 8),
            altitude: 0,
            horizontalAccuracy: metres,
            verticalAccuracy: -1,
            timestamp: now.addingTimeInterval(-age)
        )
    }

    /// On a page that stays on show: from a minute on it is looked for again, and what is known stays until there is a new one or none was found.
    @Test func itIsLookedForAgainBeforeTheOldOneIsOfNoUse() {
        #expect(NearFix.isDue(nil, now: now) && !NearFix.isDue(fix(50, age: 59), now: now))
        #expect(NearFix.isDue(fix(50, age: 60), now: now) && NearFix.isDue(fix(300), now: now))
        #expect(NearFix.isHeld(fix(50, age: 149), now: now) && !NearFix.isHeld(fix(50, age: 150), now: now))
        #expect(!NearFix.isHeld(fix(600), now: now))
        // (a bit rougher than the old one, but good enough: the search is over)
        #expect(NearFix.takes(fix(90), over: fix(20, age: 70), now: now))
        #expect(!NearFix.takes(fix(90), over: fix(20, age: 10), now: now))
        #expect(!NearFix.takes(fix(300), over: fix(20, age: 70), now: now))
        // (what the system still had from before is no new one)
        #expect(!NearFix.takes(fix(50, age: 80), over: fix(20, age: 70), now: now))
        #expect(NearFix.takes(fix(300), over: nil, now: now))
    }

    @Test func aPositionIsGoodEnough() {
        #expect(NearFix.isGood(fix(400, age: 100), now: now) && !NearFix.isEnough(fix(400), now: now) && NearFix
            .isEnough(
                fix(100),
                now: now
            ))
        #expect(!NearFix.isGood(fix(10, age: 121), now: now) && !NearFix.isGood(fix(501), now: now) && !NearFix.isGood(
            fix(-1),
            now: now
        ))
        #expect(NearFix.isBetter(fix(400), than: nil, now: now) && NearFix.isBetter(
            fix(400),
            than: fix(20, age: 200),
            now: now
        ))
        #expect(NearFix.isBetter(fix(50), than: fix(80), now: now) && !NearFix.isBetter(
            fix(90),
            than: fix(80),
            now: now
        ))
        #expect(NearFix.isBetter(fix(90, lat: 47.01), than: fix(80), now: now) && !NearFix.isBetter(
            fix(3000),
            than: nil,
            now: now
        ))
    }
}
