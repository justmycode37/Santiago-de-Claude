import Foundation

/// How much of the world is drawn: the most there is, or less when the phone does not keep up. Detail gives way before
/// frames do, in a fixed order, and comes back slowly.
nonisolated struct Budget: Sendable {
    struct Quality: Equatable, Sendable {
        /// Of the screen's pixels each way.
        var resolution = 1.0
        /// Lighter land: fewer triangles of it, no trees far away, and of the strokes on rock only the main ones.
        var isLight = false
        /// How far there are buildings, of what there would be.
        var radius = 1.0
        /// Points the land may be off.
        var error = 4.0
        /// How often the graphics chip may be told to draw something in one frame.
        var calls = Budget.calls
    }

    /// From everything to the least, each step one thing less.
    static let steps: [Quality] = [
        Quality(),
        Quality(resolution: 0.85),
        Quality(resolution: 0.85, isLight: true),
        Quality(resolution: 0.7, isLight: true),
        Quality(resolution: 0.7, isLight: true, radius: 0.7),
        Quality(resolution: 0.7, isLight: true, radius: 0.5, error: 5.5),
        Quality(resolution: 0.7, isLight: true, radius: 0.5, error: 7),
    ]

    /// Triangles in one frame: of all parts, of the land and the buildings, and of the vehicles (whose bodies are drawn twice: what is hidden, and what is not). Beyond the first the chip's own memory may
    /// not hold them, and a frame would be lost.
    static let triangles = (all: 700_000, land: 380_000, buildings: 260_000, trees: 160_000, vehicles: 120_000)
    /// How often the graphics chip is told to draw something in one frame, over all passes: all of Zürich at zoom 14 takes 800,
    /// half a millisecond of the main thread. With less the town ends at a line half-way up the picture.
    static let calls = 900
    /// The same where less is drawn.
    static let light = (land: 220_000, trees: 80_000, calls: 450)

    /// What the phone asks for by itself: a warm one or one that saves power starts further down, with fewer frames.
    enum Strain: Int, Sendable { case none, some, much }

    /// What one frame may take, as the document has it: seconds.
    static let cpu = 0.0015, gpu = 0.005

    /// Seconds from one frame to the next that count as in time: as the screen goes, but no sooner than whoever moves the map asks for them. (What the camera goes
    /// along with moves it 60 times a second: on a screen that could do 120 every one of those frames would count as late.)
    /// - Parameters:
    ///   - screen: nil: not known yet
    ///   - asked: 0: as often as the screen goes
    static func due(screen: Double?, asked: Double) -> Double { max(screen ?? 1 / 60, asked) }

    private(set) var step = 0
    private var frames = 0, late = 0
    /// Draws in a frame this phone may have: few to begin with, and more only once frames with nearly as many had time to spare.
    private(set) var room: Int
    static let more = 150
    /// Seconds such frames came in time, and how many there have to be.
    private var spare = 0.0, trust = 3.0

    init(room: Int = Budget.calls) { self.room = min(Self.calls, max(Self.light.calls, room)) }

    /// Whether there may be more in a frame than so far. - Returns: whether it changed
    private mutating func widen(_ interval: Double, draws: Int, isLate: Bool, hasTime: Bool) -> Bool {
        if isLate { spare = 0; return false }
        // (a frame with little in it says nothing about one with more)
        guard room < Self.calls, step == floor, hasTime, draws * 4 > room * 3 else { return false }
        spare += interval
        guard spare >= trust else { return false }
        (room, spare) = (min(Self.calls, room + Self.more), 0)
        return true
    }
    /// Seconds without a late frame, and how many there have to be before a step back up.
    private var calm = 0.0, patience = 4.0, sinceUp = Double.infinity

    var strain = Strain.none { didSet { if strain != oldValue { step = max(step, floor); (frames, late, calm) = (0, 0, 0) } } }
    private var floor: Int { [0, 2, 3][strain.rawValue] }
    var quality: Quality {
        var q = Self.steps[step]
        q.calls = min(q.isLight ? Self.light.calls : Self.calls, room)
        return q
    }
    /// Frames a second.
    var rate: Double { strain == .none ? 120 : 60 }

    /// One frame while the map moves.
    /// - Parameters:
    ///   - interval: seconds since the frame before
    ///   - due: seconds there should have been (1/120, or 1/60 on a slower screen)
    ///   - gpu: seconds the world took of the graphics chip, when known
    ///   - draws: of the frame before
    ///   - loads: tiles were handed over in it: that it is late says nothing about what is drawn, neither that it is too much nor that it is not
    /// - Returns: whether the quality is another one now
    @discardableResult mutating func frame(interval: Double, due: Double, gpu: Double? = nil, draws: Int = 0, loads: Bool = false) -> Bool {
        // (a pause is not a late frame)
        guard interval < 0.25 else { return false }
        sinceUp += interval
        let isSlow = interval > due * 1.5, isMuch = (gpu ?? 0) > due
        if isSlow, loads, !isMuch { return false }
        frames += 1
        if isSlow || isMuch { late += 1; calm = 0 } else { calm += interval }
        if late >= 4, room > Self.light.calls, draws > room - Self.more {
            // (it was too much: back, and not soon again)
            (room, trust, frames, late, calm) = (max(Self.light.calls, room - Self.more), min(60, trust * 4), 0, 0, 0)
            return true
        }
        if late >= 4, step < Self.steps.count - 1 {
            // (it did not last: longer until the next try)
            patience = sinceUp < 6 ? min(60, patience * 2) : 4
            step += 1
            (frames, late, calm) = (0, 0, 0)
            return true
        }
        if frames >= 40 { (frames, late) = (0, 0) }
        if widen(interval, draws: draws, isLate: isSlow || isMuch, hasTime: (gpu ?? 0) < due * 0.5) { return true }
        if calm >= patience, step > floor, (gpu ?? 0) < due * 0.6 {
            step -= 1
            (calm, sinceUp) = (0, 0)
            return true
        }
        return false
    }

    /// The map has stood still for so many seconds more: detail comes back much sooner than in motion, a step a second, for nothing
    /// is late then. On a phone that did not keep up with it a moment ago it takes longer. - Returns: as `frame`
    @discardableResult mutating func rest(_ seconds: Double) -> Bool {
        guard step > floor else { return false }
        calm += seconds * 5
        guard calm >= patience else { return false }
        step -= 1
        (frames, late, calm, sinceUp) = (0, 0, 0, 0)
        return true
    }
    /// A frame was lost, for the chip's own memory did not hold what was in it: less at once, and not soon more again.
    mutating func lost() {
        step = min(step + 1, Self.steps.count - 1)
        patience = min(60, max(30, patience * 2))
        (frames, late, calm, sinceUp) = (0, 0, 0, 0)
    }
    /// Less than there could be is drawn: worth another frame at rest.
    var isLow: Bool { step > floor }
    /// Nothing is left to give way.
    var isLeast: Bool { step == Self.steps.count - 1 }
}

