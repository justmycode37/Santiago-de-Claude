import CoreLocation
import MapKit
import UIKit

/// A sheet of the map a layer draws on by itself, frame by frame, for what moves too much for markers (the vehicles). It
/// hangs on one annotation in the middle of the screen, so MapKit moves it with the ground and it lies between the bands
/// like any marker; what is on it is placed from `origin`.
final class MapGround {
    let content = StillLayer()
    /// What VoiceOver finds on it, inside the view it is given.
    var elements: ((UIView) -> [UIAccessibilityElement])?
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

    /// Brings it back to the middle of the screen when the map has moved on, also on the way: far off the screen MapKit takes
    /// an annotation's view away, and all that is on this one with it. Its view goes there at once.
    func recentre(_ project: MapProjection) {
        let b = host.view.bounds
        if let p = project.point(annotation.coordinate), b.insetBy(dx: b.width * 0.1, dy: b.height * 0.1).contains(p) { return }
        annotation.coordinate = host.view.convert(CGPoint(x: b.midX, y: b.midY), toCoordinateFrom: host.view)
    }

    #if DEBUG
    /// Where its view is on the screen, for `MapDrift`.
    var seenAt: CGPoint? {
        guard let v = host.view.view(for: annotation), let parent = v.superview else { return nil }
        return parent.convert(v.layer.position, to: host.view)
    }
    #endif

    func close() {
        content.sublayers = nil
        host.view.removeAnnotation(annotation)
    }
}

/// A layer that is where it was put at once. (Without a transaction of its own to say so: that would send all that is on
/// it to the screen apart from the map, and make the frame wait for it.)
final class StillLayer: CALayer {
    override func action(forKey event: String) -> CAAction? { nil }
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
        get { (annotation as? GroundAnnotation)?.ground?.elements?(self) }
        set {}
    }
}
