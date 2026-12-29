import CoreLocation
import Foundation

/// Where one of a length is drawn on its way: near its stops that is a little off the place its times say (`VehicleBodies.inset`: a tram's front halts at its mark; a train's end stands before the buffer).
nonisolated extension OwnWay {
    /// The hop, and how far along it, for one that is to be drawn with its middle at a place.
    func hop(at s: Double, length: Double,
             bodies: VehicleBodies) -> (hop: VehicleHop, f: Double, before: VehicleHop?)?
    {
        guard case (let hop, var f, let before)? = hop(at: s) else { return nil }
        guard let w = hop.way, let path = w.path, w.end > w.start, case let line = bodies.paths.line(path),
              case let total = line.lengthKm * 1000, total > 1
        else { return (
            hop,
            f,
            before
        ) }
        let want = (VehicleMotion.onRope(f, w, line) - w.start) / (w.end - w.start) * total
        for _ in 0 ..< 5 {
            guard let m = bodies.middle(hop, share: f, length: length, before: before, back: 0)?.metres,
                  abs(want - m) > 0.05 else { break }
            f = min(1, max(0, f + (want - m) / total * (w.end - w.start)))
        }
        return (hop, f, before)
    }

    /// Where the middle of one is that stands at a stop as it is drawn.
    func stands(at stop: Double, length: Double, bodies: VehicleBodies) -> Double {
        guard let (hop, f, before) = hop(at: stop), let w = hop.way, let path = w.path,
              case let total = bodies.paths.line(path).lengthKm * 1000, total > 1,
              let m = bodies.middle(hop, share: f, length: length, before: before, back: 0)?.metres else { return stop }
        let p = pieces[index(at: stop)], at = p.start + (w.start + m / total * (w.end - w.start)) * p.length
        // (further from it than half its length is a mistake somewhere)
        return abs(at - stop) < length / 2 + 5 ? at : stop
    }
}
