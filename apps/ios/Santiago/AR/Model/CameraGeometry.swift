import CoreGraphics
import CoreLocation
import Foundation

/// Where a camera looks: degrees from north (nil: not known) and degrees up from level.
nonisolated struct CameraPose: Equatable, Sendable {
    var heading: Double?
    var pitch: Double
    /// Where the compass alone has the camera looking, to hold ARKit's north against; nil: `heading` is the compass, or there is none.
    var compass: Double?

    /// How far the picture moves on the screen as the camera turns from here to `b`, as shares of the picture's size, and how far it
    /// turned, as a share of what it sees.
    func shift(to b: CameraPose, field: (h: Double, v: Double)) -> (dx: Double, dy: Double, pan: Double)? {
        guard let from = heading, let to = b.heading else { return nil }
        let yaw = GuidanceMath.turn(toward: to, from: from), up = b.pitch - pitch
        // turning right moves the picture left; looking up moves it down
        return (-yaw / field.h, up / field.v, hypot(yaw, up) / min(field.h, field.v))
    }
}

/// Where a picture that fills the screen lies on it.
nonisolated struct ScreenFit: Equatable, Sendable {
    let scale: Double, x: Double, y: Double, picture: CGSize

    init?(picture: CGSize, screen: CGSize) {
        guard picture.width > 0, picture.height > 0, screen.width > 0, screen.height > 0 else { return nil }
        scale = max(screen.width / picture.width, screen.height / picture.height)
        x = (screen.width - picture.width * scale) / 2
        y = (screen.height - picture.height * scale) / 2
        self.picture = picture
    }

    func rect(_ b: TextBox) -> CGRect {
        CGRect(
            x: x + b.x * picture.width * scale,
            y: y + b.y * picture.height * scale,
            width: b.w * picture.width * scale,
            height: b.h * picture.height * scale
        )
    }

    /// The place in the picture under a point of the screen, as shares of its size.
    func share(of p: CGPoint) -> CGPoint? {
        let q = CGPoint(x: (p.x - x) / (picture.width * scale), y: (p.y - y) / (picture.height * scale))
        return (0 ... 1).contains(q.x) && (0 ... 1).contains(q.y) ? q : nil
    }
}

/// Whether the camera's direction can be believed. North is often wrong beside rails, trams and steel: the arrow, the stops' tags and the
/// side of the road wait until the compass knows it well enough and ARKit's own north agrees with it.
nonisolated struct CompassTrust: Sendable {
    /// The compass' own error, degrees: more than this is no direction (apps/web/src/stopvision.ts asks the same of an edge in view).
    static let mostError = 30.0
    /// ARKit's heading and the compass' further apart than this: one of them is wrong.
    static let mostApart = 40.0
    /// Once lost, it has to hold this long before it counts again, so that the arrow does not flicker.
    static let backAfter = 2.0

    private var lost = false
    private var goodSince: Double?
    private(set) var apartSince: Double?

    /// `error`: `CLHeading.headingAccuracy`, negative while the compass is disturbed; nil: it has not said anything yet.
    mutating func check(_ pose: CameraPose, error: Double?, now: Double) -> (degrees: Double, accuracy: Double)? {
        let sure = error.map { $0 >= 0 && $0 <= Self.mostError } ?? false
        var apart = false
        if let h = pose.heading,
           let c = pose.compass { apart = abs(GuidanceMath.turn(toward: c, from: h)) > Self.mostApart }
        apartSince = apart && sure ? apartSince ?? now : nil
        guard let heading = pose.heading, sure, !apart else {
            (lost, goodSince) = (true, nil)
            return nil
        }
        if lost {
            goodSince = goodSince ?? now
            guard now - goodSince! >= Self.backAfter else { return nil }
            lost = false
        }
        return (heading, max(10, error!))
    }
}

/// Which way to walk next, along the way the journey was planned on.
nonisolated struct WayAhead: Equatable, Sendable {
    /// Degrees from north.
    var bearing: Double
    /// The traveller is on the way itself, well enough placed to draw it on the ground at their feet.
    var underfoot: Bool

    static let ahead = 0.012, on = 10.0, near = 40.0, placed = 12.0

    /// nil: there is no way, or the traveller is not near it.
    init?(from here: CLLocationCoordinate2D, accuracy: Double, along way: [CLLocationCoordinate2D]) {
        let line = LiveLine(way)
        guard way.count > 1, line.lengthKm > 0.002, let at = line.project(here), at.d <= Self.near,
              let start = line.point(atKm: at.km),
              let next = line.point(atKm: min(line.lengthKm, at.km + Self.ahead)) else { return nil }
        underfoot = at.d <= Self.on && accuracy >= 0 && accuracy <= Self.placed && line.lengthKm - at.km > 0.003
        // on it: the way's own direction, which a position a few metres off does not turn
        bearing = GuidanceMath.bearing(underfoot ? start : here, next)
    }
}

/// A new phase counts once it has held for a few seconds: a fix wandering about a boundary (150 m from the stop) must not restart the
/// vehicle search every time. What the live tracking says is settled already.
nonisolated struct PhaseSettle: Sendable {
    static let holdS = 3.0
    private var pending: (phase: ARPhase, since: Double)?

    /// The phase to go by, from the one so far and the one the moment suggests.
    mutating func settle(_ p: ARPhase, from current: ARPhase?, now: Double, sure: Bool) -> ARPhase {
        guard let current, p != current, !sure else { pending = nil; return p }
        if pending?.phase != p { pending = (p, now) }
        guard now - pending!.since >= Self.holdS else { return current }
        pending = nil
        return p
    }
}

/// What was said aloud a moment ago: a vehicle that was lost and found again has a new number but is not news.
nonisolated struct SaidLately: Sendable {
    static let againAfter = 20.0
    private var at: [String: Double] = [:]

    mutating func isNews(_ text: String, now: Double) -> Bool {
        defer { at[text] = now }
        return at[text].map { now - $0 > Self.againAfter } ?? true
    }
}
