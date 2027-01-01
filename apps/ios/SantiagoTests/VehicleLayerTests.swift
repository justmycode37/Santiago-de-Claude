import CoreLocation
import simd
import Testing
import UIKit
@testable import Santiago

/// The vehicles on the map view, in a window: the engine draws in no other, and only what it has drawn can be touched.
@Suite(.serialized)
struct VehicleLayerTests {
    private final class Source: VehicleSource {
        var vehicles: [MapVehicle] = []
        let layout = VehicleLayout()
        var focusedVehicle: String?, openVehicle: String?, showsAtAnyZoom = false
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

    /// Open land: the fleet knows where real tunnels are.
    private static let hb = CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.70)
    /// Where a railway north of Zürich goes into one, and which way: straight for more than a train's half before and behind.
    private static let portal = CLLocationCoordinate2D(latitude: 47.51949, longitude: 8.55538)
    private static let goesIn = SIMD2(0.9983, 0.0584)
    private static func behindPortal(_ metres: Double) -> CLLocationCoordinate2D {
        LiveGeo.offset(portal, east: goesIn.x * metres, north: goesIn.y * metres)
    }
    private static func at(_ east: Double, _ north: Double) -> CLLocationCoordinate2D {
        LiveGeo.offset(
            hb,
            east: east,
            north: north
        )
    }

