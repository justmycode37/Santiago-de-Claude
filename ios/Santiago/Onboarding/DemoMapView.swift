import MapKit
import SwiftUI

/// The tour's map: Bern from the side with its houses standing up, the way and you on it. A display link moves you and the
/// camera, so it runs as smoothly as the screen does (docs/onboarding.md, "The demo").
struct DemoMapView: UIViewRepresentable {
    let player: DemoPlayer
    let reduceMotion: Bool

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        let look = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
        look.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = look
        map.isUserInteractionEnabled = false
        map.showsCompass = false
        map.delegate = context.coordinator
        map.accessibilityElementsHidden = true
        let ride = DemoRoute.track.coordinates(from: DemoRoute.rideStart - 30, to: DemoRoute.rideEnd + 26)
        for (line, color, edge, width) in [(ride, DemoLine.tram9, DemoLine.onTram9, 7.0),
                                           (DemoRoute.walk1.coordinates(), UIColor(Palette.walk), UIColor(Palette.onAccent), 7.0),
                                           (DemoRoute.walk3.coordinates(), UIColor(Palette.walk), UIColor(Palette.onAccent), 7.0)] {
            for (c, w) in [(edge, width + 4), (color, width)] {
                let part = DemoLine(coordinates: line, count: line.count)
                (part.color, part.width) = (c, w)
                map.addOverlay(part, level: .aboveRoads)
            }
        }
        map.addAnnotations([
            DemoStop("Hirschengraben", DemoRoute.coordinate(DemoRoute.track.at(DemoRoute.rideStart))),
            DemoStop("Bern, Bahnhof", DemoRoute.coordinate(DemoRoute.track.at(DemoRoute.rideEnd))),
            DemoStop(String(localized: "Main entrance"), DemoRoute.coordinate(DemoRoute.walk3Points.last!)),
            context.coordinator.you,
        ])
        context.coordinator.run(map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) { context.coordinator.turning = !reduceMotion }
    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) { coordinator.end() }
    func makeCoordinator() -> Coordinator { Coordinator(player) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let you = MKPointAnnotation()
        var turning = true
        private let player: DemoPlayer
        private weak var map: MKMapView?
        private weak var puck: DemoPuckView?
        private var link: CADisplayLink?
        private var last: CFTimeInterval?
        private var shown: DemoFrame?
        /// Before the demo: the camera goes slowly round the square.
        private var turn = 0.0

        init(_ player: DemoPlayer) {
            self.player = player
            you.coordinate = player.frame.you
        }

        func run(_ map: MKMapView) {
            self.map = map
            let link = CADisplayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            self.link = link
            move()
        }

        func end() { link?.invalidate(); link = nil }

        @objc private func step(_ link: CADisplayLink) {
            let dt = last.map { link.timestamp - $0 } ?? 0
            last = link.timestamp
            player.tick(dt)
            if !player.playing, turning { turn += min(dt, 0.1) * 2.5 }
            move()
        }

        private func move() {
            guard let map else { return }
            guard player.playing else {
                shown = nil
                let middle = DemoRoute.coordinate((x: 5, y: -150))
                return map.camera = MKMapCamera(lookingAtCenter: middle, fromDistance: 760, pitch: 60, heading: 30 + turn)
            }
            let f = player.frame
            guard f != shown else { return }
            shown = f
            you.coordinate = f.you
            puck?.show(tram: f.asTram)
            map.camera = MKMapCamera(lookingAtCenter: f.center, fromDistance: f.distance, pitch: 54, heading: f.heading.truncatingRemainder(dividingBy: 360))
        }

        func mapViewDidFinishRenderingMap(_ map: MKMapView, fullyRendered: Bool) { if fullyRendered { player.mapReady() } }

        func mapView(_ map: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: overlay)
            if let line = overlay as? DemoLine { (r.strokeColor, r.lineWidth) = (line.color.resolvedColor(with: map.traitCollection), line.width) }
            (r.lineCap, r.lineJoin) = (.round, .round)
            return r
        }

        func mapView(_ map: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            if annotation === you {
                let v = DemoPuckView(annotation: annotation, reuseIdentifier: nil)
                puck = v
                v.show(tram: player.playing && player.frame.asTram)
                return v
            }
            return DemoStopView(annotation: annotation, reuseIdentifier: nil)
        }
    }
}

