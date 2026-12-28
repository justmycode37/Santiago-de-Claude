import Foundation

/// What a trip under way is felt by, and what VoiceOver says of its own accord (docs/design.md, "Haptics"): one haptic for whatever has
/// happened since the last look, each event once.
nonisolated struct TripFeel: Sendable {
    struct Said: Equatable, Sendable {
        var haptic: Haptic?
        /// To be read out.
        var spoken: [String] = []
        /// Their stop comes next, for the first time.
        var isAlight = false
    }

    /// Something that has just happened to the trip itself: it started, was planned anew, got another walk.
    private var pending: Haptic?
    private var said: Set<String> = []
    /// When their stop was said by the times alone, without a fix that had it near: it is said once more when one has, if that was long ago
    /// (`TripReminders.againS`) or a fix since had it far off still (then: -∞).
    private var blind: [String: Double] = [:]
    private var cue: String?
    private var isRiding: Bool?

    /// Another trip is followed from here.
    init(_ begun: Haptic? = nil) {
        pending = begun
    }
    /// The trip goes on by another journey: where they still get off the same ride at the same stop, and were told to, they are not told again.
    mutating func goOn(from old: JourneyTimeline, to new: JourneyTimeline) {
        let told = old.rides.indices.filter { said.contains(Self.alight(Guidance.alightKey($0))) }
            .map { TripReminders.stopKey(old.rides[$0]) }
        self = TripFeel(.success)
        said = Set(new.rides.indices.filter { told.contains(TripReminders.stopKey(new.rides[$0])) }
            .map { Self.alight(Guidance.alightKey($0)) })
    }
    private static func alight(_ key: String) -> String {
        "alight|\(key)"
    }
    /// A new way after leaving the old one.
    mutating func rerouted() {
        pending = pending ?? .next
    }

    /// After a start, or back in front: where the notification has said it, it is not felt as well.
    mutating func remember(_ trip: JourneyTimeline, alarms: TripReminders, now: Double) {
        for (index, ride) in trip.rides.enumerated() where alarms.alreadyTold(ride, now: now) {
            let key = Self.alight(Guidance.alightKey(index))
            if said.insert(key).inserted, let at = alarms.toldBlind(ride) { blind[key] = min(at, now) }
        }
    }

    /// The alarm for their stop has sounded over the app: it is not felt as well.
    mutating func heard(_ g: Guidance, now: Double) {
        let key = Self.alight(g.key)
        if said.insert(key).inserted, !(g.isMeasured && g.isClose) { blind[key] = now }
    }

    private static let order: [Haptic] = [.getOff, .failure, .warning, .arrived, .start, .success, .next]

    /// - Parameter buzz: the setting for their stop is on (`Settings.alightBuzz`)
    /// - Parameter hasAlarms: the system lets the booked alarm come (`TripReminders.isNext`)
    /// - Parameter isSeen: the app is on screen; else only a notification can say that their stop is next, and without one it waits
    mutating func look(_ g: Guidance?, buzz: Bool, hasAlarms: Bool = true, isSeen: Bool = true, now: Double) -> Said {
        var out = Said(), felt = [pending].compactMap { $0 }
        pending = nil
        guard let g else { return Said(haptic: felt.first) }

        let isNext = TripReminders.isNext(g, hasAlarms: hasAlarms, now: now)
        let key = isNext ? Self.alight(g.key) : g.kind == .trouble || g.action == .arrived ? g.key : nil
        if g.kind == .gps,
           g
               .action == .ride ||
               (g.action == .alight && (g.beforeLastDeparture || (g.isMeasured && !g.isClose)))
        {
            blind = blind.mapValues { _ in -.infinity }
        }
        if isNext, let key, g.isMeasured, let at = blind[key] {
            if now - at >= TripReminders.againS { said.remove(key) }
            blind[key] = nil
        }
        if let key, !(isNext && !isSeen && !hasAlarms), said.insert(key).inserted {
            out.isAlight = isNext
            if isNext, !g.isMeasured { blind[key] = now }
            out.spoken.append(g.spoken)
            if isNext { if buzz { felt.append(.getOff) } }
            else { felt.append(g.action == .arrived ? .arrived : g.action == .offRoute ? .warning : .failure) }
        }
        if g.kind != .trouble { said = said.filter { !$0.hasPrefix("off") } } // (off the route again: said again)

        if let m = g.moved, said.insert("moved|\(g.line?.label ?? "")|\(m.to)").inserted { felt.append(.warning) }
        if let h = g.hurry, h.level != .ok, said.insert("hurry|\(g.step ?? -1)").inserted { felt.append(.warning) }

        if g.kind != .trouble {
            let rides = g.action == .ride || g.action == .alight
            // (at a flickering position once per step: also back to one they were at before)
            let isNew = said.insert("\(rides)|\(g.step ?? -1)").inserted
            if let isRiding, isRiding != rides, isNew { felt.append(.next) }
            isRiding = rides
        }
        if let c = g.cue, c != cue {
            felt.append(.next)
            out.spoken.append(c)
        }
        cue = g.cue
        return Said(haptic: Self.order.first(where: felt.contains), spoken: out.spoken, isAlight: out.isAlight)
    }
}
