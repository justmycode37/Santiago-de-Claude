import Foundation

/// One Rust ride as last observed by the host. The track belongs to its session.
nonisolated struct OwnRide: Sendable {
    typealias Out = OwnWire.Out
    struct Times: Sendable, Equatable {
        var seq: Int, arr: Double, dep: Double?
        var wire: OwnWire.Time { .init(arr: arr, dep: dep, seq: seq) }
    }
    struct Now: Sendable {
        var s: Double, v: Double, seat: Double, jumped: Bool
        init(_ r: OwnWire.Reply) {
            (s, v, seat, jumped) = (r.middle, r.speed, r.seatDrawn, r.jumped)
        }
    }
    var way: OwnWay
    var state: OwnWire.Reply
    var id: String { state.id ?? "" }
    var length: Double { state.length }
    var middle: Double { state.middle }
    var seat: Double { state.seat }
    var seatDrawn: Double { state.seatDrawn }
    var isEntering: Bool { state.isEntering }
    var late: Double? { state.late }
    var waits: OwnWire.At? { state.waits }
    var isAt: OwnWire.At? { state.isAt }
    var isSurelyAt: OwnWire.At? { state.isSurelyAt }
    func isSeen(_ t: Double) -> Bool {
        state.now == t ? state.isSeen : way.session.ask(.status, t)?.isSeen == true
    }
    func times(at t: Double) -> [Times] {
        OwnWire.geometry(.init(times: t, tracker: way.session.id))?.times.map(\.local) ?? []
    }
}

nonisolated extension OwnWire.Time {
    var local: OwnRide.Times { .init(seq: seq, arr: arr, dep: dep) }
}
