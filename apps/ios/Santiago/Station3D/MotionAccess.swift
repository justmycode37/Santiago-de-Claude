import CoreMotion

/// Whether the phone's motion and air pressure may be read, for the map: it uses them where they were allowed before, and never asks by itself. (The station's 3D view asks as it opens.)
struct MotionAccess {
    var isGiven: () -> Bool = { CMAltimeter.authorizationStatus() == .authorized }
    /// Asks, once: whoever has answered is not asked again. It is over when they have.
    var ask: () async -> Void = MotionAccess.ask

    static let phone = MotionAccess()

    private static func ask() async {
        guard CMAltimeter.isRelativeAltitudeAvailable(),
              CMAltimeter.authorizationStatus() == .notDetermined else { return }
        // (there is no other way to ask than to begin)
        let altimeter = CMAltimeter()
        altimeter.startRelativeAltitudeUpdates(to: .main) { _, _ in }
        while CMAltimeter.authorizationStatus() == .notDetermined,
              !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)) }
        altimeter.stopRelativeAltitudeUpdates()
    }
}
