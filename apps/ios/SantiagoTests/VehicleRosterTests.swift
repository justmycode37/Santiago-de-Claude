// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The operators' own vehicles: which of them runs where. (The engine draws them.)
nonisolated struct VehicleRosterTests {
    init() throws {
        try RulesDoor.open()
    }

    static let fleet: VehicleRoster? = {
        guard let v = try? RepoFiles.data("data/vehicles3d/vehicles.json"),
              let f = try? RepoFiles.data("data/vehicles3d/fleet.json") else { return nil }
        return try? VehicleRoster(vehicles: v, fleet: f)
    }()
    private static let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)

    // MARK: Which runs where

    @Test func everyFormationIsWhole() throws {
        let fleet = try #require(Self.fleet)
        #expect(fleet.formations.count > 100 && fleet.cars.count < 1 << 16)
        for name in fleet.formations {
            let m = try #require(fleet.make(name), "\(name)")
            #expect(
                m.looks.count == m.parts.count && m.parts.allSatisfy { $0 > 1 && $0 < 140 } && m.width > 1 && m
                    .width < 20 && m.length < 420,
                "\(name): \(m.length) m"
            )
            #expect(m.doors.allSatisfy { $0 >= 0 && $0 <= m.length }, "\(name)")
        }
    }

    /// Every mode has a neutral vehicle, and what is not known never wears somebody's colours.
    @Test func theUnknownIsNeutral() throws {
        let fleet = try #require(Self.fleet)
        for mode: Kante_V1_Mode in [.rail, .tram, .metro, .funicular, .rack, .cableway, .boat, .bus, .onDemand] {
            for cat in ["", "S", "IC", "X"] {
                let names = fleet.names(mode: mode, category: cat, operator: "Nowhere Transport", name: "1", in: [])
                let looks = names.compactMap(fleet.make).flatMap(\.looks)
                #expect(
                    !looks.isEmpty && looks.allSatisfy { fleet.cars[$0.car].id.hasPrefix("neutral-") },
                    "\(mode) \(cat): \(names)"
                )
            }
        }
    }

    /// Nearly all trips of the timetable have the vehicle of their own operator.
    @Test func theTimetablesOperatorsHaveTheirOwn() throws {
        let fleet = try #require(Self.fleet),
            all: [String: [String: Int]] = try RepoFiles.json("apps/ios/scripts/vehicles/operators.json")
        for (kind, mode, least) in [
            ("rail", Kante_V1_Mode.rail, 0.97),
            ("tram", .tram, 0.97),
            ("metro", .metro, 0.97),
            ("bus", .bus, 0.85)
        ] {
            let ops = try #require(all[kind]), total = ops.values.reduce(0, +)
            let own = ops.filter { op, _ in
                fleet.names(mode: mode, category: "", operator: op, name: "", in: []).compactMap(fleet.make)
                    .flatMap(\.looks).contains { !fleet.cars[$0.car].id.hasPrefix("neutral-") }
            }
            let share = Double(own.values.reduce(0, +)) / Double(total)
            #expect(
                share > least,
                "\(kind): \(share); without: \(ops.filter { own[$0.key] == nil }.sorted { $0.value > $1.value }.prefix(8).map(\.key))"
            )
        }
    }

    /// The Polybahn's open platform is uphill, also on the way down to Central. (Which end that is: engine/rust/crates/coach.)
    @Test func aFunicularsFrontIsUphill() throws {
        let fleet = try #require(Self.fleet), makes = VehicleMakes(roster: { fleet })
        let car = makes.of(mode: .funicular, category: "FUN", operator: "Poly-Bahn Zürich", name: "24"),
            train = makes.of(
                mode: .rail,
                category: "S",
                operator: "Schweizerische Bundesbahnen SBB",
                name: "S3"
            )
        let look = try #require(car.looks.first)
        #expect(car.facesUp && !train.facesUp && fleet.cars[look.car].id == "others-polybahn/car")
        #expect(look.join?.count == 3)
    }

    /// The small funiculars and cable cars wear their own colours; a chairlift beside them, and a line whose car nobody knows, stays neutral.
    @Test(arguments: [
        (Kante_V1_Mode.funicular, "FUN", "Verkehrsbetriebe Luzern AG", "", "others-guetsch/car"), (
            .funicular,
            "FUN",
            "Montreux-Vevey-Riviera (mtgn)",
            "",
            "others-mvr/territet"
        ),
        (.funicular, "FUN", "Montreux-Vevey-Riviera (las)", "", "others-mvr/sonloup"), (
            .funicular,
            "FUN",
            "Montreux-Vevey-Riviera (vcp)",
            "",
            "others-mvr/pelerin"
        ),
        (.funicular, "FUN", "VerticAlp SA", "", "others-verticalp/car"), (
            .funicular,
            "FUN",
            "VerticAlp SA",
            "21432",
            "neutral-"
        ),
        (.funicular, "FUN", "Zugerbergbahn", "", "others-zugerberg/car"), (
            .funicular,
            "FUN",
            "Funiculaire Saint-Imier-Mont-Soleil SA",
            "",
            "others-stimier/car"
        ),
        (.funicular, "FUN", "Niederhornbahn AG", "", "others-beatenberg/car"), (
            .funicular,
            "FUN",
            "Treib-Seelisberg-Bahn",
            "",
            "others-treib/car"
        ),
        (.funicular, "FUN", "Bürgenstock Bahn AG", "", "others-buergenstock/car"), (
            .funicular,
            "FUN",
            "Braunwald-Standseilbahn",
            "",
            "others-braunwald/car"
        ),
        (.funicular, "FUN", "Lugano-Monte San Salvatore", "", "others-salvatore/car"), (
            .rack,
            "CC",
            "Dolderbahn Betriebs AG",
            "",
            "others-dolder/"
        ),
        (.cableway, "PB", "Lauterbrunnen-Mürren", "", "others-gruetschalp/cabin"), (
            .cableway,
            "GB",
            "Marbach-Marbachegg",
            "",
            "others-entlebuch/marbachegg"
        ),
        (.cableway, "PB", "Bergbahnen Sörenberg AG", "", "others-entlebuch/rothorn"), (
            .cableway,
            "GB",
            "Bergbahnen Sörenberg AG",
            "",
            "others-entlebuch/rossweid"
        ),
        (.cableway, "SL", "Bergbahnen Sörenberg AG", "", "neutral-"),
    ] as [(Kante_V1_Mode, String, String, String, String)])
    func theSmallOnesHaveTheirOwn(
        mode: Kante_V1_Mode,
        category: String,
        owner: String,
        line: String,
        car: String
    ) throws {
        let fleet = try #require(Self.fleet), m = VehicleMakes(roster: { fleet }).of(
            mode: mode,
            category: category,
            operator: owner,
            name: line
        )
        #expect(
            !m.looks.isEmpty && m.looks.allSatisfy { fleet.cars[$0.car].id.hasPrefix(car) },
            "\(owner) \(line): \(m.looks.map { fleet.cars[$0.car].id })"
        )
        #expect(m.hangs == (mode == .cableway) && m.facesUp == (mode == .funicular))
    }

    /// A cabin hangs level however steep its rope is, also one with a model of its own; a lift is a small one, and no bus. What runs on rails or a road leans with it.
    @Test func whatHangsStaysLevel() throws {
        let fleet = try #require(Self.fleet), makes = VehicleMakes(roster: { fleet })
        for op in ["Nowhere Transport", "Luftseilbahn Wengen-Männlichen"] {
            let m = makes.of(mode: .cableway, category: "GB", operator: op, name: "")
            #expect(m.hangs && !m.road && !m.rail && !m.facesUp, "\(op)")
        }
        for (cat, op) in [
            ("ASC", "Nowhere Transport"),
            ("", "Nowhere Transport"),
            ("GB", "Bergbahnen Meiringen-Hasliberg")
        ] {
            let lift = makes.of(mode: .lift, category: cat, operator: op, name: "")
            #expect(
                lift.hangs && !lift.road && !lift.rail && lift.length < 3 && lift.looks
                    .allSatisfy { fleet.cars[$0.car].id.hasPrefix("neutral-lift") },
                "\(cat) \(op)"
            )
        }
        for mode: Kante_V1_Mode in [.rail, .tram, .metro, .funicular, .rack, .bus, .boat] { #expect(
            !makes.of(mode: mode, category: "", operator: "", name: "").hangs,
            "\(mode)"
        ) }
    }

    /// Two trains coupled nose to nose, and an engine before its coaches, have nothing between them that one could walk through; the coaches of one train do.
    @Test func nothingJoinsTwoCabs() throws {
        let vehicles = Data(#"{"cars":[{"id":"a/end","length":20,"width":2.8,"height":4,"cabs":[false,true],"doors":[],"tone":"f1f2f2"},{"id":"a/mid","length":20,"width":2.8,"height":4,"cabs":[false,false],"doors":[],"tone":"f1f2f2"},{"id":"b/loco","length":18,"width":2.9,"height":4,"cabs":[true,true],"doors":[],"tone":"e1001a"}]}"#
            .utf8)
        let table = Data(#"{"formations":{"double":{"cars":[[0,1],[1,0],[0,0],[0,1],[0,0]],"gap":0.5,"cabs":2},"pulled":{"cars":[[1,0],[1,1],[2,0]],"gap":0.5,"cabs":1}},"operators":{},"regions":{},"rules":[]}"#
            .utf8)
        let fleet = try VehicleRoster(vehicles: vehicles, fleet: table)
        #expect(try #require(fleet.make("double")).looks.dropLast().map(\.isJoined) == [true, true, false, true])
        #expect(try #require(fleet.make("pulled")).looks.dropLast().map(\.isJoined) == [true, false])
    }

    /// The timetable calls some trains of a railway "rack" that run on rails and racks alike: they are that railway's all the same.
    @Test func aRackTrainIsItsRailwaysOwn() throws {
        let fleet = try #require(Self.fleet)
        for owner in ["Matterhorn Gotthard Bahn (bvz)", "Zentralbahn", "VerticAlp SA"] {
            let looks = fleet.names(mode: .rack, category: "R", operator: owner, name: "", in: [])
                .compactMap(fleet.make).flatMap(\.looks)
            #expect(!looks.isEmpty && !looks.contains { fleet.cars[$0.car].id.hasPrefix("neutral-") }, "\(owner)")
        }
    }

    @Test func aLineIsItsNumberAlone() {
        #expect(VehicleRoster.number("IC3", category: "IC") == "3" && VehicleRoster
            .number("IC 3", category: "IC") == "3" && VehicleRoster.number(
                "3",
                category: "IC"
            ) == "3")
        #expect(VehicleRoster.number("S", category: "S") == "S" && VehicleRoster
            .number("10", category: "B") == "10" && VehicleRoster.number(
                "m2",
                category: "M"
            ) == "2")
    }

    /// The same trip has the same vehicle each time, another one perhaps another, and both kinds do come.
    @Test func aTripKeepsItsVehicle() throws {
        let vehicles = Data(#"{"cars":[{"id":"a/x","length":20,"width":2.8,"height":4,"cabs":[true,true],"doors":[5,15],"tone":"f1f2f2"},{"id":"b/x","length":10,"width":2.6,"height":3,"cabs":[false,true],"doors":[1],"tone":"e1001a"}]}"#
            .utf8)
        let table = Data(#"{"formations":{"one":{"cars":[[0,0]],"gap":0.5,"cabs":2},"two":{"cars":[[1,1],[1,0]],"gap":0.5,"cabs":2},"far":{"cars":[[0,0]],"gap":0,"cabs":1}},"operators":{"o":["Our Railway"]},"regions":{"bern":[[46.95,7.44,20]]},"rules":[{"op":"o","line":["7"],"in":["bern"],"use":["far"]},{"op":"o","use":["one","two"]}]}"#
            .utf8)
        let fleet = try VehicleRoster(vehicles: vehicles, fleet: table), makes = VehicleMakes(roster: { fleet })
        func of(_ trip: String, _ line: String = "S1", _ at: CLLocationCoordinate2D? = nil) -> VehicleMake {
            makes.of(
                mode: .rail,
                category: "S",
                operator: "our railway ",
                name: line,
                near: at,
                trip: trip
            )
        }
        let trips = (0 ..< 60).map { of("trip-\($0)") }
        #expect(trips == (0 ..< 60).map { of("trip-\($0)") })
        #expect((10 ... 50).contains(trips.filter { $0.parts.count == 1 }.count))
        // a car that runs the other way round has its doors there, too
        let two = try #require(fleet.make("two"))
        #expect(two.looks[0].colour == 0xE1001A && two.doors == [9, 11.5] && two.looks
            .map(\.isTurned) == [true, false] && two.length == 20.5)
        // a line's number counts in its region only
        let zurich = CLLocationCoordinate2D(latitude: 47.4, longitude: 8.5)
        #expect(of("a", "S7", Self.bern) == fleet.make("far") && of("b", "S7", zurich) != fleet.make("far"))
        // and a train that leaves the region is the same one still
        #expect(of("a", "S7", zurich) == fleet.make("far"))
    }
}
