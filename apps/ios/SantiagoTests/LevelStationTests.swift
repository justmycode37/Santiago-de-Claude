// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The levels of the real stations: which are offered, what is opened for them, and what goes on them (docs/world-levels.md).
struct LevelStationTests {
    init() throws {
        try RulesDoor.open()
    }

    @Test(arguments: [
        ("zurich", [-5.0, -4, -3, -2, -1, 0]),
        ("basel", [-1, 0, 1]),
        ("stadelhofen", [-1, 0, 1]),
        ("luzern", [-1, 0, 1]),
        ("lausanne", [-2, -1, 0])
    ])
    nonisolated func aStationOffersTheLevelsItHasAFloorOf(_ key: String, _ levels: [Double]) async throws {
        #expect(try await LevelWordsTests.scene(key).levels.map(\.id) == levels)
    }

    /// Two stations lie one below the other at Zürich HB.
    @Test nonisolated func aPlatformHasItsLevel() async throws {
        let s = try await LevelWordsTests.scene("zurich")
        #expect(s.platform("41") == -4 && s.platform("41/42") == -4 && s.platform("33") == -5 && s
            .platform("21") == -3 && s.platform("7") == 0 && s.platform("99") == nil)
    }

    /// A tram has a "1" as well, and does not stop where the trains do.
    @Test nonisolated func aTramStopsWhereItsStopIs() async throws {
        for (key, mode, trains) in [
            ("hardbruecke", LineMode.tram, 1.0),
            ("geneve", .tram, 0),
            ("vevey", .bus, 0),
            ("stettbach", .tram, 0)
        ] {
            let s = try await LevelWordsTests.scene(key), m = try LevelWordsTests.model(key).0
            let stop = try #require(m.stops.first { $0.mode == mode.rawValue }, "\(key)"), at = m.toCoordinate(stop.xy)
            for label in ["1", "", stop.ref] { #expect(
                s.level(of: mode, platform: label, at: at) == trains,
                "\(key), \(label)"
            ) }
            let train = try #require(m.stops.first { $0.mode == "train" && !$0.ref.isEmpty })
            #expect(
                s.level(of: .train, platform: train.ref, at: m.toCoordinate(train.xy)) == train.level && train
                    .level != trains,
                "\(key)"
            )
        }
        // a train nobody knows the platform of: as its walk ends, or where all of them stop
        let hb = try await LevelWordsTests.scene("zurich"), at = CLLocationCoordinate2D(
            latitude: 47.378823,
            longitude: 8.53876
        )
        #expect(hb.level(of: .train, platform: "", at: at) == nil && hb.level(
            of: .train,
            platform: "",
            at: at,
            walk: -4
        ) == -4)
        #expect(hb
            .level(of: .bus, platform: "41", at: CLLocationCoordinate2D(latitude: 47.3790, longitude: 8.5300)) == 0)
    }
}
