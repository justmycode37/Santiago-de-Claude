import AVFoundation
import SwiftUI
import UIKit

/// The camera without ARKit, for a phone where world tracking does not run (or fails): the same pictures, with where it looks from the
/// motion sensors and the compass. The arrow is then drawn flat over the picture.
struct PlainCameraView: UIViewRepresentable {
    /// False: the camera and the compass rest.
    var runs = true
    var torch = false
    var events: CameraEvents

    func makeCoordinator() -> Coordinator {
        Coordinator(events)
    }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.set(runs: runs)
        return view
    }

    func updateUIView(_ view: Preview, context: Context) {
        context.coordinator.events = events
        context.coordinator.set(runs: runs)
        context.coordinator.setTorch(torch)
        view.turn()
    }

    static func dismantleUIView(_ view: Preview, coordinator: Coordinator) {
        coordinator.set(runs: false)
    }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            turn()
        }

        /// The sensor lies along the phone's long side, the app stands upright.
        func turn() {
            if let c = preview.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        }
    }

    final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
        nonisolated let session = AVCaptureSession()
        var events: CameraEvents
        private let compass = CameraCompass()
        private nonisolated let gate = FrameGate()
        private nonisolated let queue = DispatchQueue(label: "santiago.camera", qos: .userInitiated)
        private var device: AVCaptureDevice?
        private var field = (across: 65.0, down: 40.0)
        private var torch = TorchLight()
        private var held = HeldPhone()
        private var watchers: [NSObjectProtocol] = []
        private var runs = false

        init(_ events: CameraEvents) {
            self.events = events
        }

        func set(runs on: Bool) {
            guard on != runs else { return }
            runs = on
            guard on else { stop(); return }
            guard device != nil || prepare() else { events.onState(.failed); return }
            torch.lost() // (a camera that starts again begins without light)
            compass.start()
            watch()
            queue.async { [session] in session.startRunning() }
        }

        /// The camera and what it hands on; false: there is none.
        private func prepare() -> Bool {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return false }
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
            return true
        }

        private func watch() {
            let center = NotificationCenter.default
            watchers = [
                center
                    .addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session,
                                 queue: .main)
                    { [weak self] _ in
                        MainActor.assumeIsolated { self?.events.onState(.busy) }
                    },
                center
                    .addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session,
                                 queue: .main)
                    { [weak self] _ in
                        MainActor.assumeIsolated { self?.events.onState(.failed) }
                    },
            ]
        }

        private func stop() {
            setTorch(false)
            _ = torch.keep(device, now: ProcessInfo.processInfo.systemUptime)
            watchers.forEach(NotificationCenter.default.removeObserver)
            watchers = []
            compass.stop()
            queue.async { [session] in session.stopRunning() }
        }

        func setTorch(_ on: Bool) {
            torch.wanted = on // (brought about at the next picture)
        }

        nonisolated func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sample: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard let buffer = CMSampleBufferGetImageBuffer(sample), gate.enter() else { return }
            let picture = CIImage(cvPixelBuffer: buffer), at = AppClock.shared.seconds
            Task { @MainActor [weak self, gate] in
                self?.handle(picture, at: at)
                gate.leave()
            }
        }

        private func handle(_ picture: CIImage, at: Double) {
            guard runs else { return } // (the last one, after the camera was stopped)
            events.onState(.live)
            if let e = compass.edges { held.feel(right: e.right, top: e.top) }
            let look = compass.direction, pose = CameraPose(heading: look?.heading, pitch: look?.pitch ?? 0)
            if torch.keep(device, now: ProcessInfo.processInfo.systemUptime) { events.onTorchOff() }
            events.onFrame(CameraFrame(picture: picture.oriented(held.up.orientation), at: at, pose: pose,
                                       field: held.up.isSideways ? (field.across, field.down) : (
                                           field.down,
                                           field.across
                                       ), up: held.up))
        }
    }
}
