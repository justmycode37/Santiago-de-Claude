import ARKit
import SceneKit
import SwiftUI
import UIKit

/// A camera picture handed to the readers: the pixels, how to turn them upright, and where the camera looked.
nonisolated struct CameraFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let orientation: CGImagePropertyOrientation
    /// The upright picture's size in pixels.
    let size: CGSize
    /// When it was taken, seconds since 1970.
    let at: Double
    /// Compass direction the camera looks in (ARKit aligned with gravity and heading), nil when unknown.
    let heading: Double?
    /// Pitch, degrees up from level.
    let pitch: Double
    /// Field of view of the upright picture, degrees across and down.
    let fov: (h: Double, v: Double)
}

/// ARKit's camera (world tracking aligned with gravity and compass heading), full screen, with a 3D arrow that stands
/// in the world: the way to the boarding point or the door. Hands every picture to `onFrame`, on the main actor.
struct ARCameraView: UIViewRepresentable {
    /// Where the arrow points (degrees from true north); nil hides it.
    var arrowBearing: Double?
    var onFrame: (CameraFrame) -> Void
    var onTracking: (String?) -> Void = { _ in }

    static var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.automaticallyUpdatesLighting = true
        view.rendersCameraGrain = false
        view.scene = SCNScene()
        view.session.delegate = context.coordinator
        context.coordinator.view = view
        context.coordinator.onFrame = onFrame
        context.coordinator.onTracking = onTracking
        view.scene.rootNode.addChildNode(context.coordinator.arrow)
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravityAndHeading
        // the sharpest picture at 30 fps up to 1920 wide: a whole 4K picture takes Vision about a second to read, too
        // slow for the tracker (boxes must come about every second); close reads of one display band recover detail
        if let format = ARWorldTrackingConfiguration.supportedVideoFormats
            .filter({ $0.framesPerSecond <= 30 && max($0.imageResolution.width, $0.imageResolution.height) <= 1920 })
            .max(by: { $0.imageResolution.width * $0.imageResolution.height < $1.imageResolution.width * $1.imageResolution.height }) {
            config.videoFormat = format
        }
        view.session.run(config)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {
        context.coordinator.onFrame = onFrame
        context.coordinator.onTracking = onTracking
        context.coordinator.arrowBearing = arrowBearing
    }

    static func dismantleUIView(_ view: ARSCNView, coordinator: Coordinator) {
        view.session.pause()
        coordinator.onFrame = { _ in }
    }

    final class Coordinator: NSObject, ARSessionDelegate {
        weak var view: ARSCNView?
        var onFrame: (CameraFrame) -> Void = { _ in }
        var onTracking: (String?) -> Void = { _ in }
        var arrowBearing: Double?
        let arrow = ArrowNode()
        private var lastTracking: String??

        nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
            let buffer = frame.capturedImage
            let camera = frame.camera
            let transform = camera.transform
            let intrinsics = camera.intrinsics
            let resolution = camera.imageResolution
            let timestamp = frame.timestamp
            let tracking: String?
            switch camera.trackingState {
            case .normal: tracking = nil
            case .notAvailable: tracking = "Starting the camera…"
            case .limited(let reason):
                switch reason {
                case .excessiveMotion: tracking = "Move the phone more slowly"
                case .insufficientFeatures: tracking = "Point at the street, not a blank wall"
                default: tracking = nil
                }
            }
            MainActor.assumeIsolated {
                self.handle(buffer: buffer, transform: transform, intrinsics: intrinsics, resolution: resolution,
                            timestamp: timestamp, tracking: tracking)
            }
        }

        private func handle(buffer: CVPixelBuffer, transform: simd_float4x4, intrinsics: simd_float3x3, resolution: CGSize,
                            timestamp: TimeInterval, tracking: String?) {
            if lastTracking != .some(tracking) {
                lastTracking = .some(tracking)
                onTracking(tracking)
            }
            let interface = view?.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait
            let orientation: CGImagePropertyOrientation
            switch interface {
            case .landscapeRight: orientation = .up
            case .landscapeLeft: orientation = .down
            case .portraitUpsideDown: orientation = .left
            default: orientation = .right
            }
            let portrait = orientation == .right || orientation == .left
            let size = portrait ? CGSize(width: resolution.height, height: resolution.width) : resolution
            // the sensor's field of view, turned with the picture
            let fovX = 2 * atan(Double(resolution.width) / (2 * Double(intrinsics[0][0]))) * 180 / .pi
            let fovY = 2 * atan(Double(resolution.height) / (2 * Double(intrinsics[1][1]))) * 180 / .pi
            // the camera looks along −z of its transform
            let forward = -transform.columns.2
            let heading = GuidanceMath.cameraHeading(forwardX: Double(forward.x), y: Double(forward.y), z: Double(forward.z))
            let pitch = asin(max(-1, min(1, Double(forward.y)))) * 180 / .pi
            let at = Date().timeIntervalSince1970 - (ProcessInfo.processInfo.systemUptime - timestamp)
            onFrame(CameraFrame(buffer: buffer, orientation: orientation, size: size, at: at, heading: heading, pitch: pitch,
                                fov: portrait ? (fovY, fovX) : (fovX, fovY)))
            placeArrow(camera: transform)
        }

        /// The arrow stands two metres ahead along the way, a little below the eyes, pointing along it.
        private func placeArrow(camera: simd_float4x4) {
            guard let bearing = arrowBearing else { arrow.isHidden = true; return }
            arrow.isHidden = false
            let θ = Float(bearing * .pi / 180)
            let p = camera.columns.3
            arrow.simdPosition = SIMD3(p.x + 2 * sin(θ), p.y - 0.9, p.z - 2 * cos(θ))
            arrow.simdEulerAngles = SIMD3(0, -θ, 0)
        }
    }
}

/// A flat arrow lying in the world, pointing along −z: sun-yellow (the walk's colour), navy outline.
final class ArrowNode: SCNNode {
    override init() {
        super.init()
        let path = UIBezierPath()
        // in metres, tip at −z (drawn in x/y, then laid flat)
        path.move(to: CGPoint(x: 0, y: 0.5))
        path.addLine(to: CGPoint(x: 0.3, y: 0.1))
        path.addLine(to: CGPoint(x: 0.12, y: 0.1))
        path.addLine(to: CGPoint(x: 0.12, y: -0.45))
        path.addLine(to: CGPoint(x: -0.12, y: -0.45))
        path.addLine(to: CGPoint(x: -0.12, y: 0.1))
        path.addLine(to: CGPoint(x: -0.3, y: 0.1))
        path.close()
        let shape = SCNShape(path: path, extrusionDepth: 0.04)
        let face = SCNMaterial()
        face.diffuse.contents = UIColor(hex: 0xFFD34B)
        face.lightingModel = .constant
        let side = SCNMaterial()
        side.diffuse.contents = UIColor(hex: 0x344D77)
        side.lightingModel = .constant
        shape.materials = [face, side, face]
        let body = SCNNode(geometry: shape)
        // lay it flat: its +y (the tip) becomes −z
        body.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        addChildNode(body)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
