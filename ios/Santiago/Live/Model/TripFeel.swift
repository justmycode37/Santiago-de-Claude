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
    private var cue: String?
    private var isRiding: Bool?

    /// Another trip is followed from here.
    init(_ begun: Haptic? = nil) { pending = begun }
    /// A new way after leaving the old one.
    mutating func rerouted() { pending = pending ?? .next }

    private static let order: [Haptic] = [.getOff, .failure, .warning, .arrived, .start, .success, .next]

    /// - Parameter buzz: the setting for their stop is on (`Settings.alightBuzz`)
    mutating func look(_ g: Guidance?, buzz: Bool, now: Double) -> Said {
        var out = Said(), felt = [pending].compactMap { $0 }
        pending = nil
        guard let g else { return Said(haptic: felt.first) }

        let isNext = g.kind == .gps && g.isSoonOff(now: now)
        let key = isNext ? "alight|\(g.key)" : g.kind == .trouble || g.action == .arrived ? g.key : nil
        if let key, said.insert(key).inserted {
            out.isAlight = isNext
            out.spoken.append(g.spoken)
            if isNext { if buzz { felt.append(.getOff) } } else { felt.append(g.action == .arrived ? .arrived : g.action == .offRoute ? .warning : .failure) }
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
