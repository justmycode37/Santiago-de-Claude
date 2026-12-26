import Foundation

/// What fingers on the map ask of it, touch by touch: the handlers of MapLibre GL JS as the web app sets them up. One finger or more drag; two pinch and
/// turn, and tilt it where that is wanted; two that tap go a step out; a tap and then a drag up or down zooms with one finger.
nonisolated struct MapHand: Sendable {
    struct Finger: Equatable, Sendable { var id: Int, at: SIMD2<Double> }
    /// `move`: some of them moved. `end`: some left, the others are given.
    enum Phase: Sendable { case start, move, end, cancel }
    enum Kind: CaseIterable, Sendable { case zoom, drag, tilt, turn }

    /// What the camera does for them.
    struct Change: Sendable {
        var drag: SIMD2<Double>?, zoom: Double?, turn: Double?, tilt: Double?
        /// Where they are: the middle of all that drag, and of the two that pinch.
        var around: SIMD2<Double>?, pinch: SIMD2<Double>?
        /// Two fingers tapped here.
        var tapped: SIMD2<Double>?

        /// The other's word counts where both have one.
        mutating func take(_ o: Change) {
            (drag, zoom, turn, tilt) = (o.drag ?? drag, o.zoom ?? zoom, o.turn ?? turn, o.tilt ?? tilt)
            (around, pinch, tapped) = (o.around ?? around, o.pinch ?? pinch, o.tapped ?? tapped)
        }
        mutating func add(_ o: Change) {
            if let d = o.drag, d != .zero { drag = (drag ?? .zero) + d }
            if let d = o.zoom, d != 0 { zoom = (zoom ?? 0) + d }
            if let d = o.turn, d != 0 { turn = (turn ?? 0) + d }
            if let d = o.tilt, d != 0 { tilt = (tilt ?? 0) + d }
            (around, pinch) = (o.around ?? around, o.pinch ?? pinch)
        }
        var isAny: Bool { drag ?? .zero != .zero || zoom ?? 0 != 0 || turn ?? 0 != 0 || tilt ?? 0 != 0 }
    }

    /// Two fingers tilt the map (while it goes along with the traveller), and turn it.
    var tilts = false, turns = true

    private var tap = Tap(fingers: 2), swipe = TapSwipe(), tilt = Tilt(), drag = Drag(), turn = Turn(), pinch = Pinch()

    /// Something of the map is in their hand, though it may not have moved yet.
    var holds: Bool { swipe.isActive || tilt.isActive || drag.isActive || turn.isActive || pinch.isActive }

    func holds(_ kind: Kind) -> Bool {
        switch kind {
        case .zoom: pinch.isActive || swipe.isActive
        case .drag: drag.isActive
        case .tilt: tilt.isActive
        case .turn: turn.isActive
        }
    }

    mutating func letGo() { self = { var h = MapHand(); (h.tilts, h.turns) = ($0.tilts, $0.turns); return h }(self) }

    /// The one that acts first keeps the others from it; dragging, turning and pinching go together.
    mutating func touch(_ phase: Phase, _ fingers: [Finger], at t: Double) -> Change {
        var all = Change()
        all.tapped = tap.touch(phase, fingers, at: t)
        var taken = all.tapped != nil
        if taken { swipe = TapSwipe() } else if let zoom = swipe.touch(phase, fingers, at: t) { all.zoom = zoom }
        taken = taken || swipe.isActive
        if taken || !tilts { tilt = Tilt() } else if let c = tilt.touch(phase, fingers, at: t) { all.take(c) }
        taken = taken || tilt.isActive
        if taken { (drag, turn, pinch) = (Drag(), Turn(), Pinch()); return all }
        if let c = drag.touch(phase, fingers) { all.take(c) }
        if turns, let c = turn.touch(phase, fingers) { all.take(c) }
        if let c = pinch.touch(phase, fingers) { all.take(c) }
        return all
    }

    // MARK: One finger or more

    private struct Drag: Sendable {
        private(set) var isActive = false
        private var last: [Finger] = [], way = SIMD2<Double>.zero
        /// Points a finger may tremble.
        private static let still = 3.0

        mutating func touch(_ phase: Phase, _ fingers: [Finger]) -> Change? {
            guard phase != .cancel, !fingers.isEmpty else { self = Drag(); return nil }
            guard phase != .move || isActive else { return nil }
            isActive = true
            var sum = SIMD2<Double>.zero, moved = SIMD2<Double>.zero, n = 0.0
            for f in fingers { if let was = last.first(where: { $0.id == f.id }) { sum += f.at; moved += f.at - was.at; n += 1 } }
            last = fingers
            guard n > 0, moved != .zero else { return nil }
            way += moved / n
            guard phase != .end, way.length >= Self.still else { return nil }
            return Change(drag: moved / n, around: sum / n)
        }
    }

    // MARK: Two fingers

    /// The first two that were down together, until one of them leaves.
    private struct Two: Sendable {
        private var ids: (Int, Int)?

        enum News { case began(SIMD2<Double>, SIMD2<Double>), moved(SIMD2<Double>, SIMD2<Double>), ended, none }

        mutating func touch(_ phase: Phase, _ fingers: [Finger]) -> News {
            func at(_ id: Int) -> SIMD2<Double>? { fingers.first { $0.id == id }?.at }
            switch phase {
            case .start:
                guard ids == nil, fingers.count >= 2 else { return .none }
                ids = (fingers[0].id, fingers[1].id)
                return .began(fingers[0].at, fingers[1].at)
            case .move:
                guard let ids, let a = at(ids.0), let b = at(ids.1) else { return .none }
                return .moved(a, b)
            case .end:
                guard let ids, at(ids.0) == nil || at(ids.1) == nil else { return .none }
                return .ended
            case .cancel: return .ended
            }
        }
    }

    private struct Pinch: Sendable {
        private(set) var isActive = false
        private var two = Two(), first = 0.0, last = 0.0
        /// Steps of zoom before it begins.
        private static let least = 0.1
        /// (never none, which nothing is so many times as long as)
        private static func apart(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { max(1, (a - b).length) }

        mutating func touch(_ phase: Phase, _ fingers: [Finger]) -> Change? {
            switch two.touch(phase, fingers) {
            case .none: return nil
            case .ended: self = Pinch(); return nil
            case .began(let a, let b): first = Self.apart(a, b); last = first; return nil
            case .moved(let a, let b):
                let was = last
                last = Self.apart(a, b)
                guard isActive || abs(log2(last / first)) >= Self.least else { return nil }
                isActive = true
                return Change(zoom: log2(last / was), pinch: (a + b) / 2)
            }
        }
    }

    /// The map turns only when a twist is meant: a pinch turns the fingers a little too (`twistStarts` in the web's src/geo.ts).
    private struct Turn: Sendable {
        private(set) var isActive = false
        private var two = Two(), first = SIMD2<Double>.zero, last = SIMD2<Double>.zero
        /// It is a pinch, and stays one; it is on its way to a twist, and no pinch any more.
        private var isPinch = false, isTurning = false

        mutating func touch(_ phase: Phase, _ fingers: [Finger]) -> Change? {
            switch two.touch(phase, fingers) {
            case .none: return nil
            case .ended: self = Turn(); return nil
            case .began(let a, let b): first = a - b; last = first; return nil
            case .moved(let a, let b):
                let was = last
                last = a - b
                guard isActive || begins() else { return nil }
                isActive = true
                return Change(turn: Self.degrees(last, was), pinch: (a + b) / 2)
            }
        }

        private static func degrees(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y) * 180 / .pi }

        /// 20 degrees, and more where the fingers are close together: each goes 25 points at least.
        private mutating func begins() -> Bool {
            let was = first.length, now = last.length
            guard !isPinch, was > 0, now > 0 else { return false }
            let angle = abs(Self.degrees(first, last))
            if angle >= min(90, max(20, 25 / (.pi * now) * 360)) { return true }
            if angle >= 10 { isTurning = true } else if !isTurning, abs(log2(now / was)) >= 0.35 { isPinch = true }
            return false
        }
    }

    /// Two fingers side by side go up or down together.
    private struct Tilt: Sendable {
        private(set) var isActive = false
        private var two = Two(), last = (SIMD2<Double>.zero, SIMD2<Double>.zero), isMeant: Bool?, waits: Double?

        mutating func touch(_ phase: Phase, _ fingers: [Finger], at t: Double) -> Change? {
            switch two.touch(phase, fingers) {
            case .none: return nil
            case .ended: self = Tilt(); return nil
            case .began(let a, let b):
                last = (a, b)
                if (a - b).isSteep { isMeant = false }
                return nil
            case .moved(let a, let b):
                let da = a - last.0, db = b - last.1
                if isMeant == nil { isMeant = begins(da, db, at: t) }
                guard isMeant == true else { return nil }
                last = (a, b)
                isActive = true
                return Change(tilt: (da.y + db.y) / 2 * -0.5)
            }
        }

        private mutating func begins(_ a: SIMD2<Double>, _ b: SIMD2<Double>, at t: Double) -> Bool? {
            switch (a.length >= 2, b.length >= 2) {
            case (false, false): return nil
            case (true, true): return a.isSteep && b.isSteep && (a.y > 0) == (b.y > 0)
            default: // (the other has a moment to come along)
                waits = waits ?? t
                return t - waits! < 0.1 ? nil : false
            }
        }
    }

    // MARK: Taps

    /// So many fingers come down and leave again within half a second, where they came.
    private struct Tap: Sendable {
        let fingers: Int
        private var at: SIMD2<Double>?, start: Double?, touches: [Finger] = [], isNone = false
        static let near = 30.0, soon = 0.5

        init(fingers: Int) { self.fingers = fingers }

        mutating func touch(_ phase: Phase, _ now: [Finger], at t: Double) -> SIMD2<Double>? {
            switch phase {
            case .start:
                if at != nil || now.count > fingers { isNone = true }
                guard !isNone else { return nil }
                start = start ?? t
                if now.count == fingers { (at, touches) = (now.reduce(.zero) { $0 + $1.at } / Double(fingers), now) }
            case .move:
                guard !isNone, at != nil else { return nil }
                isNone = touches.contains { f in now.first { $0.id == f.id }.map { ($0.at - f.at).length > Self.near } ?? true }
            case .end:
                if at == nil || t - (start ?? t) > Self.soon { isNone = true }
                guard now.isEmpty else { return nil }
                defer { self = Tap(fingers: fingers) }
                return isNone ? nil : at
            case .cancel: self = Tap(fingers: fingers)
            }
            return nil
        }
    }

    private struct TapSwipe: Sendable {
        private(set) var isActive = false
        private var tap = Tap(fingers: 1), tapped: (at: SIMD2<Double>, time: Double)?, finger: Finger?

        /// → steps of zoom
        mutating func touch(_ phase: Phase, _ fingers: [Finger], at t: Double) -> Double? {
            guard phase != .cancel else { self = TapSwipe(); return nil }
            guard let tapped else {
                if let p = tap.touch(phase, fingers, at: t) { tapped = (p, t) }
                return nil
            }
            switch phase {
            case .start:
                guard finger == nil, let f = fingers.first else { return nil }
                if t - tapped.time < Tap.soon, (tapped.at - f.at).length < Tap.near { finger = f } else { self = TapSwipe() }
            case .move:
                guard let was = finger, let f = fingers.first, f.id == was.id else { return nil }
                finger = f
                isActive = true
                return (f.at.y - was.at.y) / 128
            default: if finger != nil, fingers.isEmpty { self = TapSwipe() }
            }
            return nil
        }
    }
}

/// Two quick taps lay the map down or tilt it (the web's src/app/follow-cam.ts), whatever else they do.
nonisolated struct MapDoubleTap: Sendable {
    private var down: (at: SIMD2<Double>, time: Double)?, before: (at: SIMD2<Double>, time: Double)?

    /// → it is the second
    mutating func touch(_ phase: MapHand.Phase, _ fingers: [MapHand.Finger], at t: Double) -> Bool {
        switch phase {
        case .start where fingers.count == 1: down = (fingers[0].at, t)
        case .move:
            if let down, let f = fingers.first, (f.at - down.at).length > 10 { self = MapDoubleTap() }
        case .end where fingers.isEmpty && down.map { t - $0.time <= 0.3 } == true:
            let at = down!.at
            if let before, t - before.time <= 0.35, (at - before.at).length <= 30 { self = MapDoubleTap(); return true }
            (down, before) = (nil, (at, t))
        default: self = MapDoubleTap()
        }
        return false
    }
}

private nonisolated extension SIMD2<Double> {
    var isSteep: Bool { abs(y) > abs(x) }
}
