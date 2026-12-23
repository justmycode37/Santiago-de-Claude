import AVFoundation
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
        private let compass = CameraCompass()
        private nonisolated let queue = DispatchQueue(label: "santiago.camera", qos: .userInitiated)
        private var device: AVCaptureDevice?
        private var field = (across: 65.0, down: 40.0)
        private var torch = TorchLight()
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
            compass.start()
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
            _ = torch.keep(device, now: ProcessInfo.processInfo.systemUptime)
            watchers.forEach(NotificationCenter.default.removeObserver)
            compass.stop()
            queue.async { [session] in session.stopRunning() }
        }

        func setTorch(_ on: Bool) {
            torch.wanted = on // (brought about at the next picture)
        }

        nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
            let picture = CIImage(cvPixelBuffer: buffer), at = AppClock.shared.seconds
            Task { @MainActor [weak self] in self?.handle(picture, at: at) }
        }

        private func handle(_ picture: CIImage, at: Double) {
            events.onState(.live)
            let orientation = CameraOrientation.of(view), portrait = orientation == .right || orientation == .left
            let look = compass.direction, pose = CameraPose(heading: look?.heading, pitch: look?.pitch ?? 0)
            if torch.keep(device, now: ProcessInfo.processInfo.systemUptime) { events.onTorchOff() }
            events.onFrame(CameraFrame(picture: picture.oriented(orientation), at: at, pose: pose,
                                       field: portrait ? (field.down, field.across) : (field.across, field.down)))
        }
    }
}
