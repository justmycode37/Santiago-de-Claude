import CoreLocation
import Metal
import simd

/// The passes of a frame in their order: one pass of the graphics chip, into the same picture and depth.
enum WorldPass: Int, CaseIterable {
    /// Everything solid that has settled: tests and writes the depth, colour with alpha 1, no `discard`. The order does not matter.
    case solid
    /// The same for what comes or goes: `dithered` drops a share of its pixels. After the others, so that these stay fast.
    case fading
    /// What lies on the solid things without a depth of its own: shade at the foot of a wall, the journey's ribbon.
    case decal
    /// What one sees through, sorted by its part: ghosts of vehicles behind a house, water's sheen.
    case glass
}

/// One part of the world: the land, the buildings, the trees, the vehicles. Parts do not know each other; what they need of
/// each other they find in `WorldContext`.
protocol WorldPart: AnyObject {
    /// Pipelines and what else takes time. Once, before the first frame the part is in, away from the main thread where it can be.
    /// One that throws is left out, and the rest of the world goes on.
    func build(_ gpu: WorldGPU) async throws
    /// Chooses what is drawn, at the start of each frame: at most 0.3 ms, and nothing allocated.
    /// - Returns: whether another frame has to follow although the map stands still (something is still arriving or moving)
    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool
    /// Work of the graphics chip that comes before the passes: copies, textures of the part's own.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext)
    /// Draws. `WorldUniforms` is bound at buffer 0 of both stages, the ground's pictures at
    /// `WorldGround.bind`'s places; buffers from 2 and textures from 4 are the part's own.
    func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext)
    /// Whether it also has something to draw on the flat map now (`over`).
    var drawsFlat: Bool { get }
    /// Draws into the map's own picture, over the world and at full sharpness, on the flat map too: without depth, with pipelines made for
    /// `WorldGPU.Target.map`. - Parameter blend: how much of the world is there, 0…1
    func over(_ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext, blend: Double)
    /// The system is short of memory, or the map is flat for a while: give back what can be had again.
    func shrink()
}

extension WorldPart {
    func build(_ gpu: WorldGPU) async throws {}
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {}
    var drawsFlat: Bool { false }
    func over(_ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext, blend: Double) {}
    func shrink() {}
}

/// The land, for the other parts.
protocol WorldGround: AnyObject {
    /// Metres above the sea, as finely as it is known now; nil where it is not. Called often: a look into a table.
    func height(at p: CLLocationCoordinate2D) -> Double?
    /// How far off that height may still be, metres: finer land may be on its way. nil: it is not known at all.
    func off(at p: CLLocationCoordinate2D) -> Double?
    /// Whether it covers the picture: then the sky is drawn behind it, and the flat map gives way.
    var isThere: Bool { get }
    /// Binds the pictures of the ground and what it takes to read them: fragment textures 0–3, fragment buffer 1.
    func bind(_ encoder: any MTLRenderCommandEncoder)
}

extension WorldGround {
    func off(at p: CLLocationCoordinate2D) -> Double? { height(at: p) == nil ? nil : 0 }
}

/// What a frame's parts share.
final class WorldContext {
    let gpu: WorldGPU, feed: TileFeed
    weak var ground: (any WorldGround)?
    var look = WorldLook.light
    var quality = Budget.Quality()
    /// Triangles the parts have drawn in this frame, for the numbers; each part keeps to its own share of `Budget.triangles`.
    var triangles = 0
    /// Something moves slowly: the next frame is wanted in so many seconds, not at once.
    func soon(_ seconds: Double) { pause = min(pause ?? seconds, seconds) }
    fileprivate(set) var pause: Double?
    func begin() { (triangles, pause) = (0, nil) }

    /// Fewer and only the nearest tiles: little data to use, or a phone in a pocket.
    var lean = false

    /// The buildings of swisstopo's that something of ours stands in the place of (`BuildingMesh.key` of their ids): they are left
    /// out at every level from the next frame on. A landmark puts its own in once its model is there to be drawn, not
    /// before, and takes them out when it goes: so there is never a gap, and never both.
    private(set) var replaced: Set<UInt64> = []
    /// Those of them a landmark stands for: a station leaves them out of its own, too.
    private(set) var landmarked: Set<UInt64> = []
    private var stationed: Set<UInt64> = []
    func replace(_ ids: [String], _ isThere: Bool = true) {
        let keys = ids.map(BuildingMesh.key).filter { $0 != 0 }
        if isThere { landmarked.formUnion(keys) } else { landmarked.subtract(keys) }
        replaced = landmarked.union(stationed)
    }
    /// The same for the roofs, halls and houses a station draws itself while it stands.
    func replace(station keys: [UInt64], _ isThere: Bool) {
        guard !keys.isEmpty else { return }
        if isThere { stationed.formUnion(keys) } else { stationed.subtract(keys) }
        replaced = landmarked.union(stationed)
    }

    init(gpu: WorldGPU, feed: TileFeed) { (self.gpu, self.feed) = (gpu, feed) }

    func height(at p: CLLocationCoordinate2D) -> Double? { ground?.height(at: p) }

    /// The stations' tracks, where some are drawn.
    weak var rails: (any WorldRails)?
    /// How much higher than it is something on the ground counts as being, for what hides what (`forward` in the shaders), metres: more
    /// while the land is only roughly known.
    func before(at p: CLLocationCoordinate2D) -> Float { Float(min(5, max(0.7, 1.3 * (ground?.off(at: p) ?? 4)))) }
}

/// Where rails lie higher or lower than the drawn land.
protocol WorldRails: AnyObject {
    /// Metres above the sea, and how much higher these rails count as being (`WorldContext.before`); nil beside the tracks.
    func rail(at p: CLLocationCoordinate2D) -> (height: Double, before: Float)?
}

/// The colours and the light: `docs/design.md`'s whites and greys, light and dark.
struct WorldLook: Equatable {
    var isDark: Bool, satellite = false
    /// Towards the sun, and how much of the light comes from it.
    var sun: SIMD3<Float>, sunlight: Float
    var sky: SIMD3<Float>, haze: SIMD3<Float>
    /// Metres at which the haze has taken two thirds.
    var hazeAway: Float
    var wall: SIMD3<Float>, roof: SIMD3<Float>, edge: SIMD3<Float>
    /// How dark shade is.
    var shade: Float
    /// Metres round the edge of a house in which the light goes over from one side to the other.
    var soft: Float = 0.3

    static func rgb(_ hex: UInt32) -> SIMD3<Float> { SIMD3(Float(hex >> 16 & 0xff), Float(hex >> 8 & 0xff), Float(hex & 0xff)) / 255 }

    static let light = WorldLook(isDark: false, sun: simd_normalize(SIMD3(-0.45, 0.54, 0.95)), sunlight: 0.29, sky: rgb(0xE9EFF3), haze: rgb(0xEDF1F3), hazeAway: 38_000,
                                 wall: rgb(0xE5E5E5), roof: rgb(0xFFFFFF), edge: rgb(0xBDBDBD), shade: 0.19)
    static let dark = WorldLook(isDark: true, sun: simd_normalize(SIMD3(-0.45, 0.54, 0.95)), sunlight: 0.44, sky: rgb(0x151515), haze: rgb(0x161717), hazeAway: 30_000,
                                wall: rgb(0x323436), roof: rgb(0x4A4C4E), edge: rgb(0x56585B), shade: 0.4)
}
