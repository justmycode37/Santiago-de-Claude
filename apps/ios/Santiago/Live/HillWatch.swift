/// Whether the walk they set out on goes uphill: looked up once for each, as soon as the land there is known well enough. Until then, and with the map in 2D from the start, nothing is said.
final class HillWatch {
    private var walk = "", word: WalkCues.Hill?

    /// Asked again with every second and fix while they are at its start.
    func word(of way: WalkParts, _ walk: String, _ world: (any MapWorld)?) -> WalkCues.Hill? {
        if walk == self.walk { return word }
        guard let ask = world?.hill(of: way) else { return nil }
        (self.walk, word) = (walk, nil)
        Task {
            let found = await ask.value
            if walk == self.walk { word = found }
        }
        return nil
    }
}