private final class DemoLine: MKPolyline {
    /// Bern's tram 9 in its own yellow (docs/line-colours.md), with dark on it.
    static let tram9 = UIColor(hex: 0xFDC300), onTram9 = UIColor(hex: 0x14161A)
    var color = UIColor.white
    var width = 6.0
}

private final class DemoStop: NSObject, MKAnnotation {
    let title: String?
    let coordinate: CLLocationCoordinate2D
    init(_ title: String, _ coordinate: CLLocationCoordinate2D) { (self.title, self.coordinate) = (title, coordinate) }
}

/// A stop: the white dot with its dark ring, and its name.
private final class DemoStopView: MKAnnotationView {
    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        layer.cornerRadius = 8
        layer.borderWidth = 4
        layer.borderColor = DemoLine.onTram9.cgColor
        backgroundColor = .white
        displayPriority = .required
        let name = UILabel()
        name.text = annotation?.title ?? nil
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = .label
        name.sizeToFit()
        let plate = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        plate.frame = CGRect(x: 0, y: 0, width: name.bounds.width + 16, height: name.bounds.height + 8)
        plate.layer.cornerRadius = plate.bounds.height / 2
        plate.clipsToBounds = true
        name.center = CGPoint(x: plate.bounds.midX, y: plate.bounds.midY)
        plate.contentView.addSubview(name)
        plate.center = CGPoint(x: 8, y: -plate.bounds.height / 2 - 5)
        addSubview(plate)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

/// You: a dot on foot, tram 9's badge while riding.
private final class DemoPuckView: MKAnnotationView {
    private let dot = UIView(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
    private let badge = UILabel()
    private var tram: Bool?

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 64, height: 36)
        displayPriority = .required
        zPriority = .max
        (layer.shadowOpacity, layer.shadowRadius, layer.shadowOffset) = (0.35, 4, CGSize(width: 0, height: 2))
        let middle = CGPoint(x: 32, y: 18)
        dot.backgroundColor = UIColor(Palette.accent)
        (dot.layer.cornerRadius, dot.layer.borderWidth, dot.layer.borderColor) = (12, 4, UIColor.white.cgColor)
        dot.center = middle
        let text = NSMutableAttributedString(attachment: NSTextAttachment(image: UIImage(
            systemName: "tram.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))!.withTintColor(DemoLine.onTram9)))
        text.append(NSAttributedString(string: " 9", attributes: [.font: UIFont.systemFont(ofSize: 17, weight: .heavy), .foregroundColor: DemoLine.onTram9]))
        badge.attributedText = text
        badge.textAlignment = .center
        badge.bounds = CGRect(x: 0, y: 0, width: 58, height: 34)
        badge.center = middle
        badge.backgroundColor = DemoLine.tram9
        badge.clipsToBounds = true
        (badge.layer.cornerRadius, badge.layer.borderWidth, badge.layer.borderColor) = (17, 3, UIColor.white.cgColor)
        addSubview(dot)
        addSubview(badge)
        badge.alpha = 0
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(tram: Bool) {
        guard tram != self.tram else { return }
        let first = self.tram == nil
        self.tram = tram
        let (on, off): (UIView, UIView) = tram ? (badge, dot) : (dot, badge)
        let change = { (on.alpha, off.alpha) = (1, 0); (on.transform, off.transform) = (.identity, CGAffineTransform(scaleX: 0.4, y: 0.4)) }
        if first || UIAccessibility.isReduceMotionEnabled { return change() }
        UIView.animate(springDuration: 0.45, bounce: 0.3, animations: change)
    }
}
