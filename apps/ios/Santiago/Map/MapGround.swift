import CoreLocation
import UIKit

/// A sheet of the map a layer draws on by itself, frame by frame, for what moves too much for markers (the vehicles). It
/// hangs on one place in the middle of the screen, goes with the ground like any marker and lies between the bands as one;
/// what is on it is placed from `origin`.
final class MapGround {
    let content = StillLayer()
    /// What VoiceOver finds on it, inside the view it is given.
    var elements: ((UIView) -> [UIAccessibilityElement])?
    private(set) var place: CLLocationCoordinate2D
    let view = GroundView()
    private unowned let host: MapHost

    init(host: MapHost, band: MapBand) {
        self.host = host
        place = host.frame.center
        view.ground = self
        view.layer.zPosition = CGFloat(band.zPriority(order: 0.5))
        content.position = .zero
        view.layer.addSublayer(content)
        host.add(self)
    }

    /// The point of the screen the content's zero lies on.
    var origin: CGPoint? { view.center }

    /// The map moved: to where its place is now.
    func follow(_ project: MapProjection) {
        guard let p = project.point(place),
              host.view.bounds.insetBy(dx: -4000, dy: -4000).contains(p) else { recentre(project); return }
        view.center = p
    }

    /// Brings it back to the middle of the screen when the map has moved on, also on the way.
    func recentre(_ project: MapProjection) {
        let b = host.view.bounds
        if let p = project.point(place), b.insetBy(dx: b.width * 0.1, dy: b.height * 0.1).contains(p) { return }
        place = host.view.coordinate(at: CGPoint(x: b.midX, y: b.midY))
        if let p = project.point(place) { view.center = p }
    }

    #if DEBUG
        /// Where its view is on the screen, for `MapDrift`.
        var seenAt: CGPoint? { view.superview.map { $0.convert(view.layer.position, to: host.view) } }
    #endif

    func close() {
        content.sublayers = nil
        host.remove(self)
    }
}

/// A layer that is where it was put at once. (Without a transaction of its own to say so: that would send all that is on
/// it to the screen apart from the map, and make the frame wait for it.)
final class StillLayer: CALayer {
    override func action(forKey event: String) -> CAAction? {
        nil
    }
}

final class GroundView: UIView {
    fileprivate(set) weak var ground: MapGround?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        layer.anchorPoint = .zero
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("not from a storyboard")
    }

    override var accessibilityElements: [Any]? {
        get { ground?.elements?(self) }
        set {}
    }
}
