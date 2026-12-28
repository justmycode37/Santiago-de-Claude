import ARKit
import CoreMotion
import SceneKit
import SwiftUI
import UIKit

/// The camera behind the guidance, whichever way it comes: ARKit, or the plain camera where ARKit does not run.
struct CameraEvents {
    var onFrame: (CameraFrame) -> Void
    var onState: (CameraState) -> Void
    /// ARKit cannot run here: use the plain camera.
    var onNoTracking: () -> Void = {}
    /// The light went out by itself (a hot phone, another app).
    var onTorchOff: () -> Void = {}
}

/// ARKit's camera (world tracking aligned with gravity and the compass), full screen, with an arrow that stands in the world: the way to
/// the boarding point or the door. Hands every picture to `events`, on the main actor.
struct ARCameraView: UIViewRepresentable {
    /// False: the camera, the tracking and the compass rest.
    var runs = true
    /// Where the arrow on the ground points (degrees from true north); nil hides it.
    var arrowBearing: Double?
    /// Another number has ARKit find north again.
    var northAgain = 0
    var torch = false
    var events: CameraEvents

    static var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    func makeCoordinator() -> Coordinator {
        Coordinator(events)
    }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.automaticallyUpdatesLighting = false
        view.rendersCameraGrain = false
        view.rendersMotionBlur = false
        view.preferredFramesPerSecond = 30
        view.scene = SCNScene()
        view.scene.rootNode.addChildNode(context.coordinator.arrow)
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        view.session.delegate = context.coordinator
        context.coordinator.view = view
        context.coordinator.set(runs: runs)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {
        context.coordinator.events = events
        context.coordinator.arrowBearing = arrowBearing
        context.coordinator.set(runs: runs)
        if context.coordinator
            .northAgain != northAgain { context.coordinator.northAgain = northAgain; context.coordinator.run() }
        context.coordinator.setTorch(torch)
    }

    static func dismantleUIView(_ view: ARSCNView, coordinator: Coordinator) {
        coordinator.set(runs: false)
        view.session.delegate = nil
    }

    final class Coordinator: NSObject, ARSessionDelegate {
        weak var view: ARSCNView?
        var events: CameraEvents
        var arrowBearing: Double?
        var northAgain = 0
        let arrow = WayArrow()
        let compass = CameraCompass()
        private var state: CameraState?
        private var torch = TorchLight()
        private var held = HeldPhone()

        private var runs = false

        init(_ events: CameraEvents) {
            self.events = events
        }

        func set(runs on: Bool) {
            guard on != runs else { return }
            runs = on
            if on { run(); return }
            setTorch(false)
            keepTorch()
            compass.stop()
            view?.session.pause()
            arrow.isHidden = true // (the next session has another world)
        }

        func run() {
            guard runs else { return }
            compass.start()
            torch.lost() // (a new session begins without light)
            let config = ARWorldTrackingConfiguration()
            config.worldAlignment = .gravityAndHeading
            config.isLightEstimationEnabled = false
            // the sharpest picture at 30 a second up to 1920 wide, as the web asks its camera for: a display's letters far away need the pixels
            let formats = ARWorldTrackingConfiguration.supportedVideoFormats.filter { max(
                $0.imageResolution.width,
                $0.imageResolution.height
            ) <= 1920 }
            func area(_ f: ARConfiguration.VideoFormat) -> CGFloat {
                f.imageResolution.width * f.imageResolution.height
            }
            if let best = formats.max(by: { (area($0), -abs($0.framesPerSecond - 30)) < (
                area($1),
                -abs($1.framesPerSecond - 30)
            ) }) { config.videoFormat = best }
            view?.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        }

        /// (Brought about at the next picture.)
        func setTorch(_ on: Bool) {
            torch.wanted = on
        }

        func keepTorch() {
            if torch.keep(
                ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera,
                now: ProcessInfo.processInfo.systemUptime
            ) { events.onTorchOff() }
        }

        private func report(_ s: CameraState) {
            guard s != state else { return }
            state = s
            events.onState(s)
        }

