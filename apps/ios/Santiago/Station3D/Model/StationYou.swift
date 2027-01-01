import Foundation

/// Where you are in the station that is shown: what the sensors say (`IndoorSession`), and what the engine made of it on the way.
nonisolated struct StationYou: Hashable, Sendable {
    /// A position from the phone: on a floor when that is known.
    struct Fix: Hashable, Sendable, Encodable {
        var xy: Station3D.XY
        var level: Double?
        /// The floor is certain.
        var sure = false
        var levelProb: Double?
        var levelProbs: [Double: Double]?
        var accuracy: Double?
        var heading: Double?

        private enum CodingKeys: CodingKey { case xy, level, sure, accuracy, heading }
    }
    /// The same on the way that is shown, by the engine.
    struct Place: Hashable, Sendable, Decodable {
        var visible = false
        /// Metres to the station when you are not in it.
        var away: Double?
        var accuracy = 25.0
        var onWay = false
    }
    var fix: Fix?
    var place = Place()

    var visible: Bool { place.visible && fix != nil }
}
