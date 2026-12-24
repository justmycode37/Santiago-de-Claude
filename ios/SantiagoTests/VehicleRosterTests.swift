// LOGIC_TEST
import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import Metal
import simd
import Testing
@testable import Santiago

/// The operators' own vehicles: their files, which of them runs where, and how the world draws them.
struct VehicleRosterTests {
    nonisolated static let folder = (ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../Santiago/Resources")).appending(path: "Vehicles")
    nonisolated static func file(_ name: String) -> Data? { try? Data(contentsOf: folder.appending(path: name + ".svm")) }
    nonisolated static let fleet: VehicleRoster? = {
        guard let v = try? Data(contentsOf: folder.appending(path: "vehicles.json")), let f = try? Data(contentsOf: folder.appending(path: "fleet.json")) else { return nil }
        return try? VehicleRoster(vehicles: v, fleet: f)
    }()
    private static let bern = CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)

    // MARK: Which runs where

    @Test func everyFormationIsWhole() throws {
        let fleet = try #require(Self.fleet)
        #expect(fleet.formations.count > 100 && fleet.cars.count < 1 << 16)
        for name in fleet.formations {
            let m = try #require(fleet.make(name), "\(name)")
            #expect(m.looks.count == m.parts.count && m.parts.allSatisfy { $0 > 1 && $0 < 140 } && m.width > 1 && m.width < 20 && m.length < 420, "\(name): \(m.length) m")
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
                #expect(!looks.isEmpty && looks.allSatisfy { fleet.cars[$0.car].id.hasPrefix("neutral-") }, "\(mode) \(cat): \(names)")
            }
        }
    }

    /// Nearly all trips of the timetable have the vehicle of their own operator.
    @Test func theTimetablesOperatorsHaveTheirOwn() throws {
        let fleet = try #require(Self.fleet), all: [String: [String: Int]] = try RepoFiles.json("ios/scripts/vehicles/operators.json")
        for (kind, mode, least) in [("rail", Kante_V1_Mode.rail, 0.97), ("tram", .tram, 0.97), ("metro", .metro, 0.97), ("bus", .bus, 0.85)] {
            let ops = try #require(all[kind]), total = ops.values.reduce(0, +)
            let own = ops.filter { op, _ in
                fleet.names(mode: mode, category: "", operator: op, name: "", in: []).compactMap(fleet.make).flatMap(\.looks).contains { !fleet.cars[$0.car].id.hasPrefix("neutral-") }
            }
            let share = Double(own.values.reduce(0, +)) / Double(total)
            #expect(share > least, "\(kind): \(share); without: \(ops.filter { own[$0.key] == nil }.sorted { $0.value > $1.value }.prefix(8).map(\.key))")
        }
    }

    /// The Polybahn's open platform is uphill, also on the way down to Central, and does not change ends where it is nearly level.
    @Test func aFunicularsFrontIsUphill() throws {
        let fleet = try #require(Self.fleet), makes = VehicleMakes(roster: { fleet })
        let car = makes.of(mode: .funicular, category: "FUN", operator: "Poly-Bahn Zürich", name: "24"), train = makes.of(mode: .rail, category: "S", operator: "Schweizerische Bundesbahnen SBB", name: "S3")
        let look = try #require(car.looks.first)
        #expect(car.facesUp && !train.facesUp && fleet.cars[look.car].id == "others-polybahn/car")
        #expect(VehicleMake.climbs(rear: 410, front: 412, length: 8.8, before: false) && !VehicleMake.climbs(rear: 412, front: 410, length: 8.8, before: true))
        #expect(!VehicleMake.climbs(rear: 410, front: 410.1, length: 8.8, before: false) && VehicleMake.climbs(rear: 410.1, front: 410, length: 8.8, before: true))
    }

    /// Two trains coupled nose to nose, and an engine before its coaches, have nothing between them that one could walk through; the coaches of one train do.
    @Test func nothingJoinsTwoCabs() throws {
        let vehicles = Data(#"{"cars":[{"id":"a/end","length":20,"width":2.8,"height":4,"cabs":[false,true],"doors":[],"tone":"f1f2f2"},{"id":"a/mid","length":20,"width":2.8,"height":4,"cabs":[false,false],"doors":[],"tone":"f1f2f2"},{"id":"b/loco","length":18,"width":2.9,"height":4,"cabs":[true,true],"doors":[],"tone":"e1001a"}]}"#.utf8)
        let table = Data(#"{"formations":{"double":{"cars":[[0,1],[1,0],[0,0],[0,1],[0,0]],"gap":0.5,"cabs":2},"pulled":{"cars":[[1,0],[1,1],[2,0]],"gap":0.5,"cabs":1}},"operators":{},"regions":{},"rules":[]}"#.utf8)
        let fleet = try VehicleRoster(vehicles: vehicles, fleet: table)
        #expect(try #require(fleet.make("double")).looks.dropLast().map(\.isJoined) == [true, true, false, true])
        #expect(try #require(fleet.make("pulled")).looks.dropLast().map(\.isJoined) == [true, false])
    }

    /// The timetable calls some trains of a railway "rack" that run on rails and racks alike: they are that railway's all the same.
    @Test func aRackTrainIsItsRailwaysOwn() throws {
        let fleet = try #require(Self.fleet)
        for owner in ["Matterhorn Gotthard Bahn (bvz)", "Zentralbahn", "VerticAlp SA"] {
            let looks = fleet.names(mode: .rack, category: "R", operator: owner, name: "", in: []).compactMap(fleet.make).flatMap(\.looks)
            #expect(!looks.isEmpty && !looks.contains { fleet.cars[$0.car].id.hasPrefix("neutral-") }, "\(owner)")
        }
    }

    @Test func aLineIsItsNumberAlone() {
        #expect(VehicleRoster.number("IC3", category: "IC") == "3" && VehicleRoster.number("IC 3", category: "IC") == "3" && VehicleRoster.number("3", category: "IC") == "3")
        #expect(VehicleRoster.number("S", category: "S") == "S" && VehicleRoster.number("10", category: "B") == "10" && VehicleRoster.number("m2", category: "M") == "2")
    }

    /// The same trip has the same vehicle each time, another one perhaps another, and both kinds do come.
    @Test func aTripKeepsItsVehicle() throws {
        let vehicles = Data(#"{"cars":[{"id":"a/x","length":20,"width":2.8,"height":4,"cabs":[true,true],"doors":[5,15],"tone":"f1f2f2"},{"id":"b/x","length":10,"width":2.6,"height":3,"cabs":[false,true],"doors":[1],"tone":"e1001a"}]}"#.utf8)
        let table = Data(#"{"formations":{"one":{"cars":[[0,0]],"gap":0.5,"cabs":2},"two":{"cars":[[1,1],[1,0]],"gap":0.5,"cabs":2},"far":{"cars":[[0,0]],"gap":0,"cabs":1}},"operators":{"o":["Our Railway"]},"regions":{"bern":[[46.95,7.44,20]]},"rules":[{"op":"o","line":["7"],"in":["bern"],"use":["far"]},{"op":"o","use":["one","two"]}]}"#.utf8)
        let fleet = try VehicleRoster(vehicles: vehicles, fleet: table), makes = VehicleMakes(roster: { fleet })
        func of(_ trip: String, _ line: String = "S1", _ at: CLLocationCoordinate2D? = nil) -> VehicleMake { makes.of(mode: .rail, category: "S", operator: "our railway ", name: line, near: at, trip: trip) }
        let trips = (0..<60).map { of("trip-\($0)") }
        #expect(trips == (0..<60).map { of("trip-\($0)") })
        #expect((10...50).contains(trips.filter { $0.parts.count == 1 }.count))
        // a car that runs the other way round has its doors there, too
        let two = try #require(fleet.make("two"))
        #expect(two.looks[0].colour == 0xE1001A && two.doors == [9, 11.5] && two.looks.map(\.isTurned) == [true, false] && two.length == 20.5)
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
            #expect(Set(m.head.cars.map { "\(file)/\($0.name)" }) == Set(fleet.cars.filter { $0.file == file }.map(\.id)), "\(file)")
            #expect(m.head.pages.count <= 4, "\(file)")
            for (i, c) in m.head.cars.enumerated() {
                #expect(c.lods[0].numbers <= 3 * 3600 && c.lods[1].numbers <= 3 * 900, "\(file)/\(c.name): \(c.lods.map { $0.numbers / 3 })")
                for l in 0..<2 { #expect(try !m.level(i, l).isEmpty) }
            }
            for (i, c) in m.head.cars.enumerated() {
                let top = try #require(CGImageSourceCreateWithData(m.top(i) as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }, "\(file)/\(c.name)")
                #expect(abs(Double(top.width) / Double(top.height) / Double((c.length + 0.9) / (c.width + 0.9)) - 1) < 0.05, "\(file)/\(c.name)")
            }
            for (i, p) in m.head.pages.enumerated() { #expect(try m.page(i).count == VehicleModel.bytes(p), "\(file)") }
        }
    }

    @Test func aDamagedFileIsRefused() throws {
        let fleet = try #require(Self.fleet), data = try #require(Self.file(fleet.cars[0].file))
        for bad in [Data(), Data("SVM1".utf8), data.prefix(100), Data("SVM2".utf8) + data.dropFirst(4)] { #expect(throws: (any Error).self) { try VehicleModel(bad) } }
        // (the last thing in a file is its last car's picture from above, before it are that car's shapes)
        let whole = try VehicleModel(data), last = whole.head.cars.count - 1, cut = try VehicleModel(data.prefix(data.count - whole.head.cars[last].top[1] - 20))
        #expect(throws: VehicleModel.Failure.self) { try cut.top(last) }
        #expect(throws: VehicleModel.Failure.self) { try cut.level(last, 1) }
        #expect(MemoryLayout<VehicleCorner>.stride == 16)
    }

    /// A head that can be read, but says what cannot be.
    @Test func aHeadThatMakesNoSenseIsRefused() throws {
        func file(_ change: (String) -> String = { $0 }) -> Data {
            let head = Data(change(#"{"id":"a","pages":[{"data":[0,1,1],"levels":[1,1,1,1,1,1,1,1]}],"cars":[{"name":"x","length":20,"width":2.8,"height":4,"floor":0.4,"lean":0,"page":0,"join":[1,1,3],"faces":{"side":[0,0,1,1],"roof":[0,0,1,1]},"lods":[{"corners":3,"numbers":3,"data":[0,1,54]},{"corners":3,"numbers":3,"data":[0,1,54]}],"top":[0,1,1]}]}"#).utf8)
            var n = UInt32(head.count).littleEndian
            return Data("SVM1".utf8) + Data(bytes: &n, count: 4) + head + Data([0])
        }
        #expect(try VehicleModel(file()).head.cars.count == 1)
        for (is_, bad) in [(#""page":0"#, #""page":1"#), (#""numbers":3"#, #""numbers":4"#), (#""corners":3"#, #""corners":-1"#), (#""join":[1,1,3]"#, #""join":[1]"#), (#""length":20"#, #""length":0"#), (#""height":4"#, #""height":0.3"#),
                           (#""roof":[0,0,1,1]"#, #""roof":[0,0]"#), (#""levels":[1,1,1,1,1,1,1,1]"#, #""levels":[1]"#)] {
            #expect(throws: VehicleModel.Failure.self, "\(bad)") { try VehicleModel(file { $0.replacingOccurrences(of: is_, with: bad) }) }
        }
        // a place outside the file is refused when it is read
        let far = try VehicleModel(file { $0.replacingOccurrences(of: #""data":[0,1,54]"#, with: #""data":[9000000000000000000,9000000000000000000,54]"#) })
        #expect(throws: VehicleModel.Failure.self) { try far.level(0, 0) }
    }

    // MARK: As the world draws them

    /// What the shaders read is what Swift writes.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func bothSidesAgreeOnACar() async throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice().flatMap { WorldGPU($0) })
        let l = try await gpu.library(ModelShader.source + "\nkernel void size(device float* out [[buffer(0)]], const device Car* c [[buffer(1)]]) { out[0] = sizeof(Car); out[1] = c[1].page; out[2] = c[1].join.w; out[3] = sizeof(Corner); }")
        let state = try await gpu.device.makeComputePipelineState(function: try #require(l.makeFunction(name: "size")))
        var two = [TrafficModels.Car(), TrafficModels.Car(join: SIMD4(1, 2, 3, 4), page: 7)]
        let c = try #require(gpu.device.makeCommandQueue()?.makeCommandBuffer()), e = try #require(c.makeComputeCommandEncoder()), out = try #require(gpu.device.makeBuffer(length: 16))
        e.setComputePipelineState(state)
        e.setBuffer(out, offset: 0, index: 0)
        e.setBytes(&two, length: 2 * MemoryLayout<TrafficModels.Car>.stride, index: 1)
        e.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        e.endEncoding()
        await withCheckedContinuation { done in c.addCompletedHandler { _ in done.resume() }; c.commit() }
        let v = out.contents().bindMemory(to: Float.self, capacity: 4)
        #expect(Int(v[0]) == MemoryLayout<TrafficModels.Car>.stride && v[1] == 7 && v[2] == 4 && Int(v[3]) == MemoryLayout<VehicleCorner>.stride)
    }

    /// A formation as the map hands it over, from west to east.
    private static func coaches(_ make: VehicleMake, east: Double, north: Double, sea: Double, there: Double = 1) -> [Traffic.Coach] {
        var x = east, out: [Traffic.Coach] = []
        for (i, l) in make.looks.enumerated() {
            var c = Traffic.Coach(rear: SIMD3(Float(x), Float(north), Float(sea)), width: Float(l.width), front: SIMD3(Float(x + make.parts[i]), Float(north), Float(sea)), height: Float(l.height),
                                  colour: Traffic.colour(0x2D327D, there), flags: Traffic.Coach.model(l), before: 0.7)
            if i == make.looks.count - 1 { c.flags |= Traffic.Coach.cabFront } else if l.isJoined { c.link = Float(make.gap) }
            if i == 0 { c.flags |= make.cabs == 2 ? Traffic.Coach.cabRear | Traffic.Coach.tail : Traffic.Coach.tail }
            out.append(c)
            x += make.parts[i] + make.gap
        }
        return out
    }

    /// A yellow bus is grey until its file is there, yellow then, from near and from far away.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil), arguments: [false, true]) func aPostbusIsYellow(isDark: Bool) async throws {
        let fleet = try #require(Self.fleet), name = try #require(fleet.names(mode: .bus, category: "B", operator: "PostAuto AG", name: "1", in: []).first), make = try #require(fleet.make(name))
        let part = TrafficPart(roster: { Self.fleet }, files: { Self.file($0) }), traffic = Traffic()
        let made = await WorldPicture(feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) {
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
        // (over and under the windows, clear of the white stripe and the white roof by the 17 cm a point is; from far away a pixel is half a metre)
        let bands = [0.45, 2.55], all = Array(stride(from: 0.4, to: 3, by: 0.25))
        let near = p.camera(Self.bern.latitude, Self.bern.longitude - 0.0003, 18.5, 60), far = p.camera(Self.bern.latitude, Self.bern.longitude, 16, 60)
        await p.draw(near)
        let first = try yellow(bands)
        #expect(abs(first) < 0.05, "not there yet: plain grey")
        #expect(await p.rest(near) { part.models.kinds.contains { $0.state == .there } && !part.models.isMoving })
        for _ in 0..<2 { await p.draw(near) }
        let close = try yellow(bands)
        #expect(close > 0.25)
        if let folder = ProcessInfo.processInfo.environment["WORLD_PICTURES"] { p.write("\(folder)/postbus-near-\(isDark).png") }
        for _ in 0..<2 { await p.draw(far) }
        if let folder = ProcessInfo.processInfo.environment["WORLD_PICTURES"] { p.write("\(folder)/postbus-far-\(isDark).png") }
        let away = try yellow(all)
        #expect(away > 0.06)
    }

    /// Two hundred vehicles in the picture: what a frame of them costs is written down, and stays within the world's bounds.
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func manyAreWithinBounds() async throws {
        let fleet = try #require(Self.fleet), part = TrafficPart(roster: { Self.fleet }, files: { Self.file($0) }), traffic = Traffic()
        // (as many pixels as a phone has)
        let made = await WorldPicture(scale: 3, feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "no-world"))) {
            $0.add(GridPart(Self.bern, height: 540))
            $0.add(part)
        }
        let p = try #require(made), camera = p.camera(Self.bern.latitude, Self.bern.longitude, 16.8, 60)
        part.blend = { 1 }
        // (twenty kinds, as a big station has them)
        let kinds = fleet.formations.filter { (fleet.make($0)?.length ?? 999) < 160 }.enumerated().filter { $0.offset % 9 == 0 }.prefix(20).compactMap { fleet.make($0.element) }
        traffic.begin(round: Self.bern)
        for i in 0..<200 { traffic.add(Self.coaches(kinds[i % kinds.count], east: Double(i % 4) * 60 - 130, north: Double(i / 4) * 8 - 130, sea: 540)) }
        part.drive(traffic)
        #expect(await p.rest(camera, within: 20) { part.models.kinds.count { $0.state == .there } >= min(kinds.count, 8) && !part.models.isMoving })
        var gpu: [Double] = [], cpu: [Double] = []
        let world = p.renderer.context
        for _ in 0..<40 {
            gpu.append(await p.draw(camera).gpu)
            let f = try #require(p.renderer.frame), t = ContinuousClock.now
            world.begin()
            _ = part.prepare(f, world)
            cpu.append(Double(t.duration(to: .now).components.attoseconds) / 1e15)
        }
        #expect(world.triangles <= TrafficPart.most.triangles && world.calls <= TrafficPart.most.groups + 5, "\(world.triangles) triangles, \(world.calls) draws")
        #expect(part.counts.whole + part.counts.simple > 100, "\(part.counts)")
        // (no limits for the times: a test is built without the optimizer, and not on a phone)
        func times(_ v: [Double]) -> String { [20, 38].map { String(format: "%.2f", v.sorted()[$0]) }.joined(separator: " / ") }
        print("VEHICLES: \(traffic.coaches.count) cars \(part.counts), \(world.triangles) triangles, \(world.calls) draws; half and 95 %: graphics \(times(gpu.map { $0 * 1000 })) ms, prepare \(times(cpu)) ms")
        if let folder = ProcessInfo.processInfo.environment["WORLD_PICTURES"] { p.write("\(folder)/many.png") }
    }
}
