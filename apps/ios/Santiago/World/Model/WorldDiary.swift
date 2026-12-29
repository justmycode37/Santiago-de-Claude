import Foundation

/// The map's last time in 3D on this iPhone, in numbers, and whether it ended as it should. They stay on the iPhone: Settings › About shows them, to be
/// copied by hand.
nonisolated struct WorldDiary: Codable, Equatable, Sendable {
    /// Why the map is flat although nobody chose that.
    enum Fall: String, Codable, Sendable {
        /// The app was gone while 3D was on the screen: ended by the system, or crashed.
        case ended
        /// It did not run smoothly, not with the least detail either.
        case slow
    }

    /// How the map begins after the last time.
    enum Start: Sendable {
        case asChosen
        /// Flat this one time, and the setting stays: an empty battery or a crash elsewhere ends the app as well.
        case flatOnce
        /// It happened again: the setting goes off and says why.
        case off
    }
    /// So many falls in a row switch the setting off; and seconds in 3D, left as one should, after which the ones before do not count any more.
    static let tooMany = 2, good = 10.0

    /// The app's version and build that wrote it.
    var build = ""
    var began = Date.distantPast
    /// Seconds it was on the screen.
    var seen = 0.0
    /// Frames while the map moved, those that came late, and the longest time from one to the next, seconds.
    var frames = 0, late = 0, longest = 0.0
    /// The most memory the app used meanwhile, bytes.
    var memory: UInt64 = 0
    /// Seconds until the world took the flat map's place. nil: it never did.
    var came: Double?
    /// Seconds until all of the first picture was there. nil: it never was.
    var loaded: Double?
    /// Tiles of that first picture from the network, and from the disk.
    var fetched = 0, kept = 0
    /// How far detail went down (`Budget.steps`), frames that were lost, and times the system was short of memory.
    var step = 0, lost = 0, warnings = 0
    /// Draws in a frame it was found to have time for (`Budget.room`): the next time begins with as many.
    var room = Budget.light.calls
    /// The hottest the iPhone was (`ProcessInfo.ThermalState`).
    var heat = 0
    /// 3D is on the screen. Still set at the next start: the app did not come to leave it.
    var isOpen = false
    /// It was still set at the next start.
    var hasFallen = false
    /// How many times in a row it was, with no good time in 3D between.
    var falls = 0

    var lateShare: Double { frames == 0 ? 0 : Double(late) / Double(frames) }

    /// - Parameters:
    ///   - interval: seconds since the frame before; a pause of the map is none
    mutating func frame(interval: Double, due: Double) {
        guard interval > 0, interval < 1 else { return }
        frames += 1
        if interval > due * 1.5 { late += 1 }
        longest = max(longest, interval)
    }

    /// Whether the app went while 3D was on the screen. A mark of another build says nothing: an update ends the app, too.
    func fell(build now: String) -> Bool {
        isOpen && build == now
    }

    /// Asked once at each start: takes the mark away, and notes whether the app fell.
    mutating func start(build now: String) -> Start {
        guard isOpen else { return .asChosen }
        hasFallen = fell(build: now)
        isOpen = false
        falls = hasFallen ? falls + 1 : 0
        guard falls >= Self.tooMany else { return hasFallen ? .flatOnce : .asChosen }
        falls = 0 // (who switches it on again begins anew)
        return .off
    }

    /// 3D is not on the screen any more, as it should be.
    mutating func leave() {
        isOpen = false
        if seen >= Self.good { falls = 0 }
    }

    /// One line to copy.
    func line(phone: String, system: String) -> String {
        func n(_ v: Double,
               _ digits: Int) -> String
        {
            v
                .formatted(.number.precision(.fractionLength(digits)).grouping(.never)
                    .locale(Locale(identifier: "en_US_POSIX")))
        }
        let heats = ["cool", "fair", "hot", "critical"]
        return [
            "Santiago \(build)", phone, "iOS \(system)", began.formatted(.iso8601),
            "3D \(n(seen, 0)) s" + (hasFallen ? ", ended unexpectedly" : ""),
            "\(n(lateShare * 100, 1)) % of \(frames) frames late", "longest \(n(longest * 1000, 0)) ms",
            "memory \(memory / 1_048_576) MB",
            came.map { "came in after \(n($0, 1)) s" } ?? "never came in",
            loaded.map { "loaded in \(n($0, 1)) s" } ?? "never fully loaded",
            "\(fetched) from the network, \(kept) from the disk",
            "detail -\(step)", "draws \(room)", "lost \(lost)", "warnings \(warnings)", heats[min(max(heat, 0), 3)],
        ].joined(separator: " · ")
    }
}

/// When the open diary is written down again: soon at first, for most falls come early, then ever more seldom. After a fall no more is missing than the last half of
/// the time in 3D, and never more than a minute of it.
nonisolated struct DiaryPace: Sendable {
    /// Seconds until the second time, and the most between two.
    static let first = 3.0, most = 60.0
    /// So many more bytes of memory are written down at once: what the system ends the app for is what one wants to know afterwards.
    static let grown: UInt64 = 64 << 20
    private var at = 0.0, memory: UInt64 = 0, pause = first

    /// It is opened.
    mutating func begin() {
        pause = Self.first
    }
    /// It has been written.
    mutating func wrote(_ now: Double, memory: UInt64) {
        (at, self.memory) = (now, memory)
    }
    /// Asked every few seconds.
    mutating func isDue(_ now: Double, memory: UInt64) -> Bool {
        if memory >= self.memory + Self.grown { return true }
        guard now - at >= pause else { return false }
        pause = min(Self.most, pause * 2)
        return true
    }
}

/// Whether the phone cannot keep up, however little is drawn: then the map goes flat. Counted only with the least detail and while the map moves.
nonisolated struct WorldPatience: Sendable {
    /// Seconds of movement looked at together, and the share of late frames that is too much in them.
    static let span = 10.0, most = 0.25
    private var moved = 0.0, frames = 0, late = 0

    /// - Parameter isLeast: detail cannot go down any further
    /// - Returns: whether it is enough
    mutating func frame(interval: Double, due: Double, isLeast: Bool) -> Bool {
        guard isLeast else { self = WorldPatience(); return false }
        guard interval > 0, interval < 0.25 else { return false }
        moved += interval
        frames += 1
        if interval > due * 1.5 { late += 1 }
        guard moved >= Self.span else { return false }
        let isEnough = Double(late) > Double(frames) * Self.most
        self = WorldPatience()
        return isEnough
    }
}
