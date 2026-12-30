import CoreLocation
import Foundation

nonisolated extension TrackNet {
    func match(_ way: LiveLine, _ mode: Kante_V1_Mode, from start: CLLocationCoordinate2D? = nil) -> LiveLine? {
        struct Request: Encodable {
            var id: UInt32, line: RailLine, mode: Int, start: RailPoint?
        }
        let request = Request(id: tracks.handle.id, line: RailLine(way), mode: mode.rawValue,
                              start: start.map(RailPoint.init))
        return Rules.ask(.railway, ["match": request], as: RailLine.self)?.line
    }

    final class Matched {
        struct Empty: Encodable {}
        let handle = RailHandle(Rules.ask(.railway, ["session": Empty()]) ?? 0)
        var turn = 0
        var count: Int { Rules.ask(.railway, ["count": handle.id]) ?? 0 }
        func keep(since: Int) {
            _ = Rules.ask(.railway, ["keep": ["id": Int(handle.id), "since": since]], as: Int.self)
        }
    }
}
