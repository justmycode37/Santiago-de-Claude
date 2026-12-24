import Foundation
import Observation

/// Where the demo is: before it (the map turns slowly behind the welcome page), at its clock, or stepped act by act with
/// Reduce Motion. The map's display link moves it on (`tick`), the tour's pages read it.
@Observable
final class DemoPlayer {
    /// No map after this long (no network): the demo says so and the tour goes on without it.
    static let patience = 12.0
    /// A finger on the picture plays it this many times as fast.
    static let fast = 2.0

    private(set) var playing = false
    /// The map has drawn its first picture.
    private(set) var ready = false
    private(set) var failed = false
    /// What the pages show changes with the act, the card and the end; the clock itself moves every frame and is read by
    /// the map alone.
    private(set) var card = DemoCard.walkToTram
    private(set) var act = 1
    private(set) var planVisible = true
    private(set) var arrived = false
    /// Twentieths of each act, for the bar.
    private(set) var progress = [0.0, 0.0, 0.0]
    var holding = false
    var reduceMotion = false

    @ObservationIgnored private(set) var elapsed = 0.0
    @ObservationIgnored private var waited = 0.0
    /// Reduce Motion: the act shown as a still, -1 before the first.
    private(set) var still = -1

    /// The journey is at its end, or cannot be shown: the button says "Continue".
    var finished: Bool { failed || arrived }
    var frame: DemoFrame { DemoTimeline.frame(at: elapsed) }

    func start(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        (playing, failed, holding, still, elapsed, waited) = (true, false, false, -1, 0, 0)
        show()
    }

    func stop() { (playing, holding) = (false, false) }
    func mapReady() { if !ready { ready = true } }

    /// The time since the last picture has passed.
    func tick(_ dt: Double) {
        guard playing, !failed else { return }
        let dt = min(max(dt, 0), 0.1) // (after a pause in the background it goes on where it was)
        if !ready {
            waited += dt
            if waited >= Self.patience { failed = true; return }
        }
        guard !reduceMotion else { return }
        if elapsed < DemoTimeline.t1 { // the trip at a glance keeps its own length, and stays until the map is there
            elapsed = ready ? elapsed + dt : min(elapsed + dt, DemoTimeline.t1 - 0.01)
        } else {
            elapsed = min(elapsed + dt * (holding ? Self.fast : 1), DemoTimeline.end)
        }
        show()
    }

    /// Reduce Motion: on to the next act as a still picture. Before the map is there it does nothing.
    func next() {
        guard reduceMotion, ready, !failed, still < DemoTimeline.stills.count - 1 else { return }
        still += 1
        elapsed = DemoTimeline.stills[still]
        show()
    }

    private func show() {
        let f = frame
        if f.card != card { card = f.card }
        if f.act != act { act = f.act }
        if f.planVisible != planVisible { planVisible = f.planVisible }
        if f.arrived != arrived { arrived = f.arrived }
        let p = DemoTimeline.progress(at: elapsed).map { ($0 * 20).rounded(.down) / 20 }
        if p != progress { progress = p }
    }
}
