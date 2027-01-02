import Foundation

// What live data says, in words (apps/web/src/live.ts `liveText`, `runOrWait`, `liveInfoOf`, `isLive`, `depMeasured`): saying honestly how
// a position or a time was worked out, and whether to run or wait.

nonisolated enum LiveText {
    /// Measured or forecast (the engine has live data for it), not timetable only nor stale.
    static func isLive(_ info: Kante_V1_LiveInfo?) -> Bool {
        guard let info else { return false }
        return info.state == .observed || info.state == .predicted
    }

    /// Was the departure from stop `seq` measured (observed kind DEP or ARR_AND_DEP)?
    static func depMeasured(_ info: Kante_V1_LiveInfo?, seq: UInt32?) -> Bool {
        guard let info, let seq, info.hasObservedSeq, info.observedSeq == seq else { return false }
        return info.observedKind == .dep || info.observedKind == .arrAndDep
    }

    /// How a position was worked out, and whether it is dimmed (not live).
    struct Honesty: Equatable, Sendable {
        var text: String
        var dim: Bool
    }

    struct Context: Sendable {
        var basis: Kante_V1_Basis = .unspecified
        /// The stop it left, and how many seconds ago that was measured.
        var from: String?
        var leftS: Double?
        /// The stop with the last measured time.
        var observedAt: String?
    }

    /// Says how a position was worked out. `detailed` false: only the notes worth a line on a card.
    static func honesty(_ info: Kante_V1_LiveInfo?, _ ctx: Context = Context(), detailed: Bool = true) -> Honesty {
        let state = info?.state ?? .timetable
        let stale = state == .stale, timetable = state == .timetable || state == .unspecified
        if !detailed {
            var notes: [String] = []
            if stale { notes.append(String(localized: "Live updates paused")) }
            else if ctx.basis == .timetable || timetable { notes.append(String(localized: "Timetable only")) }
            if info?.inaccurate == true { notes.append(String(localized: "Times may vary")) }
            if info?.congestion == true { notes.append(String(localized: "Traffic delays")) }
            return Honesty(text: notes.joined(separator: " · "), dim: stale || timetable)
        }
        var text: String
        if stale {
            text = String(localized: "Live data is out of date: estimated from older times")
        } else if ctx.basis == .timetable || timetable {
            text = String(localized: "Timetable only, no live data")
        } else if state == .observed || ctx.basis == .observedStop {
            if let s = ctx.leftS, let from = ctx.from { text = String(localized: "Left \(from) \(ago(s)) (measured)") }
            else if let at = ctx.observedAt { text = String(localized: "Estimated from a time measured at \(at)") }
            else { text = String(localized: "Estimated from a measured time") }
        } else {
            text = String(localized: "Estimated from forecasts")
        }
        var notes: [String] = []
        if info?.inaccurate == true { notes.append(String(localized: "the operator says this forecast is unreliable")) }
        if info?.congestion == true { notes.append(String(localized: "in a traffic jam")) }
        return Honesty(
            text: notes.isEmpty ? text : "\(text) · \(notes.joined(separator: " · "))",
            dim: stale || timetable
        )
    }

    static func ago(_ s: Double) -> String {
        s < 60 ? String(localized: "just now") :
            String(localized: "\(Int((s / 60).rounded())) min ago")
    }

    /// Run or wait: seconds until it leaves, seconds of walking left.
    struct RunOrWait: Equatable, Sendable {
        enum Level: Sendable { case late, tight, ok }
        var text: String
        var level: Level
    }

    static func runOrWait(leftS: Double, walkS: Double) -> RunOrWait {
        let spare = leftS - walkS
        if spare < 0 { return RunOrWait(
            text: String(localized: "Hurry: about \(max(1, Int((-spare / 60).rounded()))) min short"),
            level: .late
        ) }
        let m = Int(spare / 60)
        if spare < 180 { return RunOrWait(
            text: m < 1 ? String(localized: "Hurry: less than 1 min to spare") :
                String(localized: "Hurry: \(m) min to spare"),
            level: .tight
        ) }
        return RunOrWait(text: String(localized: "\(m) min to spare"), level: .ok)
    }
}

nonisolated extension Kante_V1_StopCall {
    /// The expected arrival, falling back on the departure and the other way round (a call has none at an end).
    var liveArr: UInt32? { hasArr ? arr : hasDep ? dep : nil }
    var liveDep: UInt32? { hasDep ? dep : hasArr ? arr : nil }
    /// Minutes late at a time (0 where there is no live time to be late with).
    var delayMinutes: Int {
        guard live else { return 0 }
        if hasDep, hasAimedDep { return Int((Double(Int(dep) - Int(aimedDep)) / 60).rounded()) }
        if hasArr, hasAimedArr { return Int((Double(Int(arr) - Int(aimedArr)) / 60).rounded()) }
        return 0
    }
    /// The platform as the engine names it ("7", "3A–D"); "–" where it knows only the stop.
    var platform: String {
        (quay.label + (quay.hasSectors ? quay.sectors : "")).isEmpty ? "–" : quay
            .label + (quay.hasSectors ? quay.sectors : "")
    }
}

nonisolated extension Kante_V1_Trip {
    /// The first call after `seq` the vehicle stops at.
    func nextCall(after seq: UInt32) -> Kante_V1_StopCall? {
        calls.filter { $0.seq > seq && !$0.skipped }.min { $0.seq < $1.seq }
    }

    /// The calls from `seq` on that it stops at, in order.
    func calls(from seq: UInt32) -> [Kante_V1_StopCall] {
        calls.filter { $0.seq >= seq && !$0.skipped }.sorted { $0.seq < $1.seq }
    }

    var tripKey: String { "\(tripID)|\(serviceDate)" }
}

nonisolated extension Kante_V1_Vehicle {
    var tripKey: String { "\(tripID)|\(serviceDate)" }
}

nonisolated extension Kante_V1_TripRequest {
    /// For the trip with this `tripKey`.
    init?(key: String) {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        self.init()
        (id, date) = (parts[0], parts[1])
    }
}
