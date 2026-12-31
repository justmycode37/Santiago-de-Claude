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
    /// It stays so until something is done about it, also while the app is away.
    var isLasting: Bool { [.noStorage, .closed, .outdated, .nothingThere].contains(self) }
}

/// Finds the reason out of what the engine's session asks for and what comes of it. (The session itself only says that it is closed.)
nonisolated struct EngineWatch: Equatable, Sendable {
    private(set) var stand = EngineStand.opening
    private var isOpen = false
    /// The server has just said which release it has: closed right after that (`rests`), it is of a form not known here.
    private var hasJustSaid = false
    /// Why it is closed, should it be.
    private var why: EngineStand?
    /// What it is should the session do nothing more: it does not try again each time that the app comes to the front.
    private var otherwise: EngineStand?
    /// The app has just come to the front, and the session has done nothing for that yet.
    private var isBack = false
    /// On their way, also while the app is away: the server's word which release there is, and the timetable.
    private var isChecking = false, isBaseComing = false
    /// The session no longer waits for the timetable, which still comes.
    private(set) var isLate = false

    static let release = "client/release.json"
    static func isBase(_ path: String) -> Bool {
        path.hasPrefix("client/") && path.hasSuffix("/base.bin")
    }

    /// It was closed for want of storage when it was looked at last.
    var lacksStorage: Bool { stand == .noStorage || otherwise == .noStorage }

    /// It has a new session, which knows nothing of what was.
    mutating func begins() {
        self = EngineWatch()
    }

    mutating func front(_ on: Bool, leftAlone: Bool = false) {
        if stand.isLasting { otherwise = stand }
        (hasJustSaid, why, isOpen, isChecking, isBack) = (false, nil, false, false, on)
        stand = leftAlone ? .leftAlone : !on ? .away : isBaseComing ? .loading(nil) : .opening
    }
    /// It is tried again.
    mutating func asks(_ path: String) {
        isBack = false
        if path == Self.release {
            isChecking = true
            if !isOpen, !isBaseComing { (stand, why, otherwise) = (.opening, nil, nil) }
        } else if Self.isBase(path) {
            (isBaseComing, isLate) = (true, false)
            if !isOpen { (stand, why, otherwise) = (.loading(nil), nil, nil) }
        }
    }

    mutating func came(_ part: Double) {
        if isBaseComing, stand.isComing { stand = .loading(min(1, max(0, part))) }
    }
    mutating func got(_ path: String, _ file: EngineFile) {
        isBack = false
        if path == Self.release {
            (hasJustSaid, isChecking) = (false, false)
            switch file.code {
            case 200:
                // (what cannot be read is the page of a network that wants a sign-in)
                hasJustSaid = Self.format(file.data) != nil
                if !isOpen { why = hasJustSaid ? nil : .offline }
            case 404: why = .nothingThere
            default: if !isOpen { why = file.isHeldBack ? .heldBack : .offline }
            }
            // (should nothing come of it, that is what it is)
            if !isOpen { otherwise = why ?? .closed }
        } else if Self.isBase(path) {
            let wasLate = isLate
            (isBaseComing, isLate) = (false, false)
            why = file.code == 200 || file.code == EngineFile.notKept ? nil : file.isHeldBack ? .heldBack : file
                .code == 404 ? .nothingThere : .offline
            guard !isOpen, stand.isComing else { return }
            if let why { if wasLate { stand = why } } else { (stand, otherwise) = (.opening, .closed) }
        }
    }
    mutating func room(memory: Bool, storage: Bool) {
        (hasJustSaid, isBack) = (false, false)
        // (what is unpacked already needs no more storage: only a closing says that it was too little)
        why = !memory ? .closed : !storage ? .noStorage : nil
    }
    /// The timetable that came is no good.
    mutating func drops(_ path: String) {
        if Self.isBase(path) { why = .nothingThere }
    }
    mutating func now(_ state: LocalEngine.State) {
        isOpen = state != .closed
        if isOpen {
            (stand, why, otherwise, hasJustSaid, isLate, isBack) = (.ready, nil, nil, false, false, false)
            return
        }
        guard stand != .away, stand != .leftAlone else { return }
        // (it was away only for a moment: this is still the closing for that. Should nothing more come, `rests` says what it is)
        if isBack, why == nil {
            otherwise = otherwise ?? .closed
            return
        }
        // (a slow line: it goes on, and is opened once it is here)
        if isBaseComing, why == nil { return isLate = true }
        // (the server is just being asked whether it has another release: not the last word)
        if isChecking, why == nil || why == .nothingThere { return stand = .opening }
        // (said once more, it is still closed for what it was)
        stand = why ?? (hasJustSaid ? .outdated : stand.isLasting ? stand : .closed)
        hasJustSaid = false
    }

    /// What followed from the last news has been said.
    mutating func rests() {
        hasJustSaid = false
        if stand == .opening, !isChecking, !isBaseComing, let otherwise { stand = otherwise }
    }

    private static func format(_ json: Data) -> Int? {
        struct Release: Decodable { var format: Int }
        return try? JSONDecoder().decode(Release.self, from: json).format
    }
}
