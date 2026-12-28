import CoreGraphics

/// The round buttons over the map at its end, from the top down. Between the trip's card and the sheet there may not be room for all.
nonisolated enum MapButtons: CaseIterable {
    case locate, layers, compass, levels

    static let size: CGFloat = 48, gap: CGFloat = 8

    /// Those there is room for. The compass is there only while the map is turned; then it is the way back to north, and the layers, which
    /// can wait for the sheet to go down, make room for it first.
    /// - Parameters:
    ///   - room: how high the map is seen there, in points; nil: nothing is in the way
    ///   - hasLevels: the map is at a station with several levels
    static func shown(room: CGFloat?, isTurned: Bool, hasLevels: Bool = false) -> [MapButtons] {
        var all: [MapButtons] = (isTurned ? [.locate, .layers, .compass] : [.locate, .layers]) +
            (hasLevels ? [.levels] : [])
        guard let room else { return all }
        for least in [MapButtons.layers, .compass, .levels, .locate]
            where CGFloat(all.count) * (size + gap) - gap > room { all.removeAll { $0 == least } }
        return all
    }
}
