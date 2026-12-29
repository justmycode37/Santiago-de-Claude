import CoreLocation
import Foundation
import simd

/// Speculative low-priority camera-motion look-ahead prefetch.
/// All prefetched tiles stay strictly at `>= TileQueue.offscreenRank` (so visible work always preempts them) and obey Low Data Mode.
nonisolated enum WorldPrefetch {
    /// Minimum camera ground speed (m/s) before look-ahead prefetch activates.
    static let minLookAheadSpeed = 30.0
    /// Look-ahead horizon along smoothed camera velocity (seconds) and max offset (metres).
    static let lookAheadSeconds = 0.5
    static let maxLookAheadMetres = 400.0
    /// Radius around a look-ahead point for speculative off-screen building cells (metres).
    static let lookAheadBuildingRadius = 250.0

    /// Smoothed camera ground velocity tracker for `0.5 s` look-ahead during pans and flights.
    nonisolated struct Motion: Sendable {
        private var last: (x: Double, y: Double, time: Double)?
        private var velocity = SIMD2<Double>.zero

        init() {}

        mutating func reset() {
            last = nil
            velocity = .zero
        }

        /// Updates camera motion from `frame` and returns a look-ahead coordinate `0.5 s` ahead when panning/flying, or `nil` at rest.
        mutating func lookAhead(for frame: WorldFrame) -> CLLocationCoordinate2D? {
            let m = frame.anchor.metres(frame.middle)
            let x = frame.anchor.x + m.x * frame.anchor.metre
            let y = frame.anchor.y - m.y * frame.anchor.metre
            let t = frame.time
            defer { last = (x, y, t) }
            guard let prev = last else { velocity = .zero; return nil }
            let dt = t - prev.time
            guard dt > 0.001, dt <= 0.25 else { velocity = .zero; return nil }
            let inst = SIMD2((x - prev.x) / frame.anchor.metre / dt, -(y - prev.y) / frame.anchor.metre / dt)
            let alpha = min(1.0, dt * 10.0)
            velocity = velocity * (1 - alpha) + inst * alpha
            let speed = simd_length(velocity)
            guard speed >= WorldPrefetch.minLookAheadSpeed else { return nil }
            let shift = min(WorldPrefetch.maxLookAheadMetres, speed * WorldPrefetch.lookAheadSeconds)
            let dir = velocity / speed
            return frame.anchor.place(m + dir * shift)
        }
    }
}
