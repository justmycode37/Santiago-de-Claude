import CoreLocation
import Foundation
import simd

/// The vehicles' bodies as the map hands them to the world: each part of each vehicle where it is this moment. One list for all frames, filled anew for each: nothing is allocated.
nonisolated final class Traffic {
    /// One part of a vehicle, as the graphics chip reads it (`Coach` in the shader). Metres round `Traffic.zero`, heights above the sea.
    struct Coach: BitwiseCopyable, Sendable {
        // (in fours: three numbers would take the room of four here, and of three there)
        private var rearWidth: SIMD4<Float>, frontHeight: SIMD4<Float>
        /// The line's colour, 0xRRGGBB, and in the top byte how much of it is there (255: all).
        var colour: UInt32
        /// Bits: `cabFront` … `aside`: it steps back from the one that is followed, a quarter of it is there; `faded`: it has not been heard of, half of it is.
        var flags: UInt32
        /// How much nearer to the eye than it is it counts as being, metres (`WorldContext.before`).
        var before: Float
        /// Metres it goes on past its front, to the next part: what joins the two. Below 0: it hangs in the air, and has no shade under it.
        var link: Float
        /// Metres from its rear to its doors on the right side; below 0: none.
        var doors: SIMD4<Float>
        /// How it is seen where one looks at a level of a station (`LevelSight.Seen`): how much that level leaves it out, 1 as all that stands on the land; how clear its rear and its front are, 1 on the
        /// level itself: there it does not step back with all that is round that. And how much of its paint there is while its models come (`TrafficPart` sets it).
        private var sight = SIMD4<Float>(1, 0, 0, 1)
        var cut: Float { get { sight.x } set { sight.x = newValue } }
        var clear: (rear: Float, front: Float) {
            get { (sight.y, sight.z) } set { (sight.y, sight.z) = (newValue.rear, newValue.front) }
        }
        var paint: Float { get { sight.w } set { sight.w = newValue } }

        /// The middle of its floor at its rear and at its front.
        var rear: SIMD3<Float> { SIMD3(rearWidth.x, rearWidth.y, rearWidth.z) }
        var front: SIMD3<Float> { SIMD3(frontHeight.x, frontHeight.y, frontHeight.z) }
        mutating func lies(from rear: SIMD3<Float>, to front: SIMD3<Float>) {
            (rearWidth, frontHeight) = (
                SIMD4(rear, width),
                SIMD4(front, height)
            )
        }
        var width: Float { get { rearWidth.w } set { rearWidth.w = newValue } }
        var height: Float { get { frontHeight.w } set { frontHeight.w = newValue } }

        init(
            rear: SIMD3<Float> = .zero,
            width: Float = 0,
            front: SIMD3<Float> = .zero,
            height: Float = 0,
            colour: UInt32 = 0,
            flags: UInt32 = 0,
            before: Float = 0,
            link: Float = 0,
            doors: SIMD4<Float> = SIMD4(repeating: -1)
        ) {
            (rearWidth, frontHeight) = (SIMD4(rear, width), SIMD4(front, height))
            (self.colour, self.flags, self.before, self.link, self.doors) = (colour, flags, before, link, doors)
        }

        /// `turned`: its model's rear is ahead. `joint`: not a part but the rubber between two, or the bar a cabin hangs on (`isBar`). `tail`: the last part, also of one that only goes one way: its red lamps are lit. The upper 16 bits: which model it is, counted from 1 (`VehicleRoster.cars`), 0: none.
        static let cabFront: UInt32 = 1, cabRear: UInt32 = 2, disc: UInt32 = 4, aside: UInt32 = 8, faded: UInt32 = 16,
                   turned: UInt32 = 32, joint: UInt32 = 64, tail: UInt32 = 128
        /// Those the shared fleet sets.
        static let shared = cabFront | cabRear | disc | turned | tail
        static func model(_ car: Int) -> UInt32 {
            UInt32(car + 1) << 16
        }
        /// While one shape takes the place of another: how much of the finer one is there, 0…255 in steps of two (bits 9 to 15; `TrafficPart` sets it).
        var mix: UInt32 {
            get { (flags >> 9 & 0x7f) * 255 / 127 } set { flags = flags & ~0xfe00 | (min(255, newValue) >> 1) << 9 }
        }
        /// Which model it is; nil: none.
        var model: Int? { flags >> 16 == 0 ? nil : Int(flags >> 16) - 1 }
        /// From the roof of a cabin to its rope: the last part of its vehicle. (What joins two cars is made in each frame.)
        var isBar: Bool { flags & Coach.joint != 0 }
    }
    /// What joins a part to the next one: it moves with them, its rear is told from the front of the one, its front from the rear of the next (engine/rust/crates/coach).
    struct Joint: Decodable, Sendable {
        var rear: SIMD3<Float>, front: SIMD3<Float>, width: Float, height: Float
    }
    /// What the places are measured from: somewhere near the camera.
    private(set) var zero = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
    private(set) var coaches: [Coach] = []
    /// One for each of them; nil: nothing joins it to the next one.
    private(set) var joints: [Joint?] = []
    /// The parts of each vehicle, from its rear to its front.
    private(set) var vehicles: [Range<Int>] = []
    /// What there was before `begin`.
    private var last: [Coach] = [], lastZero = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
    /// Whether anything is elsewhere, or looks otherwise, than before `begin`: only then has the world to be drawn for it.
    var hasChanged: Bool {
        coaches.count != last.count || !coaches
            .isEmpty && (zero != lastZero || !coaches.withUnsafeBytes { a in last.withUnsafeBytes { b in memcmp(
                a.baseAddress!,
                b.baseAddress!,
                a.count
            ) == 0 } })
    }

    func begin(round place: CLLocationCoordinate2D) {
        lastZero = zero
        swap(&coaches, &last)
        zero = LocalFrame(place)
        coaches.removeAll(keepingCapacity: true)
        joints.removeAll(keepingCapacity: true)
        vehicles.removeAll(keepingCapacity: true)
    }

    func add(_ parts: [Coach], joints: [Joint?] = []) {
        guard !parts.isEmpty else { return }
        self.joints += parts.indices.map { $0 < joints.count ? joints[$0] : nil }
        vehicles.append(coaches.count ..< coaches.count + parts.count)
        coaches += parts
    }

    static func colour(_ hex: UInt32,
                       _ there: Double) -> UInt32
    {
        hex & 0xffffff | UInt32(min(1, max(0, there)) * 255 + 0.5) << 24
    }

    /// All parts, those further from the eye first: what is seen through a house lies over itself in that order, and has no depth to go by.
    /// - Parameters:
    ///   - eye: metres round `zero`
    ///   - reach: metres from the eye
    /// - Returns: how many of them, the first ones, are of vehicles further away than that
    @discardableResult func order(
        from eye: SIMD2<Double>,
        beyond reach: Double = 0,
        _ put: (_ n: Int, _ coach: Int) -> Void
    ) -> Int {
        func away(_ i: Int) -> Double {
            let c = coaches[i],
                m = (c.rear + c.front) / 2; return simd_length_squared(SIMD2(
                    Double(m.x),
                    Double(m.y)
                ) - eye)
        }
        let far = vehicles.map { v in (v, away((v.lowerBound + v.upperBound) / 2)) }.sorted { $0.1 > $1.1 }
        var n = 0, beyond = 0
        for (parts, a) in far {
            if a > reach * reach { beyond += parts.count }
            // (along a train the distance grows, or falls, or falls and grows again round the part that is nearest)
            var (i, j) = (parts.lowerBound, parts.upperBound - 1)
            var (a, b) = (away(i), away(j))
            while i < j {
                if a >= b { put(n, i); i += 1; a = away(i) } else { put(n, j); j -= 1; b = away(j) }
                n += 1
            }
            put(n, i)
            n += 1
        }
        return beyond
    }
}
