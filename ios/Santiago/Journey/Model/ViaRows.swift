import Foundation

/// The trip's vias as a list that is changed by hand: one more, or another in its place (`putVia` of src/app/trip-ends.ts).
nonisolated extension [JourneyVia] {
    /// In place of the one there, with its stay, or after the last while there is room.
    mutating func put(_ place: JourneyEnd, at i: Int) {
        if indices.contains(i) { self[i].place = place } else if count < JourneyVia.most { append(JourneyVia(place: place, stayS: 0)) }
    }
    /// The same for one picked: in the place of the only one there is, or as one more.
    mutating func put(_ place: JourneyEnd, isMore: Bool) { put(place, at: count == 1 && !isMore ? 0 : count) }
    /// The longest there may be a stay at this one, with those at the others.
    func room(at i: Int) -> Int { enumerated().reduce(JourneyVia.longestStay) { $0 - ($1.offset == i ? 0 : $1.element.stayS) } }
    /// Without these, each taken off once.
    func without(_ gone: [JourneyVia]) -> [JourneyVia] {
        gone.reduce(into: self) { left, v in if let i = left.firstIndex(where: { $0.place == v.place }) { left.remove(at: i) } }
    }
}
