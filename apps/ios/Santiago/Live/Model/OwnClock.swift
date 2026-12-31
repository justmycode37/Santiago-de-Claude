import Foundation

/// The map, fixes and private replay use the shared engine-clock smoother.
nonisolated struct OwnClock: Sendable {
    private let session = OwnSession()
    func now(_ engine: Double, device: Double) -> Double {
        session.ask(.clock, engine) { $0.device = device }?.now ?? engine
    }
}
