import CoreLocation
import Foundation

/// The engine has its levels from OpenStreetMap, and the app takes them as they are (`LevelNumbers`). One station is wrong there: at Zürich Hardbrücke the platforms in the middle are a level over those at
/// the sides, though all four tracks lie on one, and so the bridge with the trams is the second level up. Every answer with platforms or walks is put right as it comes.
nonisolated enum EngineLevels {
    static let bridge = CLLocationCoordinate2D(latitude: 47.38518, longitude: 8.51727), reach = 250.0
    private static let right: [Float: Float] = [1: 0, 2: 1]

    static func isThere(_ c: Kante_V1_Coord) -> Bool {
        GuidanceMath.distance(c.coordinate, bridge) < reach
    }

    static func put(_ q: inout Kante_V1_Quay) {
        if q.hasLevel, let l = right[q.level], isThere(q.pos) { q.level = l }
    }
    static func put(_ c: inout Kante_V1_StopCall) {
        if c.hasQuay { put(&c.quay) }
    }

    static func put(_ w: inout Kante_V1_Walk) {
        guard isThere(w.from.pos) || isThere(w.to.pos) else { return }
        for i in w.levels.indices
            where w.levels[i].hasLevel { if let l = right[w.levels[i].level] { w.levels[i].level = l } }
        for i in w.steps.indices {
            if w.steps[i].hasLevel, let l = right[w.steps[i].level] { w.steps[i].level = l }
            if w.steps[i].hasToLevel, let l = right[w.steps[i].toLevel] { w.steps[i].toLevel = l }
            w.steps[i].text = said(w.steps[i].text)
        }
        if w.from.hasQuay { put(&w.from.quay) }
        if w.to.hasQuay { put(&w.to.quay) }
    }

    /// The engine's own sentences, as `WalkWords` knows them: level 0 is "ground level" where one gets to, and is not named where one is.
    static func said(_ text: String) -> String {
        guard text.contains(#/level [12](?![\d.])/#) else { return text }
        var s = text
            .replacing(#/^Start on level 1(?![\d.])(?:, heading (.+))?$/#) { m in m.1.map { "Head \($0)" } ?? "Start" }
        s = s.replacing(#/\bto level 1(?![\d.])/#, with: "to ground level").replacing(
            #/ (?:on level 1(?![\d.])|\(level 1\))/#,
            with: ""
        )
        return s.replacing(#/level 2(?![\d.])/#, with: "level 1")
    }

    static func put(_ j: inout Kante_V1_Journey) {
        for i in j.legs.indices {
            switch j.legs[i].kind {
            case .walk(var w): put(&w); j.legs[i].kind = .walk(w)
            case .ride(var r):
                put(&r.from)
                put(&r.to)
                j.legs[i].kind = .ride(r)
            case nil: break
            }
        }
    }
    static func put(_ r: inout Kante_V1_PlanResponse) {
        for i in r.journeys.indices { put(&r.journeys[i]) }
        if r.hasWalkOnly { put(&r.walkOnly) }
    }
    static func put(_ r: inout Kante_V1_DeparturesResponse) {
        for i in r.quays.indices { put(&r.quays[i]) }
    }
    static func put(_ t: inout Kante_V1_Trip) {
        for i in t.calls.indices { put(&t.calls[i]) }
    }

    static func put(_ r: inout Kante_V1_RefreshResponse) {
        for i in r.trips.indices { put(&r.trips[i]) }
    }

    static func put<T>(right answer: T, _ put: (inout T) -> Void) -> T {
        var a = answer; put(&a); return a
    }
}
