// LOGIC_TEST
import Compression
import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import Metal
import simd
import Testing
@testable import Santiago

/// The operators' own vehicles: their files, which of them runs where, and how the world draws them.
/// (All files are read and unpacked here: that is not to keep the main thread from the tests that wait for a frame.)
nonisolated struct VehicleRosterTests {
    init() throws {
        try RulesDoor.open()
    }

    static let folder = (ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
        .map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../Santiago/Resources"))
        .appending(path: "Vehicles")
    static func file(_ name: String) -> Data? {
        try? Data(contentsOf: folder.appending(path: name + ".svm"))
    }
    static let fleet: VehicleRoster? = {
        guard let v = try? Data(contentsOf: folder.appending(path: "vehicles.json")),
              let f = try? Data(contentsOf: folder.appending(path: "fleet.json")) else { return nil }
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

    /// The Polybahn's open platform is uphill, also on the way down to Central, and does not change ends where it is nearly level.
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
        #expect(VehicleMake.climbs(rear: 410, front: 412, length: 8.8, before: false) && !VehicleMake.climbs(
            rear: 412,
            front: 410,
            length: 8.8,
            before: true
        ))
        #expect(!VehicleMake.climbs(rear: 410, front: 410.1, length: 8.8, before: false) && VehicleMake.climbs(
            rear: 410.1,
            front: 410,
            length: 8.8,
            before: true
        ))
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

    /// The Stoosbahn's four drums turn about their own axles, each with what is painted on it; its frame, and everything on other vehicles, leans with the track.
    @Test func theDrumsOfStoosTurn() throws {
        func turns(_ file: String) throws -> (VehicleModel, [[Set<UInt8>]]) {
            let m = try VehicleModel(#require(Self.file(file)))
            // (byte 11 of each corner)
            return (
                m,
                try m.levels().enumerated()
                    .map { i, raws in raws.enumerated().map { l, raw in
                        Set((0 ..< m.head.cars[i].lods[l].corners).map { raw[$0 * 16 + 11] })
                    } }
            )
        }
        let (stoos, by) = try turns("others-stoos"), axles = try #require(stoos.head.cars[0].turns)
        #expect(
            axles.x.count == 4 && zip(axles.x, axles.x.dropFirst()).allSatisfy { abs($1 - $0) > 3 } && axles
                .z > 1.5 && by[0] == [
                    [0, 1, 2, 3, 4],
                    [0, 1, 2, 3, 4]
                ],
            "\(axles) \(by)"
        )
        let (bus, none) = try turns("bus-post")
        #expect(bus.head.cars.allSatisfy { $0.turns == nil } && none.joined().allSatisfy { $0 == [0] })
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

    // MARK: Its files

    @Test func everyFileIsWhole() throws {
        let fleet = try #require(Self.fleet)
        for file in Set(fleet.cars.map(\.file)).sorted() {
            let m = try VehicleModel(#require(Self.file(file), "\(file)"))
            #expect(
                Set(m.head.cars.map { "\(file)/\($0.name)" }) == Set(fleet.cars.filter { $0.file == file }.map(\.id)),
                "\(file)"
            )
            #expect(m.head.pages.count <= 4, "\(file)")
            let levels = try m.levels()
            for (i, c) in m.head.cars.enumerated() {
                #expect(
                    c.lods[0].numbers <= 3 * 3600 && c.lods[1].numbers <= 3 * 900,
                    "\(file)/\(c.name): \(c.lods.map { $0.numbers / 3 })"
                )
                for l in 0 ..< 2 { #expect(levels[i][l].count == c.lods[l].corners * 16 + c.lods[l].numbers * 2) }
            }
            for (i, c) in m.head.cars.enumerated() {
                let top = try #require(
                    CGImageSourceCreateWithData(m.top(i) as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex(
                        $0,
                        0,
                        nil
                    ) },
                    "\(file)/\(c.name)"
                )
                #expect(
                    abs(Double(top.width) / Double(top.height) / Double((c.length + 0.9) / (c.width + 0.9)) - 1) < 0.05,
                    "\(file)/\(c.name)"
                )
            }
            for (i, p) in m.head.pages.enumerated() { #expect(try m.page(i).count == VehicleModel.bytes(p), "\(file)") }
        }
    }

    @Test func aDamagedFileIsRefused() throws {
        let fleet = try #require(Self.fleet), data = try #require(Self.file(fleet.cars[0].file))
        for bad in [Data(), Data("SVM2".utf8), data.prefix(100), Data("SVM1".utf8) + data.dropFirst(4)] {
            #expect(throws: (any Error).self) { try VehicleModel(bad) }
        }
        // (the last thing in a file are its shapes, before them is the last car's picture from above)
        let whole = try VehicleModel(data), last = whole.head.cars.count - 1, end = data.count - whole.head.shapes[1]
        #expect(throws: VehicleModel.Failure.self) { try VehicleModel(data.prefix(data.count - 20)).levels() }
        #expect(throws: VehicleModel.Failure.self) { try VehicleModel(data.prefix(end - 20)).top(last) }
        // a page in which a few bytes are others
        var bent = data
        let page = whole.head.pages[0].data, start = end - whole.head.shapes[0] + page[0]
        for i in 0 ..< 8 { bent[start + page[1] / 2 + i] ^= 0x5a }
        #expect(throws: VehicleModel.Failure.self) { try VehicleModel(bent).page(0) }
        #expect(MemoryLayout<VehicleCorner>.stride == 16)
    }

    /// A head that can be read, but says what cannot be.
    @Test func aHeadThatMakesNoSenseIsRefused() throws {
        func file(_ shapes: [UInt8] = [0], _ change: (String) -> String = { $0 }) -> Data {
            let head =
                Data(change(
                    #"{"id":"a","pages":[{"data":[0,1,1],"levels":[1,1,1,1,1,1,1,1]}],"cars":[{"name":"x","length":20,"width":2.8,"height":4,"floor":0.4,"lean":0,"page":0,"join":[1,1,3],"faces":{"side":[0,0,1,1],"roof":[0,0,1,1]},"lods":[{"corners":3,"numbers":3},{"corners":3,"numbers":3}],"top":[0,1,1]}],"shapes":[0,\#(shapes.count),108]}"#
                )
                .utf8)
            var n = UInt32(head.count).littleEndian
            return Data("SVM2".utf8) + Data(bytes: &n, count: 4) + head + Data(shapes)
        }
        #expect(try VehicleModel(file()).head.cars.count == 1)
        for (is_, bad) in [
            (#""page":0"#, #""page":1"#),
            (#""numbers":3"#, #""numbers":4"#),
            (#""corners":3"#, #""corners":-1"#),
            (#""join":[1,1,3]"#, #""join":[1]"#),
            (#""length":20"#, #""length":0"#),
            (#""height":4"#, #""height":0.3"#),
            (#""roof":[0,0,1,1]"#, #""roof":[0,0]"#),
            (#""levels":[1,1,1,1,1,1,1,1]"#, #""levels":[1]"#)
        ] {
            #expect(throws: VehicleModel.Failure.self, "\(bad)") { try VehicleModel(file([0]) { $0.replacingOccurrences(
                of: is_,
                with: bad
            ) }) }
        }
        // a place outside the file is refused when it is read
        let far = try VehicleModel(file([0]) { $0.replacingOccurrences(
            of: #""shapes":[0,1,108]"#,
            with: #""shapes":[9000000000000000000,9000000000000000000,108]"#
        ) })
        #expect(throws: VehicleModel.Failure.self) { try far.levels() }
        // and so is a corner there is none of
        func packed(_ raw: [UInt8]) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 1000)
            let n = compression_encode_buffer(&out, 1000, raw, raw.count, nil, COMPRESSION_ZLIB)
            return Array(out.prefix(n))
        }
        var raw = [UInt8](repeating: 0, count: 108)
        #expect(try VehicleModel(file(packed(raw))).levels() == [[
            Array(repeating: 0, count: 54),
            Array(repeating: 0, count: 54)
        ]])
        // (its number is the highest so far less this)
        raw[48] = 1
        #expect(throws: VehicleModel.Failure.self) { try VehicleModel(file(packed(raw))).levels() }
    }

    // MARK: As the world draws them

    /// What the shaders read is what Swift writes.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func bothSidesAgreeOnACar() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap { WorldGPU($0) })
        let l = try await gpu
            .library(ModelShader
                .source +
                "\nkernel void size(device float* out [[buffer(0)]], const device Car* c [[buffer(1)]]) { out[0] = sizeof(Car); out[1] = c[1].page; out[2] = c[1].join.w; out[3] = sizeof(Corner); }")
        let state = try await gpu.device.makeComputePipelineState(function: try #require(l.makeFunction(name: "size")))
        var two = [TrafficModels.Car(), TrafficModels.Car(join: SIMD4(1, 2, 3, 4), page: 7)]
        let c = try #require(gpu.device.makeCommandQueue()?.makeCommandBuffer()),
            e = try #require(c.makeComputeCommandEncoder()), out = try #require(gpu.device.makeBuffer(length: 16))
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&two, length: 2 * MemoryLayout<TrafficModels.Car>.stride, index: 1)
        e.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
        )
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: Float.self, capacity: 4)
        #expect(Int(v[0]) == MemoryLayout<TrafficModels.Car>
            .stride && v[1] == 7 && v[2] == 4 && Int(v[3]) == MemoryLayout<VehicleCorner>.stride)
    }

    /// A formation as the map hands it over, from west to east.
    @MainActor static func coaches(_ make: VehicleMake, east: Double, north: Double, sea: Double,
                                   there: Double = 1) -> [Traffic.Coach]
    {
        var x = east, out: [Traffic.Coach] = []
        for (i, l) in make.looks.enumerated() {
            var c = Traffic.Coach(
                rear: SIMD3(Float(x), Float(north), Float(sea)),
                width: Float(l.width),
                front: SIMD3(Float(x + make.parts[i]), Float(north), Float(sea)),
                height: Float(l.height),
                colour: Traffic.colour(0x2D327D, there),
                flags: Traffic.Coach.model(l),
                before: 0.7
            )
            if i == make.looks.count - 1 { c.flags |= Traffic.Coach.cabFront }
            else if l.isJoined { c.link = Float(make.gap) }
            if i == 0 { c.flags |= make.cabs == 2 ? Traffic.Coach.cabRear | Traffic.Coach.tail : Traffic.Coach.tail }
            out.append(c)
            x += make.parts[i] + make.gap
        }
        return out
    }

    /// A yellow bus is grey until its file is there, yellow then, from near and from far away.
    @MainActor @Test(
        .enabled(if: MTLCreateSystemDefaultDevice() != nil),
        arguments: [false, true]
    ) func aPostbusIsYellow(isDark: Bool) async throws {
        let fleet = try #require(Self.fleet), name = try #require(fleet.names(
            mode: .bus,
            category: "B",
            operator: "PostAuto AG",
            name: "1",
            in: []
        ).first), make = try #require(fleet.make(name))
        let part = TrafficPart(roster: { Self.fleet }, files: { Self.file($0) }), traffic = Traffic()
        let made =
            await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory
                    .appending(path: "no-world")))
            {
                $0.add(GridPart(Self.bern, height: 540))
                $0.add(part)
            }
        let p = try #require(made)
        #expect(p.renderer.troubles == [])
        p.renderer.context.look = isDark ? .dark : .light
        part.blend = { 1 }
        traffic.begin(round: Self.bern)
        traffic.add(Self.coaches(make, east: -30, north: 12, sea: 540))
        part.drive(traffic)
        func colour(_ east: Double, _ north: Double, _ up: Double) throws -> SIMD3<Double> {
            let f = try #require(p.renderer.frame), m = LocalFrame(Self.bern).place(SIMD2(east, north))
            return p.colour(try #require(f.point(f.metres(m, height: 540 + up))))
        }
        // How yellow its side is at these heights, from one end to the other: 0 is grey. (Doors, windows, wheels and stripes are not yellow.)
        func yellow(_ heights: [Double]) throws -> Double {
            var sum = 0.0, n = 0.0
            for x in stride(from: 0.5, to: make.parts[0], by: 0.5) { for up in heights {
                let c = try colour(-30 + x, 12 - make.width / 2, up)
                (sum, n) = (sum + min(c.x, c.y) - c.z, n + 1)
            } }
            return sum / n
        }
        // (under its windows; over them it is black and its roof is white)
        let band = [0.45, 0.6, 0.75]
        let near = p.camera(Self.bern.latitude, Self.bern.longitude - 0.0003, 18.5, 60), far = p.camera(
            Self.bern.latitude,
            Self.bern.longitude,
            16,
            60
        )
        await p.draw(near)
        let first = try yellow(band)
        #expect(abs(first) < 0.05, "not there yet: plain grey")
        #expect(await p.rest(near) { part.models.kinds.contains { $0.state == .there } && !part.models.isMoving })
        for _ in 0 ..< 2 { await p.draw(near) }
        let close = try yellow(band)
        #expect(close > 0.25)
        if let folder = ProcessInfo.processInfo
            .environment["WORLD_PICTURES"] { p.write("\(folder)/postbus-near-\(isDark).png") }
        for _ in 0 ..< 2 { await p.draw(far) }
        if let folder = ProcessInfo.processInfo
            .environment["WORLD_PICTURES"] { p.write("\(folder)/postbus-far-\(isDark).png") }
        let away = try yellow(band)
        #expect(away > 0.08)
    }

    /// Two hundred vehicles in the picture: what a frame of them costs is written down, and stays within the world's bounds.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func manyAreWithinBounds() async throws {
        let fleet = try #require(Self.fleet), part = TrafficPart(roster: { Self.fleet }, files: { Self.file($0) }),
            traffic = Traffic()
        // (as many pixels as a phone has)
        let made = await WorldPicture(
            scale: 3,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))
        ) {
            $0.add(GridPart(Self.bern, height: 540))
            $0.add(part)
        }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 16.8, 60)
        part.blend = { 1 }
        // (twenty kinds, as a big station has them)
        let kinds = fleet.formations.filter { (fleet.make($0)?.length ?? 999) < 160 }.enumerated()
            .filter { $0.offset % 9 == 0 }.prefix(20).compactMap { fleet.make($0.element) }
        traffic.begin(round: Self.bern)
        for i in 0 ..< 200 { traffic.add(Self.coaches(
            kinds[i % kinds.count],
            east: Double(i % 4) * 60 - 130,
            north: Double(i / 4) * 8 - 130,
            sea: 540
        )) }
        part.drive(traffic)
        #expect(await p.rest(camera, within: 20) { part.models.kinds.count { $0.state == .there } >= min(
            kinds.count,
            8
        ) && !part.models.isMoving })
        var gpu: [Double] = [], cpu: [Double] = []
        let world = p.renderer.context
        for _ in 0 ..< 40 {
            gpu.append(await p.draw(camera).gpu)
            let f = try #require(p.renderer.frame), t = ContinuousClock.now
            world.begin()
            _ = part.prepare(f, world)
            cpu.append(Double(t.duration(to: .now).components.attoseconds) / 1e15)
        }
        // (the draws of the whole world: with fewer left they take fewer, `withFewDrawsLeftTheyArePlainer`)
        #expect(
            world.triangles <= TrafficPart.most.triangles && world.calls <= world.quality.calls,
            "\(world.triangles) triangles, \(world.calls) of \(world.quality.calls) draws"
        )
        #expect(part.counts.whole + part.counts.simple > 100, "\(part.counts)")
        // (no limits for the times: a test is built without the optimizer, and not on a phone)
        func times(_ v: [Double]) -> String {
            [20, 38].map { String(format: "%.2f", v.sorted()[$0]) }
                .joined(separator: " / ")
        }
        print(
            "VEHICLES: \(traffic.coaches.count) cars \(part.counts), \(world.triangles) triangles, \(world.calls) draws; half and 95 %: graphics \(times(gpu.map { $0 * 1000 })) ms, prepare \(times(cpu)) ms"
        )
        if let folder = ProcessInfo.processInfo.environment["WORLD_PICTURES"] { p.write("\(folder)/many.png") }
    }
}
