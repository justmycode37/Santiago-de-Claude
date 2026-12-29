/// Who shows what opens over everything (App/Shell/Covers.swift): the page, or the sheet over the map while that is up. One at a time.
nonisolated struct CoverTurn: Equatable {
    enum Host { case page, sheet }

    private(set) var host: Host?
    /// The sheet over the map is on the screen, also while it goes.
    var isSheetThere = false

    /// Gives the next one its place, if one is asked for and nobody has it.
    /// - Parameter isSheetUp: the sheet over the map is to stay
    mutating func next(wanted: Bool, isSheetUp: Bool) {
        guard wanted, host == nil else { return }
        if isSheetUp { host = .sheet } else if !isSheetThere { host = .page }
    }

    /// What was up has gone. The place stays free until `next`, at a later moment: what was asked for while this one still went has been
    /// dropped by the system and comes only if it is asked for anew.
    mutating func gone() {
        host = nil
    }

    /// The sheet over the map has gone, with what it showed.
    mutating func sheetGone() {
        isSheetThere = false
        if host == .sheet { host = nil }
    }
}
