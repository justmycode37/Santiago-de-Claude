/// The parts of the world, in the app and in the scenes: each part's branch adds its own line.
enum WorldParts {
    static func add(to r: WorldRenderer) {
        // (the land takes the grid's place)
        #if DEBUG
        r.add(GridPart(GridPart.site.middle, height: GridPart.site.height))
        #endif
        r.add(BuildingPart(stations: BuildingPart.stations()))
    }
}
