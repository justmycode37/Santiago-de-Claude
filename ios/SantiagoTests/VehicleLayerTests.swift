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
        func engineNow() -> Double { 0 }
        func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] { [] }
        func vehicleTapped(_ id: String) { openVehicle = id }
    }

    private static let hb = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5402)
    private static func at(_ east: Double, _ north: Double) -> CLLocationCoordinate2D { LiveGeo.offset(hb, east: east, north: north) }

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
    private func start(_ places: [String: CLLocationCoordinate2D], mode: Kante_V1_Mode = .tram, zoom: Double, pitch: Double = 0, heading: Double = 0, headsign: String = "") async {
        source.vehicles = places.sorted { $0.key < $1.key }.map { id, c in
            let a = LiveGeo.offset(c, east: -200, north: 0), b = LiveGeo.offset(c, east: 200, north: 0)
            let hop = VehicleHop(from: a, to: b, dep: -5e8, arr: 5e8, nextSeq: 2, way: HopWayData(path: Polyline.encode([a, c, b], precision: Polyline.hopPrecision)), mode: mode)
            return MapVehicle(id: id, hop: hop, make: .of(mode: mode, category: mode == .rail ? "IC" : "T", operator: "", name: "8"), line: ShownLine(category: "T", number: "8"), headsign: headsign)
        }
        model.setCamera(center: Self.hb, zoom: zoom, heading: heading, pitch: pitch, duration: 0)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        _ = await until { layer.debugContent != nil && model.viewport != nil }
    }

    private func until(_ what: () -> Bool) async -> Bool {
        // (many times longer than it takes: the tests run side by side on one main thread)
        for _ in 0..<1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return what()
    }

    private func mapHas(_ c: CLLocationCoordinate2D) -> CGPoint { host.view.point(for: c) }

    /// How far a tap in the middle of a vehicle is off it; nil: it is not there.
    private func off(_ id: String, _ c: CLLocationCoordinate2D) -> Double? { layer.hits(at: mapHas(c)).first { $0.target == id }?.distance }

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
        for _ in 0..<30 {
            guard let p = host.projection() else { continue }
            for c in [Self.at(20, 60), Self.at(-30, -50)] { let a = mapHas(c); if let b = p.point(c) { worst = max(worst, hypot(a.x - b.x, a.y - b.y)) } else { worst = .infinity } }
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
        func stands(at height: Double) -> Bool { reach(height).map { $0 < 3 } ?? false }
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
        func shown() -> Float { layer.debugBodies }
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
        #expect(driven.coaches.first?.flags == Traffic.Coach.cabRear | Traffic.Coach.tail && driven.coaches.last?.flags == Traffic.Coach.cabFront)
        let middle = driven.zero.place(SIMD2(Double((driven.coaches[0].rear.x + driven.coaches[driven.coaches.count - 1].front.x) / 2), Double(driven.coaches[0].rear.y)))
        #expect(LiveGeo.distM(middle, c) < 0.5)
        // a tap on it
        let p = try #require(host.projection()?.point(c, height: 40))
        #expect(layer.hits(at: p).first { $0.target == "a" }?.distance ?? .infinity < 3)
        // (it comes in a quarter of a second, then all of it is there)
        #expect(await until { host.heightsChanged(); return world.driven?.coaches.first.map { $0.colour >> 24 } == 255 })
        // the others step back from the one that is followed; from further away there are only badges; without the world the map has them again
        source.focusedVehicle = "b"
        layer.themeChanged(host.theme)
        #expect(world.driven?.coaches.first.map { $0.colour >> 24 } == 64)
        source.focusedVehicle = nil
        model.setCamera(zoom: 14.7, duration: 0)
        #expect(await until { world.driven?.vehicles == 0 })
        model.setCamera(zoom: 17, duration: 0)
        #expect(await until { world.driven?.vehicles == 1 })
        host.world = nil
        #expect(await until { shown() == 1 && !parts(content).isEmpty })
    }

    /// A funicular's car has its open platform uphill, whichever way it goes.
    @Test(arguments: [true, false]) func aFunicularsCarFacesUphill(goesUp: Bool) async throws {
        let fleet = try #require(VehicleRosterTests.fleet), way = Polyline.decode(goesUp ? FunicularTracksTests.up : FunicularTracksTests.down, precision: Polyline.hopPrecision)
        let hop = VehicleHop(from: way[0], to: way[way.count - 1], dep: -5e8, arr: 5e8, nextSeq: 1, way: HopWayData(path: Polyline.encode(way, precision: Polyline.hopPrecision)), mode: .funicular)
        let make = VehicleMakes(roster: { fleet }).of(mode: .funicular, category: "FUN", operator: "Poly-Bahn Zürich", name: "24")
        try #require(make.facesUp && make.looks.count == 1)
        source.vehicles = [MapVehicle(id: "a", hop: hop, make: .of(mode: .funicular, category: "FUN", operator: "", name: "24"), model: make, line: ShownLine(category: "FUN", number: "24"), headsign: "")]
        // (by the heights of its way, also where they say otherwise than the survey)
        model.setCamera(center: way[way.count / 2], zoom: 18, heading: 0, pitch: 45, duration: 0)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        let world = MapHostTests.World("world"), low = way[goesUp ? 0 : way.count - 1]
        (world.landVersion, world.drives) = (1, 1)
        for sign in [1.0, -1.0] {
            world.slope = { 420 + sign * 0.2 * LiveGeo.distM($0, low) }
            world.landVersion += 1
            host.world = world
            #expect(await until { host.heightsChanged(); return world.driven?.coaches.first.map { ($0.flags & Traffic.Coach.turned != 0) == (goesUp != (sign > 0)) } == true }, "\(sign)")
        }
        // and there it is as long as it is, not as its place on the map drawn up the slope
        let car = try #require(world.driven?.coaches.first), long = Double(simd_distance(car.rear, car.front))
        #expect(abs(long - make.length) < 0.05 && abs(car.front.z - car.rear.z) > 1.5, "\(long) of \(make.length)")
    }

    /// A cabin hangs level over the higher one of its ends, however steep its rope is.
    @Test func aCabinHangsLevel() async throws {
        let c = Self.at(0, 0), up = CLLocationCoordinate2D(latitude: c.latitude + 0.01, longitude: c.longitude), make = VehicleMake.of(mode: .cableway, category: "GB", operator: "", name: "")
        let hop = VehicleHop(from: c, to: up, dep: -5e8, arr: 5e8, nextSeq: 1, way: HopWayData(path: Polyline.encode([c, up], precision: Polyline.hopPrecision)), mode: .cableway)
        source.vehicles = [MapVehicle(id: "a", hop: hop, make: make, line: ShownLine(category: "GB", number: ""), headsign: "")]
        model.setCamera(center: CLLocationCoordinate2D(latitude: c.latitude + 0.005, longitude: c.longitude), zoom: 18, heading: 0, pitch: 45, duration: 0)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        let world = MapHostTests.World("world")
        (world.landVersion, world.drives, world.slope) = (1, 1, { 420 + 0.8 * LiveGeo.distM($0, c) })
        host.world = world
        #expect(await until { host.heightsChanged(); return world.driven?.coaches.isEmpty == false })
        let car = try #require(world.driven?.coaches.first), long = Double(simd_distance(car.rear, car.front))
        #expect(car.rear.z == car.front.z && abs(long - make.length) < 0.05, "\(car.rear) \(car.front)")
    }

    /// One without live data is as solid in the world as any other: its badge is fainter, and VoiceOver says so. When nothing is heard any more all fade.
    @Test func withoutLiveDataOnlyTheBadgeSaysSo() async throws {
        await start(["a": Self.at(0, 60)], mode: .rail, zoom: 17, pitch: 45)
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (40, 1, 1)
        host.world = world
        func first() -> Traffic.Coach? { host.heightsChanged(); return world.driven?.coaches.first }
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

    /// On the flat map it is fainter, true to size and from further away, and so are all when nothing is heard any more.
    @Test(arguments: [17, 14.5]) func onTheFlatMapItIsFainter(zoom: Double) async throws {
        await start(["live": Self.at(0, 60), "planned": Self.at(0, -60)], zoom: zoom)
        func drawn(_ id: String) -> [Float] { layer.debugStrength(id).map { [$0.body, $0.badge] } ?? [] }
        #expect(await until { drawn("live") == [1, 1] && drawn("planned") == [1, 1] })
        source.vehicles[1].live = false
        layer.themeChanged(host.theme)
        #expect(source.vehicles[1].id == "planned" && drawn("live") == [1, 1] && drawn("planned").last ?? 1 < 1)
        source.isStale = true
        layer.themeChanged(host.theme)
        #expect(await until { drawn("planned").last ?? 1 < 1 && drawn("planned") == drawn("live") })
    }

    /// While the world comes both draw, and the map moves on: every part the world gets is where it is, not where it was seen from a frame ago.
    @Test func theirBodiesStayInPlaceWhileTheMapMoves() async throws {
        await start(["a": Self.at(-60, 60), "b": Self.at(0, 60), "c": Self.at(60, 60), "d": Self.at(0, 60)], zoom: 17, pitch: 45)
        let (content, _) = try #require(layer.debugContent)
        #expect(await until { !parts(content).isEmpty })
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion, world.drives) = (40, 1, 0.5)
        host.world = world
        host.heightsChanged()
        var worst = 0.0, zeros = Set<Double>()
        world.drove = {
            guard let d = world.driven, d.vehicles == 4 else { return }
            zeros.insert(d.zero.y)
            for k in d.coaches { worst = max(worst, abs(Double(k.rear.y) - d.zero.metres(Self.at(0, 60)).y)) }
        }
        for y in 1...12 {
            let n = zeros.count
            model.setCamera(center: Self.at(0, Double(y) * 4), duration: 0)
            #expect(await until { zeros.count > n })
        }
        #expect(worst < 0.5, "\(worst) m")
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
        model.setCamera(center: Self.at(0, 30), duration: 0)
        #expect(await until { abs(LiveGeo.distM(host.frame.center, Self.at(0, 30))) < 1 && (world.driven?.zero).map { abs($0.metres(Self.at(0, 30)).y) < 1 } == true })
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
        func way(_ sea: Float, under: Bool = false, after old: WayHeights? = nil, _ now: Double = 0) -> WayHeights { WayHeights([Float](repeating: sea, count: 90), under: [Bool](repeating: under, count: 90), version: Int(sea), after: old, now: now) }
        func high() -> Float { world.driven?.coaches.first?.rear.z ?? 0 }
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
        for _ in 0..<3 { host.heightsChanged() }
        #expect(world.driven?.vehicles == 1)
        world.ways = on
        #expect(await until { host.heightsChanged(); return world.driven?.vehicles == 0 })
    }

    /// The same for a tap and the badge, which are the map's.
    @Test func aTapFindsThemAtTheHeightOfTheirWay() async throws {
        let c = Self.at(0, 60)
        await start(["a": c], zoom: 17, pitch: 45)
        func reach(_ height: Double) -> Double? { host.projection()?.point(c, height: height).flatMap { p in layer.hits(at: p).first { $0.target == "a" }?.distance } }
        let world = MapHostTests.World("world")
        (world.sea, world.landVersion) = (40, 1)
        host.world = world
        host.heightsChanged()
        #expect(await until { reach(40).map { $0 < 3 } ?? false })
        // 70 m where it is, and 20 m more 100 m further on: nothing of that is under it
        world.ways = WayHeights((0...80).map { $0 < 60 ? 70 : 90 }, under: [Bool](repeating: false, count: 81), version: 1)
        host.heightsChanged()
        #expect(reach(70).map { $0 < 3 } == true && reach(40) == nil)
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
        // (a car's picture lies in the roofs, the last of what the vehicle's body has, in the sheet's bodies)
        var level = [content]
        for _ in 0..<2 { level = level.flatMap { (l: CALayer) -> [CALayer] in l.sublayers ?? [] } }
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

    @Test func fromNearAllSayWhereTheyGo() async {
        await start(["a": Self.hb, "b": Self.at(6, 4), "c": Self.at(0, -60)], zoom: 17, headsign: "Zürich, Bahnhofplatz")
        #expect(await until { layer.signed == ["a", "b", "c"] })
        // but for those beside the one that is followed
        source.focusedVehicle = "b"
        layer.themeChanged(host.theme)
        #expect(layer.signed == ["b"])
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
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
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
        #expect(abs(after.midY - before.midY - way) < 2, "its frame goes with the map: \(before) → \(after), the map by \(way)")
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
