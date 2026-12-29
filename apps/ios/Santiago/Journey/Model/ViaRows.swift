import Foundation

nonisolated extension JourneyVia {
    /// A via with its place in the order. `id` stays with it as it moves: a station may be on the way twice.
    struct Row: Identifiable, Equatable { var id: String, i: Int, via: JourneyVia }
}

/// The trip's vias as a list that is changed by hand: one more, another in its place, another order (`putVia`, `viaRowOf` of apps/web/src/app/trip-ends.ts).
nonisolated extension [JourneyVia] {
    var rows: [JourneyVia.Row] {
        var seen: [JourneyEnd: Int] = [:]
        return enumerated().map { i, v in
            let n = seen[v.place, default: 0]
            seen[v.place] = n + 1
            return JourneyVia.Row(id: "\(v.place.title)|\(v.place.latitude)|\(v.place.longitude)|\(n)", i: i, via: v)
        }
    }

    /// In place of the one there, with its stay, or after the last while there is room.
    mutating func put(_ place: JourneyEnd, at i: Int) {
        if indices.contains(i) { self[i].place = place } else if count < JourneyVia.most { append(JourneyVia(
            place: place,
            stayS: 0
        )) }
    }
    mutating func drop(at i: Int) {
        if indices.contains(i) { remove(at: i) }
    }
    /// It takes the place of the one there, and those between move up or down.
    mutating func move(at i: Int, to j: Int) {
        if indices.contains(i),
           indices.contains(j) { insert(remove(at: i), at: j) }
    }
    /// As a list tells it (`onMove`).
    mutating func move(_ from: IndexSet, before: Int) {
        guard let i = from.first else { return }
        move(at: i, to: before > i ? before - 1 : before)
    }
    mutating func setStay(_ seconds: Int, at i: Int) {
        if indices.contains(i) { self[i].stayS = seconds }
    }
    /// The longest there may be a stay at this one, with those at the others.
    func room(at i: Int) -> Int {
        enumerated()
            .reduce(JourneyVia.longestStay) { $0 - ($1.offset == i ? 0 : $1.element.stayS) }
    }
    /// Without these, each taken off once.
    func without(_ gone: [JourneyVia]) -> [JourneyVia] {
        gone
            .reduce(into: self) { left, v in
                if let i = left.firstIndex(where: { $0.place == v.place }) { left.remove(at: i) }
            }
    }
}
