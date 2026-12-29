import Foundation

// "Less outside": how long a journey keeps you outside, and where one waits for its rides, as the engine has worked it out
// (docs/less-outside.md). Which journey is shown first for it is the engine's choice too.

/// What is over the traveller at a stop: the open sky, a roof, underground, indoors.
nonisolated enum Cover: Sendable {
    case open, roof, under, indoor

    init(_ c: Kante_V1_StopCover) {
        switch c {
        case .roof: self = .roof
        case .underground: self = .under
        case .indoors: self = .indoor
        default: self = .open
        }
    }
}

/// The wait before boarding one ride.
nonisolated struct OutsideWait: Sendable, Equatable {
    /// The ride's place among the journey's rides.
    var ride: Int
    /// Seconds waited at the stop, not in the vehicle.
    var secs: Double
    var cover: Cover
    /// Seconds' walk to the nearest indoor space, when one is near.
    var refugeS: Double?
    /// The wait is long enough to spend most of it there.
    var refuge: Bool
}

/// A journey's time outside.
nonisolated struct Outside: Sendable {
    /// Seconds in the open or under a roof.
    var secs: Double
    var waits: [OutsideWait]

    init(_ o: Kante_V1_Outside) {
        secs = o.secs
        waits = o.waits.map { w in
            OutsideWait(
                ride: Int(w.ride),
                secs: Double(w.secs),
                cover: Cover(w.cover),
                refugeS: w.hasRefugeS ? Double(w.refugeS) : nil,
                refuge: w.refuge
            )
        }
    }

    /// Whole minutes outside, for a row.
    var minutes: Int { Int((secs / 60).rounded()) }
}
