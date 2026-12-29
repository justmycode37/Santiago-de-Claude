/// The parts of the world, in the app and in the scenes: each part's branch adds its own line.
enum WorldParts {
    static func add(to r: WorldRenderer, levels: LevelPart = LevelPart()) {
        r.add(LandPart())
        // (it says what all the others leave out)
        r.add(levels)
        // (before the buildings: what a landmark takes the place of is left out in the same frame)
        r.add(LandmarkPart())
        r.add(BridgePart())
        r.add(TunnelPart())
        r.add(CablewayPart())
        let alphabet = StationAlphabet()
        r.add(StationPart(alphabet: alphabet))
        r.add(StationPart.stops(alphabet))
        r.add(BuildingPart(stations: BuildingPart.bundled))
        // (after the others: the trees take what triangles they leave)
        r.add(TreePart())
    }
}
