import CoreLocation

/// A line of the journey through a station whose levels are looked at: which of it is on the level that is shown, and how high it goes there.
nonisolated struct LevelStretches: Sendable {
    struct Part: Equatable, Sendable {
        /// In shares of the line's length on the map.
        var span: ClosedRange<Double>
        /// What it has of its strength.
        var strength: Double
    }
    var parts: [Part]
    /// Metres above the sea of each point; not a number: on the land. None: all of it is.
    var heights: [Float]
    /// All of a line, as it is where no level is looked at.
    static let whole = LevelStretches(parts: [Part(span: 0 ... 1, strength: 1)], heights: [])

    /// How strongly a walk is seen on the other levels.
    static let other = 0.22

    /// - Parameters:
    ///   - levels: the level of each point
    ///   - share: which share of the line lies before a point
    ///   - isIn: whether a point is where the land is opened
    ///   - isOn: whether a level is the one that is shown, or a stair from it
    ///   - height: metres above the sea of a level
    ///   - other: what is left of it on another level
    init(
        _ line: [CLLocationCoordinate2D],
        levels: [Double],
        share: (Int) -> Double,
        other: Double = Self.other,
        isIn: (CLLocationCoordinate2D) -> Bool,
        isOn: (Double) -> Bool,
        height: (Double) -> Double
    ) {
        guard line.count > 1, levels.count == line.count else { self = .whole; return }
        let inside = line.map(isIn)
        guard inside.contains(true) else { self = .whole; return }
        heights = line.indices.map { inside[$0] ? Float(height(levels[$0])) : .nan }
        parts = []
        var from = 0
        func strength(_ i: Int) -> Double {
            !inside[i] && !inside[i + 1] || isOn((levels[i] + levels[i + 1]) / 2) ? 1 :
                other
        }
        for i in 1 ..< line.count where i == line.count - 1 || strength(i) != strength(from) {
            let a = from == 0 ? 0 : share(from), b = i == line.count - 1 ? 1 : share(i)
            if b > a { parts.append(Part(span: a ... b, strength: strength(from))) }
            from = i
        }
        if parts.isEmpty { parts = Self.whole.parts }
    }
    private init(parts: [Part], heights: [Float]) {
        (self.parts, self.heights) = (parts, heights)
    }

    /// What a piece of the line (nil: all of it) shares with its parts.
    func pieces(_ trim: ClosedRange<Double>?) -> [(n: Int, trim: ClosedRange<Double>?, strength: Double)] {
        parts.enumerated().compactMap { n, p in
            guard p.strength > 0 else { return nil }
            let a = max(p.span.lowerBound, trim?.lowerBound ?? 0), b = min(p.span.upperBound, trim?.upperBound ?? 1)
            guard b > a else { return nil }
            return (n, a <= 0 && b >= 1 ? nil : a ... b, p.strength)
        }
    }
}
