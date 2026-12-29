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
    /// It is open, but where the stairs are is not here yet: on its way, not loaded in Low Data Mode, or it did not come. (Only of `EngineWatch.ways`.)
    case waysComing, waysHeldBack, waysFailed

    /// It comes by itself, before long.
    var isComing: Bool {
        switch self {
        case .opening, .loading, .waysComing: true
        default: false
        }
    }
    /// Asked again a little later there may be an answer.
    var mayCome: Bool { isComing || self == .ready || self == .away || self == .offline || self == .waysFailed }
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
    /// Why there is no answer with few stairs or none, though it is open; nil: nothing is missing, or nobody has looked.
    private(set) var ways: EngineStand?
    private var waysThere: Set<String> = []

    static let release = "client/release.json"
    static func isBase(_ path: String) -> Bool {
        path.hasPrefix("client/") && path.hasSuffix("/base.bin")
    }
    /// The two files that say where the stairs are, for everybody.
    static func isWays(_ path: String) -> Bool {
        path.hasPrefix("client/") && path.contains("/footpaths/")
    }

    /// It was closed for want of storage when it was looked at last.
    var lacksStorage: Bool { stand == .noStorage || otherwise == .noStorage }

    /// It has a new session, which knows nothing of what was.
    mutating func begins() {
        self = EngineWatch(ways: ways, waysThere: waysThere)
    }
    init() {}
    private init(ways: EngineStand?, waysThere: Set<String>) {
        (self.ways, self.waysThere) = (ways, waysThere)
    }

    mutating func front(_ on: Bool, leftAlone: Bool = false) {
        if stand.isLasting { otherwise = stand }
        (hasJustSaid, why, isOpen, isChecking, isBack) = (false, nil, false, false, on)
        stand = leftAlone ? .leftAlone : !on ? .away : isBaseComing ? .loading(nil) : .opening
    }
    /// It is tried again.
    mutating func asks(_ path: String) {
        isBack = false
        // (in Low Data Mode it is tried again and again: that is still why)
        if Self.isWays(path), ways != .waysHeldBack { ways = .waysComing }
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
    /// In Low Data Mode somebody wants the ways all the same, or once more.
    mutating func loadsWays() {
        if ways != nil { ways = .waysComing }
    }
    /// The session itself says how they stand. (Why they are not loaded, Low Data Mode or not, it does not know.)
    mutating func waysAre(_ new: LocalEngine.Ways) {
        switch new {
        case .there: ways = nil
        case .loading: if ways != .waysHeldBack { ways = .waysComing }
        case .held: if ways != .waysHeldBack { ways = .waysFailed }
        }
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
        } else if Self.isWays(path) {
            guard file.code == 200 else { return ways = file.isHeldBack ? .waysHeldBack : .waysFailed }
            let folder = path.split(separator: "/").dropLast().joined(separator: "/") + "/"
            waysThere = waysThere.filter { $0.hasPrefix(folder) }.union([path])
            if waysThere.count >= 2 { ways = nil }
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
