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
    /// Vehicles. Before them roofs of thin sheets, whose colour leaves one sample of four open, fill the depth of that one too: what is under them is hidden like behind a wall.
    case moving
    /// What one sees through, sorted by its part: panes of glass, wires.
    case glass
}

/// One part of the world: the land, the buildings, the trees, the vehicles. Parts do not know each other; what they need of
/// each other they find in `WorldContext`.
protocol WorldPart: AnyObject {
    /// Pipelines and what else takes time. Once, before the first frame the part is in, away from the main thread where it can be.
    /// One that throws is left out, and the rest of the world goes on.
    func build(_ gpu: WorldGPU) async throws
    /// Needed for the first picture of the world: built ahead of the rest (`WorldRenderer`).
    var isFirst: Bool { get }
    /// Chooses what is drawn, at the start of each frame: at most 0.3 ms, and nothing allocated.
    /// - Returns: whether another frame has to follow although the map stands still (something is still arriving or moving)
    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool
    /// Work of the graphics chip that comes before the passes: copies, textures of the part's own.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext)
    /// Draws. `WorldUniforms` is bound at buffer 0 of both stages, the ground's pictures at
    /// `WorldGround.bind`'s places; buffers from 2 and textures from 4 are the part's own.
    func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext)
    /// Draws over the finished picture, into the map's own: at full sharpness, whatever the world is drawn at. `WorldUniforms` is bound at buffer 0 of
    /// the vertices, but for `pixels`; there is no depth to test.
    func over(_ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext, _ map: WorldOver)
    /// The system is short of memory, or the map is flat for a while: give back what can be had again.
    func shrink()
    /// What it shows of the picture's nearer part is there: the flat map may give way. Asked after `prepare`.
    var isReady: Bool { get }
    /// Somewhere in the picture nothing of it is there yet, or only far too coarsely.
    var isBare: Bool { get }
    /// The names it writes on the map are there, all there are for this view: they may take the place of the flat map's (`NameShift`). Asked after `prepare`.
    var hasNames: Bool { get }
    /// Another part found no room in `WorldArena`: give back about so many bytes of what is kept for later, nothing that is in the picture.
    func makeRoom(_ bytes: Int)
}

extension WorldPart {
    func build(_ gpu: WorldGPU) async throws {}
    var isFirst: Bool { false }
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {}
    func over(_ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext, _ map: WorldOver) {}
    func shrink() {}
    var isReady: Bool { true }
    var isBare: Bool { false }
    var hasNames: Bool { true }
    func makeRoom(_ bytes: Int) {}
}

/// The map's picture, as what is drawn over the world needs it: pixels, pixels a point, how far the world is there, and how far its names are, 0…1.
struct WorldOver { var pixels: SIMD2<Float>, scale: Float, blend: Float, names: Float }

/// How high the land is at a place, metres above the sea; nil where it is not known. For any thread.
///
/// A type of its own, not a plain closure: of a protocol's property that is one, the compiler (Swift 6.3) forgets that it is `@Sendable` when files are compiled together.
/// It then took the extension's default for the land's own answer, and names stood on no land.
nonisolated struct WorldHeights: Sendable {
    private let height: @Sendable (CLLocationCoordinate2D) -> Double?
    init(_ height: @escaping @Sendable (CLLocationCoordinate2D) -> Double?) {
        self.height = height
    }
    func callAsFunction(_ p: CLLocationCoordinate2D) -> Double? {
        height(p)
    }
}

/// The land, for the other parts.
protocol WorldGround: AnyObject {
    /// Metres above the sea, as finely as it is known now; nil where it is not. Called often: a look into a table.
    func height(at p: CLLocationCoordinate2D) -> Double?
    /// Another number whenever a height may have become another.
    var version: Int { get }
    /// The same heights as they are now, to look at many of them away from the main thread.
    var heights: WorldHeights { get }
    /// How far off that height may still be, metres: finer land may be on its way. nil: it is not known at all.
    func off(at p: CLLocationCoordinate2D) -> Double?
    /// Conservative terrain elevation bounds `(low, high)` in metres above sea level over a degree rectangle,
    /// including approximation error of the finest loaded mesh; `nil` where no terrain covers the rectangle yet.
    func heightRange(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double)?
    /// Same as `heightRange`, plus `isCoarse == true` when any covering tile is still coarse (`<= z10`).
    func cellHeights(west: Double, south: Double, east: Double,
                     north: Double) -> (low: Double, high: Double, isCoarse: Bool)?
    /// Whether it covers the picture: then the sky is drawn behind it, and the flat map gives way.
    var isThere: Bool { get }
    /// How many of its own pictures of the ground are there: until then the flat map's lies on it (`FlatSight`).
    var pictures: GroundPictures { get }
    /// Something of it is on its way still that is not being loaded any more: read, drawn, copied, coming in, or waiting for its turn.
    var isAtWork: Bool { get }
    /// Finer land for what is in the picture was asked for and is not there yet. Without it the heights stay as they are while the camera stands still.
    var isComing: Bool { get }
    /// Binds the pictures of the ground and what it takes to read them: fragment textures 0–3, fragment buffer 1.
    func bind(_ encoder: any MTLRenderCommandEncoder)
}

