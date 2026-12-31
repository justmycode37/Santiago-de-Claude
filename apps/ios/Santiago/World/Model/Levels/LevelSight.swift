import CoreLocation
import Foundation
import simd
import Synchronization

/// What the shared rules know a station by when they are asked what is seen of its levels (docs/shared-logic.md, "The level map"). They keep the last few stations only, and are given this one again when
/// they do not know its number any more.
nonisolated final class LevelTold: Sendable {
    private let text: [UInt8], outlines: [[UInt8]]
    private let known = Mutex<UInt32?>(nil)

    /// - Parameters:
    ///   - told: `sight` of the scene
    ///   - outlines: the pictures of its floors' outlines
    init(_ told: String, outlines: [[UInt8]]) {
        (text, self.outlines) = (Array(told.utf8), outlines)
    }
    private func number(again: Bool) -> UInt32? {
        known.withLock { number -> UInt32? in
            if number != nil, !again { return number }
            var batch = SceneBatch(133)
            batch.add(UInt32(text.count))
            batch.append(text)
            batch.append([UInt8](repeating: 0, count: -text.count & 3))
            for o in outlines { batch.append(o) }
            number = nil
            guard batch.prepare() else { return nil }
            let new: UInt32 = batch.read()
            number = new
            return new
        }
    }

    /// - Parameter write: what is asked, by the numbers of the stations
    static func ask(
        _ operation: UInt32,
        of stations: [LevelTold],
        _ write: (_ numbers: [UInt32], _ batch: inout SceneBatch) -> Void
    ) -> SceneBatch? {
        for again in [false, true] {
            let numbers = stations.compactMap { $0.number(again: again) }
            guard numbers.count == stations.count else { return nil }
            var batch = SceneBatch(operation)
            write(numbers, &batch)
            if batch.prepare() { return batch }
        }
        return nil
    }
}