    private let model = MapModel(defaults: UserDefaults(suiteName: "vehicle-layer-tests")!), source = Source()
    private let host: MapHost, layer: VehicleLayer
    private let screen = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874)), window: Window

    /// Gone from the screen with the test.
    @MainActor private final class Window {
        let window: UIWindow
        init(_ scene: UIWindowScene, _ screen: UIView) {
            window = UIWindow(windowScene: scene)
            window.frame = screen.bounds
            window.addSubview(screen)
            window.isHidden = false
        }
        isolated deinit { window.isHidden = true }
    }

    init() throws {
        window = Window(
            try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first),
            screen
        )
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
        headsign: String = "",
        center: CLLocationCoordinate2D = VehicleLayerTests.hb,
        toward: SIMD2<Double> = SIMD2(1, 0)
    ) async {
        stand(places, mode: mode, headsign: headsign, toward: toward)
        model.setCamera(center: center, zoom: zoom, heading: heading, pitch: pitch, duration: 0)
        model.add(layer)
        screen.addSubview(host.view)
        screen.layoutIfNeeded()
        _ = await until { layer.isOnMap && model.viewport != nil }
    }

    /// - Parameter toward: which way they go, east and north
    private func stand(
        _ places: [String: CLLocationCoordinate2D],
        mode: Kante_V1_Mode,
        headsign: String = "",
        toward: SIMD2<Double> = SIMD2(1, 0),
        half metres: Double = 200
    ) {
        let half = metres * simd_normalize(toward)
        source.vehicles = places.sorted { $0.key < $1.key }.map { id, c in
            let a = LiveGeo.offset(c, east: -half.x, north: -half.y), b = LiveGeo.offset(c, east: half.x, north: half.y)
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
        #expect(await until { off("here", Self.hb) == 0 && off("there", far) == nil })
        // more than a screen at once: nothing waits for the map to come to rest
        for x in stride(from: 0.0, through: 1500, by: 100) { model.setCamera(center: Self.at(x, 0), duration: 0) }
        #expect(await until { off("there", far) == 0 && off("here", Self.hb) == nil })
    }

    @Test func theyStayOnItWhileItIsTiltedAndLaidFlat() async {
        await start(["a": Self.at(20, 60), "b": Self.at(-30, -50)], zoom: 17, pitch: 60, heading: 30)
        model.setCamera(pitch: 0, duration: 0.5)
        #expect(await until { host.frame.pitch == 0 && off("a", Self.at(20, 60)) == 0 })
    }

    /// A train that goes into a tunnel is the same train all along, paler where it is under the ground: none of its coaches turns into a plain box at the portal.
    @Test(arguments: [0, 50]) func atAPortalItIsOneTrain(pitch: Double) async throws {
        let fleet = try #require(VehicleRosterTests.fleet), make = try #require(fleet.make("sbb-ic2000-8"))
        await start(
            ["a": Self.portal],
            mode: .rail,
            zoom: 17,
            pitch: pitch,
            center: Self.portal,
            toward: Self.goesIn
        )
        source.vehicles[0].make = make
        layer.themeChanged(host.theme)
        #expect(await until { layer.debugRows["a"]?.tunnel.count == make.parts.count })
        let row = try #require(layer.debugRows["a"]), under = row.tunnel
        #expect(under.first == false && under.last == true, "\(under)")
        #expect(under == under.sorted { !$0 && $1 }, "\(under)")
        #expect(row.make == make)
    }

    /// VoiceOver says of one without live data that there is none. When nothing is heard any more all fade.
    @Test func withoutLiveDataItSaysSo() async throws {
        await start(["a": Self.at(0, 60)], mode: .rail, zoom: 17, pitch: 45)
        #expect(await until { layer.debugRows["a"].map { $0.live && !$0.stale } == true && !elements().isEmpty })
        #expect(elements().first?.accessibilityValue == nil)
        source.vehicles[0].live = false
        layer.themeChanged(host.theme)
        #expect(elements().first?.accessibilityValue == String(localized: "No live data for this trip"))
        // (as long as the map moves, a picture of theirs may stand for a twentieth of a second)
        #expect(await until { layer.debugRows["a"].map { !$0.live && !$0.stale && $0.strength == 1 } == true })
        // (the last answer was a minute and a half ago)
        _ = source.layout.answer(scope: "", time: nil, clock: CACurrentMediaTime() - 95, at: Self.hb,
                                 rows: [.init(id: "a", at: Self.hb, isKept: true)])
        layer.themeChanged(host.theme)
        #expect(await until { layer.debugRows["a"]?.stale == true })
    }

    /// The traveller's dot is in the train they are in, and hid its badge: that is above it, true to size and from further away.
    @Test(arguments: [17, 14.5], [0, 50]) func theDotInItHidesNoBadge(zoom: Double, pitch: Double) async throws {
        await start(["own": Self.hb], mode: .rail, zoom: zoom, pitch: pitch)
        source.focusedVehicle = "own"
        layer.themeChanged(host.theme)
        #expect(await until { layer.debugBox("own") != nil })
        var isHidden: Bool {
            layer.debugBox("own")?.insetBy(dx: -11, dy: -11).contains(mapHas(Self.hb)) != false
        }
        if zoom < 15 { #expect(isHidden) } // (from near it is above the body, and only touches it)
        (model.showsUser, model.carried) = (true, .init(vehicle: "own", metres: 0))
        layer.themeChanged(host.theme)
        #expect(await until { !isHidden })
        // …and as they sit further ahead or behind it goes with the dot, on the same side of it.
        for metres in [-40.0, -17, 17, 40] {
            model.carried = .init(vehicle: "own", metres: metres)
            layer.themeChanged(host.theme)
            let dot = mapHas(try #require(host.carried))
            #expect(await until {
                layer.debugBox("own").map { box in
                    box.maxY < dot.y - 11 && box.maxY > dot.y - 20 && abs(box.midX - dot.x) < 2
                } == true
            }, "\(metres): \(String(describing: layer.debugBox("own"))), \(dot)")
        }
    }

    /// The ring under the dot goes with the vehicle in each frame, as the dot and the cone do.
    @Test func theDotsFootGoesWithTheTrain() async throws {
        await start(["own": Self.hb], mode: .rail, zoom: 17, pitch: 50)
        model.showsUser = true
        model.located(Self.at(0, 0))
        #expect(await until { host.surfaces.contains { $0.markers["you"] != nil } })
        let surface = try #require(host.surfaces.first { $0.markers["you"] != nil })
        host.carry(Self.at(30, 0))
        for id in ["foot", "you"] {
            let m = try #require(surface.markers[id])
            #expect(LiveGeo.distM(m.seenAt, Self.at(30, 0)) < 0.1, "\(id)")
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
        host.carry(Self.at(30, 0))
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
        func drawn() -> Double {
            layer.debugRows["train"]?.strength ?? -1
        }
        stands(Self.hb)
        #expect(await until { drawn() == 1 && source.layout.shown["train"]?.stands == true })
        stands(Self.at(0, 12))
        #expect(await until { drawn() < 1 })
        #expect(await until { drawn() == 1 && LiveGeo.distM(
            source.layout.shown["train"]!.coordinate,
            Self.at(0, 12)
        ) < 0.1 })
    }

    // MARK: At rest

    // MARK: Come and go

    @Test func theOthersComeBackWhenTheMapIsFurtherAway() async {
        let other = Self.at(60, 60)
        await start(["mine": Self.hb, "other": other], zoom: 16)
        source.focusedVehicle = "mine"
        layer.themeChanged(host.theme) // (drawn again)
        #expect(await until { off("other", other) == 0 && spoken() == ["mine"] })
        model.setCamera(zoom: 14.5, duration: 0)
        #expect(await until { host.frame.zoom < 14.6 && spoken().sorted() == ["mine", "other"] })
    }

    /// Who only sits in one sees the others as without a journey: solid and with their badges, also from near.
    @Test func besideTheOneTheyAreInTheOthersStay() async {
        let other = Self.at(60, 60)
        await start(["mine": Self.hb, "other": other], zoom: 16)
        (source.focusedVehicle, source.stepsBack) = ("mine", false)
        layer.themeChanged(host.theme)
        #expect(await until { off("other", other) == 0 && spoken().sorted() == ["mine", "other"] })
        source.stepsBack = true
        layer.themeChanged(host.theme)
        #expect(await until { spoken() == ["mine"] })
    }

    @Test func outsideTheirZoomTheyAreGoneAtOnce() async {
        await start(["a": Self.hb], zoom: 14.5)
        #expect(layer.isOnMap)
        model.setCamera(zoom: 13.6, duration: 0)
        #expect(await until { host.frame.zoom < 13.7 })
        #expect(await until { !layer.isOnMap })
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
        // (with the system's accessibility on, as it is for VoiceOver: once any test has switched that on, UIKit no longer
        // says where on the screen a view without a window is)
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let near = Self.at(5, 0)
        await start(["far": Self.at(60, 100), "near": near, "out": Self.at(900, 0)], zoom: 16)
        #expect(await until { spoken() == ["near", "far"] })
        let was = elements(), before = try #require(was.first).accessibilityFrame, there = mapHas(near)
        model.setCamera(center: Self.at(0, 40), duration: 0)
        let way = mapHas(near).y - there.y
        #expect(way > 10, "the map has moved")
        #expect(
            await until { abs(was[0].accessibilityFrame.midY - before.midY - way) < 2 },
            "its frame goes with the map: \(before) → \(was[0].accessibilityFrame), the map by \(way)"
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
        #expect(await until {
            let hits = layer.hits(at: mapHas(Self.hb))
            return hits.count == 2 && MapTapPicker.pick(hits)?.target == "b"
        })
    }
}
