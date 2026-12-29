import Foundation

/// Whether the phone is still where its last fix says, for a page that plans from "here" while it is looked at. A phone that lies still
/// sends no fixes (`LocationPlan` asks for one every 25 m), and the last one is soon too old to plan from. So once a minute the exact
/// position is asked for, until a fix has come: a few seconds of GPS, and not all the time.
nonisolated struct StillHere: Sendable {
    struct Fix: Sendable {
        /// Metres; negative: no place at all.
        var accuracy: Double
        /// Unix seconds.
        var at: Double
    }

    /// Good enough to say what leaves from there and when to go (`LocationService.goodFix`).
    static func isGood(_ fix: Fix,
                       now: Double) -> Bool
    {
        (0 ..< StartPosition.roughM).contains(fix.accuracy) && abs(now - fix.at) < StartPosition
            .freshS
    }

    enum Step: Equatable, Sendable {
        case rest
        /// The exact position is wanted; `anew`: iOS is made to begin again (`LocationService.renew`), as it gives a phone
        /// that has not moved a new one only then.
        case ask(anew: Bool)
    }

    /// A fix this old is renewed, well before it is too old.
    static let renewS = 60.0
    /// A better fix than this is not waited for; a worse one is taken after `waitS`.
    static let exactM = 30.0, waitS = 10.0
    /// Without any: asked anew after `anewS`, and after `mostS` a rest as long (in a cellar none will come).
    static let anewS = 15.0, mostS = 30.0

    /// Without "Precise Location": whether the rough place is asked for anew. A few times an hour is enough for it, also where none comes.
    /// - Parameters:
    ///   - age: how old it is, in seconds; nil: there is none
    ///   - asked: seconds since it was last asked for
    static func isRoughOld(age: Double?,
                           asked: Double) -> Bool
    {
        (age ?? .infinity) > roughRenewS && asked >= roughRenewS
    }
    static let roughRenewS = 300.0

    private var since: Double?, begun = 0.0, gaveUp: Double?

    /// What to do now; called every second or few. (`abs`: the clock may have been set, and then the time counts as passed)
    mutating func step(_ fix: Fix?, now: Double) -> Step {
        let good = fix.flatMap { Self.isGood($0, now: now) ? $0 : nil }
        guard let since else {
            if let good, abs(now - good.at) < Self.renewS { gaveUp = nil; return .rest }
            if let gaveUp, abs(now - gaveUp) < Self.mostS { return .rest }
            (self.since, begun, gaveUp) = (now, now, nil)
            return .ask(anew: true)
        }
        let waited = abs(now - since)
        if let good, good.at >= since,
           good.accuracy <= Self.exactM || waited >= Self.waitS { self.since = nil; return .rest }
        if waited >= Self.mostS { (self.since, gaveUp) = (nil, now); return .rest }
        guard abs(now - begun) >= Self.anewS else { return .ask(anew: false) }
        begun = now
        return .ask(anew: true)
    }
}
