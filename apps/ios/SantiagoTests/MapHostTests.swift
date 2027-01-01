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
        /// Pins that were let go elsewhere.
        var pins: [(id: String, at: CLLocationCoordinate2D)] = []
        func moved(_ id: String, to coordinate: CLLocationCoordinate2D) -> Bool {
            pins.append((id, coordinate)); return true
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

    /// There is one camera: the engine's. A place that is none does not reach it (it ended the app once).
    @Test func aMoveAskedForBeforeTheMapIsThereIsMadeThen() async {
        #expect(await until { layer.settled > 0 })
        #expect(LiveGeo.distM(model.center, Self.hb) < 10 && abs(model.zoom - 15) < 0.05)
        model.setCamera(center: Self.hb, zoom: 14, heading: 30, duration: 0)
        func isThere() -> Bool {
            let now = host.view.engine.now.view
            return abs(now.lon - Self.hb.longitude) < 1e-6 && abs(now.zoom - 14) < 1e-6 && abs(now.bearing - 30) < 1e-6
        }
        #expect(isThere())
        for (lat, zoom) in [(Double.nan, 12.0), (46.9, .nan)] {
            host.move(center: Self.c(7.4, lat), zoom: zoom, distance: nil, heading: nil, pitch: nil, duration: 0,
                      curve: .smooth)
        }
        #expect(isThere())
    }

    /// (Without a network it is never whole, and sleeps all the same.)
    @Test func aMapNobodySeesSleepsAndIsThereAtOnceAgain() async {
        let map = host.view.engine
        (host.isDrawn, host.isWhole, host.dozes) = (true, false, .milliseconds(200))
        model.isAway = true
        try? await Task.sleep(for: .milliseconds(20))
        model.isAway = false
        try? await Task.sleep(for: .seconds(2))
        #expect(!map.isHidden && !model.isAsleep, "only a short look elsewhere")
        host.dozes = .milliseconds(20)
        model.isAway = true
        #expect(!map.isHidden, "what comes over it still slides in")
        #expect(await until { map.isHidden && model.isAsleep })
        layer.surface.setMarkers([marker("a")])
        layer.surface.setMarkers([marker("a", Self.c(8.541, 47.378))], moving: 1)
        #expect(layer.surface.markers["a"]?.seenAt.longitude == 8.541, "nothing glides on it")
        model.isAway = false
        #expect(!map.isHidden && !model.isAsleep)
    }

    /// Who is followed walks on while another page is on show: the map stands still behind it, and goes to them as it is opened.
    @Test func aFollowedMapStandsStillBehindAnotherPage() async {
        #expect(await until { layer.settled > 0 })
        model.showsUser = true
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
        #expect(model.follow == .location)
        model.setCamera(center: Self.hb, duration: 0)
        #expect(model.follow == .none)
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
        let app = AppModel(kante: KanteClient(baseURL: nil))
        #expect(app.page == .now && app.map.away == .page, "known from the start")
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

    /// Short of memory behind another page it sleeps at once. In the background a map nobody has looked at gives all of it back, one that somebody has does not.
    @Test func ofAMapNobodySeesLittleIsKept() async {
        let s = Start("memory", used: true, isWhole: false, dozes: .seconds(60))
        #expect(await until { s.draws })
        s.host.shortOfMemory()
        #expect(s.model.isAsleep && !s.draws && !s.ahead.isMaking)
        s.host.cameBack()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!s.draws)
        s.model.isAway = false
        #expect(s.draws)
        let t = Start("background", dozes: .seconds(60))
        #expect(await until { t.draws })
        t.host.wentBehind()
        #expect(t.map.givenBack == 1)
        t.host.cameBack()
        t.model.isAway = false
        t.model.isAway = true
        t.host.wentBehind()
        #expect(t.map.givenBack == 1, "somebody has looked at it")
    }

    /// A followed trip keeps the app going in the pocket, and iOS ends the biggest of such apps first: after a while all of the map goes, or at once where memory is short,
    /// whatever page is in front.
    @Test(arguments: [(true, false), (false, true)])
    func aFollowedTripInThePocketKeepsNoMap(isShort: Bool, isAway: Bool) async {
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
    /// either, and it goes on once the app is back. And only with the app in front is anything begun.
    @Test func nothingIsDrawnInTheBackground() async {
        let t = Start("inactive", isActive: false, dozes: .seconds(60))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!t.draws && t.ahead.starts == 0)
        t.host.isActive = { true }
        t.host.cameBack()
        #expect(await until { t.draws })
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
        // The camera, a station in 3D and a piste map need the phone for themselves: what is missing is not waited for.
        (s.host.isWhole, s.host.dozes) = (false, .milliseconds(20))
        s.model.away = .under
        #expect(!s.model.isDrawnBehind)
        #expect(await until { s.model.isAsleep && !s.draws } && !s.host.isWhole)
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

    @Test func onlyWhatChangedIsChanged() async {
        layer.surface.setMarkers([marker("a"), marker("b"), marker("c")])
        let a = layer.surface.markers["a"], b = layer.surface.markers["b"]
        layer.surface.setMarkers([marker("a"), marker("b", Self.c(8.5403, 47.378)) { $0.selected = true }, marker("d")])
        #expect(layer.surface.markers["a"] === a && layer.surface.markers["b"] === b)
        #expect(b?.coordinate.longitude == 8.5403 && b?.marker.selected == true)
        #expect(await until { markers == ["a", "b", "d"] })
        #expect(abs((a?.view?.center.x ?? 0) - host.view.point(for: Self.hb).x) < 0.1)
        // what only turns is only turned, and where it is told to it glides
        layer.surface.setMarkers([marker("a") { $0.rotation = 100 }, marker("b"), marker("d")])
        let icon = a?.view?.subviews.last?.transform ?? .identity
        #expect(a?.marker.rotation == 100 && abs(atan2(icon.b, icon.a) - 100 * .pi / 180) < 0.001)
        let to = Self.c(8.5410, 47.3779)
        layer.surface.setMarkers([marker("a", to), marker("b"), marker("d")], moving: 0.3)
        #expect(a?.coordinate.longitude == to.longitude && (a?.seenAt.longitude ?? 9) < to.longitude)
        #expect(await until {
            a?.seenAt.longitude == to.longitude && abs((a?.view?.center.x ?? 0) - host.view.point(for: to).x) < 0.1
        })
        // far off the screen it needs no view
        layer.surface.moveMarkers(["a": Self.c(8.7, 47.3), "nobody": Self.hb])
        #expect(a?.coordinate.longitude == 8.7 && a?.marker.coordinate.latitude == 47.3 && markers == ["b", "d"])
        model.remove(layer)
        #expect(layer.surface.markers.isEmpty)
        #expect(await until { host.view.board.subviews.isEmpty })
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
        // Dynamic colours are those of the ground that is seen, and names are white on pictures.
        let ink = UIColor { $0.userInterfaceStyle == .dark ? .white : .black }, name = MapNameStyle(
            ink: 0x176B87,
            darkInk: 0x65B5CE
        )
        for dark in [false, true] {
            let theme = MapTheme(dark: dark, satellite: false, textScale: 1)
            let told = MapShape(id: "way", geometry: .line([Self.hb, Self.c(8.55, 47.38)]), stroke: ink).told(theme)
            #expect(told?.stroke == (dark ? [1, 1, 1, 1] : [0, 0, 0, 1]))
            #expect(name.color(theme) == UIColor(hex: dark ? 0x65B5CE : 0x176B87))
            #expect(name.color(MapTheme(dark: dark, satellite: true, textScale: 1)) == .white)
        }
        // And each layer may have the map's own stops make room.
        layer.surface.setStops(.edges)
        other.surface.setStops(MapStops.none)
        #expect(model.shownStops == .none)
        model.remove(other)
        #expect(model.shownStops == .edges)
    }

    /// Far away the map is there at once, behind a picture of what was seen, which goes once the new ground is there.
    @Test func whatWasSeenStaysUntilThereIsGround() async throws {
        #expect(await until { layer.settled > 0 })
        #expect(!model.hasDrawn, "nobody sees it yet")
        try await inWindow {
            #expect(await until { model.hasDrawn })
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
        // (set in the middle of a move, with nothing after it)
        layer.surface.setMarkers([marker("one", Self.c(8.5410, 47.3779)) { $0.name = "Zürich HB" }])
        model.setCamera(center: Self.c(8.5412, 47.3779), duration: 0)
        #expect(await until { layer.surface.markers["one"]?.nameSide != nil && !host.isMoving })
    }

    /// What has room the engine says, for the signs of all layers together. Who the map is from is never covered.
    @Test func signsAndNamesAreThereWhereTheEngineSaysSo() async throws {
        #expect(await until { layer.settled > 0 })
        let other = Layer(), credit = host.view.credit
        model.add(other)
        #expect(!credit.isHidden && credit.bounds.width > 20)
        let under = host.view.coordinate(at: CGPoint(x: credit.frame.midX, y: credit.frame.midY))
        func sign(_ id: String, _ at: CLLocationCoordinate2D, _ importance: Double = 0) -> MapMarker {
            marker(id, at) { ($0.band, $0.importance, $0.rank) = (.places, importance, .place) }
        }
        layer.surface.setMarkers([sign("bar", Self.hb, 5), sign("cafe", under)])
        other.surface.setMarkers([sign("bike", Self.c(8.5403, 47.3779)), marker("stop", Self.c(8.5440, 47.3779)) {
            $0.name = "Central"
        }])
        let bar = try #require(layer.surface.markers["bar"]), cafe = try #require(layer.surface.markers["cafe"])
        let bike = try #require(other.surface.markers["bike"]), stop = try #require(other.surface.markers["stop"])
        #expect(await until { bike.isThere && bike.view != nil && stop.nameSide != nil })
        #expect(!bar.isThere && bar.spoken == nil && !cafe.isThere)
        model.setCamera(center: under, zoom: 19, duration: 0)
        #expect(await until { cafe.isThere && cafe.view != nil })
        model.setCamera(center: Self.hb, duration: 0)
        #expect(await until { bar.isThere && bike.isThere && bar.view != nil }, "nearer both have room")
        model.remove(other)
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
            final class Follower { var lost = 0 }
            let follower = Follower()
            func isInMiddle() -> Bool {
                let p = host.view.point(for: at); return hypot(
                    p.x - host.freeRect.midX,
                    p.y - host.freeRect.midY
                ) < 2
            }
            model.goAlong(by: follower) { at }
            #expect(!model.isFollowing, "not without the camera")
            model.takeCamera(follower, losesTo: [.pan]) { follower.lost += 1 }
            model.goAlong(zoom: 16, by: follower) { at }
            await onTheWay(1 ... 20) { at = LiveGeo.offset(Self.hb, east: $0 * 2, north: 0) }
            #expect(await until { host.leads && isInMiddle() && abs(host.frame.zoom - 16) < 0.01 })
            model.insets.bottom = 450
            #expect(await until { isInMiddle() })
            host.zoomed(byTaps: -1)
            host.zoomed(byTaps: -1)
            #expect(await until { abs(host.frame.zoom - 14) < 0.01 && isInMiddle() })
            model.gesture(.zoom)
            #expect(model.isFollowing && follower.lost == 0)
            model.gesture(.pan)
            #expect(!model.isFollowing && follower.lost == 1)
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
    @Test func signsGoWithTheMapWhileOnlyTheSheetMoves() async throws {
        let pitch = 50.0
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

    /// The engine counts two taps itself, and has to hear at once that the first finger has gone. Held back until a recognizer has made up its mind, as
    /// UIKit does by itself, it came after the second finger: that is a tap with two fingers, and the map went further away.
    @Test func noRecognizerHoldsBackTheEndOfATouch() {
        let all = (host.view.gestureRecognizers ?? []) + (host.view.engine.gestureRecognizers ?? [])
        #expect(all.count >= 3)
        for g in all where g.allowedTouchTypes.contains(UITouch.TouchType.direct.rawValue as NSNumber) {
            #expect(!g.delaysTouchesEnded && !g.delaysTouchesBegan && !g.cancelsTouchesInView, "\(g)")
        }
    }

    /// Too slow for 3D: the map goes flat, but not while it goes along with something. That asks for 60 frames a second, whatever the screen can do, and keeps
    /// its tilt. Two taps (the engine counts them) switch 3D off and on, and what is followed is followed on.
    @Test func whatIsFollowedIn3DStaysIn3D() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            #expect(host.beat == 0)
            model.in3D = true
            let follower = NSObject()
            model.takeCamera(follower) {}
            model.goAlong(zoom: 16, by: follower) { Self.hb }
            #expect(await until { host.leads && abs(host.beat - 1 / 60) < 0.0001 })
            model.giveUp3D()
            #expect(model.in3D && model.fall == nil)
            #expect(await until { abs(host.frame.pitch - 45) < 0.1 && abs(host.frame.zoom - 16) < 0.01 })
            for pitch in [0.0, 45] {
                host.tiltByTaps()
                #expect(await until {
                    host.leads && abs(host.frame.pitch - pitch) < 0.5 && abs(host.frame.zoom - 16) < 0.05
                })
                #expect(model.isFollowing && model.in3D == (pitch > 0))
            }
            model.releaseCamera(follower)
            #expect(await until { host.beat == 0 })
            model.giveUp3D()
            #expect(!model.in3D && model.fall == .slow)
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
        // Whoever waits for the map to be seen does not wait on once they are called off.
        model.isCovered = true
        let waits = Task { await model.comesInSight() }, late = Task { await model.comesInSight() }
        late.cancel() // (before it has begun)
        await late.value
        waits.cancel()
        await waits.value
        #expect(!model.isSeen)
    }

    /// The engine is told what the sheet covers and what is chosen, and decides what becomes of the camera (crates/map/src/aim.rs).
    @Test func theEngineIsToldOfTheSheetAndOfWhatIsChosen() async {
        #expect(await until { layer.settled > 0 })
        model.insets = UIEdgeInsets(top: 60, left: 0, bottom: 20, right: 0)
        let trip = [Self.c(8.50, 47.30), Self.c(8.52, 47.44)]
        model.fit(trip, maxZoom: 17)
        #expect(model.shows(trip, maxZoom: 17) && !model.shows([Self.c(8.50, 47.30), Self.c(8.9, 47.44)], maxZoom: 17))
        model.insets.bottom = 480
        #expect(model.shows(trip, maxZoom: 17) && host.view.engine.now.covered.bottom == 480)
        let moves = model.moves
        model.gesture(.pan)
        #expect(model.moves == moves + 1)
        // moved by hand the ground stays; only what is chosen comes out
        model.insets.bottom = 100
        model.setCamera(center: Self.hb, zoom: 15, duration: 0)
        let low = host.view.coordinate(at: CGPoint(x: 120, y: 700))
        layer.surface.setMarkers([marker("stop", low) { $0.selected = true }])
        #expect(abs(host.view.point(for: low).y - 700) < 1, "it is seen as it is")
        model.insets.bottom = 450
        #expect(host.freeRect.contains(host.view.point(for: low)))
        #expect(await until { host.isAtRest })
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

    /// Who the map is from stands above whatever covers it, and fades once it was there for a while.
    @Test func mapCreditFadesOnce() async {
        #expect(await until { layer.settled > 0 })
        let credit = host.view.credit
        for (covered, foot) in [(384.0, 874.0 - 404), (620, 874 - 640)] {
            model.covered = covered
            #expect(!credit.isHidden && credit.frame.maxY == foot && credit.bounds.width > 20)
        }
        model.covered = 850
        #expect(credit.isHidden)
        model.covered = 0
        #expect(!credit.isHidden)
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

    @Test func voiceOverMovesAndZoomsTheMap() async {
        #expect(await until { layer.settled > 0 })
        let map = host.view.handle
        #expect(map.isAccessibilityElement && map.accessibilityTraits.contains(.adjustable))
        map.accessibilityIncrement()
        #expect(host.view.credit.isHidden)
        host.placeCredit()
        #expect(host.view.credit.isHidden)
        #expect(await until { abs(model.zoom - 16) < 0.01 })
        map.accessibilityDecrement()
        #expect(await until { abs(model.zoom - 15) < 0.01 && abs(model.center.longitude - Self.hb.longitude) < 1e-4 })
        #expect(map.accessibilityScroll(.left))
        #expect(await until {
            model.center.longitude > Self.hb.longitude + 0.002 && abs(model.center.latitude - Self.hb.latitude) < 1e-4
        })
        // It says what is meant to be said, and opens it, or picks its place.
        layer.surface.setMarkers([
            marker("sign") { $0.spoken = "Platform 7" },
            marker("arrow") { $0.name = "drawn only" },
            marker("stop") { $0.name = "Bern"; $0.rank = .stop }
        ])
        let said = layer.surface.markers.mapValues(\.spoken)
        #expect(said["sign"] == "Platform 7" && said["arrow"] == .some(nil) && said["stop"] == "Bern")
        host.activated("a", of: layer.surface, at: Self.hb)
        #expect(layer.tapped == ["a"])
        var picked: CLLocationCoordinate2D?
        model.pickPoint = { picked = $0 }
        host.activated("b", of: layer.surface, at: Self.hb)
        #expect(layer.tapped == ["a"] && picked?.latitude == Self.hb.latitude)
    }

    /// A long press takes hold of what its layer says stands there. Where it goes and whether it stays the engine says (crates/map/src/touch.rs).
    @Test func aPinIsHeldAndLetGoElsewhere() async throws {
        #expect(await until { layer.settled > 0 })
        try await inWindow {
            #expect(await until { host.isAtRest })
            layer.pin = Self.hb
            let foot = host.view.point(for: Self.hb), head = CGPoint(x: foot.x, y: foot.y - 18),
                there = CGPoint(x: head.x + 60, y: head.y - 40), was = host.view.engine.now.view
            #expect(!host.debugHold(CGPoint(x: 40, y: 200), then: there), "nothing there")
            #expect(host.debugHold(head, then: there))
            func isThere(_ c: CLLocationCoordinate2D?) -> Bool {
                // (its foot is over the finger, or nobody would see where it points)
                c
                    .map { hypot(host.view.point(for: $0).x - there.x, host.view.point(for: $0).y - there.y + 10) < 1
                    } ==
                    true
            }
            #expect(await until { isThere(layer.held) })
            #expect(layer.pins.isEmpty, "not before it is let go")
            host.debugLetGo(at: there)
            #expect(await until { layer.pins.map(\.id) == ["end"] && layer.held == nil })
            #expect(isThere(layer.pins.first?.at))
            let now = host.view.engine.now.view
            #expect(!host.isTouched && now.lon == was.lon && now.lat == was.lat, "the map stays still under it")
            // over the sheet
            model.covered = 300
            let low = CGPoint(x: head.x, y: 700)
            #expect(host.debugHold(head, then: low))
            #expect(await until { layer.held != nil })
            host.debugLetGo(at: low)
            #expect(await until { layer.held == nil } && layer.pins.count == 1)
        }
    }
}
