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
        /// under way. Where what to do now is at the top of the list itself, that comes first.
        var place: Place {
            if let focus { return .step(focus) }
            guard !isArrived, isPinned || height == .whole, let current, current > 0 else { return .top }
            return .step(current)
        }
    }

    /// What to do now stays over the list, but where it would take more than two fifths of the sheet (very large text, a small iPhone).
    static func pins(head: CGFloat, sheet: CGFloat) -> Bool { head <= sheet * 0.4 }

    /// Between what to do now and a hint under it.
    static let gap: CGFloat = 20
    /// Whether the lowest height, where nothing scrolls, has room for both.
    static func fits(head: CGFloat, hint: CGFloat, lowest: CGFloat) -> Bool { head + gap + hint <= lowest }
}

/// Keeps the list at the step under way, but never takes it out of somebody's hand: what they have scrolled to stays until they have let it alone for
/// a while, or ask for the way back themselves. (No view is drawn for it.)
nonisolated final class TripListKeeper {
    /// Seconds after the last touch in which somebody may still be reading.
    static let pause = 30.0

    /// A finger is on it, or it still runs from one.
    var isHeld = false { didSet { if isHeld != oldValue { touched = clock() } } }
    private var touched: Double?
    /// The last it was asked for that it has done.
    private(set) var done: TripList.Ask?
    private let clock: () -> Double

    init(clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    /// How many seconds until it goes there (0: at once); nil: it is there, or somebody has moved it since, and it stays.
    func wait(for ask: TripList.Ask) -> Double? {
        if isCalled(ask) { return isHeld ? 0.2 : 0 }
        let left = isHeld ? Self.pause : touched.map { max(0, $0 + Self.pause - clock()) } ?? 0
        return left > 0 && done?.place == ask.place ? nil : left
    }

    func went(to ask: TripList.Ask) {
        if isCalled(ask) { touched = nil }
        done = ask
    }

    /// They want it there: just opened, a step tapped, the way back to where they are; or the list is not seen anyway.
    private func isCalled(_ ask: TripList.Ask) -> Bool {
        guard let done else { return true }
        return ask.height == .low || ask.recenters != done.recenters || ask.focus != nil && ask.focus != done.focus
    }
}
