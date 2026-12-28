import Foundation

/// The vehicle tracker away from the main actor: matching what one picture says against a full board takes 5 ms and up to 12 on a Mac, too
/// long between two pictures on the screen. What it knows comes back as a value.
actor VehicleWatch {
    /// What is to be said right now.
    struct Look: Sendable {
        var labels: [VehicleLabel] = []
        var banner = ""
        /// The rider's own run on a fresh board.
        var run: BoardEntry?
        var usesGyro = false
    }

    private let session: VehicleSession

    init(ride: RideToBoard) {
        session = VehicleSession(ride: ride)
    }

    func look(_ now: Double) -> Look {
        Look(
            labels: session.labels(now),
            banner: session.banner(now).text,
            run: session.riderRun(now),
            usesGyro: session.gyroShiftInUse
        )
    }

    func detections(_ found: [VehicleDetection], at: Double, dx: Double?, dy: Double?, pan: Double?,
                    now: Double) -> Look
    {
        session.detections(found, at: at, shift: dx.flatMap { x in dy.map { (x, $0) } }, pan: pan)
        return look(now)
    }

    func words(_ texts: [SeenText], capturedAt: Double, now: Double) -> Look {
        session.words(texts, capturedAt: capturedAt, now: now)
        return look(now)
    }

    func turned(_ now: Double) -> Look {
        session.turned()
        return look(now)
    }

    func board(_ b: VehicleBoard) -> Look {
        session.setBoard(b)
        return look(b.at)
    }

    func readTarget(_ now: Double) -> TextBox? {
        session.readTarget(now)
    }
}
