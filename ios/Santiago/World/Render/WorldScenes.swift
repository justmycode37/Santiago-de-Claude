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
    private let words = UILabel()
    private var clock: Timer?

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
        words.frame = CGRect(x: 12, y: view.bounds.height - 70, width: view.bounds.width - 24, height: 40)
        words.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        words.numberOfLines = 2
        view.addSubview(words)
        clock = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.note() } }
    }

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        // (names lie among the areas too: over the last layer that is none)
        let layer = WorldLayer(identifier: "world"), last = style.layers.last { !($0 is MLNSymbolStyleLayer) }
        if let last { style.insertLayer(layer, above: last) } else { style.addLayer(layer) }
        for l in style.layers where l is MLNSymbolStyleLayer { l.isVisible = false }
    }

    /// What the world says of itself, for the pictures.
    private func note() {
        guard let r = WorldLayer.renderer else { return }
        words.text = String(format: "blend %.2f  z %.2f  %.0f°  shift %.0f  raised %.0f\n%d k triangles  cpu %.2f  gpu %.1f ms  step %d  lost %d", r.blend, r.frame?.zoom ?? 0, r.frame?.pitch ?? 0,
                            r.frame?.shift ?? 0, r.raised, r.context.triangles / 1000, r.cpu * 1000, r.gpu.ring.gpuTime * 1000, r.budget.step, r.gpu.ring.failures)
    }

    func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) { settle() }

    /// The land in the middle of the screen becomes the map's middle.
    private func settle() {
        guard let r = WorldLayer.renderer, let map, let c = r.camera, let rest = r.rest(c) else { return }
        map.maximumPitch = r.highest(c)
        map.setCenter(rest.middle, zoomLevel: rest.zoom, direction: map.direction, animated: false)
    }
}
#endif
