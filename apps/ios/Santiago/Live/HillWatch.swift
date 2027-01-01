import CoreLocation

/// Whether the walk they set out on goes uphill: looked up once for each, as soon as the land and the streets there are known. Until then nothing is said.
final class HillWatch {
    private var walk = "", word: WalkCues.Hill?, plan: WalkCues.HillSamples?

    /// Asked again with every second and fix while they are at its start.
    func word(of way: WalkParts, _ walk: String, _ land: (any MapLand)?) -> WalkCues.Hill? {
        guard let land else { return walk == self.walk ? word : nil }
        if walk != self.walk {
            (self.walk, word, plan) = (walk, nil, WalkCues.hillSamples(way))
            land.look(at: plan)
        }
        if let asked = plan, let ground = land.ground {
            (word, plan) = (WalkCues.hill(asked, on: ground), nil)
            land.look(at: nil)
        }
        return word
    }
}

/// The land of the map, as its engine has it (docs/map-engine.md, "hill"): it reads the heights and streets of a few places itself, also under the flat map.
protocol MapLand {
    /// - Parameter plan: nil: no places any more
    func look(at plan: WalkCues.HillSamples?)
    /// nil: not all of it is there yet.
    var ground: WalkCues.HillGround? { get }
}

extension MapEngineView: MapLand {
    func look(at plan: WalkCues.HillSamples?) {
        update(channel: "hill", plan.map { ["points": $0.points, "bounds": $0.bounds] })
    }
    var ground: WalkCues.HillGround? {
        hit(channel: "hill", at: .zero)
            .flatMap { try? JSONDecoder().decode(WalkCues.HillGround.self, from: Data($0.utf8)) }
    }
}