enum GroundPictures { case few, most, all }

extension WorldGround {
    var pictures: GroundPictures { .all }
    var isAtWork: Bool { false }
    var isComing: Bool { false }
    func off(at p: CLLocationCoordinate2D) -> Double? {
        height(at: p) == nil ? nil : 0
    }
    func heightRange(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double)? {
        let mid = CLLocationCoordinate2D(latitude: (south + north) * 0.5, longitude: (west + east) * 0.5)
        guard let h = height(at: mid) else { return nil }
        let err = off(at: mid) ?? 0
        return (h - err, h + err)
    }
    func cellHeights(west: Double, south: Double, east: Double,
                     north: Double) -> (low: Double, high: Double, isCoarse: Bool)?
    {
        heightRange(west: west, south: south, east: east, north: north).map { ($0.low, $0.high, false) }
    }
}

/// What a frame's parts share.
final class WorldContext {
    let gpu: WorldGPU, feed: TileFeed
    /// What the flat map shows of the ground.
    let sight: FlatSight
    weak var ground: (any WorldGround)?
    var look = WorldLook.light
    var quality = Budget.Quality()
    /// Triangles the parts have drawn in this frame, for the numbers; each part keeps to its own share of `Budget.triangles`.
    var triangles = 0
    /// Those of the vehicles in the frame before: they come after the trees, which leave them their room.
    var vehicles = 0
    /// And how often the graphics chip would have to be told to draw for them (0: there are none): the buildings leave them so much of `quality.calls`.
    var vehicleCalls = 0
    /// How often the parts tell the graphics chip to draw in this frame, over all passes: `Budget.calls` at most. Who comes last makes do with what is left.
    var calls = 0
    /// Something moves slowly: the next frame is wanted in so many seconds, not at once.
    func soon(_ seconds: Double) {
        pause = min(pause ?? seconds, seconds)
    }
    fileprivate(set) var pause: Double?
    func begin() {
        (triangles, calls, pause) = (0, 0, nil)
    }

    /// The world is in the picture, all of it or half faded (`WorldRenderer.blend`). In `shrink` it says whether what was drawn last has to stay.
    var isSeen = false

    /// A level of a station is looked at, or one was a moment ago: what is left out for it (`LevelPart`, before all others), and the box of that, metres round the anchor.
    var cut: WorldCut? { didSet { if cut == nil { cutBox = nil } } }
    var cutBox: WorldCutBox?
    /// What is seen of the things on the map while one does, of its names and signs too.
    var levelSight: LevelSight?
    /// The station that stands ready for it.
    var opening: WorldOpening?

    /// Reduce Motion is on: what comes fades in, and nothing grows out of the ground.
    var isCalm = false

    /// Fewer and only the nearer tiles: the phone is asked to use little data (Low Data Mode).
    var lean = false { didSet { feed.isConstrained = lean } }

    /// The buildings of swisstopo's that something of ours stands in the place of (`BuildingMesh.key` of their ids): they are left
    /// out at every level from the next frame on. A landmark puts its own in once its model is there to be drawn, not
    /// before, and takes them out when it goes: so there is never a gap, and never both.
    private(set) var replaced: Set<UInt64> = []
    /// Those of them a landmark stands for: a station leaves them out of its own, too.
    private(set) var landmarked: Set<UInt64> = []
    /// Who stands there, by its name, and a number that changes with it.
    private(set) var replacing: [String: Replacing] = [:]
    private(set) var replacings = 0
    func replace(_ ids: [String], _ isThere: Bool = true, by place: Footprint? = nil) {
        let keys = Set(ids.map(BuildingMesh.key)).subtracting([0])
        if isThere { landmarked.formUnion(keys) } else { landmarked.subtract(keys) }
        replace("landmark " + ids.joined(), isThere ? Replacing(keys: keys, place: place) : nil)
    }
    /// The same for the roofs, halls and houses a station draws itself while it stands.
    func replace(station row: Int, _ keys: [UInt64], _ isThere: Bool, by place: Footprint? = nil) {
        guard !keys.isEmpty else { return }
        replace("station \(row)", isThere ? Replacing(keys: Set(keys), place: place) : nil)
    }
    private func replace(_ name: String, _ by: Replacing?) {
        replacing[name] = by
        replaced = replacing.values.reduce(into: []) { $0.formUnion($1.keys) }
        replacings += 1
    }

