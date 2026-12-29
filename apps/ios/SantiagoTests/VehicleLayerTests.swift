import CoreLocation
import simd
import Testing
import UIKit
@testable import Santiago

/// The vehicles on the map view, without a window: where their layers are is where the map has the ground.
@Suite(.serialized)
struct VehicleLayerTests {
    private final class Source: VehicleSource {
        var vehicles: [MapVehicle] = []
        let layout = VehicleLayout()
        var isStale = false, focusedVehicle: String?, openVehicle: String?, showsAtAnyZoom = false
        /// nil: whoever is followed has the others step back.
        var stepsBack: Bool?
        var stepsOthersBack: Bool { stepsBack ?? (focusedVehicle != nil) }
        var now: () -> Double = { 0 }
        func engineNow() -> Double {
            now()
        }
        func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] {
            []
        }
        func vehicleTapped(_ id: String) {
            openVehicle = id
        }
    }

    private static let hb = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
    private static func at(_ east: Double, _ north: Double) -> CLLocationCoordinate2D {
        LiveGeo.offset(
            hb,
            east: east,
            north: north
        )
    }

    private let model = MapModel(defaults: UserDefaults(suiteName: "vehicle-layer-tests")!), source = Source()
    private let host: MapHost, layer: VehicleLayer
    private let screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))

    init() {
        layer = VehicleLayer(source: source)
        host = model.hostView()
        host.view.frame = screen.bounds
        model.insets = .zero
    }

    /// Vehicles that stand still, half-way between two stops 400 m apart on a street from west to east.
    private func start(
        _ places: [String: CLLocationCoordinate2D],
        mode: Kante_V1_Mode = .tram,
        zoom: Double,
        pitch: Double = 0,
        heading: Double = 0,
        headsign: String = ""
    ) async {
        stand(places, mode: mode, headsign: headsign)
        model.setCamera(center: Self.hb, zoom: zoom, heading: heading, pitch: pitch, duration: 0)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        _ = await until { layer.debugContent != nil && model.viewport != nil }
    }

    private func stand(_ places: [String: CLLocationCoordinate2D], mode: Kante_V1_Mode, headsign: String = "") {
        source.vehicles = places.sorted { $0.key < $1.key }.map { id, c in
            let a = LiveGeo.offset(c, east: -200, north: 0), b = LiveGeo.offset(c, east: 200, north: 0)
            let hop = VehicleHop(
                from: a,
                to: b,
                dep: -5e8,
                arr: 5e8,
                nextSeq: 2,
                way: HopWayData(path: Polyline.encode([a, c, b], precision: Polyline.hopPrecision)),
                mode: mode
            )
            return MapVehicle(
                id: id,
                hop: hop,
                make: .of(mode: mode, category: mode == .rail ? "IC" : "T", operator: "", name: "8"),
                line: ShownLine(category: "T", number: "8"),
                headsign: headsign
            )
        }
    }

    private func until(_ what: () -> Bool) async -> Bool {
        // (many times longer than it takes: the tests run side by side on one main thread)
        for _ in 0 ..< 1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return what()
    }

    private func mapHas(_ c: CLLocationCoordinate2D) -> CGPoint {
        host.view.point(for: c)
    }

    /// How far a tap in the middle of a vehicle is off it; nil: it is not there.
    private func off(_ id: String,
                     _ c: CLLocationCoordinate2D) -> Double?
    {
        layer.hits(at: mapHas(c)).first { $0.target == id }?.distance
    }

    // MARK: On the ground

    @Test func theyStayOnTheGroundHoweverFarTheMapGoes() async {
        let far = Self.at(1500, 0)
        await start(["here": Self.hb, "there": far], zoom: 16)
        #expect(off("here", Self.hb) == 0 && off("there", far) == nil)
        // more than a screen at once: nothing waits for the map to come to rest
        for x in stride(from: 0.0, through: 1500, by: 100) { model.setCamera(center: Self.at(x, 0), duration: 0) }
        #expect(await until { off("there", far) == 0 && off("here", Self.hb) == nil })
    }

    @Test func theyStayOnItWhileItIsTiltedAndLaidFlat() async {
        await start(["a": Self.at(20, 60), "b": Self.at(-30, -50)], zoom: 17, pitch: 60, heading: 30)
        model.setCamera(pitch: 0, duration: 0.5)
        var worst = 0.0
        for _ in 0 ..< 30 {
            guard let p = host.projection() else { continue }
            for c in [Self.at(20, 60), Self.at(-30, -50)] { let a = mapHas(c); if let b = p.point(c) { worst = max(
                worst,
                hypot(a.x - b.x, a.y - b.y)
            ) } else { worst = .infinity } }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(worst < 0.5)
        #expect(await until { host.frame.pitch == 0 && off("a", Self.at(20, 60)) == 0 })
    }

    /// In the world in 3D they stand on the land, not on the plane through the middle of the screen; with a mountain before them they are gone, but for the chosen one.
    @Test func theyStandOnTheLandAndGoBehindIt() async throws {
        let c = Self.at(0, 60)
        await start(["a": c], zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        func reach(_ height: Double) -> Double? {
            guard let p = host.projection()?.point(c, height: height) else { return nil }
            return layer.hits(at: p).first { $0.target == "a" }?.distance
        }
        // (what is drawn of a tilted one is its roof, 3.4 m over the ground: seven points further up here, and five and a half of them are its half width)
        func stands(at height: Double) -> Bool {
            reach(height).map { $0 < 3 } ?? false
        }
        #expect(await until { stands(at: 0) })
        (world.sea, world.landVersion) = (40, 1)
        host.world = world
        host.heightsChanged()
        #expect(stands(at: 40) && reach(0) == nil)
        // From further away, too, where it is a badge.
        model.setCamera(zoom: 14.7, duration: 0)
        #expect(await until { host.frame.zoom < 14.8 && reach(40) == 0 })
        world.land = { _ in true }
        #expect(await until { reach(40) == nil })
        source.focusedVehicle = "a"
        #expect(await until { reach(40) == 0 })
        // The flat map has it where it was.
        (source.focusedVehicle, host.world) = (nil, nil)
        #expect(await until { reach(0) == 0 })
    }

    /// The world takes their bodies over: it gets all parts where they stand, there is not one layer of them left on the map, and taps, badges and the way back stay.
    @Test func theWorldDrawsTheirBodies() async throws {
        let c = Self.at(0, 60)
        await start(["a": c], mode: .rail, zoom: 17, pitch: 45)
        let (content, _) = try #require(layer.debugContent)
        #expect(await until { !parts(content).isEmpty })
        /// The bodies' share of what is drawn.
        func shown() -> Float {
            layer.debugBodies
        }
        let world = MapHostTests.World("world"), coaches = source.vehicles[0].make.parts
        (world.sea, world.landVersion) = (40, 1)
        host.world = world
        host.heightsChanged()
        #expect(shown() == 1 && world.driven == nil)
        // half-way both draw, and what both draw is one whole
        world.drives = 0.25
        host.heightsChanged()
        #expect(shown() == 0.75)
        var driven = try #require(world.driven)
        #expect(driven.vehicles == 1 && driven.coaches.count == coaches.count)
        world.drives = 1
        host.heightsChanged()
        #expect(shown() == 0)
        driven = try #require(world.driven)
        // from west to east, 25 m each, on the land, joined to the next, cabs at both ends
        for (i, k) in driven.coaches.enumerated() {
            #expect(k.rear.z == 40 && k.front.z == 40 && abs(simd_distance(k.rear, k.front) - Float(coaches[i])) < 0.1)
            #expect(i == driven.coaches.count - 1 ? k.link == 0 : abs(k.link - 0.9) < 0.05)
        }
        #expect(driven.coaches.first?.flags == Traffic.Coach.cabRear | Traffic.Coach.tail && driven.coaches.last?
            .flags == Traffic.Coach.cabFront)
        let middle = driven.zero.place(SIMD2(
            Double((driven.coaches[0].rear.x + driven.coaches[driven.coaches.count - 1].front.x) / 2),
            Double(driven.coaches[0].rear.y)
        ))
        #expect(LiveGeo.distM(middle, c) < 0.5)
        // a tap on it
        let p = try #require(host.projection()?.point(c, height: 40))
        #expect(layer.hits(at: p).first { $0.target == "a" }?.distance ?? .infinity < 3)
        // (it comes in a quarter of a second, then all of it is there)
        #expect(await until { host.heightsChanged(); return world.driven?.coaches.first.map { $0.colour >> 24 } == 255
        })
        // the others step back from the one that is followed; from further away there are only badges; without the world the map has them again
        source.focusedVehicle = "b"
        layer.themeChanged(host.theme)
        #expect(world.driven?.coaches.first.map { $0.colour >> 24 } == 64)
        source.focusedVehicle = nil
        model.setCamera(zoom: 14.7, duration: 0)
        #expect(await until { world.driven?.vehicles == 0 })
        #expect(!source.layout.drawsBodies, "the camera that goes with one is where its badge is")
        model.setCamera(zoom: 17, duration: 0)
        #expect(await until { world.driven?.vehicles == 1 })
        #expect(source.layout.drawsBodies)
        host.world = nil
        #expect(await until { shown() == 1 && !parts(content).isEmpty })
    }

    /// A funicular's car has its open platform uphill, whichever way it goes: on the flat map, which knows no heights, on the tilted one, and in the world.
    @Test(arguments: [true, false]) func aFunicularsCarFacesUphill(goesUp: Bool) async throws {
        let fleet = try #require(VehicleRosterTests.fleet), way = Polyline.decode(
            goesUp ? FunicularTracksTests.up : FunicularTracksTests.down,
            precision: Polyline.hopPrecision
        )
        let hop = VehicleHop(
            from: way[0],
            to: way[way.count - 1],
            dep: -5e8,
            arr: 5e8,
            nextSeq: 1,
            way: HopWayData(path: Polyline.encode(way, precision: Polyline.hopPrecision)),
            mode: .funicular
        )
        let make = VehicleMakes(roster: { fleet }).of(
            mode: .funicular,
            category: "FUN",
            operator: "Poly-Bahn Zürich",
            name: "24"
        )
        try #require(make.facesUp && make.looks.count == 1)
        source.vehicles = [MapVehicle(
            id: "a",
            hop: hop,
            make: make,
            line: ShownLine(category: "FUN", number: "24"),
            headsign: ""
        )]
        model.setCamera(center: way[way.count / 2], zoom: 18, heading: 0, pitch: 0, duration: 0)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        #expect(await until { layer.debugArt("a").first.map { $0.isTurned == !goesUp } == true })
        // in the world by its heights, also where they say otherwise than the survey (a flat map hands it no vehicles)
        model.setCamera(center: way[way.count / 2], zoom: 18, heading: 0, pitch: 45, duration: 0)
        // (heights are from the map's plane here, which goes through the middle of the screen: far over it the car would be out of the picture)
        let world = MapHostTests.World("world"), low = way[goesUp ? 0 : way.count - 1], middle = LiveGeo.distM(
            way[way.count / 2],
            low
        )
        (world.landVersion, world.drives) = (1, 1)
        for sign in [1.0, -1.0] {
            world.slope = { sign * 0.2 * (LiveGeo.distM($0, low) - middle) }
            world.landVersion += 1
            host.world = world
            #expect(
                await until {
                    host.heightsChanged(); return world.driven?.coaches.first
                        .map { ($0.flags & Traffic.Coach.turned != 0) == (goesUp != (sign > 0)) } == true
                },
                "\(sign)"
            )
        }
        // and there it is as long as it is, not as its place on the map drawn up the slope
        let car = try #require(world.driven?.coaches.first), long = Double(simd_distance(car.rear, car.front))
        #expect(abs(long - make.length) < 0.05 && abs(car.front.z - car.rear.z) > 1.5, "\(long) of \(make.length)")
        // and it stays as it was laid, however long the camera moves over it
        #expect(await until { !layer.isComing })
        let was = try #require(world.driven?.coaches.first)
        var frames = 0
        world.drove = { frames += 1 }
        for n in 1 ... 20 {
            model.setCamera(
                center: LiveGeo.offset(way[way.count / 2], east: Double(n), north: 0),
                heading: Double(n) * 4,
                duration: 0
            )
            let before = frames
            #expect(await until { frames > before })
        }
        let after = try #require(world.driven?.coaches.first)
        // (give or take a millimetre, if it was laid anew at the same place)
        #expect(
            simd_distance(after.rear, was.rear) < 0.001 && simd_distance(after.front, was.front) < 0.001 && after
                .flags == was.flags,
            "\(was) \(after)"
        )
    }

    /// A cabin hangs level over the higher one of its ends, however steep its rope is.
    @Test func aCabinHangsLevel() async throws {
        let c = Self.at(0, 0), up = CLLocationCoordinate2D(latitude: c.latitude + 0.01, longitude: c.longitude),
            make = VehicleMake.of(
                mode: .cableway,
                category: "GB",
                operator: "",
                name: ""
            )
        let hop = VehicleHop(
            from: c,
            to: up,
            dep: -5e8,
            arr: 5e8,
            nextSeq: 1,
            way: HopWayData(path: Polyline.encode([c, up], precision: Polyline.hopPrecision)),
            mode: .cableway
        )
        source.vehicles = [MapVehicle(
            id: "a",
            hop: hop,
            make: make,
            line: ShownLine(category: "GB", number: ""),
            headsign: ""
        )]
        model.setCamera(
            center: CLLocationCoordinate2D(latitude: c.latitude + 0.005, longitude: c.longitude),
            zoom: 18,
            heading: 0,
            pitch: 45,
            duration: 0
        )
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        let world = MapHostTests.World("world")
        (world.landVersion, world.drives, world.slope) = (
            1,
            1,
            { 0.8 * (LiveGeo.distM($0, c) - LiveGeo.distM(up, c) / 2) }
        )
        host.world = world
        #expect(await until { host.heightsChanged(); return world.driven?.coaches.isEmpty == false })
        let car = try #require(world.driven?.coaches.first), long = Double(simd_distance(car.rear, car.front))
        #expect(car.rear.z == car.front.z && abs(long - make.length) < 0.05, "\(car.rear) \(car.front)")
    }

    /// On a tilted map the world is not there for (it is loading, was given up in the background, or cannot be had) a train is its model on all sides or a plain shape on all sides, in every frame while its pictures come: never a real roof
    /// on plain walls, nor some of its coaches real.
    @Test(arguments: ["sbb-512-6", "rabe511-6", "rabe511re-4", "rabe514-4", "dpz", "dpz-lion", "sbb-ic2000-8"])
    func withoutTheWorldATrainIsAllOneThing(name: String) async throws {
        let fleet = try #require(VehicleRosterTests.fleet), make = try #require(fleet.make(name))
        await start(["a": Self.at(0, 0)], mode: .rail, zoom: 18, pitch: 55)
        source.vehicles[0].make = make
        layer.themeChanged(host.theme)
        var mixed = 0
        let isReal = await until {
            let m = layer.debugModel("a")
            if Set(m.flatMap { [$0.roof, $0.side] }).count > 1 { mixed += 1 }
            return !m.isEmpty && m.allSatisfy { $0.roof && $0.side }
        }
        #expect(isReal && mixed == 0, "\(mixed) times half a train")
    }

    /// A flat map is tilted: a train's walls are read then. Until they are there it stays the train it was, in every frame: neither gone nor a plain box.
    @Test(arguments: ["sbb-giruno", "rabe514-4"]) func aTrainStaysWhileTheMapIsTilted(name: String) async throws {
        let fleet = try #require(VehicleRosterTests.fleet),
            make = try #require(fleet.make(name)), tops = VehicleTops.shared
        await start(["a": Self.at(0, 0)], mode: .rail, zoom: 18)
        source.vehicles[0].make = make
        layer.themeChanged(host.theme)
        func isAModel() -> Bool {
            let a = layer.debugArt("a"); return a.count == make.parts.count && a.allSatisfy { $0.top != nil }
        }
        #expect(await until { isAModel() })
        // (what another test has read goes, the roofs are drawn already)
        try await Task.sleep(for: .seconds(1.2))
        _ = tops.has(try #require(fleet.cars.indices.first { fleet.cars[$0].file == "bus-post" }))
        tops.keep(0)
        model.setCamera(pitch: 50, duration: 0)
        var gone = 0, plain = 0, mixed = 0
        #expect(await until {
            if layer.debugStrength("a")?.body != 1 { gone += 1 }
            if !isAModel() { plain += 1 }
            let m = layer.debugModel("a")
            if Set(m.flatMap { [$0.roof, $0.side] }).count > 1 { mixed += 1 }
            return make.looks.allSatisfy { tops.walls($0.car) != nil } && !layer.isComing
        })
        #expect(gone == 0 && plain == 0 && mixed == 0, "\(gone) times gone, \(plain) plain, \(mixed) half")
        #expect(layer.debugModel("a").allSatisfy { $0.roof && $0.side })
    }

    /// A train that goes into a tunnel is the same train all along, paler where it is under the ground: none of its coaches turns into a plain box at the portal.
    @Test(arguments: [0, 50]) func atAPortalItIsOneTrain(pitch: Double) async throws {
        let fleet = try #require(VehicleRosterTests.fleet), make = try #require(fleet.make("sbb-ic2000-8"))
        await start(["a": Self.hb], mode: .rail, zoom: 17, pitch: pitch)
        source.vehicles[0].make = make
        source.layout.tunnels = RailTunnels(trains: [[Self.hb, Self.at(1000, 0)]])
        layer.themeChanged(host.theme)
        #expect(await until {
            let a = layer.debugArt("a"); return a.count == make.parts.count && a.allSatisfy { $0.top != nil }
        })
        let roofs = layer.debugRoofs("a")
        #expect(
            roofs.first == 1 && roofs.last ?? 1 < 0.6 && roofs.last ?? 0 > 0.2 && roofs == roofs.sorted(by: >),
            "\(roofs)"
        )
    }

    // MARK: At a station's open level

    /// Zürich HB with one of its levels, and the place that is furthest within its pit.
    private func pit() async throws -> (scene: LevelScene, floor: Int, at: CLLocationCoordinate2D) {
        let s = try await LevelWordsTests.scene("zurich"), floor = s.floor(of: -4), f = s.mesh.floors[floor].field
        var best = (in: -Float.infinity, at: SIMD2<Double>.zero)
        for j in 0 ..< f.height { for i in 0 ..< f.width {
            let p = f.place(i, j), way = simd_length(p) * 1e-4
            if f.at(p) - Float(way) > best.in { best = (f.at(p) - Float(way), p) }
        } }
        return (s, floor, s.frame.place(best.at))
    }

    /// The badge of one that a level leaves out goes as far as the world has opened its pit, not when the level is chosen; it comes back as that closes. Left out it is not laid out again in each frame, and from further away it is there at once.
    @Test func aBadgeGoesWithThePit() async throws {
        let (s, floor, c) = try await pit()
        await start(["a": c], mode: .bus, zoom: 18, pitch: 45)
        model.setCamera(center: c, duration: 0)
        let world = MapHostTests.World("world")
        (world.sea, world.plane, world.landVersion, world.drives) = (s.sea, s.sea, 1, 1)
        host.world = world
        host.heightsChanged()
        func badge() -> Float {
            host.heightsChanged(); return layer.debugStrength("a")?.badge ?? -1
        }
        #expect(await until { badge() == 1 && world.driven?.vehicles == 1 })
        model.levels.come(s)
        model.levels.choose(s.levels[floor].id)
        // (its mesh is still being made)
        for _ in 0 ..< 40 { #expect(badge() == 1); try await Task.sleep(for: .milliseconds(20)) }
        world.pit = 0.5
        #expect(await until { abs(badge() - 0.5) < 0.01 })
        world.pit = 1
        #expect(await until { badge() == 0 })
        #expect(await until { !layer.isComing && !host.isMoving })
        var frames = 0
        world.drove = { frames += 1 }
        #expect(await until { frames >= 4 })
        var was = world.looks
        #expect(await until { frames >= 10 })
        #expect(world.looks == was, "at rest it is left alone: \(world.looks - was)")
        was = world.looks
        #expect(layer.hits(at: mapHas(c)).allSatisfy { $0.target != "a" })
        world.pit = 0.5
        model.levels.choose(nil)
        #expect(await until { abs(badge() - 0.5) < 0.01 })
        world.pit = 0
        #expect(await until { badge() == 1 })
        // from an open level at once far away
        model.levels.choose(s.levels[floor].id)
        world.pit = 0.8
        #expect(await until { badge() < 0.3 })
        model.setCamera(zoom: 14.5, duration: 0)
        #expect(await until { !source.layout.drawsBodies })
        #expect(badge() == 1)
    }

    /// The edge of a level's plan on the flat map: closed and opened again at once it is there again; while it closes it goes along with the map; and it stays while the map is tilted until the world has the vehicles.
    @Test func theEdgeOfAPlanStaysWhereItIs() async throws {
        let (s, floor, _) = try await pit(), level = s.levels[floor].id
        // (one car on the level's own track, in its tunnel)
        let track = try #require(s.plans[floor].tracks.max { $0.count < $1.count }), on = track[track.count / 2]
        await start(["a": on], mode: .rail, zoom: 18)
        source.vehicles[0].make.parts = [10]
        source.layout.tunnels = RailTunnels(trains: [[LiveGeo.offset(on, east: -500, north: 0), LiveGeo.offset(
            on,
            east: 500,
            north: 0
        )]])
        // (it stays in the picture all the time: one that is out of it lies on nothing)
        model.setCamera(center: on, duration: 0)
        model.levels.come(s)
        func draw() -> (open: Float, isMasked: Bool, isHere: Bool, at: CGPoint) {
            layer.themeChanged(host.theme); return layer.debugPit("a")
        }
        _ = draw()
        #expect(layer.debugPit("a").open == 0 && !layer.debugPit("a").isMasked)
        model.levels.choose(level)
        #expect(await until { let p = draw(); return p.open == 1 && p.isMasked })
        model.levels.choose(nil)
        var isAlwaysHere = true
        let isClosing = await until {
            let p = draw()
            if p.open > 0, !p.isHere { isAlwaysHere = false }
            return p.open < 0.9
        }
        #expect(isClosing && isAlwaysHere)
        let before = layer.debugPit("a")
        model.setCamera(center: LiveGeo.offset(on, east: 10, north: 0), duration: 0)
        let after = draw()
        if after.open > 0 { #expect(after.at != before.at, "it goes along with the map") }
        model.levels.choose(level)
        #expect(await until { let p = draw(); return p.open == 1 && p.isMasked })
        // tilted, and the world is still coming
        let world = MapHostTests.World("world"), isHere = layer.debugPit("a").isHere
        #expect(isHere, "it is on the level")
        (world.sea, world.plane, world.landVersion, world.takes) = (s.sea, s.sea, 1, true)
        host.world = world
        model.setCamera(pitch: 45, duration: 0)
        for k in 0 ..< 30 {
            world.drives = k < 20 ? 0 : Double(k - 20) / 10
            let p = draw()
            #expect(p.open == 1 && p.isMasked && p.isHere == isHere, "\(k): \(p)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The real vehicles' pictures are drawn a few in each frame, and all parts go over to them at once.
    @Test func theirPicturesComeTogether() async throws {
        let fleet = try #require(VehicleRosterTests.fleet), make = try #require(fleet.make("sbb-ic2000-8")),
            c = Self.at(
                0,
                0
            )
        await start(["a": c], mode: .rail, zoom: 17.3)
        source.vehicles[0].make = make
        layer.themeChanged(host.theme)
        var mixed = 0
        #expect(await until {
            let art = layer.debugArt("a")
            if Set(art.map { $0.top != nil }).count > 1 { mixed += 1 }
            return art.count == make.parts.count && art.allSatisfy { $0.top != nil }
        })
        #expect(mixed == 0)
        #expect(zip(layer.debugArt("a"), make.looks)
            .allSatisfy { $0.top == $1.car && $0.isTurned == $1.isTurned } && !layer.isComing)
        // one that stands asks for them no more, so they may go: what is drawn of them stays, also when it is laid anew
        let tops = VehicleTops.shared, car = make.looks[0].car,
            other = try #require(fleet.cars.indices.first { fleet.cars[$0].file != fleet.cars[car].file })
        try await Task.sleep(for: .seconds(1.2))
        _ = tops.has(other)
        tops.keep(0)
        try #require(tops.picture(car) == nil)
        layer.themeChanged(host.theme)
        #expect(layer.debugArt("a").count == make.parts.count && layer.debugArt("a").allSatisfy { $0.top != nil })
    }

    /// One without live data is as solid in the world as any other: its badge is an outline, and VoiceOver says so. When nothing is heard any more all fade.
    @Test func withoutLiveDataOnlyTheBadgeSaysSo() async throws {
        await start(["a": Self.at(0, 60)], mode: .rail, zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (40, 1, 1)
        host.world = world
        func first() -> Traffic.Coach? {
            host.heightsChanged(); return world.driven?.coaches.first
        }
        #expect(await until { first().map { $0.colour >> 24 } == 255 })
        #expect(elements().first.map { $0.accessibilityValue == nil } == true)
        source.vehicles[0].live = false
        layer.themeChanged(host.theme)
        #expect(first().map { $0.colour >> 24 == 255 && $0.flags & Traffic.Coach.faded == 0 } == true)
        #expect(elements().first?.accessibilityValue == String(localized: "No live data for this trip"))
        source.isStale = true
        layer.themeChanged(host.theme)
        #expect(first().map { $0.colour >> 24 == 128 && $0.flags & Traffic.Coach.faded != 0 } == true)
    }

    /// The same on the flat map, true to size and from further away: pale is what is in a tunnel.
    @Test(arguments: [17, 14.5]) func onTheFlatMapItIsSolidToo(zoom: Double) async throws {
        await start(["live": Self.at(0, 60), "planned": Self.at(0, -60)], zoom: zoom)
        func drawn(_ id: String) -> [Float] {
            layer.debugStrength(id).map { [$0.body, $0.badge] } ?? []
        }
        #expect(await until { drawn("live") == [1, 1] && drawn("planned") == [1, 1] })
        source.vehicles[1].live = false
        layer.themeChanged(host.theme)
        #expect(source.vehicles[1].id == "planned" && drawn("planned") == [1, 1])
        source.isStale = true
        layer.themeChanged(host.theme)
        #expect(await until { drawn("planned").last ?? 1 < 1 && drawn("planned") == drawn("live") })
    }

    /// At Zürich HB one in the tunnel lay pale over the one in the hall above it, which looked like the same train twice: it is under it, also where it is the nearer one.
    @Test(arguments: [0, 50]) func aTrainInATunnelLiesUnderTheOthers(pitch: Double) async throws {
        await start(["above": Self.hb, "deep": Self.at(0, -9)], mode: .rail, zoom: 17, pitch: pitch)
        func lies(_ first: String, over second: String) -> Bool {
            guard let a = layer.debugDepth(first), let b = layer.debugDepth(second) else { return false }
            return a > b
        }
        if pitch > 0 { #expect(await until { lies("deep", over: "above") }, "the nearer one, while both are up") }
        source.layout.tunnels = RailTunnels(trains: [[Self.at(-1000, -9), Self.at(1000, -9)]])
        layer.themeChanged(host.theme)
        #expect(await until { lies("above", over: "deep") })
    }

    /// The traveller's dot is in the train they are in, and hid its badge: that is above it, true to size and from further away.
    @Test(arguments: [17, 14.5], [0, 50]) func theDotInItHidesNoBadge(zoom: Double, pitch: Double) async throws {
        await start(["own": Self.hb], mode: .rail, zoom: zoom, pitch: pitch)
        source.focusedVehicle = "own"
        layer.themeChanged(host.theme)
        #expect(await until { layer.debugBox("own") != nil })
        func isHidden() throws -> Bool {
            try #require(layer.debugBox("own")).insetBy(dx: -11, dy: -11)
                .contains(mapHas(Self.hb))
        }
        if zoom < 15 { #expect(try isHidden()) } // (from near it is above the body, and only touches it)
        (model.showsUser, model.carried) = (true, .init(vehicle: "own", metres: 0))
        layer.themeChanged(host.theme)
        #expect(try !isHidden())
        // …and as they sit further ahead or behind it goes with the dot, on the same side of it.
        for metres in [-40.0, -17, 17, 40] {
            model.carried = .init(vehicle: "own", metres: metres)
            layer.themeChanged(host.theme)
            let box = try #require(layer.debugBox("own")), dot = mapHas(try #require(host.carried).at)
            #expect(
                zoom < 15 || box.maxY < dot.y - 11 && box.maxY > dot.y - 20 && abs(box.midX - dot.x) < 2,
                "\(metres): \(box), \(dot)"
            )
        }
    }

    /// The ring under the dot goes with the vehicle in each frame, as the dot and the cone do.
    @Test func theDotsFootGoesWithTheTrain() async throws {
        await start(["own": Self.hb], mode: .rail, zoom: 17, pitch: 50)
        model.showsUser = true
        model.located(Self.at(0, 0))
        #expect(await until { host.surfaces.contains { $0.markers["you"] != nil } })
        let surface = try #require(host.surfaces.first { $0.markers["you"] != nil })
        host.carry((Self.at(30, 0), 410))
        for id in ["foot", "you"] {
            let m = try #require(surface.markers[id])
            #expect(LiveGeo.distM(m.seenAt, Self.at(30, 0)) < 0.1 && m.marker.height == 410, "\(id)")
        }
    }

    /// The ride is over and the map does not have the train any more, while they still stand in its door: the dot is where the fixes are, and not where the train was last.
    @Test func theDotDoesNotStayWithATrainThatIsGone() async throws {
        await start(["own": Self.hb, "other": Self.at(0, 60)], mode: .rail, zoom: 17, pitch: 50)
        (model.showsUser, model.carried) = (true, .init(vehicle: "own", metres: 0))
        layer.themeChanged(host.theme)
        #expect(await until { host.carried != nil })
        source.vehicles.removeAll { $0.id == "own" }
        layer.themeChanged(host.theme)
        #expect(await until { host.carried == nil })
    }

    /// …also where no vehicle is drawn any more, and so nobody says that it is gone: with the next fix the dot is there.
    @Test func theNextFixTakesTheDotOutOfATrainThatIsGone() async throws {
        await start(["own": Self.hb], mode: .rail, zoom: 17, pitch: 50)
        model.showsUser = true
        model.located(Self.at(0, 0))
        #expect(await until { host.surfaces.contains { $0.markers["you"] != nil } })
        let surface = try #require(host.surfaces.first { $0.markers["you"] != nil })
        func isAt(_ c: CLLocationCoordinate2D) -> Bool {
            surface.markers["you"].map { LiveGeo.distM($0.marker.coordinate, c) < 0.5 } == true
        }
        // (it is there, as long as the map has the train)
        model.carried = .init(vehicle: "gone", metres: 0)
        model.carriedPlace = { _ in Self.at(30, 0) }
        host.carry((Self.at(30, 0), nil))
        #expect(isAt(Self.at(30, 0)))
        model.carriedPlace = { _ in nil }
        model.located(Self.at(4, 0))
        #expect(await until { isAt(Self.at(4, 0)) })
    }

    /// A train at a stop whose platform is another one now goes there unseen: it fades out, and in again over there.
    @Test(arguments: [17, 14.5]) func aTrainFadesToItsOtherPlatform(zoom: Double) async {
        await start(["train": Self.hb], mode: .rail, zoom: zoom)
        func stands(_ c: CLLocationCoordinate2D) {
            source.vehicles[0].hop = VehicleHop(
                from: c,
                to: c,
                dep: 0,
                arr: 0,
                nextSeq: 2,
                point: c,
                mode: .rail
            )
        }
        func drawn() -> [Float] {
            layer.debugStrength("train").map { [$0.body, $0.badge] } ?? []
        }
        stands(Self.hb)
        #expect(await until { drawn() == [1, 1] && source.layout.shown["train"]?.hop.standing == true })
        stands(Self.at(0, 12))
        #expect(await until { drawn().last ?? 1 < 1 })
        #expect(await until { drawn() == [1, 1] && LiveGeo.distM(
            source.layout.shown["train"]!.coordinate,
            Self.at(0, 12)
        ) < 0.1 })
    }

    /// Filled with the line's colour, or with the ground of the map's signs and a line round it, on both maps and with Increase Contrast.
    @Test(arguments: [false, true], [false, true]) func theBadgeWithoutLiveDataIsAnOutline(
        dark: Bool,
        strong: Bool
    ) throws {
        let theme = MapTheme(dark: dark, satellite: false, textScale: 1, strong: strong), line = ShownLine(
            category: "FUN",
            number: "24"
        ), c = LineColors.color(for: line)
        /// At a point from the badge's left end, half-way up.
        func colour(_ icon: MapIcon, _ x: CGFloat) throws -> UInt32 {
            let image = icon.image(theme), space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            var out = [UInt8](repeating: 0, count: 4)
            let g = try #require(CGContext(
                data: &out,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let whole = try #require(image.cgImage), k = image.scale
            g.draw(
                try #require(whole.cropping(to: CGRect(
                    x: ((icon.bleed + x) * k).rounded(.down),
                    y: (image.size.height / 2 * k).rounded(.down),
                    width: 1,
                    height: 1
                ))),
                in: CGRect(x: 0, y: 0, width: 1, height: 1)
            )
            return UInt32(out[0]) << 16 | UInt32(out[1]) << 8 | UInt32(out[2])
        }
        let live = MapIcon.vehicle(line), planned = MapIcon.vehicle(line, isLive: false), edge = LineColors.outline(
            c,
            dark: dark,
            strong: strong
        )
        #expect(live != planned && live.size == planned.size)
        #expect(LineColors.contrast(try colour(live, 3), c.bg) < 1.1)
        #expect(LineColors.contrast(try colour(planned, 0.6), edge) < 1.1)
        let ground = try colour(planned, 3)
        #expect(LineColors.contrast(ground, edge) > (strong ? 2.9 : 1.2) && LineColors.contrast(
            ground,
            dark ? 0x212121 : 0xFFFFFF
        ) < 1.5)
    }

    /// While the world comes both draw, and the map moves on: every part the world gets is where it is. All are measured from one place while the camera stays near it, and from another once it was far away.
    @Test func theirBodiesStayInPlaceWhileTheMapMoves() async throws {
        await start(
            ["a": Self.at(-60, 60), "b": Self.at(0, 60), "c": Self.at(60, 60), "d": Self.at(0, 60)],
            zoom: 17,
            pitch: 45
        )
        let (content, _) = try #require(layer.debugContent)
        #expect(await until { !parts(content).isEmpty })
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (40, 1, 0.5)
        host.world = world
        host.heightsChanged()
        var worst = 0.0, zeros = Set<Double>(), last: CLLocationCoordinate2D?
        world.drove = {
            last = host.frame.center
            guard let d = world.driven, d.vehicles == 4 else { return }
            zeros.insert(d.zero.y)
            for k in d.coaches { worst = max(worst, abs(Double(k.rear.y) - d.zero.metres(Self.at(0, 60)).y)) }
        }
        func goes(_ north: Double) async -> Bool {
            model.setCamera(center: Self.at(0, north), duration: 0)
            return await until { last.map { LiveGeo.distM($0, Self.at(0, north)) < 0.5 } == true }
        }
        for y in 1 ... 12 { #expect(await goes(Double(y) * 4)) }
        #expect(zeros.count == 1 && world.driven?.vehicles == 4)
        #expect(await goes(2500))
        #expect(world.driven?.vehicles == 0)
        #expect(await goes(20))
        #expect(await until { world.driven?.vehicles == 4 })
        #expect(zeros.count == 2)
        #expect(worst < 0.5, "\(worst) m")
    }

    /// The place all are measured from changes under one that is in the picture all the time: it stays where it is.
    @Test func itStaysWhereItIsWhenTheMeasuringPlaceChanges() async throws {
        let c = Self.at(0, 2010)
        await start(["a": c], zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (40, 1, 1)
        host.world = world
        host.heightsChanged()
        var worst = 0.0, zeros = Set<Double>(), last: CLLocationCoordinate2D?, isThere = false, gaps = 0
        world.drove = {
            last = host.frame.center
            guard isThere, let d = world.driven else { return }
            guard let a = d.coaches.first, let b = d.coaches.last else { gaps += 1; return }
            zeros.insert(d.zero.y)
            let at = d.zero.metres(c), m = (a.rear + b.front) / 2
            worst = max(worst, abs(Double(m.x) - at.x), abs(Double(m.y) - at.y))
        }
        for y in [0.0, 1980] + Array(stride(from: 1984.0, through: 2030, by: 4)) {
            model.setCamera(center: Self.at(0, y), duration: 0)
            #expect(await until { last.map { LiveGeo.distM($0, Self.at(0, y)) < 0.5 } == true })
            if y == 1980 {
                #expect(await until { world.driven?.vehicles == 1 })
                isThere = true
            }
        }
        #expect(
            zeros.count == 2 && gaps == 0 && worst < 0.5,
            "\(zeros.count) places, \(gaps) frames without it, \(worst) m"
        )
    }

    /// Whether one is in the picture goes by where it is drawn, far over the map's plane or under it, not by the place on the plane it is over: a cabin high above the valley, a train deep below the camera's middle.
    @Test(arguments: [400.0, -400]) func whoIsInThePictureIsSaidByItsHeight(height: Double) async throws {
        await start(["first": Self.hb], zoom: 16, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (height, 1, 1)
        host.world = world
        let project = try #require(host.projection()), inside = screen.bounds.insetBy(dx: 100, dy: 100),
            outside = screen.bounds.insetBy(
                dx: -100,
                dy: -100
            )
        func sees(_ north: Double, _ height: Double, in box: CGRect) -> Bool {
            project.point(
                Self.at(0, north),
                height: height
            ).map(box.contains) ?? false
        }
        let all = Array(stride(from: -1500.0, through: 4000, by: 20))
        // (its foot far out of the picture and it well in it; and the other way round)
        let seen = try #require(all.first { sees($0, height, in: inside) && !sees($0, 0, in: outside) }),
            gone = try #require(all.first { !sees(
                $0,
                height,
                in: outside
            ) && sees($0, 0, in: inside) })
        stand(["seen": Self.at(0, seen)], mode: .tram)
        #expect(await until { host.heightsChanged(); return world.driven?.vehicles == 1 }, "\(seen) m north")
        #expect(world.driven?.coaches.allSatisfy { $0.rear.z == Float(height) } == true)
        stand(["gone": Self.at(0, gone)], mode: .tram)
        var frames = 0
        world.drove = { frames += 1 }
        #expect(
            await until { host.heightsChanged(); return frames > 5 && world.driven?.vehicles == 0 },
            "\(gone) m north"
        )
    }

    /// A train under a mountain is in the picture although the land over it is far above it, and a long way from the middle.
    @Test func aTrainUnderAMountainIsInThePicture() async throws {
        await start(["first": Self.hb], mode: .rail, zoom: 16, pitch: 60)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (1500, 1, 1)
        world.ways = WayHeights(
            [Float](repeating: 0, count: 90),
            under: [Bool](repeating: true, count: 90),
            version: 1,
            after: nil,
            now: 0
        )
        host.world = world
        let c = Self.at(0, 1000), project = try #require(host.projection())
        #expect(project.point(c).map(screen.bounds.contains) == true && project.point(c, height: 1500)
            .map(screen.bounds.insetBy(
                dx: -200,
                dy: -200
            ).contains) != true)
        stand(["a": c], mode: .rail)
        #expect(await until {
            host.heightsChanged(); return world.driven?.vehicles == 1 && world.driven?.coaches
                .allSatisfy { $0.rear.z == 0 } == true
        })
    }

    /// One that goes along outside the picture makes nobody look for room again.
    @Test func whoIsOutOfThePictureMovesNoBadge() async throws {
        await start(["a": Self.at(0, 20), "beside": Self.at(190, 0)], zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (0, 1, 1)
        host.world = world
        host.heightsChanged()
        // (it goes north, beside the screen, 4 m/s, from where it stood)
        let from = Self.at(190, -200), to = Self.at(190, 200), begun = CACurrentMediaTime()
        source.vehicles[1].hop = VehicleHop(
            from: from,
            to: to,
            dep: 0,
            arr: 100,
            nextSeq: 2,
            way: HopWayData(path: Polyline.encode([from, to], precision: Polyline.hopPrecision)),
            mode: .tram
        )
        source.now = { min(90, 50 + CACurrentMediaTime() - begun) }
        #expect(await until { !host.isMoving && !layer.isComing && !layer.isSettling && world.driven?.vehicles == 1 })
        var frames = 0
        world.drove = { frames += 1 }
        #expect(await until { frames >= 3 })
        let rooms = layer.debugRooms, there = source.layout.shown["beside"]?.coordinate
        #expect(await until { frames >= 12 })
        #expect(layer.debugRooms == rooms)
        #expect(there.flatMap { a in source.layout.shown["beside"].map { LiveGeo.distM(a, $0.coordinate) } } ?? 0 > 0.5)
    }

    /// The world comes and goes in its own time: it knows them before it draws any, has them until it is gone, also on a map that lies flat already, and what the map draws gives way at once, also while the map moves.
    @Test func theyComeAndGoWithTheWorld() async throws {
        await start(["a": Self.at(0, 60)], zoom: 17, pitch: 45)
        let (content, _) = try #require(layer.debugContent), world = MapHostTests.World("world")
        #expect(await until { !parts(content).isEmpty })
        (world.sea, world.landVersion) = (40, 1)
        host.world = world
        host.heightsChanged()
        #expect(world.driven == nil)
        world.takes = true
        host.heightsChanged()
        #expect(world.driven?.vehicles == 1 && layer.debugBodies == 1)
        for d in [0.4, 1] {
            model.setCamera(center: Self.at(0, d), duration: 0)
            world.drives = d
            host.drivesChanged()
            #expect(layer.debugBodies == Float(1 - d))
        }
        model.setCamera(pitch: 0, duration: 0)
        #expect(await until { host.frame.pitch == 0 })
        var last: CLLocationCoordinate2D?
        world.drove = { last = host.frame.center }
        model.setCamera(center: Self.at(0, 30), duration: 0)
        #expect(await until { last.map { LiveGeo.distM($0, Self.at(0, 30)) < 1 } == true })
        #expect(world.driven?.vehicles == 1 && layer.debugBodies == 0)
        world.drives = 0
        host.drivesChanged()
        #expect(layer.debugBodies == 1)
        #expect(await until { world.driven?.vehicles == 0 && !parts(content).isEmpty })
    }

    /// They stand at the heights of their way, once these are known: on one that has just changed they glide there also while nothing moves. And one under the ground is not hidden by the mountain over it.
    @Test func theyTakeTheHeightsOfTheirWay() async throws {
        await start(["a": Self.at(0, 60)], mode: .rail, zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (40, 1, 1)
        host.world = world
        func way(_ sea: Float, under: Bool = false, after old: WayHeights? = nil,
                 _ now: Double = 0) -> WayHeights
        {
            WayHeights(
                [Float](repeating: sea, count: 90),
                under: [Bool](repeating: under, count: 90),
                version: Int(sea),
                after: old,
                now: now
            )
        }
        func high() -> Float {
            world.driven?.coaches.first?.rear.z ?? 0
        }
        host.heightsChanged()
        #expect(await until { host.heightsChanged(); return high() == 40 && !layer.isComing })
        let on = way(39)
        world.ways = on
        host.heightsChanged()
        // (the land that is drawn lies a metre over it: it counts as nearer by that much more)
        #expect(high() == 39 && world.driven?.coaches.first?.before == 3)
        // (its middle is asked for, of 400 m of way)
        #expect(world.asked.last.map { abs($0 - 200) < 1 } == true)
        world.ways = way(30, under: true, after: on, CACurrentMediaTime() + 1000)
        host.heightsChanged()
        #expect(high() == 39 && layer.isComing)
        world.ways = way(30, under: true, after: on, CACurrentMediaTime() - 1000)
        host.heightsChanged()
        #expect(high() == 30 && !layer.isComing && world.driven?.coaches.first?.before == 0)
        world.land = { _ in true }
        for _ in 0 ..< 3 { host.heightsChanged() }
        #expect(world.driven?.vehicles == 1)
        world.ways = on
        #expect(await until { host.heightsChanged(); return world.driven?.vehicles == 0 })
    }

    /// A train in a tunnel is not drawn up on the land while its heights are being made, and once it has been in the picture it stays there; one in the open waits for nothing.
    @Test(arguments: [true, false]) func aTrainInATunnelComesWithItsHeights(isUnder: Bool) async throws {
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives, world.isMaking) = (40, 1, 1, true)
        source.layout.tunnels = RailTunnels(trains: isUnder ? [[Self.at(-1000, 60), Self.at(1000, 60)]] : [])
        host.world = world
        await start(["a": Self.at(0, 60)], mode: .rail, zoom: 17, pitch: 45)
        host.heightsChanged()
        guard isUnder else { #expect(world.driven?.vehicles == 1); return }
        #expect(
            world.driven?.vehicles == 0 && layer.isComing,
            "\(world.driven?.vehicles ?? -1), under \(source.layout.isUnder(source.vehicles[0]))"
        )
        world.ways = WayHeights(
            [Float](repeating: 20, count: 90),
            under: [Bool](repeating: true, count: 90),
            version: 1
        )
        world.isMaking = false
        host.heightsChanged()
        #expect(world.driven?.vehicles == 1 && world.driven?.coaches.first?.rear.z == 20)
        world.isMaking = true
        host.heightsChanged()
        #expect(world.driven?.vehicles == 1)
    }

    /// The one the camera goes along with says how high it stands as it is drawn, body or badge: on its rails, in its tunnel, and not up on the land over that.
    @Test(arguments: [17, 14.5]) func whoIsFollowedSaysHowHighItStands(zoom: Double) async throws {
        await start(["a": Self.hb], mode: .rail, zoom: zoom, pitch: 45)
        let window =
            UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.frame = screen.bounds
        window.addSubview(screen)
        window.isHidden = false
        defer { screen.removeFromSuperview(); window.isHidden = true }
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (1500, 1, 1)
        host.world = world
        source.focusedVehicle = "a"
        let follower = NSObject()
        model.takeCamera(follower) {}
        model.goAlong(zoom: zoom, by: follower) { Self.hb }
        #expect(await until { world.leads.last == .at(1500) })
        guard zoom > 15 else { // (a badge: on the rails as soon as they are known, and nowhere until then)
            source.layout.tunnels = RailTunnels(trains: [[Self.at(-1000, 0), Self.at(1000, 0)]])
            #expect(await until { world.leads.last == .unknown })
            world.rails = 700
            #expect(await until { world.leads.last == .at(700) })
            return
        }
        world.ways = WayHeights(
            [Float](repeating: 700, count: 90),
            under: [Bool](repeating: true, count: 90),
            version: 1
        )
        #expect(await until { world.leads.last == .at(700) })
        // (and no more once it is let go)
        model.releaseCamera(follower)
        #expect(await until { world.leads.last == WorldLead.none })
    }

    /// A cabin half-way from Stechelberg up to Mürren: the camera goes with it where it is drawn, on its rope, from near and from afar, and not with the land under it.
    @Test(arguments: [17, 14.5]) func whoHangsOnARopeSaysHowHigh(zoom: Double) async throws {
        let index = CablewayIndex(try #require(CablewayFile.whole)),
            line = try #require(index.file.lines.first { $0.stops.0 == 8530988 && $0.stops.1 == 8530989 }),
            spots = index.file.spots[line.spots]
        // (as the timetable has its ways, to a metre: this rope climbs one and a half on each)
        func rounded(_ s: CablewayFile.Spot) -> CLLocationCoordinate2D {
            let c = BridgeFile
                .place(s.point); return CLLocationCoordinate2D(
                    latitude: (c.latitude * 1e5).rounded() / 1e5,
                    longitude: (c.longitude * 1e5).rounded() / 1e5
                )
        }
        let a = rounded(spots.first!), b = rounded(spots.last!), middle = CLLocationCoordinate2D(
            latitude: (a.latitude + b.latitude) / 2,
            longitude: (a.longitude + b.longitude) / 2
        )
        let hop = VehicleHop(
            from: a,
            to: b,
            dep: -5e8,
            arr: 5e8,
            nextSeq: 2,
            way: HopWayData(path: Polyline.encode([a, b], precision: Polyline.hopPrecision)),
            mode: .cableway
        )
        let make = VehicleMake.of(mode: .cableway, category: "PB", operator: "", name: ""), rides = CablewayRides()
        source.vehicles = [MapVehicle(
            id: "a",
            hop: hop,
            make: make,
            line: ShownLine(category: "PB", number: ""),
            headsign: ""
        )]
        source.focusedVehicle = "a"
        model.setCamera(center: middle, zoom: zoom, heading: 0, pitch: 45, duration: 0)
        model.add(layer)
        screen.addSubview(host.view)
        let window =
            UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.frame = screen.bounds
        window.addSubview(screen)
        window.isHidden = false
        defer { screen.removeFromSuperview(); window.isHidden = true }
        screen.layoutIfNeeded()
        #expect(await until { layer.debugContent != nil && model.viewport != nil })
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (900, 1, 1)
        rides.changed = { [host] in host.heightsChanged() }
        (world.hangs, world.marks) = ({ rides.heights(of: $0, index) }, { index.floor(at: $0, toward: $1)?.sea })
        host.world = world
        let follower = NSObject()
        model.takeCamera(follower) {}
        model.goAlong(zoom: zoom, by: follower) { middle }
        // (from near by how much of its way is done, from afar where the timetable has it)
        let ride = try #require(CablewayRide.all([a, b], on: index).first),
            rope = zoom > 15 ? ride.at(ride.length / 2).sea : try #require(index.rope(
                at: middle,
                toward: .zero
            )), arm = zoom > 15 ? make.arm : CablewayArm.plain
        func isOnIt(_ l: WorldLead) -> Bool {
            if case .at(let h) = l { abs(h - (rope - arm)) < 0.5 } else { false }
        }
        #expect(await until { world.leads.last.map(isOnIt) ?? false }, "\(world.leads.suffix(3)), rope \(rope)")
        #expect(rope > 1100)
        // (in every frame, not only when it changes: this one hardly moves. Hidden and seen again the host knows nothing of a height until it is said anew)
        for hides in [false, true] {
            model.isCovered = hides
            try? await Task.sleep(for: .milliseconds(100))
            world.leads = []
            model.isCovered = false
            #expect(await until { world.leads.last.map(isOnIt) ?? false }, "\(hides): \(world.leads.suffix(3))")
            #expect(world.leads.allSatisfy { $0 == .unknown || isOnIt($0) }, "\(world.leads)")
        }
        // (drawn on the same rope: larger than it is, its floor hangs lower by that much)
        if zoom > 15,
           let c = world.driven?.coaches
               .first
        {
            #expect(c.rear.z == c.front.z && Double(c.rear.z) < rope - arm + 0.5 && Double(c.rear.z) > rope - 3 * arm)
        }
        model.releaseCamera(follower)
        #expect(await until { world.leads.last == WorldLead.none })
    }

    /// The same for a tap and the badge, which are the map's.
    @Test func aTapFindsThemAtTheHeightOfTheirWay() async throws {
        let c = Self.at(0, 60)
        await start(["a": c], zoom: 17, pitch: 45)
        func reach(_ height: Double) -> Double? {
            host.projection()?.point(c, height: height).flatMap { p in
                layer.hits(at: p).first { $0.target == "a" }?.distance
            }
        }
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion) = (40, 1)
        host.world = world
        host.heightsChanged()
        #expect(await until { reach(40).map { $0 < 3 } ?? false })
        // 70 m where it is, and 20 m more 100 m further on: nothing of that is under it
        world.ways = WayHeights(
            (0 ... 80).map { $0 < 60 ? 70 : 90 },
            under: [Bool](repeating: false, count: 81),
            version: 1
        )
        host.heightsChanged()
        #expect(reach(70).map { $0 < 3 } == true && reach(40) == nil)
    }

    // MARK: At rest

    /// On the resting map nothing is made again for those that stand; what changes round them is seen at once.
    @Test func atRestWhoStandsIsLeftAlone() async throws {
        await start(["a": Self.at(0, 60), "b": Self.at(30, -20)], mode: .rail, zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (40, 1, 1)
        host.world = world
        host.heightsChanged()
        #expect(await until {
            host.heightsChanged(); return world.driven?.vehicles == 2 && !layer.isComing && !host.isMoving
        })
        var frames = 0
        func looks() async -> Int {
            frames = 0
            let was = world.looks
            world.drove = { frames += 1 }
            #expect(await until { frames >= 4 })
            return world.looks - was
        }
        // (the first frame at rest still lays them all out)
        _ = await looks()
        #expect(await looks() == 0)
        #expect(world.driven?.vehicles == 2)
        // other land is there: they stand on it with the next frame
        (world.sea, world.landVersion) = (50, 2)
        #expect(await until { world.driven?.coaches.allSatisfy { $0.rear.z == 50 } == true })
        // and one that has gone is gone
        source.vehicles.removeLast()
        #expect(await until { world.driven?.vehicles == 1 })
    }

    /// Who is out of the picture is not the world's: it would be drawn again for each metre that one goes.
    @Test func theWorldHearsOnlyOfThoseInThePicture() async throws {
        // (a tram is 41 m long, and the screen shows 82 m to each side of its middle)
        await start(["a": Self.at(0, 20), "beside": Self.at(150, 0)], zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (0, 1, 1)
        host.world = world
        host.heightsChanged()
        #expect(await until { host.heightsChanged(); return world.driven?.vehicles == 1 })
        model.setCamera(center: Self.at(75, 0), duration: 0)
        #expect(await until { world.driven?.vehicles == 2 })
    }

    /// A railway station's name is read first: a badge that would lie on it goes along its train frame by frame, or is not there. For nothing else does it: who stands at the stop, or has opened it, reads which one comes.
    @Test func noBadgeLiesOnAStationsName() async throws {
        await start(["a": Self.at(0, 0)], mode: .rail, zoom: 17)
        let badge = try #require(layer.debugBox("a")), at = host.view.coordinate(at: CGPoint(
            x: badge.midX - 20,
            y: badge.midY
        ))
        final class Signs: MapLayer {
            var surface: MapSurface?; func attach(to s: MapSurface) {
                surface = s
            }; func detach() {}
        }
        let signs = Signs()
        model.add(signs)
        func put(_ isStation: Bool, selected: Bool = false, band: MapBand = .stops) {
            var m = MapMarker(
                id: "hb",
                coordinate: at,
                icon: MapIcon(key: "test", size: CGSize(width: 10, height: 10)) { _, _, _ in }
            )
            (m.name, m.nameStyle, m.band, m.isStation, m.selected) = (
                "Zürich HB",
                MapNameStyle(sides: [.right]),
                band,
                isStation,
                selected
            )
            signs.surface?.setMarkers([m])
        }
        for (selected, band) in [(false, MapBand.stops), (true, .stops), (false, .user)] {
            put(false, selected: selected, band: band)
            #expect(await until { signs.surface?.markers["hb"]?.nameSide != nil })
            let rooms = layer.debugRooms
            #expect(await until { host.heightsChanged(); return layer.debugRooms > rooms + 2 })
            #expect(host.stationNames.isEmpty && layer.debugBox("a") == badge && !layer.isSettling)
        }
        put(true)
        #expect(await until { host.heightsChanged(); return layer.isSettling })
        #expect(await until { !layer.isSettling && host.stationNames.count == 1 && (layer.debugBox("a").map { b in
            !host.stationNames.contains { $0.intersects(b) }
        } ?? true) })
        #expect(layer.debugBox("a") != badge)
        // one that is opened says so at once, over the name; and the name of a station that is gone is in nobody's way
        source.openVehicle = "a"
        layer.themeChanged(host.theme)
        #expect(layer.debugBox("a") != nil)
        #expect(await until { layer.debugBox("a") == badge })
        source.openVehicle = nil
        layer.themeChanged(host.theme)
        #expect(await until { !layer.isSettling && layer.debugBox("a") != badge })
        signs.surface?.setMarkers([])
        #expect(host.stationNames.isEmpty)
    }

    /// Of all stops only the railway stations are the ones whose names badges keep clear of, from further away and among their platforms.
    @Test(arguments: [15.5, 18]) func theStopsSayWhichAreStations(zoom: Double) async throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), store = StopStore()
        let pack = try #require(await store.load()?.pack),
            station = try #require(pack.stops(near: Self.hb, within: 1000).first { $0.stop.name == "Zürich HB" })
        // (one of the platforms, and the tram stops round them)
        model.setCamera(
            center: try #require(station.stop.edges.first).coordinate,
            zoom: zoom,
            heading: 0,
            pitch: 0,
            duration: 0
        )
        model.add(StopsMapLayer(app: app, store: store))
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        func named() -> [MapMarker] {
            host.surfaces.flatMap { $0.markers.values.map(\.marker) }
                .filter { $0.name != nil }
        }
        #expect(await until { named().contains { $0.name?.hasPrefix("Zürich HB") == true } })
        #expect(
            named().allSatisfy { $0.isStation == $0.name?.hasPrefix("Zürich HB") },
            "\(named().map { ($0.name ?? "", $0.isStation) })"
        )
    }

    /// Zoomed out quickly the stops that are not there from far away go on the way, not only once the map has come to rest.
    @Test func stopsGoWhileTheMapIsZoomedOut() async throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), store = StopStore()
        _ = try #require(await store.load())
        model.setCamera(center: Self.hb, zoom: 16, heading: 0, pitch: 0, duration: 0)
        model.add(StopsMapLayer(app: app, store: store))
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        /// Those that are not there from zoom `from` out.
        func near(_ from: Double = 14) -> [PlacedMarker] {
            host.surfaces
                .flatMap { $0.markers.values.filter { $0.marker.zooms.from >= from - StopIndex.Detail.slack } }
        }
        #expect(await until { near().contains { $0.isThere && $0.marker.name != nil } })
        model.setCamera(center: Self.hb, zoom: 12, heading: 0, pitch: 0, duration: 2)
        var seen: (all: Int, there: Int)?
        #expect(await until { if seen == nil, host.isMoving, host.frame.zoom < 13.85 { seen = (
            near().count,
            near().count { $0.isThere }
        ) }; return seen != nil })
        let s = try #require(seen)
        #expect(s.all > 0 && s.there == 0, "\(s.there) of \(s.all) are still there on the way")
        // The many platforms of a large station go sooner, all but the one with its name. (Here 20 are in the picture.)
        let platforms = CLLocationCoordinate2D(latitude: 47.3785, longitude: 8.5365)
        model.setCamera(center: platforms, zoom: 17.5, heading: 0, pitch: 0, duration: 0)
        #expect(await until { near(17).count { $0.isThere } > 10 })
        model.setCamera(center: platforms, zoom: 15, heading: 0, pitch: 0, duration: 2)
        seen = nil
        #expect(await until { if seen == nil, host.isMoving, host.frame.zoom < 16.8 { seen = (
            near(17).count,
            near(17).count { $0.isThere }
        ) }; return seen != nil })
        let edges = try #require(seen)
        #expect(edges.all > 10 && edges.there == 0, "\(edges.there) of \(edges.all) edges are still there on the way")
    }

    /// A train of which some cars are left out, as it would lie in another one, is out of the picture when all others are; one that reaches behind the camera is in it.
    @Test func aTrainCutShortIsNotInThePictureFromAfar() async throws {
        await start(["a": Self.at(0, 0)], mode: .rail, zoom: 17, pitch: 45)
        let g = VehicleGlyph(bodies: CALayer(), signs: CALayer(), badges: CALayer()), at = Self.at(900, 0)
        let cars = (0 ..< 4).map { (
            LiveGeo.offset(at, east: Double($0) * 26, north: 0),
            LiveGeo.offset(at, east: Double($0) * 26 + 25, north: 0)
        ) }
        var v = source.vehicles[0]
        v.make.parts = [25, 25, 25, 25]
        v.make.looks = []
        let shown = try #require(source.layout.shown["a"]), project = try #require(host.projection()),
            origin = CGPoint.zero
        var p = VehicleLayout.Placed(vehicle: v, shown: shown, cars: cars, speed: 20)
        p.tunnel = Array(repeating: false, count: 4)
        let s = VehicleLayer.Scene(
            theme: host.theme,
            camera: host.frame,
            project: project,
            origin: origin,
            artZoom: 17,
            focus: nil,
            stepsBack: false,
            open: nil,
            stale: false
        )
        for seen in [0 ..< 4, 0 ..< 2] {
            p.seen = seen
            p.stamp += 1
            g.body(p, s)
            #expect(!g.isIn(screen.bounds, origin, speed: 20), "\(seen)")
        }
    }

    // MARK: Behind the camera

    @Test func noPartComesFromBehindTheCamera() async throws {
        // a train of 300 metres, its front in the middle, its rear end behind the camera (190 metres back)
        await start(["train": Self.at(-140, 0)], mode: .rail, zoom: 19, pitch: 60, heading: 90)
        let (content, _) = try #require(layer.debugContent)
        #expect(await until { !parts(content).isEmpty })
        let seen = parts(content), all = source.vehicles[0].make.parts.count
        #expect(!seen.isEmpty && seen.count < all, "\(seen.count) of \(all)")
        // (its way goes straight up the middle of the screen: mirrored parts would be above the horizon)
        let front = seen.map(\.minY).min() ?? 0
        #expect(seen.allSatisfy { $0.minX > -400 && $0.maxX < 400 } && front > -200, "\(seen)")
    }

    /// The frames of the parts that are drawn, as large as they come out.
    private func parts(_ content: CALayer) -> [CGRect] {
        // (a car's picture lies in the roofs, the last of what the vehicle's body has, in the sheet's bodies: those beside an open level, or those on it)
        var level = [content]
        for _ in 0 ..< 3 { level = level.flatMap { (l: CALayer) -> [CALayer] in l.sublayers ?? [] } }
        level = level.compactMap(\.sublayers?.last).flatMap { $0.sublayers ?? [] }
        return level.filter { !$0.isHidden && $0.contents != nil }.map { content.convert($0.bounds, from: $0) }
    }

    // MARK: Come and go

    @Test func theOthersComeBackWhenTheMapIsFurtherAway() async {
        let other = Self.at(60, 60)
        await start(["mine": Self.hb, "other": other], zoom: 16)
        source.focusedVehicle = "mine"
        layer.themeChanged(host.theme) // (drawn again)
        #expect(off("other", other) == 0 && spoken() == ["mine"])
        model.setCamera(zoom: 14.5, duration: 0)
        #expect(await until { host.frame.zoom < 14.6 && spoken().sorted() == ["mine", "other"] })
    }

    /// Who only sits in one sees the others as without a journey: solid and with their badges, also from near.
    @Test func besideTheOneTheyAreInTheOthersStay() async {
        let other = Self.at(60, 60)
        await start(["mine": Self.hb, "other": other], zoom: 16)
        (source.focusedVehicle, source.stepsBack) = ("mine", false)
        layer.themeChanged(host.theme)
        #expect(off("other", other) == 0 && spoken().sorted() == ["mine", "other"])
        source.stepsBack = true
        layer.themeChanged(host.theme)
        #expect(spoken() == ["mine"])
    }

    @Test func outsideTheirZoomTheyAreGoneAtOnce() async {
        await start(["a": Self.hb], zoom: 14.5)
        #expect(layer.debugContent != nil)
        model.setCamera(zoom: 13.6, duration: 0)
        #expect(await until { host.frame.zoom < 13.7 })
        #expect(await until { layer.debugContent == nil })
        model.setCamera(zoom: 14.5, duration: 0)
        #expect(await until { off("a", Self.hb) == 0 })
        // a journey's own rides are there at any
        source.showsAtAnyZoom = true
        model.setCamera(zoom: 12, duration: 0)
        #expect(await until { host.frame.zoom < 12.1 && off("a", Self.hb) == 0 })
    }

    @Test func whereTheyAreCloseOnlySomeSayWhereTheyGo() async {
        let to = "Zürich, Bahnhofplatz"
        await start(["a": Self.hb, "b": Self.at(6, 4), "c": Self.at(0, -60)], zoom: 17, headsign: to)
        #expect(await until { layer.signed.count == 2 })
        #expect(layer.signed.contains("c"))
        source.openVehicle = "b"
        layer.themeChanged(host.theme)
        #expect(layer.signed == ["b", "c"])
    }

    // MARK: Taps and VoiceOver

    private func elements() -> [UIAccessibilityElement] {
        let v = host.view.board.subviews.first { $0 is GroundView }
        return v?.accessibilityElements as? [UIAccessibilityElement] ?? []
    }
    private func spoken() -> [String] {
        let ids = source.vehicles.map(\.id)
        return elements().compactMap { e in ids.first { id in layer.isElement(e, of: id) } }
    }

    @Test func voiceOverHasTheNearestFirstAndKeepsThem() async throws {
        // (on a window, and with the system's accessibility on, as it is for VoiceOver: once any test has switched that on, UIKit no longer
        // says where on the screen a view without a window is)
        VoiceOverTree.read(true)
        let window =
            UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.addSubview(screen)
        window.isHidden = false
        defer {
            window.isHidden = true
            VoiceOverTree.read(false)
        }
        let near = Self.at(5, 0)
        await start(["far": Self.at(60, 100), "near": near, "out": Self.at(900, 0)], zoom: 16)
        #expect(await until { spoken() == ["near", "far"] })
        let was = elements(), before = try #require(was.first).accessibilityFrame, there = mapHas(near)
        // (at once: nothing here waits for a frame)
        model.setCamera(center: Self.at(0, 40), duration: 0)
        let after = was[0].accessibilityFrame, way = mapHas(near).y - there.y
        #expect(way > 10, "the map has moved")
        #expect(
            abs(after.midY - before.midY - way) < 2,
            "its frame goes with the map: \(before) → \(after), the map by \(way)"
        )
        #expect(elements().count == 2 && elements().allSatisfy { e in was.contains { $0 === e } })
        #expect(was[0].accessibilityActivate() && source.openVehicle == "near")
        // moved to the other one, the map has that first once it rests
        model.setCamera(center: Self.at(60, 100), duration: 0)
        #expect(await until { spoken() == ["far", "near"] })
    }

    @Test func theOpenOneLiesOnTop() async {
        await start(["a": Self.hb, "b": Self.at(2, 0)], zoom: 15.2)
        source.openVehicle = "b"
        layer.themeChanged(host.theme)
        let hits = layer.hits(at: mapHas(Self.hb))
        #expect(hits.count == 2 && MapTapPicker.pick(hits)?.target == "b")
    }
}