        // (ARKit calls its delegate on the main queue)
        nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
            let camera = frame.camera, buffer = frame.capturedImage, transform = camera.transform,
                intrinsics = camera.intrinsics
            let resolution = camera.imageResolution, timestamp = frame.timestamp
            let now: CameraState
            switch camera.trackingState {
            case .notAvailable, .limited(.initializing): now = .starting
            case .limited(.excessiveMotion): now = .limited(String(localized: "Move the phone more slowly"))
            case .limited(.insufficientFeatures): now =
                .limited(String(localized: "Point at the street, not at a blank wall"))
            default: now = .live
            }
            MainActor.assumeIsolated {
                handle(
                    buffer,
                    transform: transform,
                    intrinsics: intrinsics,
                    resolution: resolution,
                    timestamp: timestamp,
                    state: now
                )
            }
        }

        private func handle(
            _ buffer: CVPixelBuffer,
            transform: simd_float4x4,
            intrinsics: simd_float3x3,
            resolution: CGSize,
            timestamp: TimeInterval,
            state now: CameraState
        ) {
            guard runs else { return } // (the last one, after the camera was stopped)
            // (a picture has come: the camera itself runs, whatever the tracking still does)
            report(now == .starting ? .live : now)
            // (while ARKit begins its world does not stand yet: as it was held before)
            if now != .starting { held.feel(camera: transform) }
            // what the sensor sees, turned with the picture
            let across = 2 * atan(Double(resolution.width) / (2 * Double(intrinsics[0][0]))) * 180 / .pi
            let down = 2 * atan(Double(resolution.height) / (2 * Double(intrinsics[1][1]))) * 180 / .pi
            // the camera looks along −z of its transform; its heading is right once ARKit has settled on north
            let f = -transform.columns.2
            let heading = now == .starting ? nil : GuidanceMath.cameraHeading(
                forwardX: Double(f.x),
                y: Double(f.y),
                z: Double(f.z)
            )
            let pitch = asin(max(-1, min(1, Double(f.y)))) * 180 / .pi
            events.onFrame(CameraFrame(picture: CIImage(cvPixelBuffer: buffer).oriented(held.up.orientation),
                                       at: AppClock.shared.seconds - (ProcessInfo.processInfo.systemUptime - timestamp),
                                       pose: CameraPose(
                                           heading: heading,
                                           pitch: pitch,
                                           compass: compass.direction?.heading
                                       ), field: held.up.isSideways ? (across, down) : (down, across), up: held.up))
            arrow.point(arrowBearing, from: transform)
            keepTorch()
        }

        nonisolated func sessionWasInterrupted(_ session: ARSession) {
            MainActor.assumeIsolated { report(.busy) }
        }

        nonisolated func sessionInterruptionEnded(_ session: ARSession) {
            MainActor.assumeIsolated { run() }
        }

        nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
            let code = (error as? ARError)?.code
            MainActor.assumeIsolated {
                switch code {
                case .cameraUnauthorized: report(.failed)
                case .sensorUnavailable, .sensorFailed, .unsupportedConfiguration,
                     .invalidConfiguration: events.onNoTracking()
                case .worldTrackingFailed: run()
                default: report(.failed)
                }
            }
        }
    }
}

/// The light beside the camera, as the button has it: a session that starts again, a call or a hot phone puts it out by itself.
struct TorchLight {
    var wanted = false
    private var lit = false
    private var since = 0.0

    static var exists: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)?.hasTorch ?? false
    }

    /// The session started again: what was lit is out.
    mutating func lost() {
        lit = false
    }

    /// Brings the light to what is wanted. True: it went out and cannot be had, the button has to say so.
    mutating func keep(_ device: AVCaptureDevice?, now: Double) -> Bool {
        guard let device, device.hasTorch else { return wanted }
        if wanted != lit {
            guard now - since > 1 || !wanted else { return false } // (tried a moment ago)
            since = now
            guard device.isTorchAvailable || !wanted, (try? device.lockForConfiguration()) != nil else { return wanted }
            device.torchMode = wanted ? .on : .off
            device.unlockForConfiguration()
            lit = wanted
            return false
        }
        guard lit, now - since > 2, !device.isTorchActive else { return false }
        (lit, wanted) = (false, false)
        return true
    }
}

