/// The symbols the app draws itself (scripts/build-symbols.mjs): used by name like the system's.
nonisolated enum AppSymbol {
    /// Home, as a place and as the app's first page: the only house in the app.
    static let house = "santiago.house"
    static let houseFilled = "santiago.house.fill"

    static func isOwn(_ name: String) -> Bool {
        name.hasPrefix("santiago.")
    }
}
