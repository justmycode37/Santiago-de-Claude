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

    /// The traveller's dot sits in the train they are in, with its foot, and goes with it in each frame. Is the train gone, the dot is where the fixes are.
    @Test func theDotSitsInTheTrainAsLongAsThatIsThere() async throws {
        await start(["own": Self.hb, "other": Self.at(0, 60)], mode: .rail, zoom: 17, pitch: 50)
        model.showsUser = true
        model.located(Self.at(0, 0))
        #expect(await until { host.surfaces.contains { $0.markers["you"] != nil } })
        let surface = try #require(host.surfaces.first { $0.markers["you"] != nil })
        func isAt(_ c: CLLocationCoordinate2D) -> Bool {
            ["foot", "you"].allSatisfy { id in surface.markers[id].map { LiveGeo.distM($0.seenAt, c) < 0.5 } == true }
        }
        host.carry(Self.at(30, 0))
        #expect(isAt(Self.at(30, 0)))
        model.carried = .init(vehicle: "own", metres: 17)
        layer.themeChanged(host.theme)
        #expect(await until { host.carried.map { abs(LiveGeo.distM($0, Self.hb) - 17) < 1 } == true })
        // (its badge is over the dot, and not on it)
        let dot = mapHas(try #require(host.carried))
        #expect(await until { layer.debugBox("own").map { $0.maxY < dot.y - 11 && $0.maxY > dot.y - 20 } == true })
        source.vehicles.removeAll { $0.id == "own" }
        layer.themeChanged(host.theme)
        #expect(await until { host.carried == nil })
        // …also where no vehicle is drawn any more, and so nobody says that it is gone: with the next fix.
        (model.carried, model.carriedPlace) = (.init(vehicle: "gone", metres: 0), { Self.at(30, 0) })
        host.carry(Self.at(30, 0))
        model.carriedPlace = { nil }
        model.located(Self.at(4, 0))
        #expect(await until { isAt(Self.at(4, 0)) })
    }

    // MARK: Come and go

    @Test func outsideTheirZoomTheyAreGoneAtOnce() async {
        await start(["a": Self.hb], zoom: 14.5)
        #expect(layer.isOnMap)
        model.setCamera(zoom: 13.6, duration: 0)
        #expect(await until { host.frame.zoom < 13.7 })
        #expect(await until { !layer.isOnMap })
        model.setCamera(zoom: 14.5, duration: 0)
        #expect(await until { off("a", Self.hb) == 0 })
        // more than a screen at once: nothing waits for the map to come to rest
        model.setCamera(center: Self.at(6000, 0), duration: 0)
        #expect(await until { off("a", Self.hb) == nil })
        model.setCamera(center: Self.hb, pitch: 60, duration: 0)
        #expect(await until { off("a", Self.hb) == 0 })
        // a journey's own rides are there at any
        source.showsAtAnyZoom = true
        model.setCamera(zoom: 12, duration: 0)
        #expect(await until { host.frame.zoom < 12.1 && off("a", Self.hb) == 0 })
    }

    /// From near the others step back from the one that is followed, and say nothing; not from who only sits in one. Far away all are there.
    @Test func theOthersStepBackFromTheOneThatIsFollowed() async {
        let other = Self.at(60, 60)
        await start(["mine": Self.hb, "other": other], zoom: 16)
        source.focusedVehicle = "mine"
        layer.themeChanged(host.theme) // (drawn again)
        #expect(await until { off("other", other) == 0 && spoken() == ["mine"] })
        source.stepsBack = false
        layer.themeChanged(host.theme)
        #expect(await until { spoken().sorted() == ["mine", "other"] })
        source.stepsBack = nil
        model.setCamera(zoom: 14.5, duration: 0)
        #expect(await until { host.frame.zoom < 14.6 && spoken().sorted() == ["mine", "other"] })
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
        // (it may count as resting before it has drawn that: what is on the screen then is the picture from before)
        layer.cameraSettled(try #require(model.viewport))
        #expect(spoken() == ["far", "near"])
        #expect(await until { spoken() == ["far", "near"] })
        // Without live data it says so.
        #expect(elements().first?.accessibilityValue == nil)
        for i in source.vehicles.indices { source.vehicles[i].live = false }
        layer.themeChanged(host.theme)
        #expect(elements().first?.accessibilityValue == String(localized: "No live data for this trip"))
    }

}
