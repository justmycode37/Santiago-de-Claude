import CoreLocation
import MapLibre
import Testing
import UIKit
@testable import Santiago

/// The map view itself, without a window: what the layers ask for is what MapLibre gets.
@Suite(.serialized)
struct MapHostTests {
    private final class Layer: MapLayer {
        var surface: MapSurface!
        var tapped: [String] = []
        var settled = 0
        func attach(to surface: MapSurface) {
            self.surface = surface
        }
        func cameraSettled(_ viewport: MapViewport) {
            settled += 1
        }
        /// In each frame, as the vehicles' layer has it.
        var moved: (MapCameraFrame) -> Void = { _ in }
        func cameraMoved(_ camera: MapCameraFrame) {
            moved(camera)
        }
        func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
            tapped.append(id)
        }
        /// Pins that were let go elsewhere, and whether they may stay there.
        var pins: [(id: String, at: CLLocationCoordinate2D)] = [], takesPins = true
        func moved(_ id: String,
                   to coordinate: CLLocationCoordinate2D) -> Bool
        {
            pins.append((id, coordinate)); return takesPins
        }
    }

    private static let hb = c(8.5402, 47.3779)
    private static func c(_ lon: Double,
                          _ lat: Double) -> CLLocationCoordinate2D
    {
        .init(latitude: lat, longitude: lon)
    }

    private let model = MapModel(defaults: UserDefaults(suiteName: "map-host-tests")!)
    private let host: MapHost
    private let screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    private let layer = Layer()

    init() {
        host = model.hostView()
        host.view.frame = screen.bounds
        model.setCamera(center: Self.hb, zoom: 15, duration: 0) // (kept until the map has a size)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
    }

    /// With Reduce Motion a camera that follows glides, but nothing of ours tilts the map slowly.
    @Test func reducedMotionNeverLetsTheLandRise() {
        #expect(MapHost.isCalm(.linear, from: 60, to: 60) && MapHost.isCalm(.linear, from: 0, to: 0))
        #expect(!MapHost.isCalm(.linear, from: 0, to: 60) && !MapHost.isCalm(.linear, from: 60, to: 0))
        #expect(!MapHost.isCalm(.smooth, from: 60, to: 60))
    }

    private func until(_ what: () -> Bool) async -> Bool {
        // (many times longer than it takes: the tests run side by side on one main thread)
        for _ in 0 ..< 1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return what()
    }

    /// A move in small steps: without a window the map does not glide, it is there at once.
    private func onTheWay(_ way: ClosedRange<Double>, _ step: (Double) -> Void) async {
        for at in stride(from: way.lowerBound, through: way.upperBound, by: 1) {
            step(at); try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func marker(
        _ id: String,
        _ at: CLLocationCoordinate2D = MapHostTests.hb,
        _ change: (inout MapMarker) -> Void = { _ in }
    ) -> MapMarker {
        var m = MapMarker(id: id, coordinate: at, icon: .start)
        change(&m)
        return m
    }

    private func line(_ id: String, _ band: MapBand, order: Double = 0, _ change: (inout MapShape) -> Void = { _ in
    }) -> MapShape {
        var s = MapShape(
            id: id,
            geometry: .line([Self.hb, Self.c(8.55, 47.38), Self.c(8.56, 47.38)]),
            stroke: .red,
            band: band,
            order: order
        )
        change(&s)
        return s
    }

    /// The markers that have a view on the map.
    private var markers: Set<String> {
        Set(layer.surface.markers.values.filter { $0.view?.superview === host.view.board && $0.view?.isHidden == false }
            .map(\.marker.id))
    }
    /// The shapes as the style has them, the lowest first; those over the names after "|".
    private func drawn(_ surfaces: [MapSurface]) -> [String] {
        let all = surfaces.flatMap(\.shapes.values)
        return (host.view.map.style?.layers ?? []).compactMap { l in
            l.identifier == MapStyle.shapes ? "|" : all.first { $0.layers.first?.identifier == l.identifier }?.shape.id
        }
    }

    @Test func aMoveAskedForBeforeTheMapIsThereIsMadeThen() async {
        #expect(await until { layer.settled > 0 })
        #expect(abs(model.center.latitude - Self.hb.latitude) < 1e-4 && abs(
            model.center.longitude - Self.hb.longitude
        ) <
            1e-4)
        #expect(abs(model.zoom - 15) < 0.05)
    }

    @Test func aMapNobodySeesSleepsAndIsThereAtOnceAgain() async {
        let world = World("one")
        host.world = world
        host.dozes = .milliseconds(20)
        #expect(!model.isAsleep)
        model.isAway = true
        #expect(!host.view.map.isHidden, "what comes over it still slides in")
        #expect(await until { host.view.map.isHidden && model.isAsleep })
        layer.surface.setMarkers([marker("a")])
        layer.surface.setMarkers([marker("a", Self.c(8.541, 47.378))], moving: 1)
        #expect(layer.surface.markers["a"]?.seenAt.longitude == 8.541, "nothing glides on it")
        model.isAway = false
        #expect(!host.view.map.isHidden && !model.isAsleep)
        #expect(world.sleeps == [true, false], "and the world in 3D with it")
    }

    /// Left before all of its picture had come, it goes on behind the other page until that is there: opened again, nothing is missing.
    @Test func aMapSleepsOnceItsWorldIsWhole() async {
        let world = World("one"), map = host.view.map, model = model
        // (asked for the fifth time it is there; until then the map has to be awake)
        var wasAwake = true
        world.whenAsked = { n in
            wasAwake = wasAwake && !model.isAsleep && !map.isHidden
            world.whole = n >= 5
        }
        world.whole = false
        host.world = world
        host.isDrawn = true
        model.in3D = true
        host.dozes = .milliseconds(20)
        model.isAway = true
        #expect(world.behinds == [true])
        #expect(await until { model.isAsleep && map.isHidden })
        #expect(wasAwake && world.asks == 6)
        model.isAway = false
        #expect(world.behinds == [true, false] && world.sleeps == [true, false])
    }

    /// Without a network it never is: the map sleeps all the same.
    @Test func aWorldThatIsNeverWholeDoesNotKeepTheMapAwake() async {
        let world = World("one")
        world.whole = false
        host.world = world
        host.isDrawn = true
        model.in3D = true
        host.dozes = .milliseconds(8)
        model.isAway = true
        #expect(await until { model.isAsleep && host.view.map.isHidden })
        #expect(world.asks == 29, "it was waited for")
    }

    /// The first position there is comes late in that time: its picture has all of it anew.
    @Test func aNewPlaceIsWaitedForAnew() async {
        let world = World("one"), host = host
        world.whole = false
        world.whenAsked = { n in if n == 20 { Task { host.open(at: Self.c(7.44, 46.95)); host.isDrawn = true } } }
        host.world = world
        host.isDrawn = true
        model.in3D = true
        host.dozes = .milliseconds(20)
        model.isAway = true
        #expect(await until { model.isAsleep })
        #expect(world.asks > 40)
    }

    /// Who is followed walks on while another page is on show: the map stands still behind it, and goes to them as it is opened.
    @Test func aFollowedMapStandsStillBehindAnotherPage() async {
        #expect(await until { layer.settled > 0 })
        model.located(Self.hb)
        model.follow = .location
        #expect(await until { host.isAtRest })
        host.dozes = .seconds(60)
        model.isAway = true
        let there = Self.c(8.5450, 47.3790), was = host.frame.center
        model.located(there)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!model.isAsleep && host.isAtRest && abs(host.frame.center.longitude - was.longitude) < 1e-6)
        model.isAway = false
        #expect(await until {
            let p = host.view
                .point(for: there); return abs(p.y - host.freeRect.midY) < 2 && abs(p.x - host.freeRect.midX) < 2
        })
    }

    /// Holds a map's model as the last one, and lets it go here or on another thread, while this one waits.
    private nonisolated final class Last: @unchecked Sendable {
        var model: MapModel?
        func letGo(elsewhere: Bool) {
            guard elsewhere else { model = nil; return }
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread { self.model = nil; done.signal() }
            done.wait()
        }
    }

    /// The map's model goes while the map waits to fall asleep, and right after all was asked for that comes a little later: signs and names, the credit's new place, the traveller's dot.
    /// Nothing asks it any more. Goes it on another thread, as with a test that ends, the map is only told once all that waits on this one has had its turn.
    @Test(arguments: [false, true]) func aMapWhoseModelHasGoneEndsQuietly(elsewhere: Bool) async throws {
        UserDefaults(suiteName: "map-host-tests-gone")!.removePersistentDomain(forName: "map-host-tests-gone")
        weak var gone: MapModel?
        let last = Last(), layer = Layer(), screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        last.model = MapModel(defaults: UserDefaults(suiteName: "map-host-tests-gone")!)
        gone = last.model
        let host = try #require(last.model?.hostView())
        host.dozes = .milliseconds(20)
        host.view.frame = screen.bounds
        last.model?.add(layer)
        last.model?.showsUser = true
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        #expect(await until { layer.settled > 0 } && host.isReady)
        layer.surface.setMarkers([
            marker("one") { $0.name = "Zürich HB" },
            marker("two", Self.c(8.5412, 47.3779)) { $0.name = "Central" }
        ])
        last.model?.located(Self.c(8.5405, 47.3780), accuracy: 40)
        last.model?.insets.bottom = 200
        last.model?.covered = 320
        last.model?.isAway = true
        last.letGo(elsewhere: elsewhere)
        #expect(gone == nil && !host.isReady)
        // (what is told to it now comes too late as well)
        host.insetsChanged()
        host.placeCredit()
        host.travellerChanged()
        host.followChanged()
        host.optionsChanged()
        layer.surface.setMarkers([marker("one") { $0.name = "Bern" }])
        try await Task.sleep(for: .milliseconds(600))
        #expect(!host.isReady && !host.view.map.isHidden, "it fell asleep after its model had gone")
        #expect(layer.surface.isCovered == false)
    }

    /// The app starts on Now, and the map may be laid out before anybody says so.
    @Test func theMapKnowsFromTheStartThatItIsNotOnShow() {
        let app = AppModel(kante: KanteClient(baseURL: nil))
        #expect(app.page == .now && app.map.away == .page)
    }

    /// A start of the app on another page: a map that was looked at the last time, or never.
    private struct Start {
        let model: MapModel, host: MapHost, screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874)),
            defaults: UserDefaults
        var ahead: WorldAhead { WorldAhead.last(in: defaults) }
        /// - Parameter fell: the app went over the world being made the last time
        init(
            _ name: String,
            used: Bool = false,
            fell: Bool = false,
            dozes: Duration = .milliseconds(20),
            _ away: MapModel.Away = .page,
            make: @escaping () -> World
        ) {
            defaults = UserDefaults(suiteName: "map-host-tests-\(name)")!
            defaults.removePersistentDomain(forName: "map-host-tests-\(name)")
            if used || fell {
                var a = WorldAhead()
                a.start(build: WorldDiary.app)
                if used { _ = a.looked() }
                if fell { _ = a.making(true) }
                a.keep(in: defaults)
            }
            model = MapModel(defaults: defaults)
            model.in3D = true
            model.away = away
            host = model.hostView()
            host.dozes = dozes
            host.makes = { _ in make() }
            host.isActive = { true }
            host.view.frame = screen.bounds
            screen.addSubview(host.view)
            screen.layoutIfNeeded()
            host.isDrawn = true
        }
    }

    /// The app starts on Now: the world is made behind it, and the mark is set for just as long.
    @Test func theWorldIsMadeBehindAnotherPage() async {
        let world = World("ahead")
        world.whole = false
        // (long enough awake for all that is looked at here)
        var wasMarked = false
        let s = Start("ahead", dozes: .seconds(1)) {
            wasMarked = WorldAhead.last(in: UserDefaults(suiteName: "map-host-tests-ahead")!).isMaking; return world
        }
        #expect(s.host.world == nil, "not in the way of the first picture")
        #expect(s.host.view.map.preferredFramesPerSecond == .lowPower)
        #expect(await until { s.host.world != nil })
        #expect(wasMarked, "before anything of it is there: the app may go over just that")
        #expect(s.ahead.isMaking && s.ahead.starts == 1 && !s.model.wasLookedAt)
        s.host.leavesFront()
        #expect(!s.ahead.isMaking, "from here on it may be ended by hand")
        s.host.cameBack()
        #expect(s.ahead.isMaking)
        world.whole = true
        #expect(await until { s.model.isAsleep && s.host.view.map.isHidden })
        #expect(!s.ahead.isMaking)
        s.model.isAway = false
        #expect(s.host.world === world && s.model.wasLookedAt && s.ahead.starts == 0)
        // Left half made it is made behind the other page again.
        world.whole = false
        s.model.isAway = true
        #expect(s.ahead.isMaking)
    }

    /// The start after one the app did not outlive leaves it. That the map falls asleep in it all the same says nothing: the count stays.
    @Test func theStartThatLeavesItForgetsNothing() async {
        var made = 0
        let s = Start("fell", fell: true) { made += 1; return World("w") }
        #expect(await until { s.model.isAsleep && s.ahead.falls > 0 })
        try? await Task.sleep(for: .milliseconds(600))
        #expect(s.ahead.falls == 1 && made == 0)
        // One that comes to its end behind the page is another thing.
        let t = Start("made", fell: false) { World("w") }
        #expect(await until { t.model.isAsleep && t.host.world != nil && !t.ahead.isMaking })
        #expect(t.ahead.falls == 0)
    }

    /// Short of memory, with nobody who has looked at the map: the world goes at once, and does not come back by itself.
    @Test func aMapNobodyLookedAtGivesItsMemoryBack() async {
        var made = 0
        let s = Start("memory", used: true) { made += 1; let w = World("w\(made)"); w.whole = false; return w }
        #expect(await until { s.host.world != nil })
        let first = s.host.world as? World
        s.host.shortOfMemory()
        #expect(first?.sleeps.last == true, "nothing is fetched for it any more")
        #expect(s.host.world == nil && s.model.isAsleep && s.host.view.map.isHidden && !s.ahead.isMaking)
        s.host.cameBack()
        try? await Task.sleep(for: .milliseconds(600))
        #expect(s.host.world == nil && made == 1)
        s.model.isAway = false
        #expect(s.host.world != nil && !s.host.view.map.isHidden, "but it does for who opens the map")
        // Now it was looked at: it only gives back what is not in the picture, and sleeps.
        s.model.isAway = true
        s.host.shortOfMemory()
        let world = s.host.world as? World
        #expect(world?.sleeps.last == true && s.model.isAsleep && made == 2)
    }

    /// The app goes to the background from another page. On the way back the world is made again for who uses the map, and only for them; and only when it had not been done yet.
    @Test(arguments: [true, false]) func anAppInTheBackgroundKeepsNoWorldNobodySaw(used: Bool) async {
        var made = 0
        let s = Start("background-\(used)", used: used, dozes: .seconds(60)) { made += 1; return World("w\(made)") }
        #expect(await until { s.host.world != nil })
        let first = s.host.world as? World
        s.host.wentBehind()
        #expect(s.host.world == nil && first?.sleeps.last == true, "nothing is fetched for it any more")
        s.host.dozes = .milliseconds(20)
        s.host.cameBack()
        if used { #expect(await until { s.host.world != nil }) } else { try? await Task.sleep(for: .milliseconds(600)) }
        #expect((s.host.world != nil) == used && made == (used ? 2 : 1))
        // It was there, and nobody came to look: not once more at each return. (`isAsleep` stays while the map is woken for a picture.)
        #expect(await until { s.host.view.map.isHidden && !s.ahead.isMaking })
        s.host.wentBehind()
        s.host.cameBack()
        try? await Task.sleep(for: .milliseconds(600))
        #expect(s.host.world == nil && made == (used ? 2 : 1))
        s.model.isAway = false
        s.model.isAway = true
        let world = s.host.world
        s.host.wentBehind()
        #expect(world != nil && s.host.world === world, "somebody has looked at it")
    }

    /// A followed trip keeps the app going in the pocket, and iOS ends the biggest of such apps first: after a while all of 3D goes, or at once where memory is short, and is there again on the way back.
    @Test(arguments: [true, false]) func aFollowedTripInThePocketKeepsNo3D(isShort: Bool) async {
        var made = 0
        let s = Start("pocket-\(isShort)", dozes: .seconds(60)) { made += 1; return World("p\(made)") }
        s.model.isAway = false
        #expect(await until { s.host.world != nil })
        // Nothing goes on in the background: iOS stops the app, and it is to be as it was.
        s.host.keeps3D = 0.05
        var goesOn = false
        s.model.goesOnUnseen = { goesOn }
        s.host.wentBehind()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(s.host.world != nil && made == 1)
        s.host.cameBack()
        // A trip is. (Nobody has the camera: a pan has taken it from them.)
        goesOn = true
        // A short look at something else.
        s.host.keeps3D = 60
        let first = s.host.world as? World
        s.host.wentBehind()
        s.host.cameBack()
        #expect(s.host.world === first && made == 1)
        if isShort { s.host.wentBehind(); s.host.shortOfMemory() } else {
            // iOS had stopped the app, and the wait ends late: maybe somebody opens it. Nobody does: the next one counts.
            (s.host.keeps3D, s.host.lates) = (0.05, -1)
            s.host.wentBehind()
            try? await Task.sleep(for: .milliseconds(300))
            #expect(s.host.world === first)
            s.host.lates = 5
        }
        #expect(await until { s.host.world == nil })
        #expect(
            first?.sleeps.last == true && s.host.showsFlat && s.model.in3D,
            "what it was fetching ends, and the flat map is seen until the next one is there"
        )
        s.host.cameBack()
        #expect(s.host.world != nil && made == 2)
    }

    /// The same with another page in front of the map: that is where most trips end up in the pocket.
    @Test(arguments: [true, false]) func norBehindAnotherPage(isShort: Bool) async {
        let s = Start("pocket-page-\(isShort)", dozes: .seconds(60)) { World("p") }
        s.model.isAway = false
        #expect(await until { s.host.world != nil })
        s.model.isAway = true
        #expect(s.host.world != nil)
        s.model.goesOnUnseen = { true }
        s.host.keeps3D = isShort ? 60 : 0.05
        s.host.wentBehind()
        if isShort { s.host.shortOfMemory() }
        #expect(await until { s.host.world == nil })
        s.host.cameBack()
        s.model.isAway = false
        #expect(await until { s.host.world != nil })
    }

    /// The real one, over a map that is open, with the phone in the pocket: whoever wants one, the map, the vehicles, the names or a part of the world, no frame is asked for.
    @Test func theWorldAsksForNoFrameInTheBackground() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let world = try #require(WorldMap(host, device: device)), traffic = Self.train()
        world.renderer.blend = 1
        var signs = 0.0
        func all() async -> [Int] {
            let steps: [() -> Void] = [
                { world.shapesChanged() }, { world.behind(false) }, { world.asleep(false) },
                { world.themeChanged(MapTheme(
                    dark: true,
                    satellite: false,
                    textScale: 1,
                    strong: false
                )) },
                { world.drive(traffic, now: true) }, { signs += 1; world.laidOut(
                    [WorldSign(at: Self.hb, area: CGRect(x: 0, y: 0, width: signs, height: 9))],
                    reserved: []
                ) },
            ]
            var asked = steps.map { let was = world.asks; $0(); return world.asks - was }
            // (a part of the world is heard a moment later, and perhaps one whose programs have just been made with it)
            let was = world.asks
            world.renderer.wantsFrame()
            await withCheckedContinuation { go in DispatchQueue.main.async { go.resume() } }
            asked.append(min(1, world.asks - was))
            return asked
        }
        #expect(await all() == [1, 1, 1, 1, 1, 1, 1])
        model.isBehind = true
        #expect(await all() == [0, 0, 0, 0, 0, 0, 0])
        model.isBehind = false
        #expect(await all() == [1, 1, 1, 1, 1, 1, 1])
    }
    /// The ski map's lifts are known by their ropes, and which of them are closed: of two on one rope an open one counts, a line without a rope is none, and with the ski map they go.
    @Test func theWorldKnowsWhichLiftsAreClosed() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        await CablewayRopes.shared.load()
        let world = try #require(WorldMap(host, device: device)), index = try #require(CablewayRopes.shared.index)
        func way(_ i: Int) -> [CLLocationCoordinate2D] {
            index.ropes[i].map { r in
                r.spots.map { r.frame.place($0.p) }
            } ?? []
        }
        let all = Array(index.ropes.indices.lazy
            .filter {
                index.file.lines[$0].kind == .gondola && index.line(along: way($0)) == $0 && index
                    .line(along: way($0).reversed()) == $0
            }.prefix(3))
        #expect(all.count == 3)
        func shape(_ id: String, _ ways: [[CLLocationCoordinate2D]], isClosed: Bool) -> MapShape {
            MapShape(
                id: id,
                geometry: .lines(ways),
                stroke: .gray,
                width: .init([(10, 1), (15, 2)]),
                band: .lines,
                on: .rope,
                isClosed: isClosed,
                order: 1
            )
        }
        layer.surface.setShapes([
            shape("open", [way(all[1]).reversed(), way(all[2]), [Self.hb, Self.c(8.55, 47.38)]], isClosed: false),
            shape("shut", [way(all[0]), way(all[1])], isClosed: true)
        ])
        // (asked for again each time: another map of another test may have had its say)
        #expect(
            await until { world.shapesChanged(); return CablewayRopes.shared.lifts == [
                all[0]: true,
                all[1]: false,
                all[2]: false
            ] },
            "\(all) \(CablewayRopes.shared.lifts)"
        )
        layer.surface.setShapes([])
        #expect(await until { world.shapesChanged(); return CablewayRopes.shared.lifts.isEmpty })
    }
    /// A lift that is on the ski map and on the bikes', both shown: closed on the one it is on the other too, pale from afar and its ropes from near. While nothing is known,
    /// and for a lift that only the bikes' map has, it is as open as ever.
    @Test func theBikeMapsLiftsAreClosedWithTheSkiMaps() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        await CablewayRopes.shared.load()
        let world = try #require(WorldMap(host, device: device)), index = try #require(CablewayRopes.shared.index)
        func way(_ i: Int) -> [CLLocationCoordinate2D] {
            index.ropes[i].map { r in
                r.spots.map { r.frame.place($0.p) }
            } ?? []
        }
        let two = Array(index.ropes.indices.lazy
            .filter { index.file.lines[$0].kind == .gondola && index.line(along: way($0)) == $0 }.prefix(2))
        #expect(two.count == 2)
        let ways = two.map { way($0).map { [$0.longitude, $0.latitude] } }, all = ways.joined(),
            lons = all.map { $0[0] }, lats = all.map { $0[1] }
        let box = [lons.min()! - 0.01, lats.min()! - 0.01, lons.max()! + 0.01, lats.max()! + 0.01]
        func json(_ o: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: o)
        }
        func lift(_ n: Int) -> [String: Any] {
            ["n": ["Furi", "Riffelberg"][n], "k": "gondola", "c": ways[n]]
        }
        let files = [
            "ski/areas.json": try json([["id": "snow", "n": "Snow", "b": box]]),
            "ski/maps.json": try json([String: String]()),
            "ski/snow.json": try json([
                "n": "Snow",
                "b": box,
                "places": [Any](),
                "lifts": [lift(0)],
                "pistes": [Any]()
            ] as [String: Any]),
            "mtb/areas.json": try json([["id": "trails", "n": "Trails", "b": box]]),
            "mtb/trails.json": try json([
                "n": "Trails",
                "b": box,
                "places": [Any](),
                "lifts": [lift(1), lift(0)],
                "trails": [Any]()
            ] as [String: Any]),
        ]
        let now = Date(), said = [
            "index.json": try json(["resorts": [[
                "id": "r1",
                "country": "ch",
                "location": ["lat": (box[1] + box[3]) / 2, "lon": (box[0] + box[2]) / 2]
            ] as [String: Any]]]),
            "r1.json": try json(["details": "details/report.json"]),
            "report.json": try json([
                "updated_at": now.ISO8601Format(),
                "lifts": [["name": "Furi", "type": "gondola", "status": "closed"]]
            ] as [String: Any]),
        ]
        let name = "map-host-tests-lifts", defaults = try #require(UserDefaults(suiteName: name)),
            folder = FileManager.default.temporaryDirectory.appending(path: name)
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: folder) }
        let states = LiftStates(defaults: defaults, now: { now }) { url in
            guard let a = said[url.lastPathComponent] else { throw URLError(.badServerResponse) }
            return a
        }
        func store(_ sport: Sport) -> SportStore {
            SportStore(
                sport,
                recorder: SportRecorder(sport, defaults: defaults, folder: folder),
                lifts: states,
                files: SiteFiles { files[$0] },
                now: { now },
                you: { nil }
            )
        }
        let app = AppModel(kante: KanteClient(baseURL: nil)), ski = store(.ski), bike = store(.mtb)
        model.add(SportMapLayer(app: app, store: ski))
        model.add(SportMapLayer(app: app, store: bike, ski: ski))
        let bikes = try #require(host.surfaces.last)
        for s in [ski, bike] {
            s.setOn(true)
            await s.ready()
            s.show(SportBox(box[0], box[1], box[2], box[3]), zoom: 12)
        }
        /// What the bikes' map draws from afar, a lift to its paleness, and what the world is told of the ropes.
        func pale() -> [Int: Double] {
            var out: [Int: Double] = [:]
            for s in bikes.shapes.values.map(\.shape) where s.on == .rope {
                guard case .lines(let lines) = s.geometry, s.isClosed == (s.alpha < 1) else { continue }
                for l in lines { if let n = two.firstIndex(where: { index.line(along: l) == $0 }) { out[n] = s.alpha } }
            }
            return out
        }
        func near() -> [Int: Bool] {
            world.shapesChanged(); return CablewayRopes.shared.lifts
        }
        #expect(
            await until { pale() == [0: 1, 1: 1] && near() == [two[0]: false, two[1]: false] },
            "nothing is known: \(pale()) \(near())"
        )
        ski.setLiftStates(true)
        #expect(
            await until { pale() == [0: 0.3, 1: 1] && near() == [two[0]: true, two[1]: false] },
            "closed on the ski map: \(pale()) \(near())"
        )
        ski.setOn(false)
        #expect(
            await until { pale() == [0: 1, 1: 1] && near() == [two[0]: false, two[1]: false] },
            "the ski map is off: \(pale()) \(near())"
        )
    }
    private static func train() -> Traffic {
        let t = Traffic()
        t.begin(round: hb)
        t.add([Traffic.Coach(height: 4)])
        return t
    }

    /// Behind another page the world asks for the frames of its first picture, and what drives asks for none.
    @Test func behindAnotherPageTheVehiclesAskForNoFrame() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let world = try #require(WorldMap(host, device: device)), traffic = Self.train()
        world.renderer.blend = 1
        func asked(_ step: () -> Void) -> Int {
            let was = world.asks; step(); return world.asks - was
        }
        #expect(asked { world.drive(traffic, now: true) } == 1)
        model.isCovered = true
        world.behind(true)
        #expect(await until { asked { world.drive(traffic, now: true) } == 0 })
        let was = world.asks
        world.renderer.wantsFrame()
        #expect(await until { world.asks > was })
        #expect(asked { world.drive(traffic, now: true) } == 0)
    }

    /// The phone is locked while the map is drawn behind another page (a followed trip may keep the app going): that ends at once, a place that comes then draws nothing
    /// either, and it goes on once the app is back.
    @Test func nothingIsDrawnInTheBackground() async {
        let world = World("pocket") // (not "background": the map has a layer of that name)
        world.whole = false
        let s = Start("background-ends", dozes: .seconds(60)) { world }, map = s.host.view.map
        #expect(await until { s.host.world != nil })
        s.model.isAway = false
        s.model.isAway = true
        #expect(!map.isHidden && world.behinds.last == true)
        s.host.leavesFront()
        s.host.wentBehind()
        #expect(map.isHidden && world.sleeps.last == true && !s.model.isAsleep)
        let told = world.behinds.count
        s.host.open(at: Self.c(7.44, 46.95))
        #expect(map.isHidden && world.behinds.count == told)
        (s.host.dozes, s.host.isDrawn, world.whole) = (.milliseconds(20), true, true)
        s.host.cameBack()
        #expect(!map.isHidden && world.behinds.last == true)
        #expect(await until { s.model.isAsleep && map.isHidden })
        // On show it stays as it is: iOS takes the app's picture for the switcher.
        s.model.isAway = false
        s.host.wentBehind()
        #expect(!map.isHidden)
    }

    /// Only with the app in front is anything begun: it may be on its way to the background.
    @Test func nothingIsMadeWhileTheAppIsNotInFront() async {
        let s = Start("inactive") { World("inactive") }
        s.host.isActive = { false }
        try? await Task.sleep(for: .milliseconds(600))
        #expect(s.host.world == nil && s.ahead.starts == 0)
        s.host.isActive = { true }
        s.host.cameBack()
        #expect(await until { s.host.world != nil })
    }

    /// The camera, a station in 3D and a piste map need the phone for themselves: what is missing on the map is not waited for, nor is anything made.
    @Test func underTheCameraTheMapSleepsWithWhatItHas() async {
        let world = World("under")
        world.whole = false
        let s = Start("under") { world }
        #expect(await until { s.host.world != nil })
        s.model.away = .under
        #expect(await until { s.model.isAsleep })
        world.asks = 0
        s.model.away = .no
        s.model.away = .under
        #expect(await until { s.model.isAsleep })
        #expect(world.asks == 0)
        let other = Start("under-first", .under) { World("never") }
        try? await Task.sleep(for: .milliseconds(600))
        #expect(other.host.world == nil)
        other.model.away = .page
        #expect(await until { other.host.world != nil })
    }

    /// As long as it draws behind another page the map is in the screen's picture (`RootView`): MapLibre would wait a second for each of its own
    /// pictures there. Not when it sleeps, in front, under what covers the whole screen, or in the background.
    @Test func behindAPageItIsInTheScreensPictureWhileItDraws() async {
        let world = World("drawn-behind")
        world.whole = false
        let s = Start("drawn-behind", dozes: .milliseconds(400)) { world }
        #expect(await until { s.host.world != nil })
        #expect(s.model.isDrawnBehind && !s.host.view.map.isHidden)
        s.host.wentBehind()
        #expect(!s.model.isDrawnBehind && s.host.view.map.isHidden)
        s.host.cameBack()
        #expect(s.model.isDrawnBehind && !s.host.view.map.isHidden)
        world.whole = true
        #expect(await until { s.model.isAsleep })
        #expect(!s.model.isDrawnBehind && s.host.view.map.isHidden)
        s.model.away = .no
        #expect(!s.model.isDrawnBehind && !s.host.view.map.isHidden)
        s.model.away = .page
        #expect(s.model.isDrawnBehind && !s.host.view.map.isHidden)
        s.model.away = .under
        #expect(!s.model.isDrawnBehind)
    }

    /// While the page in front is scrolled (UIKit's run loop says so) the map behind it draws nothing, and goes on after that.
    @Test func theMapBehindAScrolledPageStandsStill() async {
        let world = World("scroll")
        world.whole = false
        let s = Start("scroll", dozes: .seconds(60)) { world }
        #expect(await until { s.host.world != nil })
        // (as when a finger drags a list)
        func drag() -> Bool {
            final class Look { var wasHidden: Bool? }
            let look = Look(), map = s.host.view.map
            RunLoop.main.add(Timer(timeInterval: 0.001, repeats: false) { _ in
                MainActor.assumeIsolated { look.wasHidden = map.isHidden }
                CFRunLoopStop(CFRunLoopGetMain())
            }, forMode: .tracking)
            while look.wasHidden == nil { RunLoop.main.run(mode: .tracking, before: Date().addingTimeInterval(1)) }
            return look.wasHidden == true
        }
        let shown = s.model.isDrawnBehind
        #expect(drag())
        #expect(!s.model.isAsleep)
        #expect(shown && s.model.isDrawnBehind, "it only pauses")
        #expect(await until { !s.host.view.map.isHidden } && !s.model.isAsleep)
        s.model.isAway = false
        #expect(!drag(), "the map itself is not a page behind")
    }

    /// What looks at the ground lies over all of it, and under the first of the layers' shapes.
    @Test func theLookAtTheGroundLiesUnderTheShapes() async throws {
        #expect(await until { !drawn([]).isEmpty })
        layer.surface.setShapes([line("way", .journey)])
        let way = try #require(layer.surface.shapes["way"]?.layers.first?.identifier), world = World("one")
        world.sight = MLNBackgroundStyleLayer(identifier: "one-sight")
        host.world = world
        let all = (host.view.map.style?.layers ?? []).map(\.identifier),
            at = try #require(all.firstIndex(of: "one-sight")), first = try #require(all.firstIndex(of: way))
        #expect(at < first)
        // (the world over that, and under the flat map's names)
        let one = try #require(all.firstIndex(of: "one"))
        #expect(one > first && all[(one + 1)...].count > 5 && one > all.firstIndex(of: MapStyle.shapes) ?? all.count)
        #expect(host.view.map.style?.layers.enumerated()
            .allSatisfy { ($0.element is MLNSymbolStyleLayer) == ($0.offset > one) } == true)
        #expect(at < (all.firstIndex(of: MapStyle.shapes) ?? all.count))
        host.world = nil
        #expect(host.view.map.style?.layers.contains { $0.identifier == "one-sight" } == false)
    }

    /// A tilted map that jumps tells the world: the land there may be a thousand metres higher, and the place would not be in the middle.
    @Test func theWorldKnowsOfAJump() async throws {
        #expect(await until { layer.settled > 0 })
        let world = World("one"), there = Self.c(9.6757, 46.6808)
        host.world = world
        model.setCamera(center: there, zoom: 16, pitch: 0, duration: 0)
        #expect(world.flights.isEmpty)
        model.setCamera(center: there, zoom: 16, pitch: 45, duration: 0)
        let f = try #require(world.flights.last)
        #expect(world.flights.count == 1 && f.takes == 0 && f.to.latitude == there.latitude)
    }

    @Test func aShortLookElsewhereDoesNotPutTheMapToSleep() async {
        host.dozes = .milliseconds(200)
        model.isAway = true
        try? await Task.sleep(for: .milliseconds(20))
        model.isAway = false
        try? await Task.sleep(for: .seconds(2))
        #expect(!host.view.map.isHidden && !model.isAsleep)
    }

    @Test func onlyWhatChangedIsChanged() async {
        layer.surface.setMarkers([marker("a"), marker("b"), marker("c")])
        let a = layer.surface.markers["a"], b = layer.surface.markers["b"]
        layer.surface.setMarkers([marker("a"), marker("b", Self.c(8.5403, 47.378)) { $0.selected = true }, marker("d")])
        #expect(layer.surface.markers["a"] === a && layer.surface.markers["b"] === b)
        #expect(b?.coordinate.longitude == 8.5403 && b?.marker.selected == true)
        #expect(await until { markers == ["a", "b", "d"] })
        #expect(abs((a?.view?.center.x ?? 0) - host.view.point(for: Self.hb).x) < 0.1)
        // far off the screen it needs no view
        layer.surface.moveMarkers(["a": Self.c(8.7, 47.3), "nobody": Self.hb])
        #expect(a?.coordinate.longitude == 8.7 && a?.marker.coordinate.latitude == 47.3 && markers == ["b", "d"])
        model.remove(layer)
        #expect(layer.surface.markers.isEmpty)
        #expect(await until { host.view.board.subviews.isEmpty })
    }

    @Test func whatOnlyTurnsIsOnlyTurned() async throws {
        #expect(await until { layer.settled > 0 })
        layer.surface.setMarkers([marker("cone") { $0.rotation = 10 }])
        let cone = try #require(layer.surface.markers["cone"])
        #expect(await until { cone.view != nil })
        layer.surface.setMarkers([marker("cone") { $0.rotation = 100 }])
        let icon = try #require(cone.view?.subviews.last)
        #expect(cone.marker.rotation == 100 && abs(atan2(icon.transform.b, icon.transform.a) - 100 * .pi / 180) < 0.001)
    }

    @Test func markersGlide() async throws {
        layer.surface.setMarkers([marker("a")])
        let a = try #require(layer.surface.markers["a"]), to = Self.c(8.5410, 47.3779)
        layer.surface.setMarkers([marker("a", to)], moving: 0.3)
        #expect(a.coordinate.longitude == to.longitude && a.seenAt.longitude < to.longitude)
        #expect(await until {
            a.seenAt.longitude == to.longitude && abs((a.view?.center.x ?? 0) - host.view.point(for: to).x) < 0.1
        })
    }

    @Test func shapesLieInTheOrderOfTheirBands() async {
        #expect(await until { !drawn([]).isEmpty }) // (the style)
        let other = Layer()
        model.add(other)
        layer.surface.setShapes([line("ride", .journey, order: 2), line("edge", .journey, order: 1)])
        other.surface.setShapes([
            line("trail", .lines),
            line("name", .lines) { $0.aboveLabels = true },
            line("area", .areas)
        ])
        let both = [layer.surface!, other.surface!]
        #expect(drawn(both) == ["area", "trail", "edge", "ride", "|", "name"])
        // another way for the same line
        let was = layer.surface.shapes["edge"]
        layer.surface.setShapes([
            line("ride", .journey, order: 2),
            line("edge", .journey, order: 1) { $0.geometry = .line([Self.hb, Self.c(8.6, 47.4)]) }
        ])
        #expect(layer.surface.shapes["edge"] === was && drawn(both) == ["area", "trail", "edge", "ride", "|", "name"])
        // another height
        layer.surface.setShapes([line("ride", .journey, order: 2), line("edge", .journey, order: 3)])
        #expect(drawn(both) == ["area", "trail", "ride", "edge", "|", "name"])
        // another ground has them all again
        model.style = .satellite
        #expect(await until { drawn(both) == ["area", "trail", "ride", "edge", "|", "name"] })
        model.style = .standard
        #expect(await until { drawn(both) == ["area", "trail", "ride", "edge", "|", "name"] })
        model.remove(other)
        #expect(drawn(both) == ["ride", "edge", "|"])
    }

    /// A world that draws nothing.
    final class World: MapWorld {
        let identifier: String, highestPitch: Double
        init(_ name: String, most: Double = MapZoom.pitch) {
            (identifier, highestPitch) = (name, most)
        }
        func layer() -> MLNStyleLayer {
            MLNBackgroundStyleLayer(identifier: identifier)
        }
        var landVersion = 0, sea: Double?, looks = 0, blend = 1.0
        /// How high above the sea the map's plane lies, as in the app: at the land in the middle of the picture.
        var plane = 0.0
        /// How high the land is at a place, where it is not the same all over.
        var slope: ((CLLocationCoordinate2D) -> Double)?
        /// Whether a walk's start goes uphill, where that is known, and how often it was asked.
        var hill: WalkCues.Hill?, knowsHill = false, hillAsks = 0
        func hill(of way: WalkParts) -> Task<WalkCues.Hill?, Never>? {
            hillAsks += 1; return knowsHill ? Task { [
                hill
            ] in
                hill
            } : nil
        }
        func land(at c: CLLocationCoordinate2D) -> Double? {
            looks += 1; return slope?(c) ?? sea
        }
        func up(_ sea: Double) -> Double {
            (sea - plane) * blend
        }
        var isSeen: Bool { blend > 0 }
        /// How far the level that is looked at is open.
        var pit = 0.0
        func opened(_: String, _: Int) -> Double {
            pit
        }
        var drives = 0.0, takes = false, driven: (coaches: [Traffic.Coach], vehicles: Int, zero: LocalFrame)?
        func drive(_ t: Traffic, now: Bool) {
            driven = (t.coaches, t.vehicles.count, t.zero); drove()
        }
        var drove: () -> Void = {}
        /// What the ways' heights are, when they are known, and the metres that were asked for.
        var ways: WayHeights?, asked: [Double] = [], isMaking = false
        func awaits(_: RideWay, near _: Double) -> Bool {
            isMaking
        }
        func heights(of ride: RideWay,
                     near metres: Double) -> RideHeights?
        {
            asked.append(metres); return hangs?(ride) ?? ways.map { RideHeights(
                ride,
                now: $0
            ) }
        }
        /// Those of what hangs on a rope, and where that is only a mark.
        var hangs: ((RideWay) -> RideHeights?)?, marks: ((CLLocationCoordinate2D, SIMD2<Double>) -> Double?)?
        var land: (CLLocationCoordinate2D) -> Bool = { _ in false }
        func isHidden(_ c: CLLocationCoordinate2D, above: Double) -> Bool {
            land(c)
        }
        var labels: [CGRect] = [], signs: [WorldSign] = [], reserved: [CGRect] = []
        func laidOut(_ s: [WorldSign], reserved r: [CGRect]) {
            (signs, reserved) = (s, r); heard()
        }
        var heard: () -> Void = {}
        func place(under p: CGPoint) -> CLLocationCoordinate2D? {
            nil
        }
        func rest() -> (center: CLLocationCoordinate2D, zoom: Double)? {
            nil
        }
        var flights: [(to: CLLocationCoordinate2D, takes: Double)] = [], sleeps: [Bool] = []
        func fly(to c: CLLocationCoordinate2D, takes: Double, evenly: Bool) {
            flights.append((c, takes)); isEven = evenly
        }
        /// The last flight was one that follows something, which stands where it goes.
        var isEven = false
        func asleep(_ now: Bool) {
            sleeps.append(now)
        }
        /// What the camera goes along with, and how far it has to go back.
        var leads: [WorldLead] = [], mountain = 0.0
        func goAlong(with l: WorldLead) {
            if leads.last != l { leads.append(l) }
        }
        /// Rails under the land, where a tunnel is asked for.
        var rails: Double?
        func stand(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode,
                   under: Bool) -> (sea: Double, before: Float)?
        {
            marks?(c, toward).map { ($0, 0) } ?? (under ? rails : nil).map { ($0, 1) } ?? land(at: c).map { ($0, 1) }
        }
        func away(from shot: MapShot,
                  pace: SIMD2<Double>) -> Double
        {
            mountains?(shot, leads.last ?? .none) ?? mountain
        }
        /// The same, by where the camera is to be and how high that stands which it follows.
        var mountains: ((MapShot, WorldLead) -> Double)?
        var whole = true, asks = 0, whenAsked: (Int) -> Void = { _ in }, behinds: [Bool] = []
        var isWhole: Bool { asks += 1; whenAsked(asks); return whole }
        var isBare = false
        func behind(_ now: Bool) {
            behinds.append(now)
        }
        /// Made anew for each style, as the real one, unless the test brings its own.
        var sight: MLNStyleLayer?, hasSight = false
        func ground() -> MLNStyleLayer? {
            sight ??
                (hasSight ? MLNBackgroundStyleLayer(identifier: identifier + "-sight") : nil)
        }
        func stop() {}
        func themeChanged(_ t: MapTheme) {}
        var shapes = 0
        func shapesChanged() {
            shapes += 1
        }
    }

    /// The world takes its picture of the flat map over the ground and under all that is ours; over photos also under the map's own lines, which the world's photos lack.
    @Test func thePictureOfTheGroundHasNoLinesOverPhotos() async throws {
        #expect(await until { !drawn([]).isEmpty })
        layer.surface.setShapes([line("way", .journey)])
        let way = try #require(layer.surface.shapes["way"]?.layers.first?.identifier)
        func order() -> [String] {
            (host.view.map.style?.layers ?? []).map(\.identifier)
        }
        let world = World("one")
        world.hasSight = true
        host.world = world
        let drawnMap = order(), at = try #require(drawnMap.firstIndex(of: "one-sight"))
        #expect(at < drawnMap.firstIndex(of: way) ?? 0 && at > drawnMap
            .lastIndex { $0.contains("road") && !$0.contains("number") } ?? 1000)
        model.style = .satellite
        #expect(await until { order().contains("swissimage") && order().contains("one-sight") })
        #expect(Array(order().prefix(4)) == ["background", "swissimage", "beyond", "one-sight"])
        model.style = .standard
    }

    /// (either ended the app: MapLibre throws, and nobody can catch that)
    @Test func neitherALayerLeftBehindNorAPlaceThatIsNoneEndsTheApp() async throws {
        #expect(await until { !drawn([]).isEmpty })
        let style = try #require(host.view.map.style)
        for id in ["one", "one-sight"] { style.addLayer(MLNBackgroundStyleLayer(identifier: id)) }
        let world = World("one")
        world.hasSight = true
        host.world = world
        #expect(style.layers.count { $0.identifier.hasPrefix("one") } == 2)
        host.world = nil
        #expect(!style.layers.contains { $0.identifier.hasPrefix("one") })
        let was = host.view.map.centerCoordinate
        for (at, zoom) in [
            (CLLocationCoordinate2D(latitude: .nan, longitude: 7.4), 12.0),
            (CLLocationCoordinate2D(latitude: 46.9, longitude: 7.4), .nan)
        ] {
            host.move(center: at, zoom: zoom, distance: nil, heading: nil, pitch: nil, duration: 0, curve: .smooth)
        }
        let now = host.view.map.centerCoordinate
        #expect(abs(now.latitude - was.latitude) < 1e-6 && abs(now.longitude - was.longitude) < 1e-6)
    }

    /// What is flat goes and comes back as it was, with another ground too, and there is one world at most.
    @Test func theWorldHidesTheFlatMapAndGivesItBack() async throws {
        #expect(await until { !drawn([]).isEmpty })
        func seen() -> [String: Float] {
            Dictionary(
                (host.view.map.style?.layers ?? []).map { ($0.identifier, $0.minimumZoomLevel) },
                uniquingKeysWith: { a, _ in a }
            )
        }
        layer.surface.setShapes([line("way", .journey) { $0.zooms = ZoomSpan(from: 9) }])
        let way = try #require(layer.surface.shapes["way"]?.layers.first?.identifier), before = seen()
        host.world = World("one")
        host.showsFlat = false
        // (its names are seen until the world has its own)
        let names = Set((host.view.map.style?.layers ?? []).filter { $0 is MLNSymbolStyleLayer }.map(\.identifier))
        #expect(names.count > 5 && seen()
            .allSatisfy { $0.key == "one" || ($0.value == MapStyle.never) != names.contains($0.key) })
        #expect(seen().filter { names.contains($0.key) } == before.filter { names.contains($0.key) })
        host.showsFlatNames = false
        #expect(seen().allSatisfy { $0.key == "one" || $0.value == MapStyle.never })
        layer.surface.setShapes([line("way", .journey) { $0.zooms = ZoomSpan(from: 9) }, line("new", .journey)])
        #expect(layer.surface.shapes["new"]?.layers.first?.minimumZoomLevel == MapStyle.never)
        model.style = .satellite
        #expect(await until {
            seen()["one"] != nil && layer.surface.shapes["new"]?.layers
                .isEmpty == false && seen()["slot-shapes"] == MapStyle.never
        })
        model.style = .standard
        #expect(await until { seen().count == before.count + 2 && seen()["slot-shapes"] == MapStyle.never })
        host.world = World("two")
        #expect(seen()["one"] == nil && seen()["two"] != nil)
        layer.surface.setShapes([])
        host.world = nil
        #expect(host.showsFlat && host.showsFlatNames && seen() == before.filter { $0.key != way })
    }

    /// Far away the map is there at once, behind a picture of what was seen: that goes when the flat map has drawn and the world has something everywhere.
    @Test func whatWasSeenStaysUntilTheWorldHasGround() async throws {
        #expect(await until { !drawn([]).isEmpty })
        try await inWindow {
            #expect(await until { host.isAtRest && host.view.curtain == nil })
            let world = World("one"), map = host.view.map
            world.isBare = true
            host.world = world
            model.fit([Self.c(7.43, 46.94), Self.c(7.45, 46.95)])
            #expect(abs(host.frame.center.longitude - 7.44) < 0.05 || abs(map.centerCoordinate.longitude - 7.44) < 0.05)
            #expect(host.view.curtain != nil)
            world.isBare = false
            host.mapViewDidFinishRenderingFrame(map, fullyRendered: false)
            #expect(host.view.curtain != nil, "the flat map was not whole yet")
            world.isBare = true
            host.mapViewDidFinishRenderingFrame(map, fullyRendered: true)
            #expect(host.view.curtain != nil, "the world's ground is bare")
            // (the flat map is at work again under the world: the ground alone counts now)
            world.isBare = false
            host.mapViewDidFinishRenderingFrame(map, fullyRendered: false)
            #expect(host.view.curtain == nil, "the ground is there")
        }
    }

    /// With Reduce Motion nothing flies: what is far away fades. What follows something goes on as it did.
    @Test func reducedMotionFadesToo() {
        #expect(MapHost.fadesToo(.smooth, isReduced: true))
        #expect(!MapHost.fadesToo(.linear, isReduced: true) && !MapHost.fadesToo(.smooth, isReduced: false))
    }

    /// Zoomed out in 3D the flat map comes back under the world before its names do: the tiles that come in between have the names all the same.
    /// (With points of our own, which need no network.)
    @Test func namesAreInTheTilesThatCameWithoutThem() async throws {
        #expect(await until { !drawn([]).isEmpty })
        try await inWindow {
            let style = try #require(host.view.map.style)
            let source = MLNShapeSource(identifier: "dots", features: (0 ..< 400).map { k in
                let p = MLNPointFeature()
                p.coordinate = Self.c(
                    Self.hb.longitude + Double(k % 20 - 10) * 0.004,
                    Self.hb.latitude + Double(k / 20 - 10) * 0.004
                )
                return p
            }, options: nil)
            style.addSource(source)
            let dots = MLNCircleStyleLayer(identifier: "dots", source: source), names = MLNSymbolStyleLayer(
                identifier: "dot-names",
                source: source
            )
            names.iconImageName = NSExpression(forConstantValue: "room|12|12")
            names.iconAllowsOverlap = NSExpression(forConstantValue: true)
            style.addLayer(dots)
            style.addLayer(names)
            func seen(_ l: MLNStyleLayer) -> Int {
                host.view.map.visibleFeatures(
                    in: host.view.map.bounds,
                    styleLayerIdentifiers: [l.identifier]
                ).count
            }
            func aside() -> Double {
                ((names.iconTranslation?.constantValue as? NSValue)?.cgVectorValue.dx)
                    .map(Double.init) ?? 0
            }
            #expect(await until { seen(dots) > 0 && seen(names) > 0 })
            let near = seen(dots)
            host.showsFlatNames = false
            #expect(aside() > 1e4)
            model.setCamera(center: Self.hb, zoom: 12, duration: 0)
            #expect(await until { host.isAtRest && abs(host.frame.zoom - 12) < 0.05 && seen(dots) > near * 4 })
            host.showsFlatNames = true
            #expect(aside() == 0)
            #expect(
                await until { seen(names) > near * 4 },
                "\(seen(names)) names of \(seen(dots)), \(near) from nearby"
            )
        }
    }

    /// Under the world in 3D the way behind a traveller goes on every second: the flat map gets it when it is seen again.
    @Test func aWayThatMovesOutOfSightIsBroughtLater() async throws {
        #expect(await until { !drawn([]).isEmpty })
        func show(_ share: Double) {
            layer.surface.setShapes([line("way", .journey) { $0.trim = 0 ... share }])
        }
        show(0.2)
        let way = try #require(layer.surface.shapes["way"])
        /// Where the line ends that MapLibre has.
        func end() -> Double? {
            guard let id = (way.layers.first as? MLNLineStyleLayer)?.sourceIdentifier,
                  let source = host.view.map.style?.source(withIdentifier: id) as? MLNShapeSource,
                  let drawn = source.shape as? MLNPolyline, drawn.pointCount > 0 else { return nil }
            return drawn.coordinates[Int(drawn.pointCount) - 1].longitude
        }
        func ends(at share: Double) -> Bool {
            guard case .line(let all) = way.shape.geometry, let want = MapOutline.part(of: all, 0 ... share).last,
                  let end = end() else { return false }
            return abs(end - want.longitude) < 1e-9
        }
        show(0.3)
        #expect(!way.isBehind && ends(at: 0.3))
        host.showsFlat = false
        #expect(!way.isBehind)
        show(0.4)
        #expect(way.isBehind && way.shape.trim == 0 ... 0.4 && ends(at: 0.3))
        host.showsFlat = true
        #expect(!way.isBehind && ends(at: 0.4))
    }

    /// On satellite pictures every name is white, whatever colour it has on the map.
    @Test func namesAreWhiteOnPictures() {
        let stop = MapNameStyle(ink: 0x176B87, darkInk: 0x65B5CE)
        func ink(_ dark: Bool, _ satellite: Bool) -> UIColor {
            stop.color(MapTheme(
                dark: dark,
                satellite: satellite,
                textScale: 1
            ))
        }
        #expect(ink(false, true) == .white && ink(true, true) == .white)
        #expect(ink(false, false) == UIColor(hex: 0x176B87) && ink(true, false) == UIColor(hex: 0x65B5CE))
    }

    /// Stops and names behind a mountain go; what someone has chosen, and the flat map's, do not.
    @Test func landHidesWhatIsBehindIt() async throws {
        #expect(await until { layer.settled > 0 })
        let far = Self.c(8.5410, 47.3790)
        layer.surface.setMarkers([
            marker("near") { $0.band = .stops },
            marker("far", far) { $0.band = .stops },
            marker("chosen", far) { ($0.band, $0.selected) = (.stops, true) }
        ])
        let world = World("one")
        world.land = { $0.latitude > 47.3785 }
        host.world = world
        func behind() -> Set<String> {
            Set(layer.surface.markers.values.filter(\.isBehind).map(\.marker.id))
        }
        model.setCamera(pitch: 50, duration: 0)
        #expect(await until { behind() == ["far"] })
        #expect(await until { !markers.contains("far") } && markers.isSuperset(of: ["near", "chosen"]))
        world.land = { _ in false }
        model.setCamera(zoom: 15.2, duration: 0)
        #expect(await until { behind().isEmpty && markers.contains("far") })
        world.land = { _ in true }
        model.setCamera(zoom: 15, duration: 0)
        #expect(await until { behind() == ["near", "far"] })
        host.world = nil
        #expect(behind().isEmpty, "without a world nothing is behind it")
        host.world = world
        model.setCamera(zoom: 15.2, duration: 0)
        #expect(await until { behind() == ["near", "far"] })
        model.setCamera(pitch: 0, duration: 0)
        #expect(await until { behind().isEmpty && markers.count == 3 })
    }

    /// The names on the map make room for a vehicle's label; the chosen one's does not, and the world is told where it is.
    @Test func namesGiveWayToTheVehicles() async throws {
        #expect(await until { layer.settled > 0 })
        let other = Self.c(8.5402, 47.3760)
        layer.surface.setMarkers([
            marker("stop") { ($0.name, $0.band) = ("Zürich HB", .stops) },
            marker("chosen", other) { ($0.name, $0.band, $0.selected) = ("Bellevue", .stops, true) }
        ])
        let stop = try #require(layer.surface.markers["stop"]), chosen = try #require(layer.surface.markers["chosen"]),
            world = World("one")
        host.world = world
        #expect(await until { stop.nameSide != nil && chosen.nameSide != nil })
        // (the chosen one's sign and name, and who the map is from)
        #expect(host.firstLabels.count == 3 && host.firstLabels.contains(host.view.credit.frame))
        world.labels = [host.view.bounds]
        host.labelsMoved()
        #expect(await until { stop.nameSide == nil })
        #expect(chosen.nameSide != nil)
        world.labels = []
        host.labelsMoved()
        #expect(await until { stop.nameSide != nil })
    }

    /// A sign stands on the land; the land is looked at once, and again when finer land has come.
    @Test func aSignStandsOnTheLand() async throws {
        #expect(await until { layer.settled > 0 })
        layer.surface.setMarkers([marker("stop")])
        let stop = try #require(layer.surface.markers["stop"]), world = World("one")
        host.world = world
        model.setCamera(pitch: 50, duration: 0)
        #expect(await until { stop.view != nil && host.frame.pitch > 49 })
        let flat = try #require(stop.view).center.y
        (world.sea, world.landVersion) = (100, 1)
        host.heightsChanged()
        #expect(await until { (stop.view?.center.y ?? flat) < flat - 5 })
        let high = try #require(stop.view).center.y, looks = world.looks
        world.blend = 0.5
        host.heightsChanged()
        #expect(await until { (stop.view?.center.y ?? high) > high + 2 })
        #expect(world.looks == looks)
    }

    /// The world is there and waits for its photos, up to 20 s: until it comes the tilted map is used as the flat one is.
    @Test func theMapIsUsedWhileTheWorldWaits() async throws {
        #expect(await until { layer.settled > 0 })
        let world = World("one")
        (world.sea, world.blend) = (500, 0)
        host.world = world
        layer.surface.setMarkers([marker("stop") { $0.rank = .stop }])
        let stop = try #require(layer.surface.markers["stop"])
        model.setCamera(pitch: 50, duration: 0)
        #expect(await until { stop.view != nil && host.frame.pitch > 49 })
        #expect(host.showsFlat)
        let at = try #require(stop.view).center, seen = host.view.coordinate(at: at)
        #expect(
            abs(seen.latitude - Self.hb.latitude) < 1e-4 && abs(seen.longitude - Self.hb.longitude) < 1e-4,
            "it lies on the flat map, where a tap finds it"
        )
        model.setCamera(zoom: 16, duration: 0) // (two taps do it on the map itself: MapLibre’s own)
        #expect(await until { abs(model.zoom - 16) < 0.01 })
        model.setCamera(center: Self.c(8.55, 47.38), duration: 0)
        #expect(await until { abs(model.center.longitude - 8.55) < 1e-4 && host.frame.pitch > 49 })
        #expect(host.showsFlat && world.flights.last?.to.longitude == 8.55, "the world knows where it is to come")
    }

    /// Finer land comes in for the coarse one, 40 m lower: the sign seen goes down to it, it does not jump.
    @Test func aSignGoesSoftlyToTheFinerLand() async throws {
        #expect(await until { layer.settled > 0 })
        layer.surface.setMarkers([marker("stop")])
        let stop = try #require(layer.surface.markers["stop"]), world = World("one")
        (world.sea, world.landVersion) = (100, 1)
        host.world = world
        model.setCamera(zoom: 16, pitch: 50, duration: 0)
        #expect(await until { stop.view != nil && host.frame.pitch > 49 && host.isAtRest })
        let coarse = try #require(stop.view).center.y
        (world.sea, world.landVersion) = (60, 2)
        host.heightsChanged()
        #expect(abs(try #require(stop.view).center.y - coarse) < 2)
        #expect(await until { stop.land?.ground.isMoving(at: CACurrentMediaTime()) == false })
        #expect(await until { (stop.view?.center.y ?? coarse) > coarse + 10 })
        #expect(stop.land?.ground.seen(at: CACurrentMediaTime()) == 60)
        #expect(await until { !host.isGliding })
        // on a map that sleeps it is there at once
        model.isAsleep = true
        (world.sea, world.landVersion) = (90, 3)
        host.heightsChanged()
        #expect(stop.land?.ground.seen(at: CACurrentMediaTime()) == 90 && !host.isGliding)
        model.isAsleep = false
        (world.sea, world.landVersion) = (50, 4)
        host.heightsChanged()
        #expect(host.isGliding)
        host.close()
        #expect(!host.isGliding, "nothing goes on for a map that has gone")
    }

    /// The world draws the ground's names: it is told where the map's own signs and their names are, seen from their places, from when the map begins to tilt.
    @Test func theWorldKnowsTheMapsSigns() async throws {
        #expect(await until { layer.settled > 0 })
        let world = World("one")
        host.world = world
        layer.surface.setMarkers([marker("stop") { $0.name = "Bern" }])
        let stop = try #require(layer.surface.markers["stop"])
        #expect(await until { stop.nameSide != nil })
        #expect(world.signs.isEmpty, "the flat map has its own names")
        // (as it begins to tilt, not when it has come to rest)
        var pitch: Double?
        world.heard = { [weak host] in pitch = pitch ?? host?.frame.pitch }
        await onTheWay(0 ... 50) { model.setCamera(pitch: $0, duration: 0) }
        #expect(try #require(pitch) < 40)
        #expect(await until { host.frame.pitch > 49 && stop.nameSide != nil && world.signs.count == 2 })
        #expect(
            await until { !host.view.credit.isHidden && world.reserved == [host.view.credit.frame] },
            "nor over who the map is from"
        )
        #expect(world.signs[0].area == stop.iconRect(at: .zero) && world.signs[1].area.minY >= world.signs[0].area
            .maxY - MapNameStyle.halo)
        #expect(world.signs
            .allSatisfy { $0.at.latitude == stop.seenAt.latitude && $0.at.longitude == stop.seenAt.longitude })
        layer.surface.setMarkers([])
        #expect(await until { world.signs.isEmpty })
    }

    /// In the world names are laid out on the way, too: a stop that comes into view has its name before the map stands still.
    /// Also as long as the flat map goes on under it.
    @Test(arguments: [false, true]) func namesComeWhileTheWorldTurns(isFlatThere: Bool) async throws {
        #expect(await until { layer.settled > 0 })
        let world = World("one")
        host.world = world
        host.showsFlat = isFlatThere
        model.setCamera(center: Self.hb, zoom: 15, heading: 0, pitch: 50, duration: 0)
        layer.surface.setMarkers([
            marker("here") { $0.name = "Here" },
            marker("east", Self.c(8.5468, 47.3779)) { $0.name = "East" }
        ])
        let here = try #require(layer.surface.markers["here"]), east = try #require(layer.surface.markers["east"])
        #expect(await until { here.nameSide != nil && host.frame.pitch > 49 })
        #expect(east.nameSide == nil, "it is not on the screen")
        var headings: [Double] = [], named: Double?
        world.heard = { [weak host] in
            guard let h = host?.frame.heading else { return }
            headings.append(h)
            if east.nameSide != nil { named = named ?? h }
        }
        await onTheWay(0 ... 90) { model.setCamera(heading: $0, duration: 0) }
        #expect(try #require(named) < 88)
        #expect(headings.contains { $0 > 5 && $0 < 45 }, "from the start on")
        host.world = nil
    }

    /// A mountain is in the way of the eye while the map is on its way somewhere: it arrives, and only then the tilt gives way.
    @Test func theLandDoesNotEndAMove() async {
        #expect(await until { layer.settled > 0 })
        host.world = World("one", most: 40)
        let to = Self.c(8.5480, 47.3820)
        model.setCamera(center: to, zoom: 16, pitch: 55, duration: 0.6)
        #expect(await until {
            abs(host.view.map.centerCoordinate.latitude - to.latitude) < 1e-5 &&
                abs(host.view.map.centerCoordinate.longitude - to.longitude) < 1e-5 &&
                abs(host.view.map.zoomLevel - 16) <
                0.01
        })
        #expect(await until { host.view.map.camera.pitch < 41 })
        host.world = nil
    }

    @Test func aShapeLooksAsItWasAskedTo() async throws {
        #expect(await until { !drawn([]).isEmpty })
        layer.surface.setShapes([line("way", .journey) { $0.zooms = ZoomSpan(to: 16); $0.width = ZoomCurve([
            (10, 2),
            (16, 6)
        ]); $0.dash = [1, 2]; $0.alpha = 0.4 }])
        let way = try #require(layer.surface.shapes["way"]), l = try #require(way.layers.first as? MLNLineStyleLayer)
        #expect(abs(l.maximumZoomLevel - 15.99) < 0.001 && abs((l.lineOpacity.constantValue as? Double ?? 0) - 0.4) <
            0.001 && l.lineDashPattern != nil)
        #expect((l.lineWidth.mgl_jsonExpressionObject as? [Any])?.count == 7)
        #expect(!way.isOut)
        model.setCamera(zoom: 17, duration: 0)
        #expect(way.isOut)
        layer.surface.setShapes([MapShape(
            id: "way",
            geometry: .area([Self.hb, Self.c(8.55, 47.38), Self.c(8.55, 47.37)]),
            stroke: .red,
            fill: .blue
        )])
        #expect(layer.surface.shapes["way"]?.layers.count == 2, "an area with its edge")
    }

    /// Signs of two layers on one spot: the more important one is there, and only it can be tapped. Nearer both are.
    @Test func ofTwoSignsOnEachOtherOneIsThere() async throws {
        #expect(await until { layer.settled > 0 })
        let other = Layer()
        model.add(other)
        func sign(_ id: String, _ at: CLLocationCoordinate2D, _ importance: Double) -> MapMarker {
            marker(id, at) { (
                $0.band,
                $0.importance,
                $0.rank
            ) = (.places, importance, .place) }
        }
        layer.surface.setMarkers([sign("bar", Self.hb, 5)])
        other.surface.setMarkers([sign("bike", Self.c(8.5403, 47.3779), 0)])
        let bar = try #require(layer.surface.markers["bar"]), bike = try #require(other.surface.markers["bike"])
        #expect(await until { bike.isThere && bike.view != nil })
        #expect(!bar.isThere && bar.spoken == nil)
        model.setCamera(zoom: 19, duration: 0)
        #expect(await until { bar.isThere && bike.isThere && bar.view != nil })
        model.remove(other)
    }

    /// Land hides the more important one of two signs on one spot: the other is there.
    @Test func aSignBehindLandLeavesItsRoom() async throws {
        #expect(await until { layer.settled > 0 })
        let world = World("one"), hill = Self.c(8.5403, 47.3779)
        world.land = { abs($0.longitude - hill.longitude) < 1e-5 }
        host.world = world
        model.setCamera(pitch: 50, duration: 0)
        #expect(await until { host.frame.pitch > 40 })
        func sign(_ id: String, _ at: CLLocationCoordinate2D, _ importance: Double) -> MapMarker {
            marker(id, at) { (
                $0.band,
                $0.importance,
                $0.rank
            ) = (.places, importance, .place) }
        }
        layer.surface.setMarkers([sign("bar", Self.hb, 5), sign("bike", hill, 0)])
        let bar = try #require(layer.surface.markers["bar"]), bike = try #require(layer.surface.markers["bike"])
        #expect(await until { bar.isThere && bar.view != nil })
        #expect(!bike.isThere)
        host.world = nil
    }

    /// No sign on who the map is from; it comes when the map is moved on.
    @Test func noSignLiesOnTheCredit() async throws {
        #expect(await until { layer.settled > 0 })
        let credit = host.view.credit
        #expect(!credit.isHidden && credit.bounds.width > 20)
        let under = host.view.coordinate(at: CGPoint(x: credit.frame.midX, y: credit.frame.midY))
        layer.surface.setMarkers([
            marker("bar", under) { ($0.band, $0.rank) = (.places, .place) },
            marker("cafe", Self.hb) { ($0.band, $0.rank) = (.places, .place) }
        ])
        let bar = try #require(layer.surface.markers["bar"]), cafe = try #require(layer.surface.markers["cafe"])
        #expect(await until { cafe.isThere })
        #expect(!bar.isThere)
        model.setCamera(center: under, duration: 0)
        #expect(await until { bar.isThere })
    }

    @Test func markersFollowTheZoom() async throws {
        layer.surface.setMarkers([
            marker("near") { $0.zooms = ZoomSpan(from: 16) },
            marker("icon") { $0.scale = ZoomCurve([(15, 0.5), (17, 1)]); $0.fade = ZoomCurve([(15, 0.4), (17, 1)]) }
        ])
        let near = try #require(layer.surface.markers["near"]), icon = try #require(layer.surface.markers["icon"])
        let full = MapIcon.start.size.width
        #expect(await until { layer.settled > 0 })
        #expect(!near.isThere && abs(icon.alpha - 0.4) < 0.03 && abs(icon.iconRect(at: .zero).width - full / 2) < 0.5)
        model.setCamera(zoom: 17, duration: 0)
        #expect(await until { near.isThere && icon.alpha > 0.98 && abs(icon.iconRect(at: .zero).width - full) < 0.2 })
    }

    @Test func whatTheSheetCoversIsNotTheMiddle() async {
        #expect(await until { layer.settled > 0 })
        func at(_ c: CLLocationCoordinate2D) -> CGPoint {
            host.view.point(for: c)
        }
        // where the map was sent a moment ago comes to the middle of what is free now
        model.setCamera(center: Self.hb, zoom: 15, duration: 0)
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 400, right: 0)
        #expect(await until { abs(at(Self.hb).y - (60 + 474) / 2) < 3 && abs(at(Self.hb).x - 201) < 3 })
        let trip = [Self.c(8.50, 47.36), Self.c(8.58, 47.40)]
        model.fit(trip, maxZoom: 17)
        #expect(await until { trip.map(at).allSatisfy { CGRect(x: 0, y: 60, width: 402, height: 414).contains($0) } })
    }

    /// The sheet goes up and down over a map that was not sent anywhere: the ground stays where it is, tilted or not, and the middle is that of
    /// what is free.
    @Test(arguments: [0.0, 45]) func theGroundStaysUnderTheSheet(pitch: Double) async throws {
        #expect(await until { layer.settled > 0 })
        model.setCamera(center: Self.hb, zoom: 15, pitch: pitch, duration: 0)
        #expect(await until { host.isAtRest })
        let there = [Self.hb, Self.c(8.545, 47.382), Self.c(8.536, 47.375)], before = there.map(host.view.point(for:)),
            settled = layer.settled
        for foot in [120.0, 260, 450] {
            model.insets.bottom = foot
            for (c, p) in zip(there, before) { let now = host.view.point(for: c); #expect(hypot(
                now.x - p.x,
                now.y - p.y
            ) < 0.5) }
        }
        #expect(await until { layer.settled > settled })
        let middle = host.view.point(for: model.center)
        #expect(abs(middle.x - 201) < 1 && abs(middle.y - host.freeRect.midY) < 1)
        // a move from there begins with what is free now
        model.setCamera(zoom: 16, duration: 0)
        #expect(abs(host.view.point(for: model.center).y - host.freeRect.midY) < 2)
    }

    /// Only what is chosen comes out from under the sheet, and what the traveller has moved away from does not.
    @Test func whatIsChosenComesOutFromUnderTheSheet() async throws {
        #expect(await until { layer.settled > 0 })
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 100, right: 0)
        model.setCamera(center: Self.hb, zoom: 15, duration: 0)
        #expect(await until { host.isAtRest })
        let low = host.view.coordinate(at: CGPoint(x: 120, y: 700))
        layer.surface.setMarkers([marker("stop", low) { $0.selected = true }])
        #expect(abs(host.view.point(for: low).y - 700) < 1, "it is seen as it is")
        model.insets.bottom = 450
        let p = host.view.point(for: low)
        #expect(abs(p.y - host.freeRect.midY) < 2 && abs(p.x - 120) < 2)
    }

    /// The traveller stands still in the middle, and the sheet comes up: they stay in the middle of what is free.
    @Test func whoIsFollowedStaysInTheMiddleAboveTheSheet() async throws {
        #expect(await until { layer.settled > 0 })
        model.located(Self.hb)
        model.follow = .location
        #expect(await until { host.isAtRest })
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 450, right: 0)
        #expect(await until { abs(host.view.point(for: Self.hb).y - host.freeRect.midY) < 2 })
        #expect(model.follow == .location)
    }

    /// The camera goes along with something, and lets it go.
    @Test func itGoesAlongUntilAnythingElseMovesTheMap() async {
        #expect(await until { layer.settled > 0 })
        final class Follower { var lost = 0 }
        let follower = Follower(), at = Self.c(8.55, 47.38)
        model.goAlong(by: follower) { at }
        #expect(!model.isFollowing, "not without the camera")
        model.takeCamera(follower, losesTo: [.pan]) { follower.lost += 1 }
        model.goAlong(zoom: 16, by: follower) { at }
        #expect(LiveGeo.distM(host.frame.center, at) < 1 && abs(host.frame.zoom - 16) < 0.01)
        model.gesture(.zoom)
        #expect(model.isFollowing && follower.lost == 0)
        model.gesture(.pan)
        #expect(!model.isFollowing && follower.lost == 1)
    }

    /// The map in a window, as in the app: there it glides and flies.
    private func inWindow(_ run: () async throws -> Void) async throws {
        let window =
            UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.frame = screen.bounds
        window.addSubview(screen)
        window.isHidden = false
        defer { screen.removeFromSuperview(); window.isHidden = true }
        try await run()
    }

    /// Frame by frame with what moves: it stays in the middle of the free part, also with the sheet, and a tap with two fingers takes it further away.
    @Test func whatItGoesAlongWithStaysInTheMiddle() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            var at = Self.hb
            let follower = NSObject()
            func isInMiddle() -> Bool {
                let p = host.view.point(for: at); return hypot(
                    p.x - host.freeRect.midX,
                    p.y - host.freeRect.midY
                ) < 2
            }
            model.takeCamera(follower, losesTo: [.pan]) {}
            model.goAlong(zoom: 16, by: follower) { at }
            for k in 1 ...
                20
            {
                at = LiveGeo.offset(Self.hb, east: Double(k) * 2, north: 0); try? await Task
                    .sleep(for: .milliseconds(20))
            }
            #expect(await until { host.leads && isInMiddle() && abs(host.frame.zoom - 16) < 0.01 })
            model.insets.bottom = 450
            #expect(await until { isInMiddle() })
            host.zoomed(byTaps: -1)
            host.zoomed(byTaps: -1)
            #expect(await until { abs(host.frame.zoom - 14) < 0.01 && isInMiddle() })
            #expect(model.isFollowing)
            model.releaseCamera(follower)
            #expect(await until { !host.debugDrives })
        }
    }

    /// Looks at a sign in each frame the map draws, once all that lies over it has its place for that frame, until its place has gone 60 points and the map is at rest.
    /// (Not every few milliseconds: a slow Mac draws the whole way in a frame or two, and between two looks it was over.)
    /// - Returns: how far the sign was from its place at most; nil: it never got there
    private func farthest(_ sign: PlacedMarker, from place: CLLocationCoordinate2D,
                          since start: CGFloat) async -> CGFloat?
    {
        let map = host.view.map, own = map.onFrame
        var off = 0.0 as CGFloat, way = start - host.view.point(for: place).y
        map.onFrame = {
            own?()
            let now = host.view.point(for: place).y
            way = start - now
            off = max(off, abs((sign.view?.center.y ?? .infinity) - now))
        }
        defer { map.onFrame = own }
        return await until { way > 60 && host.isAtRest } ? off : nil
    }

    /// The sheet comes up right after the map was sent to a place: only the edge moves, and a sign goes with its place, not only once all is at rest.
    @Test(arguments: [0.0, 50]) func signsGoWithTheMapWhileOnlyTheSheetMoves(pitch: Double) async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 100, right: 0)
            layer.surface.setMarkers([marker("place")])
            model.setCamera(center: Self.hb, zoom: 16, pitch: pitch, duration: 0)
            let sign = try #require(layer.surface.markers["place"])
            #expect(await until { sign.view != nil })
            #expect(await until { host.isAtRest })
            let start = host.view.point(for: Self.hb).y
            model
                .setCamera(center: Self.hb, zoom: 16, pitch: pitch, duration: 0) // (sent there: it goes with the sheet)
            model.insets.bottom = 450
            let off = try #require(await farthest(sign, from: Self.hb, since: start))
            #expect(off < 20, "it stands where it was until the map is at rest")
        }
    }

    /// The sheet comes up while the map flies somewhere far: the flight goes on, and its goal is in the middle of what is free in the end,
    /// and the sign that stands there goes with it.
    @Test func aFlightIsLetFinish() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let far = Self.c(7.44, 46.95)
            layer.surface.setMarkers([marker("goal", far)])
            let landing = host.freeRect.midY // (the flight ends in the middle of what is free as it begins)
            model.setCamera(center: far, zoom: 15)
            let lands = host.debugLands
            #expect(lands != nil)
            for foot in [300.0, 350, 400, 450] { model.insets.bottom = foot; #expect(host.debugLands == lands) }
            #expect(await until { host.debugLands == nil })
            // (it has landed, and only the edge moves now: until the map is at rest again)
            let sign = try #require(layer.surface.markers["goal"]), off = try #require(await farthest(
                sign,
                from: far,
                since: landing
            ))
            #expect(off < 20, "it stands where it was until the map is at rest")
            #expect(await until {
                abs(host.view.point(for: far).y - host.freeRect.midY) < 2 && abs(host.frame.zoom - 15) < 0.01
            })
        }
    }

    /// The first position is in the middle until the start is laid out: after that a sheet does not take the map back to it, nor tilt it again.
    @Test func theStartIsForgottenOnceItIsLaidOut() async throws {
        #expect(await until { layer.settled > 0 })
        host.open(at: Self.hb)
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 100, right: 0)
        #expect(abs(host.view.point(for: Self.hb).y - host.freeRect.midY) < 2)
        let near = host.view.coordinate(at: CGPoint(x: 150, y: 300))
        layer.surface.setMarkers([marker("place", near) { $0.selected = true }])
        let before = host.view.point(for: near)
        model.insets.bottom = 300
        let p = host.view.point(for: near)
        #expect(hypot(p.x - before.x, p.y - before.y) < 0.5)
        layer.surface.setMarkers([])
        // 3D is switched off before the start is laid out
        host.world = World("world")
        model.in3D = true
        host.open(at: Self.c(8.55, 47.38))
        #expect(host.frame.pitch > 40)
        model.in3D = false
        model.insets.bottom = 200
        #expect(host.frame.pitch < 0.1)
        #expect(await until { host.isAtRest })
    }

    /// Too slow for 3D: the map goes flat, but not while it goes along with something. That asks for 60 frames a second, whatever the screen can do.
    @Test func whatIsFollowedIn3DStaysIn3D() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            #expect(host.beat == 0)
            model.in3D = true
            let follower = NSObject()
            model.takeCamera(follower) {}
            model.goAlong(by: follower) { Self.hb }
            #expect(await until { host.leads && abs(host.beat - 1 / 60) < 0.0001 })
            model.giveUp3D()
            #expect(model.in3D && model.fall == nil)
            model.releaseCamera(follower)
            #expect(await until { host.beat == 0 })
            model.giveUp3D()
            #expect(!model.in3D && model.fall == .slow)
        }
    }

    /// What is followed in 3D keeps its tilt, whatever land comes near: the camera goes back instead, and is as near as before after that. The world hears how high it stands, and when it is let go.
    @Test func whatIsFollowedKeepsItsTilt() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let world = World("world", most: 20)
            host.world = world
            model.in3D = true
            let follower = NSObject()
            model.takeCamera(follower) {}
            model.goAlong(zoom: 16, by: follower) { Self.hb }
            #expect(await until { host.leads && abs(host.frame.pitch - 45) < 0.1 && abs(host.frame.zoom - 16) < 0.01 })
            host.stood(.at(640))
            #expect(world.leads.last == .at(640))
            world.mountain = 1
            #expect(await until { abs(host.frame.zoom - 15) < 0.01 })
            #expect(abs(host.frame.pitch - 45) < 0.1 && LiveGeo.distM(host.frame.center, Self.hb) < 1)
            world.mountain = 0
            #expect(await until { abs(host.frame.zoom - 16) < 0.01 })
            model.releaseCamera(follower)
            #expect(world.leads.last == WorldLead.none)
            #expect(await until { host.frame.pitch < 25 })
        }
    }

    /// Two taps tilt a map that lies flat over the country, and it stays so at rest; two more lay it flat and switch 3D off, two more tilt it again. Its zoom and its middle stay.
    @Test func twoTapsTiltTheMapAndLayItFlat() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            host.world = World("world")
            model.in3D = true
            model.setCamera(center: Self.hb, zoom: 9, duration: 0)
            #expect(await until { abs(host.frame.zoom - 9) < 0.01 && host.frame.pitch < 0.1 && host.isAtRest })
            func isThere(_ pitch: Double) async throws -> Bool {
                guard await until({ abs(host.frame.pitch - pitch) < 0.5 && host.isAtRest }) else { return false }
                try? await Task.sleep(for: .milliseconds(700))
                let middle = try #require(model.viewport).center
                return abs(host.frame.pitch - pitch) < 0.5 && abs(host.frame.zoom - 9) < 0.05 && LiveGeo.distM(
                    middle,
                    Self.hb
                ) < 300
            }
            for (pitch, is3D) in [(45.0, true), (0, false), (45, true)] {
                host.tiltByTaps()
                #expect(model.in3D == is3D)
                let there = try await isThere(pitch)
                #expect(there, "\(host.frame.pitch)°, zoom \(host.frame.zoom), not \(pitch)°")
            }
        }
    }

    /// What is followed is followed on when two taps tilt the map or lay it flat.
    @Test func twoTapsKeepFollowing() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            host.world = World("world")
            model.in3D = true
            let follower = NSObject()
            model.takeCamera(follower, losesTo: [.pan]) {}
            model.goAlong(zoom: 16, by: follower) { Self.hb }
            #expect(await until { host.leads && abs(host.frame.pitch - 45) < 0.1 && abs(host.frame.zoom - 16) < 0.01 })
            for pitch in [0.0, 45] {
                host.tiltByTaps()
                #expect(await until {
                    host.leads && abs(host.frame.pitch - pitch) < 0.5 && abs(host.frame.zoom - 16) < 0.05
                })
                #expect(model.isFollowing)
            }
            model.releaseCamera(follower)
        }
    }

    /// Fingers only tilt the map while it is out of the way of a mountain: it is as near as before once that is past. A pinch says anew how near it is to be.
    @Test func fingersWhileItIsOutOfTheWay() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let world = World("world"), map = host.view.map
            host.world = world
            model.in3D = true
            let follower = NSObject()
            model.takeCamera(follower) {}
            model.goAlong(zoom: 16, by: follower) { Self.hb }
            #expect(await until { host.leads && abs(host.frame.pitch - 45) < 0.1 && abs(host.frame.zoom - 16) < 0.01 })
            // (no nearer than 15 is there room)
            world.mountains = { shot, _ in max(0, shot.zoom - 15) }
            func hold(_ change: () -> Void) async {
                host.debugHeld = true
                #expect(await until { !host.leads })
                change()
                #expect(world.leads.last == WorldLead.none)
                host.debugHeld = false
                #expect(await until { host.leads })
            }
            #expect(await until { abs(host.frame.zoom - 15) < 0.01 })
            await hold {
                let c = map.camera
                c.pitch = 30
                map.setCamera(c, animated: false)
                map.setZoomLevel(15, animated: false)
            }
            #expect(await until { abs(host.frame.pitch - 30) < 0.5 && abs(host.frame.zoom - 15) < 0.01 })
            world.mountains = { _, _ in 0 }
            #expect(await until { abs(host.frame.zoom - 16) < 0.01 })
            #expect(abs(host.frame.pitch - 30) < 0.5)
            world.mountains = { shot, _ in max(0, shot.zoom - 15) }
            #expect(await until { abs(host.frame.zoom - 15) < 0.01 })
            await hold { map.setZoomLevel(14.5, animated: false) }
            world.mountains = { _, _ in 0 }
            try? await Task.sleep(for: .milliseconds(300))
            #expect(abs(host.frame.zoom - 14.5) < 0.02)
            model.releaseCamera(follower)
        }
    }

    /// The phone was in a pocket while the train climbed, or went into a tunnel: the first picture after that is as near as it should be there, not as the height from before would have it, and nothing
    /// zooms after it. And nobody tells the world of that old height.
    @Test func seenAgainOnAClimbItIsAsNearAsItWas() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let world = World("world"), high = LiveGeo.offset(Self.hb, east: 5000, north: 0), deep = LiveGeo.offset(
                Self.hb,
                east: 10_000,
                north: 0
            )
            host.world = world
            model.in3D = true
            // the land is 600 m high, then 1,100 m; at last the train is 600 m under it
            func land(_ c: CLLocationCoordinate2D) -> Double {
                c.longitude < Self.hb.longitude + 0.03 ? 600 : 1100
            }
            world
                .mountains = { shot, lead in
                    if case .at(let h) = lead { max(0, (land(shot.center) - h) / 500) } else { 0 }
                }
            var at = Self.hb, sea = 600.0, zooms: [Double] = []
            layer.moved = { f in zooms.append(f.zoom); host.stood(.at(sea)) }
            defer { layer.moved = { _ in } }
            let follower = NSObject()
            model.takeCamera(follower) {}
            model.goAlong(zoom: 16, by: follower) { at = LiveGeo.offset(at, east: 0.2, north: 0); return at }
            #expect(await until {
                host.leads && abs(host.frame.pitch - 45) < 0.1 && abs(host.frame.zoom - 16) < 0.01 && world.leads
                    .last == .at(600)
            })
            /// Seen again at `c`: how near the map is in each frame after the first two, for a second.
            func seenAgain(_ c: CLLocationCoordinate2D, _ height: Double) async -> [Double] {
                model.isCovered = true
                (at, sea) = (c, height)
                try? await Task.sleep(for: .milliseconds(100))
                (zooms, world.leads) = ([], [])
                model.isCovered = false
                #expect(await until { zooms.count > 60 })
                return Array(zooms.dropFirst(2))
            }
            let up = await seenAgain(high, 1100)
            #expect(up.allSatisfy { abs($0 - 16) < 0.01 }, "\(up.min() ?? 0)")
            #expect(!world.leads.contains(.at(600)) && world.leads.last == .at(1100))
            // into the tunnel: a step and more back at once
            let under = await seenAgain(deep, 500)
            #expect(under.allSatisfy { abs($0 - 14.8) < 0.01 }, "\(under.max() ?? 0)")
            model.releaseCamera(follower)
        }
    }

    /// How the map lies goes by the zoom that was chosen: a camera that had to go two steps back, past where a free map begins to lie down, keeps its tilt, however often the map comes to rest. Nor do
    /// fingers that begin to pinch lay it down, or some that tilt it switch 3D off.
    @Test func outOfTheWayItDoesNotLieDown() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let world = World("world")
            host.world = world
            model.in3D = true
            world.mountain = 2
            let trip = NSObject()
            model.takeCamera(trip) {}
            model.setCamera(
                center: Self.hb,
                zoom: 14.6,
                heading: 0,
                duration: 0.2,
                curve: .linear,
                by: trip,
                over: Self.hb
            )
            #expect(await until { abs(host.frame.zoom - 12.6) < 0.01 && !host.debugDrives })
            #expect(abs(host.frame.pitch - 45) < 0.1)
            for n in 1 ... 5 {
                let was = layer.settled
                host.middleMoved()
                #expect(await until { layer.settled > was })
                try? await Task.sleep(for: .milliseconds(100))
                #expect(
                    abs(host.frame.pitch - 45) < 0.1 && abs(host.frame.zoom - 12.6) < 0.01,
                    "at rest \(n): \(host.frame.pitch)°, zoom \(host.frame.zoom)"
                )
            }
            model.releaseCamera(trip)
            #expect(world.leads.last == WorldLead.none)
            let follower = NSObject()
            model.takeCamera(follower) {}
            model.goAlong(zoom: 14.6, by: follower) { Self.hb }
            #expect(await until { host.leads && abs(host.frame.zoom - 12.6) < 0.01 && abs(host.frame.pitch - 45) < 0.1
            })
            // (at once, while it is still on its way out of there, and again once it is there)
            for when in ["at once", "later"] {
                host.debugHeld = true
                #expect(await until { !host.leads })
                host.debugLean()
                #expect(abs(host.view.map.camera.pitch - 45) < 0.5, "a pinch begins, \(when)")
                host.debugTilted()
                #expect(model.in3D)
                host.debugHeld = false
                #expect(await until { host.leads })
                try? await Task.sleep(for: .seconds(2.5))
                #expect(
                    abs(host.frame.pitch - 45) < 0.5 && abs(host.frame.zoom - 12.6) < 0.05,
                    "\(when): \(host.frame.pitch)°, zoom \(host.frame.zoom)"
                )
            }
            // where it is let go it is a map like any other: it may lie down as its zoom has it
            model.releaseCamera(follower)
            #expect(await until { host.frame.pitch < 40 })
        }
    }

    /// Following ends, a trip or the traveller's dot: the world hears that nothing is followed any more, and the free map rests as before.
    @Test func theEndOfFollowingIsHeard() async throws {
        #expect(await until { layer.settled > 0 })
        let world = World("world")
        host.world = world
        model.in3D = true
        world.leads = [.land]
        let trip = NSObject()
        model.takeCamera(trip) {}
        model.setCamera(center: Self.hb, zoom: 16, duration: 0, curve: .linear, by: trip, over: Self.hb)
        model.releaseCamera(trip)
        #expect(world.leads.last == WorldLead.none)
        world.leads = [.land]
        model.follow = .location
        model.follow = .none
        #expect(world.leads.last == WorldLead.none)
    }

    /// A trip's camera looks ahead: the sheet that goes up and 3D switched on leave the plane on the land under the traveller, also while they stand. VoiceOver's zoom counts from what was chosen.
    @Test func aTripStaysOnItsLand() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let world = World("world"), ahead = LiveGeo.offset(Self.hb, east: 0, north: 60)
            host.world = world
            model.in3D = true
            let trip = NSObject()
            func isHere() -> Bool {
                world.flights.last.map { LiveGeo.distM($0.to, Self.hb) < 1 } == true && world
                    .isEven
            }
            model.takeCamera(trip) {}
            model.setCamera(
                center: ahead,
                zoom: 17,
                heading: 0,
                pitch: 45,
                duration: 0.2,
                curve: .linear,
                by: trip,
                over: Self.hb
            )
            #expect(isHere())
            #expect(await until { abs(host.frame.zoom - 17) < 0.01 && !host.debugDrives })
            world.flights = []
            model.insets.bottom += 120
            #expect(isHere(), "the sheet")
            #expect(await until { !host.debugDrives })
            model.in3D = false
            #expect(await until { host.frame.pitch < 0.1 && !host.debugDrives })
            world.flights = []
            model.in3D = true
            #expect(isHere(), "3D")
            #expect(await until { host.frame.pitch > 44 && !host.debugDrives })
            world.mountain = 1
            model.setCamera(
                center: ahead,
                zoom: 17,
                heading: 0,
                pitch: 45,
                duration: 0.2,
                curve: .linear,
                by: trip,
                over: Self.hb
            )
            #expect(await until { abs(host.frame.zoom - 16) < 0.01 && !host.debugDrives })
            host.view.handle.accessibilityIncrement()
            #expect(await until { abs(host.frame.zoom - 17) < 0.01 }, "18 chosen, one step back")
            #expect(await until { !host.debugDrives })
            // let go: the land in the middle again
            model.releaseCamera(trip)
            world.flights = []
            model.setCamera(center: ahead, zoom: 16, duration: 0.2)
            #expect(world.flights.last.map { LiveGeo.distM($0.to, ahead) < 1 } == true && !world.isEven)
        }
    }

    /// Off because it was too slow: another version tries again, the same one does not, and what was switched off by hand stays off.
    @Test func anotherVersionTries3DAgain() {
        func start(_ build: String, _ fall: WorldDiary.Fall?) -> (wants: Bool, fall: WorldDiary.Fall?) {
            let d = UserDefaults(suiteName: "map-3d-again-\(UUID())")!
            WorldDiary(build: build).keep(in: d)
            d.set(fall?.rawValue, forKey: "santiago.world.fall")
            let m = MapModel(defaults: d)
            return (m.startAgain(false), m.fall)
        }
        let old = start("1.0 (1)", .slow), same = start(WorldDiary.app, .slow), byHand = start("1.0 (1)", nil),
            ended = start(
                "1.0 (1)",
                .ended
            )
        #expect(old.wants && old.fall == nil)
        #expect(!same.wants && same.fall == .slow)
        #expect(!byHand.wants && byHand.fall == nil)
        #expect(!ended.wants && ended.fall == .ended)
    }

    /// While nobody sees the map nothing moves the camera; seen again it is where that is which it goes along with.
    @Test func itStandsStillWhileNobodySeesIt() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow { await standsStill() }
    }
    private func standsStill() async {
        let follower = NSObject()
        var at: CLLocationCoordinate2D? = Self.hb, asked = 0
        model.takeCamera(follower) {}
        model.goAlong(by: follower) { asked += 1; return at }
        #expect(await until { host.leads && asked > 2 })
        model.isCovered = true
        #expect(!host.debugDrives && !host.leads)
        let before = asked
        at = Self.c(8.5450, 47.3790)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(asked == before)
        async let seen: Void = model.comesInSight()
        model.isCovered = false
        await seen
        #expect(host.debugDrives)
        #expect(await until { LiveGeo.distM(model.debugMiddle, at!) < 2 })
        model.isBehind = true
        #expect(!host.debugDrives)
        // nobody knows where it is at first, then it is 5 km on: the map is there in that frame
        let far = LiveGeo.offset(at!, east: 5000, north: 0)
        (at, asked) = (nil, 0)
        model.isBehind = false
        #expect(host.debugDrives)
        #expect(await until { asked > 2 })
        (at, asked) = (far, 0)
        #expect(await until { asked > 0 })
        #expect(LiveGeo.distM(model.debugMiddle, far) < 5)
        model.releaseCamera(follower)
        #expect(await until { !host.debugDrives })
    }

    /// Whoever waits for the map to be seen does not wait on once they are called off.
    @Test func waitingForTheMapEndsWhenItIsCalledOff() async {
        model.isCovered = true
        let waits = Task { await model.comesInSight() }, late = Task { await model.comesInSight() }
        late.cancel() // (before it has begun)
        await late.value
        waits.cancel()
        await waits.value
        #expect(!model.isSeen)
    }

    /// What was fitted before the sheet came up is fitted again to what is left; not once a finger has moved the map.
    @Test func aFitGoesOnWithTheSheet() async {
        #expect(await until { layer.settled > 0 })
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 20, right: 0)
        let trip = [Self.c(8.50, 47.30), Self.c(8.52, 47.44)]
        model.fit(trip, maxZoom: 17)
        #expect(model.shows(trip, maxZoom: 17) && !model.shows([Self.c(8.50, 47.30), Self.c(8.9, 47.44)], maxZoom: 17))
        model.insets.bottom = 480
        #expect(await until { model.shows(trip, maxZoom: 17) })
        let moves = model.moves
        model.gesture(.pan)
        #expect(model.moves == moves + 1)
    }

    /// The first position comes when the map sleeps: it is woken for a picture of the place, in 3D too, and sleeps on.
    @Test(arguments: [false, true]) func theFirstPositionWakesAMapThatSleeps(inWorld: Bool) async {
        let name = "map-host-tests-first-\(inWorld)", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let model = MapModel(defaults: defaults), host = model.hostView()
        host.dozes = .milliseconds(20)
        host.view.frame = screen.bounds
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        model.isAway = true
        #expect(await until { host.view.map.isHidden && model.isAsleep })
        let world = World("world")
        if inWorld {
            host.world = world
            host.showsFlat = false
        }
        model.located(Self.hb)
        #expect(!host.view.map.isHidden && model.isAsleep, "for the layers it sleeps on")
        #expect(world.behinds == (inWorld ? [true] : []), "the world gets its land there meanwhile")
        #expect(abs(host.frame.center.latitude - Self.hb.latitude) < 1e-4 && abs(host.frame.zoom - 15) < 0.05)
        #expect(await until { host.view.map.isHidden })
        model.located(Self.c(8.55, 47.38))
        #expect(host.view.map.isHidden, "only the first one moves it")
    }

    /// What is opened stays in sight: neither the first position, coming later, nor who is followed takes the map away from it, and it is not left
    /// under the sheet.
    @Test func whatIsOpenedIsAndStaysInSight() async throws {
        let name = "map-host-tests-reveal", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let model = MapModel(defaults: defaults), host = model.hostView()
        host.view.frame = screen.bounds
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        #expect(await until { host.isReady && host.projection() != nil })
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 400, right: 0)
        func isInMiddle(_ c: CLLocationCoordinate2D) -> Bool {
            let p = host.view.point(for: c)
            return abs(p.x - host.freeRect.midX) < 2 && abs(p.y - host.freeRect.midY) < 2
        }
        // on the map as it begins, where nobody chose to be
        let first = host.view.coordinate(at: CGPoint(x: 150, y: 250))
        #expect(host.sees(first) && !model.isInSight(first))
        model.reveal(first, zoom: 15.5)
        model.located(Self.hb)
        #expect(await until { isInMiddle(first) })
        // what is seen stays where it is, what lies under the sheet or further away does not
        let near = host.view.coordinate(at: CGPoint(x: 150, y: 250)), under = host.view.coordinate(at: CGPoint(
            x: 150,
            y: 700
        )), moves = model.moves
        model.reveal(near, zoom: 15.5)
        #expect(model.moves == moves && isInMiddle(first))
        model.reveal(under, zoom: 15.5)
        #expect(await until { isInMiddle(under) })
        // right after the map went somewhere, before it says so
        model.setCamera(center: Self.hb, zoom: 16, duration: 0)
        model.reveal(under, zoom: 15.5)
        #expect(await until { isInMiddle(under) } && abs(host.frame.zoom - 16) < 0.01)
        // while the traveller is followed
        model.located(Self.hb)
        model.follow = .location
        #expect(await until { isInMiddle(Self.hb) })
        let next = host.view.coordinate(at: CGPoint(x: 150, y: 250))
        model.reveal(next, zoom: 15.5)
        #expect(!model.isFollowing)
        #expect(await until { isInMiddle(next) })
    }

    @Test func mapCreditFadesOnce() async {
        #expect(!host.view.credit.isHidden)
        let window = UIWindow(frame: screen.bounds)
        window.addSubview(screen)
        defer { screen.removeFromSuperview() }
        #expect(host.debugCreditCounting)
        model.isCovered = true
        #expect(!host.debugCreditCounting)
        model.covered = 870
        model.isCovered = false
        #expect(!host.debugCreditCounting)
        model.covered = 300
        #expect(host.debugCreditCounting)
        #expect(await until { host.view.credit.isHidden })
        model.covered = 0
        #expect(host.view.credit.isHidden)
    }

    @Test func accessibleZoomDismissesCreditImmediately() {
        #expect(!host.view.credit.isHidden)
        host.view.handle.accessibilityIncrement()
        #expect(host.view.credit.isHidden)
        host.placeCredit()
        #expect(host.view.credit.isHidden)
    }

    @Test func whoTheMapIsFromStandsAboveWhateverCoversIt() async {
        #expect(await until { layer.settled > 0 })
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 400, right: 0)
        let credit = host.view.credit
        model.covered = 384
        #expect(!credit.isHidden && credit.frame.maxY == 874 - 404 && credit.bounds.width > 20)
        model.covered = 620
        #expect(!credit.isHidden && credit.frame.maxY == 874 - 640)
        model.covered = 850
        #expect(credit.isHidden)
    }

    @Test func layersMakeRoomForEachOther() {
        let hike = Layer()
        model.add(hike)
        layer.surface.setStops(.edges)
        hike.surface.setStops(MapStops.none)
        #expect(model.shownStops == .none)
        model.remove(hike)
        #expect(model.shownStops == .edges)
        layer.surface.setStops(nil)
        #expect(model.shownStops == .all)
    }

    @Test func voiceOverMovesAndZoomsTheMap() async {
        #expect(await until { layer.settled > 0 })
        let map = host.view.handle
        #expect(map.isAccessibilityElement && map.accessibilityTraits.contains(.adjustable))
        map.accessibilityIncrement()
        #expect(await until { abs(model.zoom - 16) < 0.01 })
        map.accessibilityDecrement()
        #expect(await until { abs(model.zoom - 15) < 0.01 && abs(model.center.longitude - Self.hb.longitude) < 1e-4 })
        #expect(map.accessibilityScroll(.left))
        #expect(await until {
            model.center.longitude > Self.hb.longitude + 0.002 && abs(model.center.latitude - Self.hb.latitude) < 1e-4
        })
    }

    @Test func voiceOverOpensAThingOrPicksItsPlace() {
        host.activated("a", of: layer.surface, at: Self.hb)
        #expect(layer.tapped == ["a"])
        var picked: CLLocationCoordinate2D?
        model.pickPoint = { picked = $0 }
        host.activated("b", of: layer.surface, at: Self.hb)
        #expect(layer.tapped == ["a"] && picked?.latitude == Self.hb.latitude)
    }

    // MARK: A pin in the hand

    /// The finger on the pin's head; its foot is where it stands.
    private func head(_ id: String) -> CGPoint {
        let foot = host.view.point(for: layer.surface.markers[id]!.coordinate)
        return CGPoint(x: foot.x, y: foot.y - 18)
    }
    private func far(_ id: String, from p: CGPoint) -> CGFloat {
        let at = host.view.point(for: layer.surface.markers[id]!.coordinate)
        return hypot(at.x - p.x, at.y - p.y)
    }

    @Test func aPinIsHeldAndLetGoElsewhere() async {
        #expect(await until { layer.settled > 0 })
        layer.surface.setMarkers([marker("end") { $0.isMovable = true }, marker("stop", Self.c(8.545, 47.3779))])
        #expect(!host.lift(at: head("stop")), "that one stays where it is")
        #expect(!host.lift(at: CGPoint(x: 40, y: 200)), "nothing there")
        let moving = (host.view.map.gestureRecognizers ?? []).filter(\.isEnabled), p = head("end")
        #expect(!moving.isEmpty)
        #expect(host.lift(at: p))
        #expect(moving.allSatisfy { !$0.isEnabled }, "the map stays still under it")
        #expect(layer.surface.markers["end"]?.isLifted == true)
        host.drag(to: CGPoint(x: p.x + 60, y: p.y - 40))
        // (its foot is over the finger, or nobody would see where it points)
        let foot = CGPoint(x: p.x + 60, y: p.y - 40 + 18 - 28)
        #expect(far("end", from: foot) < 1)
        // what the layer draws meanwhile does not take it out of the hand
        layer.surface.setMarkers([marker("end") { $0.isMovable = true; $0.name = "Zug" }])
        #expect(far("end", from: foot) < 1)
        #expect(layer.pins.isEmpty, "not before it is let go")
        host.letGo()
        #expect(layer.pins.map(\.id) == ["end"])
        #expect(far("end", from: foot) < 1)
        #expect(moving.allSatisfy(\.isEnabled) && layer.surface.markers["end"]?.isLifted == false)
        if let at = layer.pins.first?
            .at { let q = host.view.point(for: at); #expect(hypot(q.x - foot.x, q.y - foot.y) < 1) }
    }

    @Test func aPinThatMayNotStayGoesBack() async {
        #expect(await until { layer.settled > 0 })
        layer.surface.setMarkers([marker("end") { $0.isMovable = true }])
        let home = host.view.point(for: Self.hb), p = head("end")
        func isHome() -> Bool {
            far("end", from: home) < 1 && layer.surface.markers["end"]?.isLifted == false
        }
        // held, and not moved
        #expect(host.lift(at: p))
        host.letGo()
        #expect(layer.pins.isEmpty && isHome())
        #expect(await until { !host.isGliding })
        // the call that comes in
        #expect(host.lift(at: p))
        host.drag(to: CGPoint(x: p.x + 60, y: p.y))
        host.letGo(isCancelled: true)
        #expect(layer.pins.isEmpty && isHome())
        #expect(await until { !host.isGliding })
        // over the sheet
        model.covered = 300
        #expect(host.lift(at: p))
        host.drag(to: CGPoint(x: p.x, y: 700))
        host.letGo()
        #expect(layer.pins.isEmpty && isHome())
        #expect(await until { !host.isGliding })
        // its layer does not take it there
        layer.takesPins = false
        #expect(host.lift(at: p))
        host.drag(to: CGPoint(x: p.x + 60, y: p.y))
        host.letGo()
        #expect(layer.pins.count == 1 && isHome())
        #expect(await until { !host.isGliding })
        // gone while it was held
        #expect(host.lift(at: p))
        layer.surface.setMarkers([])
        host.drag(to: CGPoint(x: p.x + 60, y: p.y))
        host.letGo()
        #expect(layer.pins.count == 1 && layer.surface.markers.isEmpty)
    }

    @Test func onlyWhatIsMeantToBeSaidIsSaid() {
        layer.surface.setMarkers([
            marker("sign") { $0.spoken = "Platform 7" },
            marker("arrow") { $0.name = "drawn only" },
            marker("stop") { $0.name = "Bern"; $0.rank = .stop }
        ])
        #expect(layer.surface.markers["sign"]?.spoken == "Platform 7" && layer.surface.markers["arrow"]?
            .spoken == nil && layer.surface.markers["stop"]?.spoken == "Bern")
    }

    /// The map may still be on its way to rest when its model goes: it ends then, and asks nothing of it.
    /// Frames come before the style does, with nothing in them; and all of a map has come only long after the first trains. (Without a window the map draws none: they are said here.)
    @Test func theMapIsDrawnFromItsFirstFrameWithAStyle() async throws {
        let bare = MLNMapView(frame: screen.bounds, styleURL: URL(fileURLWithPath: "/nowhere/style.json"))
        try #require(bare.style == nil)
        host.mapViewDidFinishRenderingFrame(bare, fullyRendered: false)
        #expect(!model.hasDrawn)
        #expect(await until { host.view.map.style != nil })
        host.mapViewDidFinishRenderingFrame(host.view.map, fullyRendered: false)
        #expect(model.hasDrawn)
    }

    @Test func aMapWithoutItsModelIsStill() async throws {
        var model: MapModel? = MapModel(defaults: UserDefaults(suiteName: "map-host-tests")!)
        let host = try #require(model?.hostView()), layer = Layer(), screen = UIView(frame: CGRect(
            x: 0,
            y: 0,
            width: 402,
            height: 874
        ))
        host.view.frame = screen.bounds
        model?.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        #expect(await until { layer.settled > 0 })
        model?.setCamera(center: Self.c(8.5412, 47.3779), duration: 0)
        layer.surface.setMarkers([marker("one") { $0.name = "Zürich HB" }])
        model = nil
        #expect(!host.isReady)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        #expect(!host.isReady)
    }

    @Test func theMoreImportantNameHasTheRoom() async {
        #expect(await until { layer.settled > 0 })
        // (45 points apart: each name clear of the other's sign, not of its name)
        func named(_ id: String, _ importance: Double, open: Bool = false) -> MapMarker {
            marker(
                id,
                Self.c(8.5402 + importance * 0.00097, 47.3779)
            ) { $0.name = "Zürich HB"; $0.importance = importance; $0.selected = open }
        }
        layer.surface.setMarkers([named("second", 2), named("first", 1)])
        func shown(_ id: String) -> Bool {
            layer.surface.markers[id]?.nameSide != nil
        }
        #expect(await until { shown("first") && !shown("second") })
        layer.surface.setMarkers([named("second", 2, open: true), named("first", 1)])
        #expect(await until { shown("second") && !shown("first") })
    }

    /// Set in the middle of a move, with nothing after it: the names still come.
    @Test func namesComeWhateverTheMapIsDoing() async {
        #expect(await until { layer.settled > 0 })
        model.setCamera(center: Self.c(8.5410, 47.3779), duration: 0)
        layer.surface.setMarkers([marker("one", Self.c(8.5410, 47.3779)) { $0.name = "Zürich HB" }])
        model.setCamera(center: Self.c(8.5412, 47.3779), duration: 0)
        #expect(await until { layer.surface.markers["one"]?.nameSide != nil })
        let host = model.hostView()
        #expect(await until { !host.isMoving })
    }

    @Test func theDotIsFollowed() async {
        model.showsUser = true
        model.located(Self.hb)
        model.follow = .location
        let next = Self.c(8.5412, 47.3779)
        model.located(next)
        #expect(await until { abs(model.center.longitude - next.longitude) < 1e-5 })
        #expect(model.follow == .location)
        model.setCamera(center: Self.hb, duration: 0)
        #expect(model.follow == .none)
    }

    /// The journey's lines: without one nothing is made for them; with one MapLibre's own line stands until ours can be drawn, and never neither.
    @Test func aJourneysLineIsThereFromTheFirstFrame() async throws {
        #expect(await until { layer.surface != nil && host.view.map.style != nil })
        #expect(host.flowing == nil)
        let way = [Self.hb, Self.c(8.55, 47.38)]
        layer.surface.setShapes([MapShape(id: "ride", geometry: .line(way), stroke: .red, flows: true)])
        let flowing = try #require(host.flowing), placed = try #require(layer.surface.shapes["ride"])
        #expect(flowing.lines.count == 1 && (flowing.isThere || !placed.layers.isEmpty) && layer.surface
            .isPlain == !flowing.isThere)
        // (the world covers the flat map: nobody sees the change, and it need not be drawn first)
        host.showsFlat = false
        #expect(await until { flowing.isThere || flowing.isBroken })
        #expect(flowing.isBroken || placed.layers.isEmpty && !layer.surface.isPlain)
        #expect(host.view.map.style?.layer(withIdentifier: FlatLines.identifier) != nil || flowing.isBroken)
    }
}
