import CoreLocation
import UIKit

/// How the map looks now, for what is drawn on it.
struct MapTheme: Equatable, Hashable {
    var dark: Bool
    var satellite: Bool
    /// The traveller's text size, as far as names on a map follow it (1…1.5).
    var textScale: CGFloat
    /// Increase Contrast.
    var strong = false

    /// Light text on what is dark: the dark map and the satellite pictures.
    var night: Bool { dark || satellite }
    /// The outline of lines and signs, the map's own ground.
    var casing: UIColor { dark ? UIColor(hex: 0x0B0D10) : .white }
    var traits: UITraitCollection { UITraitCollection(userInterfaceStyle: dark ? .dark : .light) }
}

/// What a feature draws on the map. The map keeps the layer; the layer keeps nothing of the map but the `MapSurface` it is
/// given. Every method but `attach` has an empty default.
protocol MapLayer: AnyObject {
    /// The map is there: keep `surface`, draw, and `surface.observe` the store the layer shows.
    func attach(to surface: MapSurface)
    /// The layer is taken off; what it put on the surface goes by itself.
    func detach()
    /// The map came to rest: choose what to draw for `viewport`.
    func cameraSettled(_ viewport: MapViewport)
    /// Every frame in which the camera moves. Markers and shapes keep their place by themselves.
    func cameraMoved(_ camera: MapCameraFrame)
    /// The land is drawn higher or lower than before, or has come, on a map that stands still. Markers and shapes go along by themselves.
    func heightsChanged()
    /// The world draws more or less of the vehicles than a frame ago: only what is quick, it is in the middle of a frame.
    func drivesChanged()
    /// Light or dark, map or satellite, text size. Markers and shapes are drawn again by themselves.
    func themeChanged(_ theme: MapTheme)
    /// A tap on a marker (`MapMarker.rank`) or shape (`MapShape.rank`) of this layer.
    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D)
    /// What a long press at a point takes hold of, and where that stands; nil: nothing.
    func grip(at point: CGPoint) -> (id: String, at: CLLocationCoordinate2D)?
    /// It goes with the finger to there; nil: it is let go.
    func held(_ id: String, at coordinate: CLLocationCoordinate2D?)
    /// …at another place than before. False: it goes back to where it was.
    func moved(_ id: String, to coordinate: CLLocationCoordinate2D) -> Bool
    /// What a layer that draws in its own way has near a tap (markers and shapes are found by themselves).
    func hits(at point: CGPoint) -> [MapHit<String>]
    /// What the engine draws for it, for the names of the world in 3D and for VoiceOver.
    func marks() -> [MapMark]
}

extension MapLayer {
    func marks() -> [MapMark] {
        []
    }
    func grip(at point: CGPoint) -> (id: String, at: CLLocationCoordinate2D)? {
        nil
    }
    func held(_ id: String, at coordinate: CLLocationCoordinate2D?) {}
    func hits(at point: CGPoint) -> [MapHit<String>] {
        []
    }
    func detach() {}
    func cameraSettled(_ viewport: MapViewport) {}
    func cameraMoved(_ camera: MapCameraFrame) {}
    func heightsChanged() {}
    func drivesChanged() {}
    func themeChanged(_ theme: MapTheme) {}
    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {}
    func moved(_ id: String, to coordinate: CLLocationCoordinate2D) -> Bool {
        false
    }
}

/// A layer's own part of the map: it says which markers and shapes there are, and the surface works out what changed.
final class MapSurface {
    unowned let host: MapHost
    weak var layer: MapLayer?
    var markers: [String: PlacedMarker] = [:]
    var shapes: [String: PlacedShape] = [:]
    /// The marker chosen last (`MapHost.keepInSight`), and where it is if the engine draws it.
    var chosen: String?, chosenAt: CLLocationCoordinate2D?
    private var watches: [ObservationLoop] = []

    init(host: MapHost, layer: MapLayer) {
        self.host = host
        self.layer = layer
    }

    // MARK: What the map shows

    var theme: MapTheme { host.theme }
    /// nil until the map has come to rest once. Not observed: `cameraSettled` says when it is another.
    var viewport: MapViewport? { host.viewport }
    var camera: MapCameraFrame { host.frame }
    func point(for c: CLLocationCoordinate2D) -> CGPoint {
        host.view.point(for: c)
    }
    func coordinate(at p: CGPoint) -> CLLocationCoordinate2D {
        host.view.coordinate(at: p)
    }

    // MARK: What the layer draws

    /// The markers there are now; those with the same id move, change or stay.
    /// - Parameter moving: seconds in which markers glide to a new place (0: at once)
    func setMarkers(_ list: [MapMarker], moving: TimeInterval = 0) {
        host.setMarkers(list, of: self, moving: moving)
    }

    /// Markers of this layer to new places, and nothing else: for what moves many times a second. Names keep their side.
    /// - Parameter moving: seconds in which they glide there (0: at once)
    func moveMarkers(_ to: [String: CLLocationCoordinate2D], moving: TimeInterval = 0) {
        host.moveMarkers(
            to,
            of: self,
            moving: moving
        )
    }

    func setShapes(_ list: [MapShape]) {
        host.setShapes(list, of: self)
    }

    /// What is open of all that the engine draws for the layer: it does not stay under the sheet.
    func choose(_ id: String?, at c: CLLocationCoordinate2D? = nil) {
        host.choose(id, at: c, of: self)
    }

    /// The traveller has gone on along the lines (`MapShape.passed`).
    func linesMoved() {
        host.linesMoved()
    }
    /// Where their dot is seen this moment.
    var dot: CLLocationCoordinate2D? { host.dot }

    /// The whole map on the screen.
    var bounds: CGRect { host.view.bounds }
    /// nil: the map has no size yet.
    func projection() -> MapProjection? {
        host.projection()
    }
    /// The camera is on its way.
    var isMoving: Bool { host.isMoving }
    /// Nobody sees the map (`MapModel.isCovered`). Observed.
    var isCovered: Bool { host.model.isCovered }
    /// A sheet of the map to draw on frame by frame; taken away with `close()`.
    func ground(band: MapBand) -> MapGround {
        MapGround(host: host, band: band)
    }

    // MARK: What makes room for the layer

    /// The stops are gone while this layer shows something else to look at: from near only their edges with the numbers are
    /// left (`.edges`), or nothing (`.none`). Of several layers that ask the one that leaves less counts; nil takes it back.
    func setStops(_ left: MapStops?) {
        host.setStops(left, by: self)
    }

    /// Runs `update` now and again after anything observable it read has changed.
    func observe(_ update: @escaping () -> Void) {
        let loop = ObservationLoop(update)
        watches.append(loop)
        loop.run()
    }

    func close() {
        watches.forEach { $0.stop() }
        watches = []
        setMarkers([])
        setShapes([])
        setStops(nil)
    }
}

/// Calls a closure again whenever something observable it reads changes, once per turn of the main loop.
final class ObservationLoop {
    private var update: (() -> Void)?

    init(_ update: @escaping () -> Void) {
        self.update = update
    }

    func run() {
        guard let update else { return }
        withObservationTracking(update) { [weak self] in
            Task { @MainActor [weak self] in self?.run() }
        }
    }

    func stop() {
        update = nil
    }
}
