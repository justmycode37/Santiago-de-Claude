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
    /// Why it was closed before the app was away. That holds until its session does something about it: it does not ask again each time.
    private var before: EngineStand?
    private var hasActed = false
    /// The session no longer waits for the timetable, which still comes.
    private(set) var isLate = false
    /// Why there is no answer with few stairs or none, though it is open; nil: nothing is missing, or nobody has looked.
    private(set) var ways: EngineStand?
    private var waysThere: Set<String> = []

    /// It was closed for want of storage when it was looked at last.
    var lacksStorage: Bool { stand == .noStorage || before == .noStorage }

    /// The two files that say where the stairs are, for everybody.
    static func isWays(_ path: String) -> Bool {
        path.hasPrefix("client/") && path.contains("/footpaths/")
    }
    static func isBase(_ path: String) -> Bool {
        path.hasPrefix("client/") && path.hasSuffix("/base.bin")
    }

    mutating func front(_ on: Bool, leftAlone: Bool = false) {
        if stand.isLasting { before = stand }
        (hasJustSaid, why, isOpen, hasActed, isLate) = (false, nil, false, false, false)
        stand = leftAlone ? .leftAlone : on ? .opening : .away
    }
    /// It is tried again.
    mutating func asks(_ path: String) {
        // (in Low Data Mode it is tried again and again: that is still why)
        if Self.isWays(path), ways != .waysHeldBack { ways = .waysComing }
        guard !isOpen else { return }
        if path == Self.release || Self.isBase(path) { (hasActed, before, isLate) = (true, nil, false) }
        if path == Self.release { (stand, why) = (.opening, nil) }
        if Self.isBase(path) { (stand, why) = (.loading(nil), nil) }
    }
    static let release = "client/release.json"

    mutating func came(_ part: Double) {
        // (one that was on its way as the app was left goes on, and is not asked for again)
        if stand == .opening { stand = .loading(nil) }
        if case .loading = stand { stand = .loading(min(1, max(0, part))) }
    }
    /// In Low Data Mode somebody wants the ways all the same, or once more.
    mutating func loadsWays() {
        if ways != nil { ways = .waysComing }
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
            if file.code == 200, !isOpen {
                // (should nothing come of it, it is closed)
                (stand, hasActed, before) = (.opening, false, .closed)
            } else if isLate, let why { stand = why }
            isLate = false
        } else if Self.isWays(path) {
            guard file.code == 200 else { return ways = file.isHeldBack ? .waysHeldBack : .waysFailed }
            let folder = path.prefix { $0 != "." }.split(separator: "/").dropLast().joined(separator: "/")
            waysThere = waysThere.filter { $0.hasPrefix(folder + "/") }.union([path])
            if waysThere.count >= 2 { ways = nil }
        }
    }
    mutating func room(memory: Bool, storage: Bool) {
        (hasJustSaid, hasActed) = (false, true)
        // (what is unpacked already needs no more storage: only a closing says that it was too little)
        why = !memory ? .closed : !storage ? .noStorage : nil
    }
    /// The timetable that came is no good.
    mutating func drops(_ path: String) {
        if Self.isBase(path) { why = .nothingThere }
    }
    mutating func now(_ state: LocalEngine.State) {
        isOpen = state != .closed
        if isOpen { (stand, why, hasJustSaid, before, isLate) = (.ready, nil, false, nil, false); return }
        guard stand != .away, stand != .leftAlone else { return }
        // (a slow line: it goes on, and is opened once it is here)
        if case .loading = stand, why == nil { return isLate = true }
        stand = why ?? (hasJustSaid ? .outdated : .closed)
        hasJustSaid = false
    }

    /// What followed from the last news has been said.
    mutating func rests() {
        hasJustSaid = false
        if stand == .opening, !hasActed, let before { stand = before }
    }

    private static func format(_ json: Data) -> Int? {
        struct Release: Decodable { var format: Int }
        return try? JSONDecoder().decode(Release.self, from: json).format
    }
}