    init(gpu: WorldGPU, feed: TileFeed) {
        (self.gpu, self.feed, sight) = (gpu, feed, FlatSight(gpu))
    }

    func height(at p: CLLocationCoordinate2D) -> Double? {
        ground?.height(at: p)
    }

    /// The stations' tracks, where some are drawn, and what carries a way over a valley.
    weak var rails: (any WorldRails)?
    weak var decks: (any WorldDecks)?
    /// Short tunnels and underpasses one goes through.
    weak var tunnels: TunnelPart?
    /// They are being built still: what looks different with them waits.
    var awaitsDecks = false
    /// How much higher than it is something on the ground counts as being, for what hides what (`forward` in the shaders), metres: more
    /// while the land is only roughly known.
    func before(at p: CLLocationCoordinate2D) -> Float {
        Float(min(5, max(0.7, 1.3 * (ground?.off(at: p) ?? 4))))
    }

    /// Where something that goes along here stands: on a station's rails, else on the floor of a short tunnel, else on a deck, else on the land; nil where that is not known.
    /// (Whoever knows it to be in a tunnel asks for that first: there may well be a bridge over it.)
    /// - Parameter toward: where it goes, metres east and north, of any length; zero: not known
    func way(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
             on way: WorldWay) -> (height: Double, before: Float)?
    {
        if way ==
            .rope
        {
            return CablewayRopes.shared.index?.rope(at: p, toward: toward).map { ($0, 0) } ?? height(at: p).map { (
                $0,
                before(at: p)
            ) }
        }
        if way == .rail, let r = rails?.rail(at: p) { return r }
        if let f = tunnels?.index?.floors.floor(at: p, toward: toward, on: way) { return (f, before(at: p)) }
        if let d = decks?.deck(at: p, toward: toward, on: way) { return d }
        return height(at: p).map { ($0, before(at: p)) }
    }
}

/// Trains, trams and funiculars; buses and cars; on foot; and what hangs on a cableway's rope.
nonisolated enum WorldWay: Sendable { case rail, road, path, rope }

/// Where rails lie higher or lower than the drawn land.
protocol WorldRails: AnyObject {
    /// Another number whenever rails came or went: what lies on them looks again.
    var railsVersion: Int { get }
    /// Metres above the sea, and how much higher these rails count as being (`WorldContext.before`); nil beside the tracks.
    func rail(at p: CLLocationCoordinate2D) -> (height: Double, before: Float)?
}

/// What carries a way above the land: bridges and viaducts.
protocol WorldDecks: AnyObject {
    /// The deck a way of this kind runs on here: metres above the sea, and `before` as for rails; nil: none, or one that only crosses over.
    /// Called often, up to some thousand times in a frame: a look into a table, and nothing is loaded for it.
    /// - Parameter toward: tells the deck one is on from the one one goes under, the same in both directions; zero: not known
    func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>, on way: WorldWay) -> (height: Double, before: Float)?
}

/// The colours and the light: `docs/design.md`'s whites and greys, light and dark.
struct WorldLook: Equatable {
    var isDark: Bool, satellite = false
    /// Increase Contrast: what is faint is less so.
    var strong = false
    /// Towards the sun, and how much of the light comes from it.
    var sun: SIMD3<Float>, sunlight: Float
    var sky: SIMD3<Float>, haze: SIMD3<Float>
    /// Metres at which the haze has taken two thirds.
    var hazeAway: Float
    var wall: SIMD3<Float>, roof: SIMD3<Float>, edge: SIMD3<Float>
    /// How dark shade is.
    var shade: Float

    /// Which ground the flat map has with it.
    var ground: Int { satellite ? 2 : isDark ? 1 : 0 }

    static func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(
            Float(hex >> 16 & 0xff),
            Float(hex >> 8 & 0xff),
            Float(hex & 0xff)
        ) / 255
    }

    static let light = WorldLook(
        isDark: false,
        sun: simd_normalize(SIMD3(-0.45, 0.54, 0.95)),
        sunlight: 0.29,
        sky: rgb(0xE9EFF3),
        haze: rgb(0xEDF1F3),
        hazeAway: 38_000,
        wall: rgb(0xE5E5E5),
        roof: rgb(0xFFFFFF),
        edge: rgb(0xBDBDBD),
        shade: 0.19
    )
    static let dark = WorldLook(
        isDark: true,
        sun: simd_normalize(SIMD3(-0.45, 0.54, 0.95)),
        sunlight: 0.44,
        sky: rgb(0x151515),
        haze: rgb(0x161717),
        hazeAway: 30_000,
        wall: rgb(0x323436),
        roof: rgb(0x4A4C4E),
        edge: rgb(0x56585B),
        shade: 0.4
    )
}
