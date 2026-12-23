import CoreLocation
import MapKit
import UIKit

/// From places to points of the screen for one frame: worked out once, so that hundreds of points cost next to nothing.
struct MapProjection {
    private let view: MKMapView
    /// Seen from above the map is flat: a shift, a turn and a scale. Tilted, MapKit is asked for each point.
    private let flat: (origin: MKMapPoint, at: CGPoint, ex: CGVector, ey: CGVector)?

    init(_ view: MKMapView, camera: MapCameraFrame) {
        self.view = view
        guard camera.pitch < 0.01 else { flat = nil; return }
        let o = MKMapPoint(camera.center), d = 100 * camera.metresPerPoint * MKMapPointsPerMeterAtLatitude(camera.center.latitude)
        let at = view.convert(o.coordinate, toPointTo: view)
        let x = view.convert(MKMapPoint(x: o.x + d, y: o.y).coordinate, toPointTo: view), y = view.convert(MKMapPoint(x: o.x, y: o.y + d).coordinate, toPointTo: view)
        flat = (o, at, CGVector(dx: (x.x - at.x) / d, dy: (x.y - at.y) / d), CGVector(dx: (y.x - at.x) / d, dy: (y.y - at.y) / d))
    }

    func point(_ c: CLLocationCoordinate2D) -> CGPoint {
        guard let f = flat else { return view.convert(c, toPointTo: view) }
        let p = MKMapPoint(c), x = p.x - f.origin.x, y = p.y - f.origin.y
        return CGPoint(x: f.at.x + f.ex.dx * x + f.ey.dx * y, y: f.at.y + f.ex.dy * x + f.ey.dy * y)
    }
}

/// A sheet of the map a layer draws on by itself, frame by frame, for what moves too much for markers (the vehicles). It
/// hangs on one annotation in the middle of the screen, so MapKit moves it with the ground and it lies between the bands
/// like any marker; what is on it is placed from `origin`.
final class MapGround {
    let content = CALayer()
    /// What VoiceOver finds on it.
    var elements: (() -> [UIAccessibilityElement])?
    private let annotation: GroundAnnotation
    private unowned let host: MapHost

    init(host: MapHost, band: MapBand) {
        self.host = host
        annotation = GroundAnnotation(host.frame.center, zPriority: band.zPriority(order: 0.5))
        annotation.ground = self
        host.view.addAnnotation(annotation)
    }

    /// The point of the screen the content's zero lies on; nil while MapKit does not show it. It is where MapKit puts the
    /// annotation for this frame, not where its view lies this moment: that may still be the last frame's place.
    var origin: CGPoint? {
        host.view.view(for: annotation) == nil ? nil : host.view.convert(annotation.coordinate, toPointTo: host.view)
    }

    /// Brings it back to the middle when the map has moved on, before it leaves the screen.
    func recentre(always: Bool = false) {
        let b = host.view.bounds, p = host.view.convert(annotation.coordinate, toPointTo: host.view)
        guard always || !b.insetBy(dx: b.width * 0.2, dy: b.height * 0.2).contains(p) else { return }
        annotation.coordinate = host.view.convert(CGPoint(x: b.midX, y: b.midY), toCoordinateFrom: host.view)
    }

    func close() {
        content.sublayers = nil
        host.view.removeAnnotation(annotation)
    }
}

final class GroundAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    let zPriority: Float
    weak var ground: MapGround?

    init(_ c: CLLocationCoordinate2D, zPriority: Float) {
        coordinate = c
        self.zPriority = zPriority
    }
}

final class GroundView: MKAnnotationView {
    static let reuse = "ground"
    private weak var shown: CALayer?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        isEnabled = false
        collisionMode = .none
        displayPriority = .required
        bounds = CGRect(x: 0, y: 0, width: 2, height: 2)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func update() {
        guard let a = annotation as? GroundAnnotation, let g = a.ground else { return }
        zPriority = MKAnnotationViewZPriority(rawValue: a.zPriority)
        shown?.removeFromSuperlayer()
        g.content.position = CGPoint(x: 1, y: 1)
        layer.addSublayer(g.content)
        shown = g.content
    }

    override var accessibilityElements: [Any]? {
        get { (annotation as? GroundAnnotation)?.ground?.elements?() }
        set {}
    }
}
