import CoreMotion

/// The steps the phone counts by itself, and how high it is, for the end of a ride: below ground nothing else says that somebody has got off (`OwnTracker.step`).
/// Only near the stop where they get off, only where motion was allowed before, also with the app out of sight, and never kept.
final class StepWatch {
    private var pedometer: CMPedometer?, altimeter: CMAltimeter?, steps = 0, up: Double?

    /// - Parameter took: so many steps in all since it began, the height above where it began (m), and as of when
    func run(_ on: Bool, _ took: @escaping @MainActor (Int, Double?, Date) -> Void) {
        guard on != (pedometer != nil) else { return }
        guard on, CMPedometer.isStepCountingAvailable(), CMPedometer.authorizationStatus() == .authorized else {
            pedometer?.stopUpdates()
            altimeter?.stopRelativeAltitudeUpdates()
            (pedometer, altimeter, steps, up) = (nil, nil, 0, nil)
            return
        }
        let p = CMPedometer()
        pedometer = p
        // (it is called on a queue of its own)
        p.startUpdates(from: .now) { @Sendable [weak self] data, _ in
            guard let data, case let (n, at) = (data.numberOfSteps.intValue, data.endDate) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.pedometer != nil else { return }
                self.steps = n
                took(n, self.up, at)
            }
        }
        // (what it tells of first are steps from here on)
        took(0, nil, .now)
        guard CMAltimeter.isRelativeAltitudeAvailable() else { return }
        let a = CMAltimeter()
        altimeter = a
        a.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
            guard let z = data?.relativeAltitude.doubleValue else { return }
            MainActor.assumeIsolated {
                guard let self, self.pedometer != nil else { return }
                let was = self.up
                self.up = z
                // (about once a second: told on only while it changes, on an escalator say)
                if was.map({ abs(z - $0) > 0.2 }) ?? true { took(self.steps, z, .now) }
            }
        }
    }
}
