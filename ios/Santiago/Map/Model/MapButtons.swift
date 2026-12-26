import CoreGraphics

/// The round buttons over the map at its end, from the top down, as on the web: the menu, where you are, north. Between the trip's card and the
/// sheet there may not be room for all.
nonisolated enum MapButtons: CaseIterable {
    case menu, locate, north

    static let size: CGFloat = 44, gap: CGFloat = 10

    /// How much height the menu takes with so many buttons out under its own.
    static func fan(_ count: Int) -> CGFloat { size + CGFloat(count) * (size + gap) }

    /// Those there is room for. North is there only while the map is turned or tilted; the menu, which can wait for the sheet to go down, makes room first.
    /// - Parameters:
    ///   - room: how high the map is seen there, in points; nil: nothing is in the way
    ///   - isTurned: away from north, or tilted
    ///   - goesAlong: the map follows the traveller on their trip: there is nowhere to go back to
    static func shown(room: CGFloat?, isTurned: Bool, goesAlong: Bool = false) -> [MapButtons] {
        var all = allCases.filter { $0 == .locate ? !goesAlong : $0 == .north ? isTurned : true }
        guard let room else { return all }
        for least in [MapButtons.menu, .north, .locate] where CGFloat(all.count) * (size + gap) - gap > room { all.removeAll { $0 == least } }
        return all
    }
}
