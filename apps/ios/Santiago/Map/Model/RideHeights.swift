import CoreLocation
import Foundation

/// The ways a vehicle lies on, one after the other: its rear may still be on the one it came, its front already on the next. Metres are counted from where `now` begins, before that they
/// are negative: the same metres its parts are laid by (`VehicleLayout.Placed.along`).
nonisolated struct RideWay: Hashable, Sendable {
    var behind: EncodedPath?, now: EncodedPath, next: EncodedPath?
    var mode: Kante_V1_Mode
    /// Metres of `now` and of `behind`.
    var length: Double, back: Double
}

/// How high one way's rails or road are, every few metres of it: what trains, their badges and the camera take their height from. Made away from the main thread (`RideProfile`).
nonisolated final class WayHeights: Sendable {
    /// Metres from one height to the next.
    static let step = 5.0
    /// Seconds others take to come in.
    static let glide = 0.5
    /// Metres above the sea; and of those before it, with the time they began to give way.
    private let heights: [Float], old: [Float], born: Double
    /// Which are under the ground.
    private let under: [Bool]
    /// How far to the right of the way a bus drives to be on its deck (`RideProfile.pulls`), in steps of `fine`, and of those before; empty: nowhere.
    private let aside: [Int8], oldAside: [Int8]
    /// How much of what it says of that counted when it was made, 0…1: none of the first of a way, of which nothing was known.
    private let counted: Double
    private static let fine = 0.06
    static func small(_ metres: Double) -> Int8 {
        Int8(max(-127, min(127, (metres / fine).rounded())))
    }
    /// Metres of the way at which they begin: a long way's are made part by part.
    private let start: Double
    let version: Int
    /// Metres of the way to the last of them.
    var length: Double { start + Double(heights.count - 1) * Self.step }

    /// - Parameters:
    ///   - heights: at 0, 5, 10 … metres of the way, or from the one with the number `first` on; two or more
    ///   - old: what was there until `now`
    init(
        _ heights: [Float],
        under: [Bool],
        aside: [Int8] = [],
        first: Int = 0,
        version: Int,
        after old: WayHeights? = nil,
        now: Double = 0
    ) {
        (self.heights, self.under, self.aside, self.version, born, start) = (
            heights,
            under,
            Self.some(aside),
            version,
            now,
            Double(first) * Self.step
        )
        oldAside = old.map { o in o.hasAside ? Self.some(heights.indices.map { Self.small(o.aside(
            Double(first + $0) * Self.step,
            now
        )) }) : [] } ?? Self.some(aside)
        counted = old?.counts(now) ?? 1
        self.old = old.map { o in heights.indices.map { Float(o.sea(Double(first + $0) * Self.step, now)) } } ?? []
    }

    /// The first of a way, whose parts stood at heights of their own until `now`: `before`, as many. `asideBefore`: how far aside they were by the part beside it; nil: there was none.
    init(
        _ heights: [Float],
        under: [Bool],
        aside: [Int8] = [],
        first: Int = 0,
        version: Int,
        from before: [Float],
        aside asideBefore: [Int8]? = nil,
        now: Double
    ) {
        (self.aside, oldAside) = (Self.some(aside), Self.some(asideBefore ?? []))
        counted = asideBefore == nil ? 0 : 1
        (self.heights, self.under, self.version, born, old, start) = (
            heights,
            under,
            version,
            now,
            before.count == heights.count ? before : [],
            Double(first) * Self.step
        )
    }

    /// Until when they still move.
    var settles: Double { old.isEmpty ? -.infinity : born + Self.glide }

    /// Which of so many heights is at a metre, and how far it is to the next. (Before the first is the first; so is what is no number.)
    private static func spot(_ metres: Double, _ count: Int) -> Double {
        metres > 0 ? min(
            metres / step,
            Double(count - 1)
        ) : 0
    }

    private static func read(_ all: [Float], _ metres: Double) -> Double {
        guard all.count > 1 else { return Double(all.first ?? 0) }
        let x = spot(metres, all.count), i = min(Int(x), all.count - 2), a = Double(all[i])
        return a + (Double(all[i + 1]) - a) * (x - Double(i))
    }

    func sea(_ metres: Double, _ now: Double) -> Double {
        let metres = metres - start, h = Self.read(heights, metres)
        guard !old.isEmpty, now < born + Self.glide else { return h }
        let t = max(0, now - born) / Self.glide, was = Self.read(old, metres)
        return was + (h - was) * t * t * (3 - 2 * t)
    }

    var hasAside: Bool { !aside.isEmpty || !oldAside.isEmpty }
    /// Whether it has some between two of its metres.
    func hasAside(from a: Double, to b: Double) -> Bool {
        func some(_ all: [Int8]) -> Bool {
            !all.isEmpty && all[Int(Self.spot(a - start, all.count)) ... min(
                all.count - 1,
                Int(Self.spot(b - start, all.count)) + 1
            )].contains { $0 != 0 }
        }
        return hasAside && b >= a && (some(aside) || some(oldAside))
    }
    /// Nothing at all instead of nothing at every place, which would be copied on and looked at for ever.
    private static func some(_ all: [Int8]) -> [Int8] {
        all.contains { $0 != 0 } ? all : []
    }
    private static func read(_ all: [Int8], _ metres: Double) -> Double {
        guard all.count > 1 else { return Double(all.first ?? 0) * fine }
        let x = spot(metres, all.count), i = min(Int(x), all.count - 2), a = Double(all[i])
        return (a + (Double(all[i + 1]) - a) * (x - Double(i))) * fine
    }
    func aside(_ metres: Double, _ now: Double) -> Double {
        guard hasAside else { return 0 }
        let metres = metres - start, h = Self.read(aside, metres)
        guard !old.isEmpty, now < born + Self.glide else { return h }
        return Self.read(oldAside, metres) * (1 - gone(now)) + h * gone(now)
    }
    /// How much of what it says to the side counts where another way meets it: the first of a way comes in as it glides.
    func counts(_ now: Double) -> Double {
        counted >= 1 || old.isEmpty ? 1 : counted + (1 - counted) * gone(now)
    }
    private func gone(_ now: Double) -> Double {
        let t = min(1, max(0, now - born) / Self.glide); return t * t *
            (3 - 2 * t)
    }

    func isUnder(_ metres: Double) -> Bool {
        !under
            .isEmpty && under[Int(Self.spot(metres - start, under.count).rounded())]
    }
}

