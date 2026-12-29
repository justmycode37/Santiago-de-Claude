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

    /// How high the list under them may be, points: it ends over what covers the map's foot, the sheet or the strip.
    /// - Parameters:
    ///   - top: where the buttons begin on the screen
    ///   - covered: how much of the screen is covered from below
    static func listRoom(screen: CGFloat, covered: CGFloat, top: CGFloat, shown: Int) -> CGFloat {
        screen - covered - gap - top - CGFloat(shown) * (size + gap)
    }
    /// Where a list that is longer than its room ends, points: in the middle of a line, so that one sees that it goes on.
    static func listEnd(room: CGFloat) -> CGFloat {
        let line = size + gap
        return max(size, ((room - size / 2) / line).rounded(.down) * line + size / 2)
    }
    /// How far it is from their outer edge to the screen's other side, points: they stand on the right, in Arabic on the left.
    static func reach(from low: CGFloat, to high: CGFloat, screen: CGFloat, isRightToLeft: Bool) -> CGFloat {
        isRightToLeft ? screen - low : high
    }
}
