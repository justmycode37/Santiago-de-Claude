import SceneKit
import SwiftUI
import UIKit

/// Shows a `StationSceneController` and passes on the fingers, as Apple Maps' 3D has them: one finger moves the station,
/// two pinch and turn it, two moved up or down together tilt it, a double tap goes nearer and a tap with two fingers
/// away. At eye height one finger looks round.
struct StationSceneView: UIViewRepresentable {
    let controller: StationSceneController
    /// What the controls and the card cover, in points.
    var top: CGFloat
    var bottom: CGFloat
    var right: CGFloat = 0
    /// Nothing of it is seen: the card is over all of it.
    var rests = false

    func makeUIView(context: Context) -> StationSceneUIView {
        StationSceneUIView(controller)
    }

    func updateUIView(_ view: StationSceneUIView, context: Context) {
        view.covered = .init(top: top, left: 0, bottom: bottom, right: right)
        view.rests = rests
    }

    static func dismantleUIView(_ view: StationSceneUIView, coordinator: ()) {
        view.stop()
    }
}

final class StationSceneUIView: SCNView, UIGestureRecognizerDelegate {
    private let controller: StationSceneController
    private var link: CADisplayLink?
    private var awake = true
    private var observers: [any NSObjectProtocol] = []
    var covered = UIEdgeInsets.zero { didSet { if covered != oldValue { fit() } } }

    var rests = false { didSet { if rests != oldValue { wake() } } }

    private enum Two { case tilt, pinch }
    private var two: Two?
    private let pinch = UIPinchGestureRecognizer(), rotation = UIRotationGestureRecognizer(),
                pair = UIPanGestureRecognizer()
    private var fingers = Set<ObjectIdentifier>(), lastAt = CGPoint.zero

    /// Moving: as smooth as the screen of an iPhone 12. Only shimmering: a few pictures a second.
    private static let moving = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60),
                       shimmering = CAFrameRateRange(
                           minimum: 10,
                           maximum: 20,
                           preferred: 15
                       )

    init(_ controller: StationSceneController) {
        self.controller = controller
        super.init(frame: .zero, options: [SCNView.Option.preferredDevice.rawValue: controller.device])
        scene = controller.scene
        pointOfView = controller.cameraNode
        antialiasingMode = .multisampling4X
        isJitteringEnabled = false
        rendersContinuously = false
        backgroundColor = .clear
        isAccessibilityElement = false
        addGestures()
        controller.wake = { [weak self] in self?.wake() }
        let center = NotificationCenter.default
        observers = [
            center
                .addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                             queue: .main)
                { [weak self] _ in MainActor.assumeIsolated { self?.link?.isPaused = true }
                },
            center
                .addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                             queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.wake() } },
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    // MARK: - Drawing

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { link?.invalidate(); link = nil; return }
        controller.pixelScale = window.traitCollection.displayScale
        guard link == nil else { return }
        let l = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        l.preferredFrameRateRange = Self.moving
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// (a display link holds on to its target)
    private final class Ticker: NSObject {
        weak var view: StationSceneUIView?
        init(_ v: StationSceneUIView) {
            view = v
        }
        @objc func tick(_ l: CADisplayLink) {
            if let view { view.frame(l) } else { l.invalidate() }
        }
    }

    private func frame(_ l: CADisplayLink) {
        guard bounds.width > 1 else { return }
        awake = false
        let moving = controller.tick(CACurrentMediaTime())
        setNeedsDisplay()
        if moving || awake { l.preferredFrameRateRange = Self.moving } else if controller.shimmers,
                                                                               !rests
        {
            l.preferredFrameRateRange = Self
                .shimmering
        } else { l.isPaused = true }
    }

    private func wake() {
        awake = true
        link?.preferredFrameRateRange = Self.moving
        link?.isPaused = false
    }

    func stop() {
        link?.invalidate()
        link = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        controller.halt()
        controller.wake = nil
        scene = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews(); fit()
    }

    private func fit() {
        guard bounds.width > 1 else { return }
        controller.viewport = .init(
            width: Float(bounds.width),
            height: Float(bounds.height),
            top: Float(covered.top),
            bottom: Float(covered.bottom),
            right: Float(covered.right)
        )
    }

    // MARK: - Fingers

    private func addGestures() {
        let one = UIPanGestureRecognizer(target: self, action: #selector(drag))
        one.maximumNumberOfTouches = 1
        let near = UITapGestureRecognizer(target: self, action: #selector(nearer))
        near.numberOfTapsRequired = 2
        let far = UITapGestureRecognizer(target: self, action: #selector(farther))
        far.numberOfTouchesRequired = 2
        (pair.minimumNumberOfTouches, pair.maximumNumberOfTouches) = (2, 2)
        for g in [pinch, rotation, pair] as [UIGestureRecognizer] {
            g.addTarget(self, action: #selector(twoFingers)); g.delegate = self
        }
        for g in [one, near, far, pinch, rotation, pair] as [UIGestureRecognizer] { addGestureRecognizer(g) }
    }

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        let both: [UIGestureRecognizer] = [pinch, rotation, pair]
        return both.contains(a) && both.contains(b)
    }

    @objc private func drag(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            controller.touched()
            // (from where the finger came down: the place under it stays under it)
            let t = g.translation(in: self)
            lastAt = CGPoint(x: p.x - t.x, y: p.y - t.y)
        case .changed: break
        case .ended: return controller.thrown(g.velocity(in: self), at: p)
        default: return
        }
        controller.pan(from: lastAt, to: p)
        lastAt = p
    }

    @objc private func twoFingers(_ g: UIGestureRecognizer) {
        switch g.state {
        case .began:
            if fingers.isEmpty { controller.touched(); two = nil }
            fingers.insert(ObjectIdentifier(g))
        case .changed: break
        default:
            fingers.remove(ObjectIdentifier(g))
            return
        }
        guard g.numberOfTouches >= 2 else { return }
        let at = g.location(in: self), moved = pair.translation(in: self)
        if two == nil {
            // both fingers up or down together, before they part or turn, is a tilt for as long as they stay down
            if abs(pinch.scale - 1) > 0.05 || abs(rotation.rotation) > 0.09 || abs(moved.x) > 14 { two = .pinch }
            else if abs(moved.y) > 10 { two = .tilt } else { return }
            restart()
            lastAt = at
            return
        }
        switch two! {
        case .tilt: controller.tilt(moved.y)
        case .pinch:
            controller.zoom(pinch.scale, at: at)
            controller.turn(rotation.rotation, about: at)
            if g === pair { controller.pan(from: CGPoint(x: at.x - moved.x, y: at.y - moved.y), to: at) }
            else { pinch.scale = 1; rotation.rotation = 0; return }
        }
        restart()
    }
    private func restart() {
        pinch.scale = 1; rotation.rotation = 0; pair.setTranslation(.zero, in: self)
    }

    @objc private func nearer(_ g: UITapGestureRecognizer) {
        controller.touched(); controller.zoomed(
            2,
            at: g.location(in: self)
        )
    }
    @objc private func farther(_ g: UITapGestureRecognizer) {
        controller.touched(); controller.zoomed(
            0.5,
            at: g.location(in: self)
        )
    }
}
