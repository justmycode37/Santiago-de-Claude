import Foundation

/// The tour's film: one journey, Zürich HB – Chur – St. Moritz, in five shots one after the other, made beforehand (`ios/scripts/tour-film.sh`, docs/tour.md).
nonisolated enum TourShot: String, CaseIterable, Sendable {
    case zurich, walensee, chur, landwasser, stmoritz

    /// As long as `scripts/tour-film.json` makes it (`OnboardingTests` compares them).
    var seconds: Double {
        switch self {
        case .zurich, .stmoritz: 5
        case .walensee: 4.5
        case .chur: 4
        case .landwasser: 5.5
        }
    }
    /// Seconds into it, its strongest moment: the still of it, and where the film rests on a page that has only a picture.
    var best: Double {
        switch self {
        case .zurich: 4.8
        case .walensee: 3.6
        case .chur: 3.8
        case .landwasser: 4.4
        case .stmoritz: 4.8
        }
    }
}

/// What the guide says over it.
nonisolated enum TourCard: CaseIterable, Sendable { case platform, train, getOff, change, mountains, there }

/// Which shot and which of the guide's cards there is at a second of the film.
nonisolated enum TourReel {
    static func start(of shot: TourShot) -> Double { TourShot.allCases.prefix { $0 != shot }.reduce(0) { $0 + $1.seconds } }
    static func end(of shot: TourShot) -> Double { start(of: shot) + shot.seconds }
    static var end: Double { TourShot.allCases.reduce(0) { $0 + $1.seconds } }

    static func shot(at t: Double) -> TourShot { TourShot.allCases.first { t < end(of: $0) } ?? .stmoritz }

    /// So long into the change one is told to get off, then where to go on.
    static let getsOff = 1.7
    static func card(at t: Double) -> TourCard {
        let shot = shot(at: t)
        return switch shot {
        case .zurich: .platform
        case .walensee: .train
        case .chur: t - start(of: shot) < getsOff ? .getOff : .change
        case .landwasser: .mountains
        case .stmoritz: .there
        }
    }
}