/// Where the camera looks by the motion sensors and the compass alone, however the phone is held.
final class CameraCompass {
    private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        motion.deviceMotionUpdateInterval = 1 / 30
        motion.startDeviceMotionUpdates(using: frames.contains(.xTrueNorthZVertical) ? .xTrueNorthZVertical
            : frames.contains(.xMagneticNorthZVertical) ? .xMagneticNorthZVertical : .xArbitraryZVertical)
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
    }

    /// How far up the screen's right and top edge point (`HeldPhone`).
    var edges: (right: Double, top: Double)? { motion.deviceMotion.map { (-$0.gravity.x, -$0.gravity.y) } }

    /// The heading is nil without a compass, or looking almost straight up or down.
    var direction: (heading: Double?, pitch: Double)? {
        guard let m = motion.deviceMotion else { return nil }
        // the camera looks along the phone's −z; the reference has x to the north, y to the west, z up
        let r = m.attitude.rotationMatrix, north = -r.m31, west = -r.m32, up = -r.m33
        return (
            motion.attitudeReferenceFrame == .xArbitraryZVertical ? nil : GuidanceMath.cameraHeading(
                forwardX: -west,
                y: up,
                z: -north
            ),
            asin(max(-1, min(1, up))) * 180 / .pi
        )
    }
}

/// Three chevrons lying on the ground ahead, one after the other, pointing the way: the accent as it is on dark (it shows best over a picture), with a white edge.
final class WayArrow: SCNNode {
    /// How far ahead the first one lies and how far apart they are, metres.
    private static let ahead: Float = 1.8, apart: Float = 0.75, down: Float = 1.25

    override init() {
        super.init()
        let path = UIBezierPath()
        // in metres, the tip at +y; laid flat below, +y becomes ahead (−z)
        for (i, p) in [(0, 0.28), (0.42, -0.1), (0.42, -0.32), (0, 0.06), (-0.42, -0.32), (-0.42, -0.1)].enumerated() {
            let q = CGPoint(x: p.0, y: p.1)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.close()
        path.lineJoinStyle = .round
        func material(_ colour: UIColor) -> SCNMaterial {
            let m = SCNMaterial()
            m.diffuse.contents = colour
            m.lightingModel = .constant
            return m
        }
        let shape = SCNShape(path: path, extrusionDepth: 0.05)
        shape.chamferRadius = 0.02
        shape
            .materials =
            [material(UIColor(Palette.accentInk).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)))] +
            Array(
                repeating: material(.white),
                count: 4
            )
        for i in 0 ..< 3 {
            let node = SCNNode(geometry: shape)
            node.eulerAngles.x = -.pi / 2
            node.position.z = -Float(i) * Self.apart
            node.opacity = 1 - CGFloat(i) * 0.25
            addChildNode(node)
            guard !UIAccessibility.isReduceMotionEnabled else { continue }
            // a light runs along them, the way to go
            let glow = SCNAction.sequence([
                .wait(duration: Double(i) * 0.25),
                .fadeOpacity(to: 1, duration: 0.25),
                .fadeOpacity(to: 0.45, duration: 0.55),
                .wait(duration: 0.9 - Double(i) * 0.25)
            ])
            node.runAction(.repeatForever(glow))
        }
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Lies ahead of the camera on the way to go, about where the ground is.
    func point(_ bearing: Double?, from camera: simd_float4x4) {
        guard let bearing else { isHidden = true; return }
        let θ = Float(bearing * .pi / 180), p = camera.columns.3
        let at = SIMD3(p.x + Self.ahead * sin(θ), p.y - Self.down, p.z - Self.ahead * cos(θ))
        // (eased, so that a fix a few metres off does not make it jump)
        simdPosition = isHidden ? at : simdPosition + (at - simdPosition) * 0.2
        simdOrientation = isHidden ? simd_quatf(angle: -θ, axis: SIMD3(0, 1, 0)) : simd_slerp(
            simdOrientation,
            simd_quatf(angle: -θ, axis: SIMD3(0, 1, 0)),
            0.2
        )
        isHidden = false
    }
}
