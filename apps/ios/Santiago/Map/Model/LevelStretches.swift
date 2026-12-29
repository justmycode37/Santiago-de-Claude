import CoreLocation

/// A piece of a line whose neighbours are stronger: from where to where it goes, in shares of the line's length on the map, and how many times as strong what comes before and after it is (1: as strong, or less).
nonisolated struct LinePiece: Equatable, Sendable {
    var span: ClosedRange<Double>, before: Double, after: Double
}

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
    /// The line they are of, where that is a finer one (`fine`).
    var line: [CLLocationCoordinate2D]?
    /// All of a line, as it is where no level is looked at.
    static let whole = LevelStretches(parts: [Part(span: 0 ... 1, strength: 1)], heights: [])

    /// How strongly a ride is seen on the other levels.
    static let other = 0.22

    /// - Parameters:
    ///   - levels: the level of each point
    ///   - share: which share of the line lies before a point
    ///   - other: how strongly it is seen on the other levels
    ///   - isIn: whether a point is where the land is opened
    ///   - isOn: whether a level is the one that is shown, or a stair from it
    ///   - height: metres above the sea of a level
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

    /// The line with a point every 10 m where it goes through the station: a straight track may have none in all of it.
    /// - Parameter middle: of the station; further than `reach` metres from it nothing is looked at
    static func fine(
        _ line: [CLLocationCoordinate2D],
        round middle: CLLocationCoordinate2D,
        reach: Double = 1500,
        isIn: (CLLocationCoordinate2D) -> Bool
    ) -> [CLLocationCoordinate2D] {
        guard var last = line.first else { return line }
        var out = [last]
        for b in line.dropFirst() {
            let a = last, n = Int(LiveGeo.distM(a, b) / 10)
            last = b
            if n > 1, LiveGeo.project(middle, onSegment: a, b).d < reach {
                let between = (1 ..< n).map { k in let t = Double(k) / Double(n); return CLLocationCoordinate2D(
                    latitude: a.latitude + (b.latitude - a.latitude) * t,
                    longitude: a.longitude + (b.longitude - a.longitude) * t
                ) }
                if between.contains(where: isIn) { out += between }
            }
            out.append(b)
        }
        return out
    }

    /// What a piece of the line (nil: all of it) shares with its parts.
    func pieces(_ trim: ClosedRange<Double>?)
        -> [(n: Int, trim: ClosedRange<Double>?, strength: Double, piece: LinePiece?)]
    {
        parts.enumerated().compactMap { n, p in
            guard p.strength > 0 else { return nil }
            let a = max(p.span.lowerBound, trim?.lowerBound ?? 0), b = min(p.span.upperBound, trim?.upperBound ?? 1)
            guard b > a else { return nil }
            func next(_ i: Int) -> Double {
                parts.indices.contains(i) ? max(1, parts[i].strength / p.strength) : 1
            }
            let before = next(n - 1), after = next(n + 1)
            return (
                n,
                a <= 0 && b >= 1 ? nil : a ... b,
                p.strength,
                before > 1 || after > 1 ? LinePiece(span: p.span, before: before, after: after) : nil
            )
        }
    }
}
