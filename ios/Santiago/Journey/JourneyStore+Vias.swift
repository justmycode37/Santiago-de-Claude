import Foundation

/// The trip's stops on the way: one more, another in its place, another order (`putVia`, `viaRowOf` of src/app/trip-ends.ts). Whoever changes them
/// has the journeys planned again.
extension JourneyStore {
    var vias: [JourneyVia] { via?.all ?? [] }

    /// A via with its place in the order. `id` stays with it as it moves: a station may be on the way twice.
    struct ViaRow: Identifiable { var id: String, i: Int, via: JourneyVia }
    var viaRows: [ViaRow] {
        var seen: [JourneyEnd: Int] = [:]
        return vias.enumerated().map { i, v in
            let n = seen[v.place, default: 0]
            seen[v.place] = n + 1
            return ViaRow(id: "\(v.place.title)|\(v.place.latitude)|\(v.place.longitude)|\(n)", i: i, via: v)
        }
    }

    /// The trip can have one more (the engine takes three; onto a friend's trains none).
    var takesAnotherVia: Bool { app.to != nil && features.contains("via") && join == nil && vias.count < JourneyVia.most }

    /// In place of the one there, with its stay, or after the last.
    func putVia(_ place: JourneyEnd, at i: Int) {
        var all = vias
        if all.indices.contains(i) { all[i].place = place } else if all.count < JourneyVia.most { all.append(JourneyVia(place: place, stayS: 0)) }
        via = .chain(all)
    }
    func removeVia(at i: Int) {
        var all = vias
        guard all.indices.contains(i) else { return }
        all.remove(at: i)
        via = .chain(all)
    }
    /// It takes the place of the one there, and those between move up or down.
    func moveVia(at i: Int, to j: Int) {
        var all = vias
        guard all.indices.contains(i), all.indices.contains(j) else { return }
        all.insert(all.remove(at: i), at: j)
        via = .chain(all)
    }
    /// As a list tells it (`onMove`).
    func moveVias(_ from: IndexSet, to: Int) {
        guard let i = from.first else { return }
        moveVia(at: i, to: to > i ? to - 1 : to)
    }
    func setStay(_ seconds: Int, at i: Int) {
        var all = vias
        guard all.indices.contains(i) else { return }
        all[i].stayS = seconds
        via = .chain(all)
    }
}
