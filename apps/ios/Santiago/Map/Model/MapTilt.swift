import CoreLocation
import Foundation

/// How the map lies in 3D: across the land from near, and flat once it shows the country, where there is nothing to look across.
nonisolated struct MapTilt: Equatable, Sendable {
    /// From which zoom it lies flat, and from which it is tilted as far as was chosen.
    static let flat = 11.5, full = 14.0
    static let usual = 45.0

    /// How far the traveller tilted it, or as it comes.
    var chosen = MapTilt.usual
    /// From which zoom on: nearer than `full` never, further out where two taps tilted it there.
    var from = MapTilt.full

    func pitch(at zoom: Double) -> Double {
        let t = min(1, max(0, 1 + (zoom - from) / (Self.full - Self.flat)))
        return chosen * t * t * (3 - 2 * t)
    }

    /// The tilt a map at rest goes back to, nil when it lies well. `most`: over steep land it cannot be tilted as far as it should lie, and rests there.
    func right(from pitch: Double, at zoom: Double, most: Double) -> Double? {
        let to = min(self.pitch(at: zoom), most)
        return abs(pitch - to) > 1 ? to : nil
    }

    /// The tilt to go along with something in, from the one the map has `now`; `well`: as it should lie in 3D. With 3D off it goes flat, also when it is only
    /// just lying down; where there is no 3D at all it stays as fingers left it.
    static func along(in3D: Bool, has3D: Bool, well: Double, now: Double) -> Double {
        in3D ? well : has3D ? 0 : now
    }

    /// The tilt fingers left the map with at a zoom: what they would have chosen from near. nil: they put it flat.
    static func left(with pitch: Double, at zoom: Double) -> MapTilt? {
        let share = MapTilt(chosen: 1).pitch(at: zoom)
        guard pitch > 5 else { return nil }
        return share < 0.2 ? MapTilt() : MapTilt(chosen: min(70, pitch / share))
    }

    /// What two taps make of a map that lies at `pitch`: all of 3D where it is flat or hardly tilted, from as far away as it is seen. nil: flat.
    /// - Parameter most: over steep land it cannot be tilted further than that
    func tapped(from pitch: Double, at zoom: Double, most: Double) -> MapTilt? {
        pitch > min(Self.usual, most) / 2 ? nil : MapTilt(chosen: max(chosen, Self.usual), from: min(zoom, Self.full))
    }

    /// How much further away the camera has to be for what fits a flat map to fit the tilted one: a corner that comes nearer
    /// grows, and reaches further out from the middle.
    /// - Parameters:
    ///   - half: half of the free part the box fills on the flat map, in points
    ///   - focal: how far the picture lies behind the lens, in points
    /// - Returns: steps of zoom, 0 or less
    static func room(half: CGSize, pitch: Double, focal: Double) -> Double {
        let s = sin(pitch * .pi / 180), c = cos(pitch * .pi / 180)
        guard s > 0.001, half.height > 0 || half.width > 0 else { return 0 }
        // The near edge at `k` times its size: w·k / (1 − h·k·s/f) = w, and down h·k·c / (1 − h·k·s/f) = h.
        let lean = Double(half.height) * s / focal
        let across = 1 / (1 + lean), down = 1 / (c + lean)
        return min(0, log2(min(across, down)))
    }
}
