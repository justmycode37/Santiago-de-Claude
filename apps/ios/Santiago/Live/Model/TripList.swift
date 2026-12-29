import CoreGraphics
import Foundation

/// The journey's steps in the sheet while it is followed (`TrackingScreen`): what stands over them, where the list opens and when it goes on by itself.
nonisolated enum TripList {
    enum Height: Hashable { case low, half, whole }
    enum Place: Hashable { case top, step(Int) }

    /// What the list is asked for: it goes anew whenever this changes.
    struct Ask: Hashable {
        var height = Height.low
        /// A step that was tapped, here or on the map.
        var focus: Int?
        var current: Int?
        var isArrived = false
        /// What to do now stands over the list, else at its top.
        var isPinned = true
        /// How often they wanted the map back at where they are.
        var recenters = 0

        /// The step tapped, else the one under way. From the start of the trip its heading stays to be seen, and once they are there no step is
        /// under way. Where what to do now is at the top of the list itself, that comes first, and at the lowest height, which has nothing else, always.
        var place: Place {
            if !isPinned, height == .low { return .top }
            if let focus { return .step(focus) }
            guard !isArrived, isPinned || height == .whole, let current, current > 0 else { return .top }
            return .step(current)
        }

        /// What is behind them is folded at half height where the list begins with what to do now, but not while they look at a step of it.
        func folds(_ isFolded: Bool) -> Bool {
            isFolded && height != .whole && focus.map { $0 >= current ?? 0 } ?? true
        }
    }

    /// What to do now stays over the list where it takes no more than half of the sheet (it does with very large text, or on a small iPhone). While
    /// they are at that height it stays as it is when a line comes in ("Offline"), or the list would shift under who reads it, but not where next to
    /// nothing of the list would be left.
    /// - Parameter was: how it is at this height; nil: the sheet comes to it only now
    static func pins(head: CGFloat, sheet: CGFloat,
                     was: Bool? = nil) -> Bool
    {
        was != false && head <= sheet * (was == true ? 0.65 : 0.5)
    }

    /// Between the list's upper edge and the step it goes to: the ring in that one's first row stands clear of the edge, which fades.
    static let room: CGFloat = 6
    /// Where in the list, `height` of which is seen, a step's upper edge comes to stand (0: at the top, 1: at the foot).
    static func top(seen height: CGFloat) -> CGFloat {
        height > room ? room / height : 0
    }

    /// Nearly all of the list is seen: it could go no further than into the heading over the steps, which would rest there half faded. It stays at its top.
    /// - Parameter over: how much more of the list there is than is seen
    static func isWhole(over: CGFloat, heading: CGFloat) -> Bool {
        over < heading
    }

    /// Between what to do now and a hint under it.
    static let gap: CGFloat = 20
    /// Whether the lowest height, where nothing scrolls, has room for both.
    static func fits(head: CGFloat, hint: CGFloat, lowest: CGFloat) -> Bool {
        head + gap + hint <= lowest
    }

    /// How much is seen of the journey while the sheet is pulled up from its lowest height. (Half the screen can be as little as 40 points above that.)
    static func share(above: CGFloat) -> CGFloat {
        EdgeReach.part(above, from: 6, to: 36)
    }
}

/// Keeps the list at the step under way, but never takes it out of somebody's hand: what they have scrolled to stays, whatever the sheet does, until the
/// trip has gone on and they have let the list alone for a while, or until they ask for the way back themselves. (No view is drawn for it.)
nonisolated final class TripListKeeper {
    /// Seconds after the last touch in which somebody may still be reading.
    static let pause: Double = {
        #if DEBUG
            let d = UserDefaults.standard // (the test with a finger does not wait that long)
            if d.object(forKey: "santiago.list-pause") != nil { return d.double(forKey: "santiago.list-pause") }
        #endif
        return 30
    }()

    /// A finger is on it, or it still runs from one.
    var isHeld = false { didSet { if isHeld != oldValue { touched = clock() } } }
    /// So much of the list is seen.
    var seen: CGFloat = 0
    /// So much more of it there is, and so high is what stands over the steps.
    var over: CGFloat = .infinity, heading: CGFloat = 0
    /// Since the list last went anywhere by itself.
    private var touched: Double?
    /// The last it was asked for that it has done.
    private(set) var done: TripList.Ask?
    private let clock: () -> Double

    init(clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    /// How many seconds until it goes there (0: at once); nil: somebody has moved it, and the trip has not gone on since: it stays.
    func wait(for ask: TripList.Ask) -> Double? {
        if isCalled(ask) { return isHeld ? 0.2 : 0 }
        guard let touched else { return 0 }
        guard ask.current != done?.current || ask.isArrived != done?.isArrived else { return nil }
        return isHeld ? Self.pause : max(0, touched + Self.pause - clock())
    }

    func went(to ask: TripList.Ask) {
        (touched, done) = (nil, ask)
    }
    /// It stands where it went by itself, for this, and nobody has touched it since: so it stays at its step when what is over that becomes higher or lower.
    func stands(at ask: TripList.Ask) -> Bool {
        touched == nil && !isHeld && done == ask
    }
    /// The sheet is another one, but the list is where they have it.
    func stays(at ask: TripList.Ask) {
        done = ask
    }

    /// They want it there: just opened, a step tapped, the way back to where they are; or the list is not seen anyway.
    private func isCalled(_ ask: TripList.Ask) -> Bool {
        guard let done else { return true }
        return ask.height == .low || ask.recenters != done.recenters || ask.focus != nil && ask.focus != done.focus
    }
}
