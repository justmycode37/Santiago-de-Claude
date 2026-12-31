import ARKit
import AVFoundation
import CoreMotion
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

/// ARKit's camera (world tracking aligned with gravity and the compass), full screen, with an arrow that lies on the ground: the way to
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

    func makeUIView(context: Context) -> ARPicture {
        let view = ARPicture()
        context.coordinator.view = view
        context.coordinator.set(runs: runs)
        return view
    }

    func updateUIView(_ view: ARPicture, context: Context) {
        context.coordinator.events = events
        context.coordinator.arrowBearing = arrowBearing
        context.coordinator.set(runs: runs)
        if context.coordinator
            .northAgain != northAgain { context.coordinator.northAgain = northAgain; context.coordinator.run() }
        context.coordinator.setTorch(torch)
    }

    static func dismantleUIView(_ view: ARPicture, coordinator: Coordinator) {
        coordinator.set(runs: false)
        coordinator.session.delegate = nil
    }

    final class Coordinator: NSObject, ARSessionDelegate {
        weak var view: ARPicture?
        let session = ARSession()
        var events: CameraEvents
        var arrowBearing: Double?
        var northAgain = 0
        let compass = CameraCompass()
        private var state: CameraState?
        private var torch = TorchLight()
        private var held = HeldPhone()

        private var runs = false

        init(_ events: CameraEvents) {
            self.events = events
            super.init()
            session.delegate = self
        }

        func set(runs on: Bool) {
            guard on != runs else { return }
            runs = on
            if on { run(); return }
            setTorch(false)
            keepTorch()
            compass.stop()
            session.pause()
            view?.point(nil) // (the next session has another world)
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
            session.run(config, options: [.resetTracking, .removeExistingAnchors])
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
            view?.show(buffer)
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
            view?.point(
                arrowBearing,
                seen: CameraLens(transform: transform, intrinsics: intrinsics, resolution: resolution)
            )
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

/// ARKit's pictures as they come, filling the view, and the arrow on the ground over them: the accent as it is on dark (it shows best over a
/// picture), with a white edge.
final class ARPicture: UIView {
    /// (as wide as the view is high: the sensor's picture lies on its side)
    private let picture = AVSampleBufferDisplayLayer()
    private let chevrons = (0 ..< GroundArrow.count).map { _ in CAShapeLayer() }
    private var arrow = GroundArrow()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .black
        accessibilityElementsHidden = true
        picture.videoGravity = .resizeAspectFill
        layer.addSublayer(picture)
        let accent = UIColor(Palette.accentInk).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        // (the nearest over the others)
        for (i, c) in chevrons.enumerated().reversed() {
            c.fillColor = accent.cgColor
            c.strokeColor = UIColor.white.cgColor
            c.lineJoin = .round
            c.opacity = 1 - Float(i) * 0.25
            c.isHidden = true
            layer.addSublayer(c)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        still {
            picture.bounds = CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
            picture.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
        }
    }

    func show(_ buffer: CVPixelBuffer) {
        let out = picture.sampleBufferRenderer
        if out.status == .failed || out.requiresFlushToResumeDecoding { out.flush() }
        guard out.isReadyForMoreMediaData, let format = try? CMVideoFormatDescription(imageBuffer: buffer),
              let sample = try? CMSampleBuffer(
                  imageBuffer: buffer,
                  formatDescription: format,
                  sampleTiming: CMSampleTimingInfo(
                      duration: .invalid,
                      presentationTimeStamp: CMClock.hostTimeClock.time,
                      decodeTimeStamp: .invalid
                  )
              ) else { return }
        sample.sampleAttachments[0][.displayImmediately] = true
        out.enqueue(sample)
    }

    /// Where the arrow points, degrees from true north; nil hides it.
    func point(_ bearing: Double?, seen lens: CameraLens? = nil) {
        let bearing = lens == nil ? nil : bearing
        if arrow.bearing == nil, bearing != nil { glow() }
        arrow.point(bearing, from: lens?.transform ?? matrix_identity_float4x4)
        still {
            for (i, c) in chevrons.enumerated() {
                let seen = lens.flatMap { arrow.outline(i, seen: $0, on: bounds.size) }
                c.isHidden = seen == nil
                c.path = seen?.path
                c.lineWidth = seen?.edge ?? 0
            }
        }
    }

    /// A light runs along them, the way to go.
    private func glow() {
        for (i, c) in chevrons.enumerated() {
            c.removeAllAnimations()
            guard !UIAccessibility.isReduceMotionEnabled else { continue }
            let light = CAKeyframeAnimation(keyPath: "opacity"), wait = Double(i) * 0.25, all = 1.7
            light.values = [0.45, 0.45, 1, 0.45, 0.45]
            light.keyTimes = [0, wait, wait + 0.25, wait + 0.8, all].map { NSNumber(value: $0 / all) }
            light.duration = all
            light.repeatCount = .infinity
            light.isRemovedOnCompletion = false
            c.add(light, forKey: "glow")
        }
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
