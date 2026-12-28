import Foundation

/// The tour's film, made beforehand (`apps/ios/scripts/tour-film.sh`, docs/tour.md): several places of the country that go over into each other round and round, and then the trip to
/// Zürich, in one file one after the other.
nonisolated enum TourShot: String, CaseIterable, Sendable {
    /// The first page's; on foot to the platform; the train comes into Zürich HB; the station.
    case round, walk, ride, arrival

    /// As long as `scripts/tour-film.json` makes it (`OnboardingTests` compares them).
    var seconds: Double {
        switch self {
        case .round: TourReel.scenes.reduce(0) { $0 + $1.seconds - TourReel.change }
        case .walk: 8
        case .ride: 5
        case .arrival: 6
        }
    }
}

/// The pictures beside the film (`tour-<name>-light.heic`).
nonisolated enum TourPhoto: String, CaseIterable, Sendable {
    /// The film's very first, out of focus; the first page's for whoever wants nothing to move; what lies behind the pages that choose a journey.
    case first, round, walensee
    /// The last ones of the shots.
    case walk, ride, arrival
    /// Behind the pages that make the app one's own.
    case stmoritz

    init(_ shot: TourShot) {
        self = switch shot { case .round: .round; case .walk: .walk; case .ride: .ride; case .arrival: .arrival }
    }
}

/// What the guide says on the way to the train.
nonisolated enum TourCard: CaseIterable, Sendable { case way, platform }

/// Which shot there is at a second of the film, what the guide says then, and which part of it a page plays.
nonisolated enum TourReel {
    /// The places of the first page, and how long the change from one to the next is, in which they lie over each other (`scripts/tour-round.py`).
    static let scenes = [
        (name: "landwasser", seconds: 5.5),
        (name: "aare", seconds: 6.0),
        (name: "walensee", seconds: 4.5),
        (name: "bern", seconds: 6.0),
        (name: "stmoritz", seconds: 5.0)
    ], change = 1.1

    /// How much of the page's colour lies over the film, from the top (0) to the foot (1) of a screen so high.
    /// - Parameter drop: how far the message has pushed the words down (pt): nothing behind them gets thinner for it
    static func veil(drop: Double, height: Double) -> [(at: Double, share: Double)] {
        let down = height > 0 ? min(0.3, max(0, drop) / height) : 0, told = min(1, max(0, drop) / 60)
        func between(_ a: Double, _ b: Double) -> Double {
            a + (b - a) * told
        }
        return [
            (0, 0.78),
            (0.16 + down, between(0.6, 0.76)),
            (0.27 + down, between(0.28, 0.68)),
            (between(0.38, 0.43) + down, 0),
            (0.76, 0),
            (1, 0.55)
        ]
    }

    static func start(of shot: TourShot) -> Double {
        TourShot.allCases.prefix { $0 != shot }
            .reduce(0) { $0 + $1.seconds }
    }
    static func end(of shot: TourShot) -> Double {
        start(of: shot) + shot.seconds
    }
    static var end: Double { TourShot.allCases.reduce(0) { $0 + $1.seconds } }

    static func shot(at t: Double) -> TourShot {
        TourShot.allCases.first { t < end(of: $0) } ?? .arrival
    }

    /// The seconds of it a page plays; nil: it rests on a picture.
    static func span(of page: TourPage) -> ClosedRange<Double>? {
        switch page {
        case .hello: start(of: .round) ... end(of: .round)
        case .walk: start(of: .walk) ... end(of: .walk)
        case .ride: start(of: .ride) ... end(of: .ride)
        case .arrived: start(of: .arrival) ... end(of: .arrival)
        case .search, .leave, .places, .pace, .ticket, .look, .location: nil
        }
    }

    /// The first page's part goes round and round: there is always something on its way.
    static func isRound(_ page: TourPage) -> Bool {
        page == .hello
    }

    /// The picture on which a page rests, sharp: under the pages out of focus the one of the page beside it, so that it is there already when that one is swiped to.
    static func rest(of page: TourPage) -> TourPhoto {
        switch page {
        case .hello, .search: .round
        case .leave, .walk: .walk
        case .ride: .ride
        case .arrived, .places, .pace, .ticket: .arrival
        case .look, .location: .stmoritz
        }
    }

    /// What lies out of focus behind a page on which one reads or chooses; nil: the film, or a sharp picture.
    static func ground(of page: TourPage) -> TourPhoto? {
        switch page {
        case .search, .leave: .walensee
        case .places, .pace, .ticket, .look: .stmoritz
        case .hello, .walk, .ride, .arrived, .location: nil
        }
    }

    // MARK: On foot

    /// How long the way to the platform is, and after how many seconds of the shot one is there: the film's dot goes at an even speed.
    static let way = 165.0, walks = 6.6
    private static func left(at t: Double) -> Double {
        way * (1 - min(max((t - start(of: .walk)) / walks, 0), 1))
    }
    /// Nearer than 30 m the guide says that one is there, as on a real way (`TripFollower.boarding`).
    static func card(at t: Double) -> TourCard {
        left(at: t) < 30 ? .platform : .way
    }
    /// To ten metres, as the guide says it.
    static func metres(at t: Double) -> Double {
        (left(at: t) / 10).rounded() * 10
    }
}
