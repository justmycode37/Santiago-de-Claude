/// The parts of the world, in the app and in the scenes: each part's branch adds its own line.
enum WorldParts {
    static func add(to r: WorldRenderer) {
        r.add(LandPart())
        r.add(BuildingPart(stations: BuildingPart.stations()))
        // (after the others: the trees take what triangles they leave)
        r.add(TreePart())
    }
}