/// Paces world-requested frames (`WorldMap.asksForFrame`) against the camera's own cadence (`MapHost.beat`).
/// While the camera follows a vehicle at 60 Hz on a 120 Hz screen, world animations and tile arrivals wait past the
/// mid-frame 120 Hz vsync (65 % of `pace`, ~10.8 ms at 60 Hz) so they coalesce into the camera's next 60 Hz frame
/// instead of waking MapLibre in between, while still driving 60 Hz when the followed vehicle pauses.
nonisolated struct FramePace: Sendable {
    /// Camera intervals longer than this (below 90 Hz, e.g. 60 Hz following) pace world-driven asks.
    static let threshold = 1.0 / 90.0
    /// Fraction of `pace` to wait after the last drawn frame: strictly past a 120 Hz mid-vsync (0.5) and safely before the next 60 Hz vsync (1.0).
    static let share = 0.65

    private(set) var lastDrawn = -Double.infinity
    private(set) var isWaiting = false

    /// Records that a frame was drawn (camera- or world-driven) and clears any queued defer.
    mutating func drew(at now: Double) {
        lastDrawn = now
        isWaiting = false
    }

    /// Returns `nil` to request a frame immediately, `> 0` to schedule one coalesced defer after that many seconds,
    /// or `0` when a defer is already scheduled (caller does nothing).
    mutating func delay(at now: Double, pace: Double, always: Bool = false) -> Double? {
        guard !always, pace > Self.threshold, lastDrawn.isFinite else { isWaiting = false; return nil }
        let wait = lastDrawn + pace * Self.share - now
        guard wait > 0.001 else { isWaiting = false; return nil }
        if isWaiting { return 0 }
        isWaiting = true
        return wait
    }

    /// Consumes a scheduled defer when its timer fires; returns false if a frame already drew in the meantime.
    mutating func fire() -> Bool {
        guard isWaiting else { return false }
        isWaiting = false
        return true
    }

    mutating func reset() {
        lastDrawn = -Double.infinity
        isWaiting = false
    }
}
