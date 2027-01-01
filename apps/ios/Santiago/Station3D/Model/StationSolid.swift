import Foundation

nonisolated extension Station3D {
    /// What the app reads itself of the companion for the 3D view (`stations3d/<key>.solid.js`). Its floors, walls and rooms are
    /// the engine's: it draws them, and lays the walks on them.
    struct Solid: Codable, Sendable {
        /// "platform", "place", "sector", "entrance", "room"; `z`: metres above level 0.
        struct Label: Codable, Sendable { var kind: String; var text: String; var z: Double }

        var levels: [Level]
        var labels: [Label] = []
        var attribution: [String] = []
    }
}