/// The heights of a ride, to be asked at any of its metres a thousand times in a frame: nothing is looked up for it and nothing allocated.
nonisolated struct RideHeights: Sendable {
    private let now: WayHeights, behind: WayHeights?, next: WayHeights?, length: Double, back: Double
    /// Beyond an end that nothing leads on from it goes on climbing: what stands in a funicular's station with its rear beyond the way is as steep as before it.
    private let climbsOn: Bool
    /// The rope it hangs on, and how far below that its floor is, metres; nil: it goes on rails or a road.
    let rope: CablewayWay?
    var arm = 0.0
    /// Another number whenever its heights are others.
    let version: Int
    /// Until when they still glide to those (`CACurrentMediaTime`).
    var settles: Double { max(now.settles, behind?.settles ?? -.infinity, next?.settles ?? -.infinity) }

    init(_ ride: RideWay, now: WayHeights, behind: WayHeights? = nil, next: WayHeights? = nil) {
        (self.now, self.behind, self.next, length, back) = (now, behind, next, ride.length, ride.back)
        climbsOn = ride.mode == .funicular || ride.mode == .rack
        rope = nil
        version = (now.version &* 31 &+ (behind?.version ?? 0)) &* 31 &+ (next?.version ?? 0)
    }

    /// On a rope.
    init(on rope: CablewayWay, _ ride: RideWay, version: Int) {
        (now, behind, next, length, back) = (Self.none, nil, nil, ride.length, ride.back)
        (climbsOn, self.rope, self.version) = (false, rope, version)
    }
    private static let none = WayHeights([0, 0], under: [], version: 0)

    /// Two ways meet at one height, in the middle between their two: each leads there over its last metres, a short one over half of it, so that both its ends do.
    private static let joint = 40.0

    /// Metres above the sea of the rails or the road at a metre of the ride, and whether it is under the ground there.
    /// - Parameter time: `CACurrentMediaTime()`
    func at(_ metres: Double, now time: Double) -> (sea: Double, under: Bool) {
        if let rope { return (rope.at(metres).sea - arm, false) }
        if metres < 0,
           let behind { return Self.near(behind, back + metres, end: back, -metres, of: back, now, 0, time) }
        if metres > length, let next { return Self.near(
            next,
            metres - length,
            end: 0,
            metres - length,
            of: next.length,
            now,
            length,
            time
        ) }
        if climbsOn, metres < 0 || metres > length, metres.isFinite {
            let end = metres < 0 ? 0 : length, inside = metres < 0 ? min(10, length) : max(0, length - 10),
                sea = now.sea(
                    end,
                    time
                ), d = abs(end - inside)
            return (
                sea + (d > 0 ? (sea - now.sea(inside, time)) / d * min(30, abs(metres - end)) : 0),
                now.isUnder(end)
            )
        }
        if metres < length / 2, let behind { return Self.near(
            now,
            metres,
            end: 0,
            max(0, metres),
            of: length,
            behind,
            back,
            time
        ) }
        if metres >= length / 2, let next { return Self.near(
            now,
            metres,
            end: length,
            max(0, length - metres),
            of: length,
            next,
            0,
            time
        ) }
        return (now.sea(metres, time), now.isUnder(metres))
    }

    /// Whether a bus on it drives beside its way anywhere.
    var hasAside: Bool { now.hasAside || behind?.hasAside == true || next?.hasAside == true }
    /// The same between two of its metres.
    func hasAside(from a: Double, to b: Double) -> Bool {
        guard hasAside else { return false }
        // (an end counts as far as the ways meet, and beyond it)
        return now.hasAside(from: a, to: b) || behind.map { a < length / 2 && $0.hasAside(
            from: min(back, back + a),
            to: back
        ) } == true || next.map { b > length / 2 && $0.hasAside(from: 0, to: max(0, b - length)) } == true
    }
    /// Metres to the right of the ride a bus drives at one of its metres. Two ways that meet do so in the middle between their two, as with their heights; the one that has just become known comes in
    /// as it glides, and until then the other's end holds.
    func aside(_ metres: Double, now time: Double) -> Double {
        func near(
            _ way: WayHeights,
            _ metres: Double,
            end: Double,
            _ away: Double,
            of length: Double,
            _ other: WayHeights,
            _ there: Double
        ) -> Double {
            let mine = way.counts(time), theirs = other.counts(time), meets = max(
                0,
                1 - away / max(1, min(Self.joint, length / 2))
            )
            if mine < theirs {
                let beside = other.aside(there, time)
                return beside * Self.beyond(away) * (1 - mine) + way.aside(metres, time) + (beside * mine - way.aside(
                    end,
                    time
                )) / 2 * meets
            }
            let x = way.aside(metres, time)
            return meets > 0 ? x + (other.aside(there, time) - way.aside(end, time) * (mine > theirs ? theirs : 1)) /
                2 *
                meets : x
        }
        if metres < 0, let behind { return near(behind, back + metres, end: back, -metres, of: back, now, 0) }
        if metres > length, let next { return near(
            next,
            metres - length,
            end: 0,
            metres - length,
            of: next.length,
            now,
            length
        ) }
        if metres < 0 || metres >
            length { return now.aside(metres, time) * Self.beyond(metres < 0 ? -metres : metres - length) }
        if metres < length / 2, let behind { return near(now, metres, end: 0, metres, of: length, behind, back) }
        if metres >= length / 2,
           let next { return near(now, metres, end: length, length - metres, of: length, next, 0) }
        return now.aside(metres, time)
    }
    /// How much of an end's still holds so many metres beyond it, where nothing is known: all of it for as long as a bus is, and then less.
    private static func beyond(_ metres: Double) -> Double {
        min(1, max(0, (60 - metres) / 40))
    }

    /// `away` metres from the end at which `way`, `length` metres long, meets `other`.
    private static func near(
        _ way: WayHeights,
        _ metres: Double,
        end: Double,
        _ away: Double,
        of length: Double,
        _ other: WayHeights,
        _ there: Double,
        _ time: Double
    ) -> (sea: Double, under: Bool) {
        let h = way.sea(metres, time), over = max(1, min(joint, length / 2))
        guard away < over else { return (h, way.isUnder(metres)) }
        return (h + (other.sea(there, time) - way.sea(end, time)) / 2 * (1 - away / over), way.isUnder(metres))
    }
}
