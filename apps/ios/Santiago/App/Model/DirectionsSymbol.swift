/// (not in AppSymbol.swift: the widgets have that file too, and do not know the app's language)
nonisolated extension AppSymbol {
    /// "Directions": an arrow that turns the way the line is read. (A menu or a swipe action does not flip its picture itself.)
    static var directions: String { directions(isRightToLeft: AppText.language.isRightToLeft) }
    static func directions(isRightToLeft: Bool) -> String {
        isRightToLeft ? "arrow.turn.up.left" :
            "arrow.turn.up.right"
    }
}
