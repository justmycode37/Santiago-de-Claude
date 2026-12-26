import Foundation

/// The tour's film: one trip from Bern to Zürich in five shots one after the other, made beforehand (`ios/scripts/tour-film.sh`, docs/tour.md).
nonisolated enum TourShot: String, CaseIterable, Sendable {
    /// Over the old town; a train on the bridge over the Aare; on foot to the platform; on board; Zürich.
    case bern, aare, walk, ride, arrival

    /// As long as `scripts/tour-film.json` makes it (`OnboardingTests` compares them).
    var seconds: Double {
        switch self {
        case .bern, .ride: 5
        case .aare: 4
        case .walk: 8
        case .arrival: 6
        }
    }
}

/// What the guide says on the way to the train.
nonisolated enum TourCard: CaseIterable, Sendable { case way, platform }

/// Which shot there is at a second of the film, what the guide says then, and which part of it a page plays.
nonisolated enum TourReel {
    static func start(of shot: TourShot) -> Double { TourShot.allCases.prefix { $0 != shot }.reduce(0) { $0 + $1.seconds } }
    static func end(of shot: TourShot) -> Double { start(of: shot) + shot.seconds }
    static var end: Double { TourShot.allCases.reduce(0) { $0 + $1.seconds } }

    static func shot(at t: Double) -> TourShot { TourShot.allCases.first { t < end(of: $0) } ?? .arrival }

    /// The seconds of it a page plays; nil: it rests on a picture.
    static func span(of page: TourPage) -> ClosedRange<Double>? {
        switch page {
        case .hello: start(of: .bern)...end(of: .aare)
        case .walk: start(of: .walk)...end(of: .walk)
        case .ride: start(of: .ride)...end(of: .ride)
        case .arrived: start(of: .arrival)...end(of: .arrival)
        case .search, .leave, .places, .pace, .ticket, .look, .location: nil
        }
    }

    /// The shot on whose last picture a page rests: the one that was on before it.
    static func rest(of page: TourPage) -> TourShot {
        switch page {
        case .hello, .search, .leave: .aare
        case .walk: .walk
        case .ride: .ride
        case .arrived, .places, .pace, .ticket, .look, .location: .arrival
        }
    }

    // MARK: On foot

    /// Metres still to go where the walk begins and where one is on the platform, and how long one stands there before the shot is over.
    static let way = (from: 180.0, to: 20.0), stands = 1.4
    static func card(at t: Double) -> TourCard { t < end(of: .walk) - stands ? .way : .platform }
    /// To ten metres, as the guide says it.
    static func metres(at t: Double) -> Double {
        let done = min(max((t - start(of: .walk)) / (TourShot.walk.seconds - stands), 0), 1)
        return ((way.from + (way.to - way.from) * done) / 10).rounded() * 10
    }
}
