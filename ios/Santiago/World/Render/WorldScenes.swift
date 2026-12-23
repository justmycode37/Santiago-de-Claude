#if DEBUG
import CoreLocation
import MapLibre
import SwiftUI

/// `dev.sh shot "world:46.9489,7.4391,16.2,60,20" out.png`: the world alone on a plain map, at a camera
/// (latitude, longitude, zoom, tilt, direction). `world-grid` has the test grid in it.
enum WorldScenes {
    static let all: [String: DebugScene.Run] = [
        "world": { _, camera in show(camera) { WorldParts.add(to: $0) } },
        "world-grid": { _, camera in show(camera) { r in r.add(GridPart(place(camera).0)) } },
    ]

    private static func place(_ s: String) -> (CLLocationCoordinate2D, zoom: Double, pitch: Double, bearing: Double) {
        let n = s.split(separator: ",").compactMap { Double($0) }
        func at(_ i: Int, _ other: Double) -> Double { n.indices.contains(i) ? n[i] : other }
        return (CLLocationCoordinate2D(latitude: at(0, 46.9489), longitude: at(1, 7.4391)), at(2, 16), at(3, 60), at(4, 0))
    }

    private static func show(_ camera: String, _ parts: @escaping (WorldRenderer) -> Void) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        let stage = WorldStage(place(camera), parts)
        stage.modalPresentationStyle = .fullScreen
        top?.present(stage, animated: false)
    }
}

/// A plain map with the world in it, without the app round it.
final class WorldStage: UIViewController, MLNMapViewDelegate {
    private let start: (CLLocationCoordinate2D, zoom: Double, pitch: Double, bearing: Double), parts: (WorldRenderer) -> Void
    private(set) var map: MLNMapView?

    init(_ start: (CLLocationCoordinate2D, zoom: Double, pitch: Double, bearing: Double), _ parts: @escaping (WorldRenderer) -> Void) {
        (self.start, self.parts) = (start, parts)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        let dark = traitCollection.userInterfaceStyle == .dark
        let map = MLNMapView(frame: view.bounds, styleURL: URL(string: "https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json"))
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.delegate = self
        map.logoView.isHidden = true
        map.attributionButton.isHidden = true
        map.compassView.isHidden = true
        map.preferredFramesPerSecond = .maximum
        view.addSubview(map)
        let size = view.bounds.size, away = Double(size.height) / 2 / tan(18.43494882 * .pi / 180) / MapCamera.pointsPerMetre(start.0.latitude, start.zoom)
        // (MapLibre's own zoom and tilt, not Apple's height)
        map.setCenter(start.0, zoomLevel: start.zoom, direction: start.bearing, animated: false)
        let c = map.camera
        c.pitch = start.pitch
        c.viewingDistance = away
        map.setCamera(c, animated: false)
        self.map = map
        if let device = map.backendResource().device, let r = WorldRenderer(device: device, feed: TileFeed()) {
            r.context.look = dark ? .dark : .light
            parts(r)
            WorldLayer.renderer = r
        }
    }

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        let layer = WorldLayer(identifier: "world"), names = style.layers.first { $0 is MLNSymbolStyleLayer }
        if let names { style.insertLayer(layer, below: names) } else { style.addLayer(layer) }
    }
}

/// The parts of the world, in the app and in the scenes: each branch adds its own line.
enum WorldParts {
    static func add(to r: WorldRenderer) {
        r.add(GridPart(CLLocationCoordinate2D(latitude: 46.9489, longitude: 7.4391)))
    }
}
#endif
