/// The symbols the app draws itself (scripts/build-symbols.mjs): used by name like the system's.
nonisolated enum AppSymbol {
    /// Home, as a place and as the app's first page: the only house in the app.
    static let house = "santiago.house"
    static let houseFilled = "santiago.house.fill"

    /// "Directions": an arrow that turns the way the line is read. (A menu or a swipe action does not flip its picture itself.)
    static var directions: String { directions(isRightToLeft: AppText.language.isRightToLeft) }
    static func directions(isRightToLeft: Bool) -> String { isRightToLeft ? "arrow.turn.up.left" : "arrow.turn.up.right" }

    static func isOwn(_ name: String) -> Bool { name.hasPrefix("santiago.") }
}