/// A level that is looked at. What of the vehicles and of the land is seen there is for the shared rules to say.
nonisolated struct LevelSight {
    let scene: LevelScene, floor: Int
    /// Where the eye is, and how high above the sea; nil: the map lies flat.
    var eye: (place: CLLocationCoordinate2D, height: Double)?

    /// As the rules take it.
    /// - Parameters:
    ///   - zero: what the places that are asked for are measured from
    ///   - open: how far the world has opened it, 0…1
    private func write(_ number: UInt32, round zero: LocalFrame, open: Float, to batch: inout SceneBatch) {
        let at = zero.metres(.zero, in: scene.frame), longer = zero.metre / scene.frame.metre,
            e = eye.map { zero.metres($0.place) } ?? .zero
        batch.add(number)
        batch.add(UInt32(floor))
        batch.append([longer, at.x, longer, at.y, scene.sea, Double(open), e.x, e.y, eye?.height ?? 0])
    }

    /// Which of the things that stand on the land have to go: the land is open there, or they are between the eye and the level.
    func hides(_ all: [(place: CLLocationCoordinate2D, land: Double)]) -> [Bool] {
        guard !all.isEmpty else { return [] }
        var answer = LevelTold.ask(135, of: [scene.told]) { numbers, batch in
            batch.add(UInt32(eye == nil ? 0 : 1))
            batch.add(UInt32(all.count))
            write(numbers[0], round: scene.frame, open: 1, to: &batch)
            batch.append(all.flatMap { a in
                let p = scene.frame.metres(a.place)
                return [Float(p.x), Float(p.y), Float(a.land)]
            })
        }
        let said: [UInt8]? = answer?.array(all.count)
        return said?.map { $0 > 0 } ?? all.map { _ in false }
    }

    /// A part of a vehicle as it is asked for: metres round the same place as all others, its heights above the sea.
    struct Part: BitwiseCopyable {
        private var rear: (Float, Float, Float), front: (Float, Float, Float), bits: UInt32
        init(rear: SIMD3<Float>, front: SIMD3<Float>, isUnder: Bool = false, isBar: Bool = false) {
            (self.rear, self.front) = ((rear.x, rear.y, rear.z), (front.x, front.y, front.z))
            bits = (isUnder ? 1 : 0) | (isBar ? 2 : 0)
        }
    }
    /// …and as it is seen: how high its ends are, how clear they are (1: as above the ground), and how much of it is there where it goes as a whole.
    struct SeenPart: BitwiseCopyable {
        var rear: Float, front: Float, clearRear: Float, clearFront: Float, there: Float
    }
    /// What is seen of a vehicle.
    struct Seen {
        /// How far it counts as being on the level that is looked at, 0…1.
        var on: Float
        /// How much of its badge there is: that goes with the last quarter of it.
        var badge: Float
        /// It is still on its way from one level to the other.
        var isComing: Bool
        var parts: [SeenPart]

        /// Its coaches in the world. None of them goes: one on another level is left out within the rim, each pixel by itself. Only the bar of a cabin that stands on the level is not there.
        func coaches(_ all: [Traffic.Coach]) -> [Traffic.Coach] {
            zip(all, parts).compactMap { c, p in
                if c.isBar, on >= 1, p.there <= 0 { return nil }
                var c = c
                c.lies(from: SIMD3(c.rear.x, c.rear.y, p.rear), to: SIMD3(c.front.x, c.front.y, p.front))
                (c.cut, c.clear) = (1 - on, (p.clearRear, p.clearFront))
                return c
            }
        }
    }

    /// - Parameters:
    ///   - levels: the one that is looked at first, then the one that closes, and how far the world has opened each
    ///   - isLeaving: none is looked at any more, the first one closes
    ///   - zero: what the parts are measured from
    ///   - isMarked: it is followed or open: its badge stays, it says where the train is
    ///   - on: how far it was on the level when it was last asked for
    ///   - since: seconds since then; below 0: it has not been asked for, and is at once what it is
    static func look(
        _ levels: [(sight: LevelSight, open: Float)],
        isLeaving: Bool = false,
        at parts: [Part],
        round zero: LocalFrame,
        isMarked: Bool = false,
        on: Float = 0,
        since: Float = -1
    ) -> Seen? {
        guard let first = levels.first else { return nil }
        var answer = LevelTold.ask(134, of: levels.map(\.sight.scene.told)) { numbers, batch in
            batch.add(UInt32((first.sight.eye == nil ? 0 : 1) | (isLeaving ? 2 : 0)))
            batch.add(UInt32(levels.count))
            batch.add(UInt32(1))
            for (l, n) in zip(levels, numbers) { l.sight.write(n, round: zero, open: l.open, to: &batch) }
            batch.add(UInt32(isMarked ? 1 : 0))
            batch.add(UInt32(parts.count))
            batch.add(on)
            batch.add(since)
            batch.append(parts)
        }
        guard let said: [Float] = answer?.array(3), let seen: [SeenPart] = answer?.array(parts.count)
        else { return nil }
        return Seen(on: said[0], badge: said[1], isComing: said[0] != said[2], parts: seen)
    }

    /// One of the world's vehicles, on this level alone, as it is at once.
    func look(at coaches: [Traffic.Coach], round zero: LocalFrame) -> Seen? {
        Self.look([(self, 1)], at: coaches.map(Part.init), round: zero)
    }

    /// A vehicle on the flat map, by the ends of its parts: there only the places are known, and whether it is in a tunnel.
    func look(
        flat parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)],
        isUnder: Bool,
        isMarked: Bool = false
    ) -> Seen? {
        func at(_ c: CLLocationCoordinate2D) -> SIMD3<Float> {
            SIMD3(SIMD2<Float>(scene.frame.metres(c)), 0)
        }
        return Self.look(
            [(self, 1)],
            at: parts.map { Part(rear: at($0.0), front: at($0.1), isUnder: isUnder) },
            round: scene.frame,
            isMarked: isMarked
        )
    }

    /// Whether nothing of a part is to be seen: it need not be drawn. (Only what the shaders would leave out anyhow.)
    func covers(_ c: Traffic.Coach, round zero: LocalFrame) -> Bool {
        let field = scene.mesh.floors[floor].field, n = max(2, Int(simd_distance(c.rear, c.front) / 3))
        guard c.cut >= 1 else { return false }
        return (0 ... n).allSatisfy {
            let v = c.rear + (c.front - c.rear) * (Float($0) / Float(n))
            return field.at(zero.metres(SIMD2(Double(v.x), Double(v.y)), in: scene.frame)) > c.width / 2 + 1
        }
    }
}
nonisolated extension LevelSight.Part {
    init(_ c: Traffic.Coach) {
        self.init(rear: c.rear, front: c.front, isBar: c.isBar)
    }
}

/// How far a vehicle counted as being on the level that is looked at, and when that was asked: the rules let it go over from one to the other in a moment, as the levels do.
nonisolated struct LevelStay: Equatable, Sendable {
    private(set) var on: Float = 0
    private var at: Double?

    /// Seconds since it was asked for.
    /// - Parameter isNew: the level is only just being opened, and nothing was left out for it before
    func since(_ now: Double, isNew: Bool) -> Float {
        at.map { Float(max(0, now - $0)) } ?? (isNew ? 0 : -1)
    }
    mutating func goes(_ on: Float, at now: Double) {
        (self.on, at) = (on, now)
    }
    /// No level is looked at, nor was one a moment ago.
    mutating func leave(_ now: Double) {
        (on, at) = (0, now)
    }
}
