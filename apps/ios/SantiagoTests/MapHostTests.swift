import CoreLocation
import Testing
import UIKit
@testable import Santiago

/// The map view itself, without a window: what the layers ask for is what the engine gets.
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
        /// Where its one pin stands that can be moved, and where that is while a finger has hold of it.
        var pin: CLLocationCoordinate2D?, held: CLLocationCoordinate2D?
        func grip(at point: CGPoint) -> (id: String, at: CLLocationCoordinate2D)? {
            pin.flatMap { at in
                let foot = surface.point(for: at)
                return hypot(point.x - foot.x, point.y - foot.y + 18) < 22 ? ("end", at) : nil
            }
        }
        func held(_ id: String, at coordinate: CLLocationCoordinate2D?) {
            held = coordinate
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

    @Test func aMoveAskedForBeforeTheMapIsThereIsMadeThen() async {
        #expect(await until { layer.settled > 0 })
        #expect(abs(model.center.latitude - Self.hb.latitude) < 1e-4 && abs(
            model.center.longitude - Self.hb.longitude
        ) <
            1e-4)
        #expect(abs(model.zoom - 15) < 0.05)
    }

    @Test func aMapNobodySeesSleepsAndIsThereAtOnceAgain() async {
        let map = host.view.engine
        host.dozes = .milliseconds(20)
        #expect(!model.isAsleep)
        model.isAway = true
        #expect(!map.isHidden, "what comes over it still slides in")
        #expect(await until { map.isHidden && model.isAsleep })
        layer.surface.setMarkers([marker("a")])
        layer.surface.setMarkers([marker("a", Self.c(8.541, 47.378))], moving: 1)
        #expect(layer.surface.markers["a"]?.seenAt.longitude == 8.541, "nothing glides on it")
        model.isAway = false
        #expect(!map.isHidden && !model.isAsleep)
    }

    /// Left before all of its picture had come, it goes on behind the other page until that is there: opened again, nothing is missing.
    @Test func aMapSleepsOnceItIsWhole() async {
        let map = host.view.engine
        (host.isDrawn, host.isWhole) = (true, false)
        host.dozes = .milliseconds(200)
        model.isAway = true
        try? await Task.sleep(for: .milliseconds(500))
        #expect(!model.isAsleep && !map.isHidden)
        host.isWhole = true
        #expect(await until { model.isAsleep && map.isHidden })
    }

    /// Without a network it never is: the map sleeps all the same.
    @Test func aMapThatIsNeverWholeDoesNotStayAwake() async {
        (host.isDrawn, host.isWhole) = (true, false)
        host.dozes = .milliseconds(8)
        model.isAway = true
        #expect(await until { model.isAsleep && host.view.engine.isHidden })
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
        #expect(!host.isReady && !host.view.engine.isHidden, "it fell asleep after its model had gone")
        #expect(layer.surface.isCovered == false)
    }

    /// The app starts on Now, and the map may be laid out before anybody says so.
    @Test func theMapKnowsFromTheStartThatItIsNotOnShow() {
        let app = AppModel(kante: KanteClient(baseURL: nil))
        #expect(app.page == .now && app.map.away == .page)
    }

    /// A start of the app on another page, where the map is made in steps: a map that was looked at the last time, or never.
    private struct Start {
        let model: MapModel, host: MapHost, screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874)),
            defaults: UserDefaults
        var ahead: EarlyMap { EarlyMap.last(in: defaults) }
        var map: MapEngineView { host.view.engine }
        /// The engine has begun, and nobody has hidden it.
        var draws: Bool { !map.isHidden }
        /// - Parameter fell: the app went over the map being made the last time
        init(
            _ name: String,
            used: Bool = false,
            fell: Bool = false,
            isWhole: Bool = true,
            isActive: Bool = true,
            dozes: Duration = .milliseconds(20),
            _ away: MapModel.Away = .page
        ) {
            defaults = UserDefaults(suiteName: "map-host-tests-\(name)")!
            defaults.removePersistentDomain(forName: "map-host-tests-\(name)")
            if used || fell {
                var a = EarlyMap()
                a.start(build: MapDiary.app)
                if used { _ = a.looked() }
                if fell { _ = a.making(true) }
                a.keep(in: defaults)
            }
            model = MapModel(defaults: defaults)
            (model.in3D, model.isMadeInSteps, model.away) = (true, true, away)
            host = model.hostView()
            (host.dozes, host.isDrawn, host.isWhole) = (dozes, true, isWhole)
            host.isActive = { isActive }
            host.view.frame = screen.bounds
            screen.addSubview(host.view)
            screen.layoutIfNeeded()
        }
    }

    /// The app starts on Now: the map is made behind it, and the mark is set for just as long.
    @Test func theMapIsMadeBehindAnotherPage() async {
        let s = Start("ahead", isWhole: false, dozes: .milliseconds(400))
        #expect(!s.draws, "not in the way of the first picture")
        #expect(await until { s.draws })
        #expect(s.ahead.isMaking && s.ahead.starts == 1 && !s.model.wasLookedAt)
        s.host.leavesFront()
        #expect(!s.ahead.isMaking, "from here on it may be ended by hand")
        s.host.cameBack()
        #expect(s.ahead.isMaking)
        s.host.isWhole = true
        #expect(await until { s.model.isAsleep && !s.draws })
        #expect(!s.ahead.isMaking)
        s.model.isAway = false
        #expect(s.draws && s.model.wasLookedAt && s.ahead.starts == 0)
        // Left half made it is made behind the other page again.
        s.host.isWhole = false
        s.model.isAway = true
        #expect(s.ahead.isMaking)
    }

    /// The start after one the app did not outlive leaves it. That the map falls asleep in it all the same says nothing: the count stays.
    @Test func theStartThatLeavesItForgetsNothing() async {
        let s = Start("fell", fell: true)
        #expect(await until { s.model.isAsleep && s.ahead.falls > 0 })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(s.ahead.falls == 1 && !s.draws)
        s.model.isAway = false
        #expect(s.draws, "but it is there for who opens the map")
        // One that comes to its end behind the page is another thing.
        let t = Start("made", dozes: .milliseconds(400))
        #expect(await until { t.draws })
        #expect(await until { t.model.isAsleep && !t.ahead.isMaking })
        #expect(t.ahead.falls == 0)
    }

    /// Short of memory behind another page it sleeps at once.
    @Test func shortOfMemoryBehindAPageItSleeps() async {
        let s = Start("memory", used: true, isWhole: false, dozes: .seconds(60))
        #expect(await until { s.draws })
        s.host.shortOfMemory()
        #expect(s.model.isAsleep && !s.draws && !s.ahead.isMaking)
        s.host.cameBack()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!s.draws)
        s.model.isAway = false
        #expect(s.draws)
    }

    /// The app goes to the background from another page: a map nobody has looked at gives all of it back, one that somebody has does not.
    @Test func inTheBackgroundNothingIsKeptOfAMapNobodySaw() async {
        let s = Start("background", dozes: .seconds(60))
        #expect(await until { s.draws })
        s.host.wentBehind()
        #expect(s.map.givenBack == 1)
        s.host.cameBack()
        s.model.isAway = false
        s.model.isAway = true
        s.host.wentBehind()
        #expect(s.map.givenBack == 1, "somebody has looked at it")
    }

    /// A followed trip keeps the app going in the pocket, and iOS ends the biggest of such apps first: after a while all of the map goes, or at once where memory is short,
    /// whatever page is in front.
    @Test(arguments: [true, false], [true, false]) func aFollowedTripInThePocketKeepsNoMap(
        isShort: Bool,
        isAway: Bool
    ) async {
        let s = Start("pocket-\(isShort)-\(isAway)", dozes: .seconds(60)), map = s.map
        s.model.isAway = false
        s.model.isAway = isAway
        #expect(s.draws)
        // Nothing goes on in the background: iOS stops the app, and it is to be as it was.
        s.host.keeps = 0.05
        var goesOn = false
        s.model.goesOnUnseen = { goesOn }
        s.host.wentBehind()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(map.givenBack == 0)
        s.host.cameBack()
        // A trip is. (Nobody has the camera: a pan has taken it from them.) A short look at something else.
        goesOn = true
        s.host.keeps = 60
        s.host.wentBehind()
        s.host.cameBack()
        #expect(map.givenBack == 0)
        if isShort { s.host.wentBehind(); s.host.shortOfMemory() } else {
            // iOS had stopped the app, and the wait ends late: maybe somebody opens it. Nobody does: the next one counts.
            (s.host.keeps, s.host.lates) = (0.05, -1)
            s.host.wentBehind()
            try? await Task.sleep(for: .milliseconds(200))
            #expect(map.givenBack == 0)
            s.host.lates = 5
        }
        #expect(await until { map.givenBack == 1 } && s.model.in3D)
        s.host.cameBack()
        #expect(isAway || s.draws)
    }

    /// The phone is locked while the map is drawn behind another page (a followed trip may keep the app going): that ends at once, a place that comes then draws nothing
    /// either, and it goes on once the app is back.
    @Test func nothingIsDrawnInTheBackground() async {
        let s = Start("background-ends", isWhole: false, dozes: .seconds(60))
        s.model.isAway = false
        s.model.isAway = true
        #expect(s.draws)
        s.host.leavesFront()
        s.host.wentBehind()
        #expect(!s.draws && !s.model.isAsleep)
        s.host.open(at: Self.c(7.44, 46.95))
        #expect(!s.draws)
        (s.host.dozes, s.host.isDrawn, s.host.isWhole) = (.milliseconds(20), true, true)
        s.host.cameBack()
        #expect(s.draws)
        #expect(await until { s.model.isAsleep && !s.draws })
        // On show it stays as it is: iOS takes the app's picture for the switcher.
        s.model.isAway = false
        s.host.wentBehind()
        #expect(s.draws)
    }

    /// Only with the app in front is anything begun: it may be on its way to the background.
    @Test func nothingIsMadeWhileTheAppIsNotInFront() async {
        let s = Start("inactive", isActive: false, dozes: .seconds(60))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!s.draws && s.ahead.starts == 0)
        s.host.isActive = { true }
        s.host.cameBack()
        #expect(await until { s.draws })
    }

    /// The camera, a station in 3D and a piste map need the phone for themselves: what is missing on the map is not waited for.
    @Test func underTheCameraTheMapSleepsWithWhatItHas() async {
        let s = Start("under", isWhole: false, dozes: .milliseconds(100))
        #expect(await until { s.draws })
        s.model.away = .under
        #expect(await until { s.model.isAsleep && !s.draws })
        #expect(!s.host.isWhole)
    }

    /// As long as it draws behind another page the map is in the screen's picture (`RootView`). Not when it sleeps, in front, under what covers
    /// the whole screen, or in the background.
    @Test func behindAPageItIsInTheScreensPictureWhileItDraws() async {
        let s = Start("drawn-behind", isWhole: false, dozes: .milliseconds(400))
        #expect(await until { s.draws } && s.model.isDrawnBehind)
        s.host.wentBehind()
        #expect(!s.model.isDrawnBehind && !s.draws)
        s.host.cameBack()
        #expect(s.model.isDrawnBehind && s.draws)
        s.host.isWhole = true
        #expect(await until { s.model.isAsleep })
        #expect(!s.model.isDrawnBehind && !s.draws)
        s.model.away = .no
        #expect(!s.model.isDrawnBehind && s.draws)
        s.model.away = .page
        #expect(s.model.isDrawnBehind && s.draws)
        s.model.away = .under
        #expect(!s.model.isDrawnBehind)
    }

    /// While the page in front is scrolled (UIKit's run loop says so) the map behind it draws nothing, and goes on after that.
    @Test func theMapBehindAScrolledPageStandsStill() async {
        let s = Start("scroll", isWhole: false, dozes: .seconds(60))
        #expect(await until { s.draws })
        // (as when a finger drags a list)
        func drag() -> Bool {
            final class Look { var wasHidden: Bool? }
            let look = Look(), map = s.map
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
        #expect(await until { s.draws } && !s.model.isAsleep)
        s.model.isAway = false
        #expect(!drag(), "the map itself is not a page behind")
    }

    @Test func aShortLookElsewhereDoesNotPutTheMapToSleep() async {
        host.dozes = .milliseconds(200)
        model.isAway = true
        try? await Task.sleep(for: .milliseconds(20))
        model.isAway = false
        try? await Task.sleep(for: .seconds(2))
        #expect(!host.view.engine.isHidden && !model.isAsleep)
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

    /// What the engine is told of the lines, areas and dots of a layer: each layer has its own set, and one that did not change is not told again.
    @Test func theEngineIsToldOfTheShapes() async throws {
        let other = Layer(), closed = MapShape(
            id: "slope",
            geometry: .area([Self.hb, Self.c(8.55, 47.38), Self.c(8.55, 47.37)]),
            stroke: .red,
            fill: .blue,
            band: .areas
        )
        model.add(other)
        layer.surface.setShapes([line("way", .journey, order: 2) {
            $0.zooms = ZoomSpan(from: 9, to: 16)
            $0.width = ZoomCurve([(10, 2), (16, 6)])
            ($0.dash, $0.alpha, $0.rank) = ([1, 2], 0.4, .line)
        }])
        other.surface.setShapes([closed])
        #expect(layer.surface.number != other.surface.number)
        let way = try #require(layer.surface.told.first), slope = try #require(other.surface.told.first)
        #expect(way.lines?.first?.count == 3 && way.lines?.first?.first == [8.5402, 47.3779] && way.area == nil)
        #expect(way.width == [[10, 2], [16, 6]] && way.dash == [1, 2] && way.zooms == [8.99, 15.99] && way.tap == "way")
        #expect(abs((way.stroke?.last ?? 0) - 0.4) < 1e-6 && way.fill == nil)
        #expect(slope.area?.first?.count == 3 && slope.fill != nil && slope.tap == nil && slope.zooms == nil)
        #expect(way.order > slope.order, "a journey lies over the slopes")
        layer.surface.setShapes([])
        #expect(layer.surface.told.isEmpty)
        model.remove(other)
    }

    /// Dynamic colours are those of the ground that is seen.
    @Test func shapesHaveTheColoursOfTheGround() async throws {
        let ink = UIColor { $0.userInterfaceStyle == .dark ? .white : .black }
        let s = MapShape(id: "way", geometry: .line([Self.hb, Self.c(8.55, 47.38)]), stroke: ink)
        func told(_ dark: Bool) -> [Double]? {
            s.told(MapTheme(dark: dark, satellite: false, textScale: 1))?.stroke
        }
        #expect(told(false) == [0, 0, 0, 1] && told(true) == [1, 1, 1, 1])
    }

    /// (it ended the app once)
    @Test func aPlaceThatIsNoneMovesNothing() async {
        #expect(await until { layer.settled > 0 })
        let was = host.view.engine.now.view
        for (at, zoom) in [
            (CLLocationCoordinate2D(latitude: .nan, longitude: 7.4), 12.0),
            (CLLocationCoordinate2D(latitude: 46.9, longitude: 7.4), .nan)
        ] {
            host.move(center: at, zoom: zoom, distance: nil, heading: nil, pitch: nil, duration: 0, curve: .smooth)
        }
        let now = host.view.engine.now.view
        #expect(abs(now.lat - was.lat) < 1e-6 && abs(now.lon - was.lon) < 1e-6)
    }

    /// Far away the map is there at once, behind a picture of what was seen, which goes once the new ground is there.
    @Test func whatWasSeenStaysUntilThereIsGround() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            #expect(await until { host.isAtRest && host.view.curtain == nil })
            model.fit([Self.c(7.43, 46.94), Self.c(7.45, 46.95)])
            #expect(abs(host.view.engine.now.view.lon - 7.44) < 0.05)
            #expect(host.view.curtain != nil)
            #expect(await until { host.view.curtain == nil })
        }
    }

    /// On a tilted map names are laid out on the way, too: a stop that comes into view has its name before the map stands still.
    @Test func namesComeWhileTheMapTurns() async throws {
        #expect(await until { layer.settled > 0 })
        model.setCamera(center: Self.hb, zoom: 15, heading: 0, pitch: 50, duration: 0)
        layer.surface.setMarkers([
            marker("here") { $0.name = "Here" },
            marker("east", Self.c(8.5468, 47.3779)) { $0.name = "East" }
        ])
        let here = try #require(layer.surface.markers["here"]), east = try #require(layer.surface.markers["east"])
        #expect(await until { here.nameSide != nil && host.frame.pitch > 49 })
        #expect(east.nameSide == nil, "it is not on the screen")
        var named: Double?
        await onTheWay(0 ... 90) {
            model.setCamera(heading: $0, duration: 0)
            if east.nameSide != nil { named = named ?? $0 }
        }
        #expect(try #require(named) < 88)
    }

    /// What is followed in 3D keeps its tilt.
    @Test func whatIsFollowedKeepsItsTilt() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            model.in3D = true
            let follower = NSObject()
            model.takeCamera(follower) {}
            model.goAlong(zoom: 16, by: follower) { Self.hb }
            #expect(await until { host.leads && abs(host.frame.pitch - 45) < 0.1 && abs(host.frame.zoom - 16) < 0.01 })
            #expect(LiveGeo.distM(host.frame.center, Self.hb) < 1)
            model.releaseCamera(follower)
        }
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
        let map = host.view.engine, own = map.onStep
        var off = 0.0 as CGFloat, way = start - host.view.point(for: place).y
        map.onStep = {
            own()
            let now = host.view.point(for: place).y
            way = start - now
            off = max(off, abs((sign.view?.center.y ?? .infinity) - now))
        }
        defer { map.onStep = own }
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
        // (where that is on the map flies nowhere; a test cannot say it for its own app alone, so scripts/test-app.sh looks for it first)
        try #require(!UIAccessibility.isReduceMotionEnabled, "this is about the map without Reduce Motion")
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let far = Self.c(8.5700, 47.3950) // (across the town: to another one it would be there at once)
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

    /// A place is chosen while the phone is slow: the map is there and has not come to rest when the card's height is known at last, long after it was sent
    /// there. The place comes out from under the card all the same.
    @Test func whatTheMapWasSentToStaysAboveACardThatComesLate() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            let place = Self.c(8.3075, 47.0517) // (in another town: the map is there at once)
            model.insets = UIEdgeInsets(top: 62, left: 0, bottom: 140, right: 0)
            model.show(place, zoom: 15.5)
            layer.surface.setMarkers([marker("place", place) { $0.selected = true }])
            // (the sheet is open and has no height yet: the map is sent there anew with each of these, for as long as it waits for the sheet)
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < 1.1 {
                model.insets.bottom = model.insets.bottom == 16 ? 140 : 16
                try? await Task.sleep(for: .milliseconds(30))
            }
            // (no frame for longer than the way takes, and than the map waits)
            Thread.sleep(forTimeInterval: 0.6)
            #expect(!host.isAtRest)
            model.insets.bottom = 433
            #expect(await until { host.isAtRest })
            let p = host.view.point(for: place)
            #expect(abs(p.y - host.freeRect.midY) < 2 && abs(p.x - 201) < 2, "it is at \(p), free is \(host.freeRect)")
        }
    }

    /// The engine counts two taps itself, and has to hear at once that the first finger has gone. Held back until a recognizer has made up its mind, as
    /// UIKit does by itself, it came after the second finger: that is a tap with two fingers, and the map went further away.
    @Test func noRecognizerHoldsBackTheEndOfATouch() {
        let all = (host.view.gestureRecognizers ?? []) + (host.view.engine.gestureRecognizers ?? [])
        #expect(all.count >= 3)
        for g in all where g.allowedTouchTypes.contains(UITouch.TouchType.direct.rawValue as NSNumber) {
            #expect(!g.delaysTouchesEnded && !g.delaysTouchesBegan && !g.cancelsTouchesInView, "\(g)")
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

    /// Two taps lay a tilted map flat and switch 3D off, two more tilt it again, and it stays so at rest. Its zoom and its middle stay. (From far away they go nearer: the engine's.)
    @Test func twoTapsTiltTheMapAndLayItFlat() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            model.in3D = true
            model.setCamera(center: Self.hb, zoom: 15, duration: 0)
            #expect(await until { abs(host.frame.zoom - 15) < 0.01 && host.frame.pitch > 44.9 && host.isAtRest })
            func isThere(_ pitch: Double) async throws -> Bool {
                guard await until({ abs(host.frame.pitch - pitch) < 0.5 && host.isAtRest }) else { return false }
                try? await Task.sleep(for: .milliseconds(700))
                let middle = try #require(model.viewport).center
                return abs(host.frame.pitch - pitch) < 0.5 && abs(host.frame.zoom - 15) < 0.05 && LiveGeo.distM(
                    middle,
                    Self.hb
                ) < 5
            }
            for (pitch, is3D) in [(0.0, false), (45, true), (0, false)] {
                host.tiltByTaps()
                #expect(await until { model.in3D == is3D })
                let there = try await isThere(pitch)
                #expect(there, "\(host.frame.pitch)°, zoom \(host.frame.zoom), not \(pitch)°")
            }
        }
    }

    /// What is followed is followed on when two taps tilt the map or lay it flat.
    @Test func twoTapsKeepFollowing() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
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

    /// Off because it was too slow: another version tries again, the same one does not, and what was switched off by hand stays off.
    @Test func anotherVersionTries3DAgain() {
        func start(_ build: String, _ fall: MapDiary.Fall?) -> (wants: Bool, fall: MapDiary.Fall?) {
            let d = UserDefaults(suiteName: "map-3d-again-\(UUID())")!
            MapDiary(build: build).keep(in: d)
            d.set(fall?.rawValue, forKey: "santiago.world.fall")
            let m = MapModel(defaults: d)
            return (m.startAgain(false), m.fall)
        }
        let old = start("1.0 (1)", .slow), same = start(MapDiary.app, .slow), byHand = start("1.0 (1)", nil),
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

    /// The first position comes when the map sleeps: it is woken for a picture of the place, and sleeps on.
    @Test func theFirstPositionWakesAMapThatSleeps() async {
        let name = "map-host-tests-first", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let model = MapModel(defaults: defaults), host = model.hostView(), map = host.view.engine
        host.dozes = .milliseconds(20)
        host.view.frame = screen.bounds
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        model.isAway = true
        #expect(await until { map.isHidden && model.isAsleep })
        model.located(Self.hb)
        #expect(!map.isHidden && model.isAsleep, "for the layers it sleeps on")
        #expect(abs(host.frame.center.latitude - Self.hb.latitude) < 1e-4 && abs(host.frame.zoom - 15) < 0.05)
        #expect(await until { map.isHidden })
        model.located(Self.c(8.55, 47.38))
        #expect(map.isHidden, "only the first one moves it")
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
        #expect(await until { host.isReady })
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
    private func head() -> CGPoint {
        let foot = host.view.point(for: layer.pin!)
        return CGPoint(x: foot.x, y: foot.y - 18)
    }

    @Test func aPinIsHeldAndLetGoElsewhere() async {
        #expect(await until { layer.settled > 0 })
        layer.pin = Self.hb
        #expect(!host.lift(at: CGPoint(x: 40, y: 200)), "nothing there")
        let p = head(), was = host.view.engine.now.view
        #expect(host.lift(at: p))
        host.drag(to: CGPoint(x: p.x + 60, y: p.y - 40))
        // (its foot is over the finger, or nobody would see where it points)
        let foot = CGPoint(x: p.x + 60, y: p.y - 40 + 18 - 28)
        func isThere(_ c: CLLocationCoordinate2D?) -> Bool {
            c.map { let q = host.view.point(for: $0); return hypot(q.x - foot.x, q.y - foot.y) < 1 } == true
        }
        #expect(isThere(layer.held))
        #expect(layer.pins.isEmpty, "not before it is let go")
        host.letGo()
        #expect(layer.pins.map(\.id) == ["end"] && isThere(layer.pins.first?.at))
        #expect(layer.held == nil)
        let now = host.view.engine.now.view
        #expect(!host.isTouched && now.lon == was.lon && now.lat == was.lat, "the map stays still under it")
    }

    @Test func aPinThatMayNotStayGoesBack() async {
        #expect(await until { layer.settled > 0 })
        layer.pin = Self.hb
        let p = head()
        // held, and not moved
        #expect(host.lift(at: p))
        host.letGo()
        #expect(layer.pins.isEmpty && layer.held == nil)
        // the call that comes in
        #expect(host.lift(at: p))
        host.drag(to: CGPoint(x: p.x + 60, y: p.y))
        host.letGo(isCancelled: true)
        #expect(layer.pins.isEmpty && layer.held == nil)
        // over the sheet
        model.covered = 300
        #expect(host.lift(at: p))
        host.drag(to: CGPoint(x: p.x, y: 700))
        host.letGo()
        #expect(layer.pins.isEmpty && layer.held == nil)
        // its layer does not take it there
        layer.takesPins = false
        #expect(host.lift(at: p))
        host.drag(to: CGPoint(x: p.x + 60, y: p.y))
        host.letGo()
        #expect(layer.pins.count == 1 && layer.held == nil)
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

    /// Vehicles come with the first of it, long before all of it is there.
    @Test func theMapIsDrawnFromTheEnginesFirstFrame() async throws {
        #expect(!model.hasDrawn, "nobody sees it yet")
        try await inWindow { #expect(await until { model.hasDrawn }) }
    }

    /// There is one camera: the engine's.
    @Test func theEngineHasTheMapsCamera() {
        model.setCamera(center: Self.hb, zoom: 15, heading: 30, duration: 0)
        let now = host.view.engine.now
        #expect(abs(now.view.lon - Self.hb.longitude) < 1e-6 && abs(now.view.zoom - 15) < 1e-6 && abs(now.view
                .bearing - 30) < 1e-6)
        #expect(abs(now.bottom - model.insets.bottom) < 0.01)
    }

    /// The map may still be on its way to rest when its model goes: it ends then, and asks nothing of it.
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

}
