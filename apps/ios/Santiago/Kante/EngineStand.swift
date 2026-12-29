import Foundation

/// Whether the engine in the app can answer, and if not, why: "not ready yet" is another thing than "cannot be had".
nonisolated enum EngineStand: Equatable, Sendable {
    /// It is being looked up, or opened.
    case opening
    /// The timetable is on its way; how much of it is here (0 to 1), where that is known.
    case loading(Double?)
    case ready
    /// The app is not in front.
    case away
    /// The server did not answer.
    case offline
    /// Low Data Mode: the timetable is loaded once somebody says so.
    case heldBack
    /// Too little storage is free.
    case noStorage
    /// It was closed for want of memory, or broke.
    case closed
    /// The app ended too often with it (`EngineEnds`).
    case leftAlone
    /// The server's files are of a form that this version of the app does not know.
    case outdated
    /// The server has nothing for it now, or something that is no good.
    case nothingThere
    /// This phone has too little memory for it, whatever is done.
    case unfit

    /// It comes by itself, before long.
    var isComing: Bool {
        switch self {
        case .opening, .loading: true
        default: false
        }
    }
    /// Asked again a little later there may be an answer.
    var mayCome: Bool { isComing || self == .ready || self == .away || self == .offline }
}

/// Finds the reason out of what the engine's session asks for and what comes of it. (The session itself only says that it is closed.)
nonisolated struct EngineWatch: Equatable, Sendable {
    private(set) var stand = EngineStand.opening
    private var isOpen = false
    /// The server has just said which release it has: closed right after that (`rests`), it is of a form not known here.
    private var hasJustSaid = false
    /// Why it is closed, should it be.
    private var why: EngineStand?

    static func isBase(_ path: String) -> Bool {
        path.hasPrefix("client/") && path.hasSuffix("/base.bin")
    }

    mutating func front(_ on: Bool, leftAlone: Bool = false) {
        (hasJustSaid, why, isOpen) = (false, nil, false)
        stand = leftAlone ? .leftAlone : on ? .opening : .away
    }
    /// It is tried again.
    mutating func asks(_ path: String) {
        guard !isOpen else { return }
        if path == Self.release { (stand, why) = (.opening, nil) }
        if Self.isBase(path) { (stand, why) = (.loading(nil), nil) }
    }
    static let release = "client/release.json"

    mutating func came(_ part: Double) {
        if case .loading = stand { stand = .loading(min(1, max(0, part))) }
    }
    mutating func got(_ path: String, _ file: EngineFile) {
        if path == Self.release {
            hasJustSaid = false
            switch file.code {
            case 200:
                // (what cannot be read is the page of a network that wants a sign-in)
                hasJustSaid = Self.format(file.data) != nil
                if !isOpen { why = hasJustSaid ? nil : .offline }
            case 404: why = .nothingThere
            default: if !isOpen { why = file.isHeldBack ? .heldBack : .offline }
            }
        } else if Self.isBase(path) {
            why = file.code == 200 ? nil : file.isHeldBack ? .heldBack : file.code == 404 ? .nothingThere : .offline
            if file.code == 200, !isOpen { stand = .opening }
        }
    }
    mutating func room(memory: Bool, storage: Bool) {
        hasJustSaid = false
        // (what is unpacked already needs no more storage: only a closing says that it was too little)
        why = !memory ? .closed : !storage ? .noStorage : nil
    }
    /// The timetable that came is no good.
    mutating func drops(_ path: String) {
        if Self.isBase(path) { why = .nothingThere }
    }
    mutating func now(_ state: LocalEngine.State) {
        isOpen = state != .closed
        if isOpen { (stand, why, hasJustSaid) = (.ready, nil, false); return }
        guard stand != .away, stand != .leftAlone else { return }
        stand = why ?? (hasJustSaid ? .outdated : .closed)
        hasJustSaid = false
    }

    /// What followed from the last news has been said.
    mutating func rests() {
        hasJustSaid = false
    }

    private static func format(_ json: Data) -> Int? {
        struct Release: Decodable { var format: Int }
        return try? JSONDecoder().decode(Release.self, from: json).format
    }
}
