import Foundation
import Observation

/// Where the demo is: the trip at a glance until the map is there, then its clock, or stepped act by act with Reduce Motion. The map's
/// display link moves it on (`tick`), the tour's pages read it.
@Observable
final class DemoPlayer {
    /// No map after this long (no network): the demo says so and the tour goes on without it.
    static let patience = 12.0
    /// A finger on the picture plays it this many times as fast.
    static let fast = 2.0
    /// The trip at a glance, long enough to be read (with Reduce Motion it stands there at once), and a little longer once the map is there
    /// too; it fades before the walk sets off; and a moment at the end.
    static let glance = 3.8, stillGlance = 0.4, more = 0.35, fade = 0.7, rest = 0.4

    private(set) var playing = false
    /// The map has drawn its first picture.
    private(set) var ready = false
    private(set) var failed = false
    /// What the pages show changes with the act, the card and the end; the clock itself moves every frame and is read by the map alone.
    private(set) var card = DemoCard.walkToTram
    private(set) var act = 1
    private(set) var planVisible = true
    private(set) var arrived = false
    private(set) var reduceMotion = false
    var holding = false

    /// Since the walk set off.
    @ObservationIgnored private(set) var elapsed = 0.0
    /// Since the demo began, and when the map was there.
    @ObservationIgnored private var waited = 0.0
    @ObservationIgnored private var readyAt = 0.0
    @ObservationIgnored private var rested = 0.0

    /// The journey is at its end, or cannot be shown: the button says "Continue".
    var finished: Bool { failed || arrived }
    var frame: DemoFrame { reduceMotion ? DemoTimeline.still(act) : DemoTimeline.frame(at: elapsed) }

    func start(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        (playing, ready, failed, holding, planVisible, arrived, act) = (true, false, false, false, true, false, 1)
        (elapsed, waited, readyAt, rested) = (0, 0, 0, 0)
        show()
    }

    func stop() { (playing, holding) = (false, false) }

    func mapReady() {
        guard playing, !ready, !failed else { return }
        (ready, readyAt) = (true, waited)
    }

    /// The time since the last picture has passed.
    func tick(_ dt: Double) {
        guard playing, !finished else { return }
        let dt = min(max(dt, 0), 0.1) // (after a pause in the background it goes on where it was)
        waited += dt
        guard ready else {
            if waited >= Self.patience { failed = true }
            return
        }
        let over = max(reduceMotion ? Self.stillGlance : Self.glance, readyAt) + Self.more
        guard waited >= over else { return }
        if planVisible { planVisible = false }
        guard !reduceMotion, waited >= over + Self.fade else { return }
        if elapsed < DemoTimeline.end {
            elapsed = min(elapsed + dt * (holding ? Self.fast : 1), DemoTimeline.end)
            show()
        } else {
            rested += dt
            if rested >= Self.rest { (arrived, holding) = (true, false) }
        }
    }

    /// Reduce Motion: on to the still picture of the next act. Before the first is there it does nothing.
    func next() {
        guard reduceMotion, !planVisible, !finished else { return }
        act += 1
        show()
        if act == 3 { arrived = true }
    }

    private func show() {
        let f = frame
        if f.card != card { card = f.card }
        if f.act != act { act = f.act }
    }
}
