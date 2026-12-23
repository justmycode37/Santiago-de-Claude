import AVFoundation
import CoreMotion
import SwiftUI
import UIKit

/// The camera without ARKit, for a phone where world tracking does not run (or fails): the same pictures, with where it looks from the
/// motion sensors and the compass. The arrow is then drawn flat over the picture.
struct PlainCameraView: UIViewRepresentable {
    var torch = false
    var events: CameraEvents

    func makeCoordinator() -> Coordinator { Coordinator(events) }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.view = view
        context.coordinator.start()
        return view
    }

    func updateUIView(_ view: Preview, context: Context) {
        context.coordinator.events = events
        context.coordinator.setTorch(torch)
        view.turn()
    }

    static func dismantleUIView(_ view: Preview, coordinator: Coordinator) { coordinator.stop() }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            turn()
        }

        /// The sensor lies along the phone's long side.
        func turn() {
            let angle: CGFloat = switch CameraOrientation.of(self) {
            case .up: 0
            case .down: 180
            case .left: 270
            default: 90
            }
            if let c = preview.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        }
    }

    final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
        nonisolated let session = AVCaptureSession()
        weak var view: UIView?
        var events: CameraEvents
        private let motion = CMMotionManager()
        private nonisolated let queue = DispatchQueue(label: "santiago.camera", qos: .userInitiated)
        private var device: AVCaptureDevice?
        private var field = (across: 65.0, down: 40.0)
        private var torchOn = false
        private var watchers: [NSObjectProtocol] = []

        init(_ events: CameraEvents) { self.events = events }

        func start() {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { events.onState(.failed); return }
            self.device = device
            session.beginConfiguration()
            session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(output) { session.addOutput(output) }
            session.commitConfiguration()
            let across = Double(device.activeFormat.videoFieldOfView)
            field = (across, 2 * atan(tan(across / 2 * .pi / 180) * 9 / 16) * 180 / .pi)
            motion.deviceMotionUpdateInterval = 1 / 30
            let frames = CMMotionManager.availableAttitudeReferenceFrames()
            motion.startDeviceMotionUpdates(using: frames.contains(.xTrueNorthZVertical) ? .xTrueNorthZVertical
                : frames.contains(.xMagneticNorthZVertical) ? .xMagneticNorthZVertical : .xArbitraryZVertical)
            let center = NotificationCenter.default
            watchers = [
                center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.events.onState(.busy) }
                },
                center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.events.onState(.failed) }
                },
            ]
            queue.async { [session] in session.startRunning() }
        }

        func stop() {
            setTorch(false)
            watchers.forEach(NotificationCenter.default.removeObserver)
            motion.stopDeviceMotionUpdates()
            queue.async { [session] in session.stopRunning() }
        }

        func setTorch(_ on: Bool) {
            guard on != torchOn, let device else { return }
            Torch.set(device, on)
            torchOn = on
        }

        nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
            let picture = CIImage(cvPixelBuffer: buffer), at = Date().timeIntervalSince1970
            Task { @MainActor [weak self] in self?.handle(picture, at: at) }
        }

        private func handle(_ picture: CIImage, at: Double) {
            events.onState(.live)
            let orientation = CameraOrientation.of(view), portrait = orientation == .right || orientation == .left
            var pose = CameraPose(heading: nil, pitch: 0)
            if let m = motion.deviceMotion {
                // the camera looks along the phone's −z; the reference has x to the north, y to the west, z up
                let r = m.attitude.rotationMatrix, north = -r.m31, west = -r.m32, up = -r.m33
                if motion.attitudeReferenceFrame != .xArbitraryZVertical { pose.heading = GuidanceMath.cameraHeading(forwardX: -west, y: up, z: -north) }
                pose.pitch = asin(max(-1, min(1, up))) * 180 / .pi
            }
            events.onFrame(CameraFrame(picture: picture.oriented(orientation), at: at, pose: pose,
                                       field: portrait ? (field.down, field.across) : (field.across, field.down)))
        }
    }
}
