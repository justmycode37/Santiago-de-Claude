import CoreLocation
import MapLibre

/// The world in 3D (docs/map-3d.md) as the map needs it: `MapHost.world`. Its heights are metres above the map's plane, on
/// which the middle of the screen lies.
protocol MapWorld: AnyObject {
    /// The name of its layer: the one that is not hidden with the flat map.
    var identifier: String { get }
    /// What draws it, made anew for each style: the map puts it over its ground, lines and shapes, and under its names.
    func layer() -> MLNStyleLayer
    /// What looks at the flat map's ground, made anew for each style: the map puts it right above the ground, under its shapes and names. nil: nothing does.
    func ground() -> MLNStyleLayer?
    /// It is in the picture, all of it or half faded. (The flat map may go on under it: `MapHost.showsFlat` does not say so.)
    var isSeen: Bool { get }
    /// The map has drawn a frame. - Parameter whole: all that belongs to it was there
    func drawn(whole: Bool)
    /// How high the ground is drawn at a place this moment; 0 on the flat map.
    func height(at c: CLLocationCoordinate2D) -> Double
    /// The same in two steps, for what looks at hundreds of places in each frame: how high above the sea the ground is at a place (nil: not
    /// known), which stays as long as `landVersion` does, and how high that is drawn this moment.
    func land(at c: CLLocationCoordinate2D) -> Double?
    var landVersion: Int { get }
    /// "Walk uphill", "Walk downhill" at the start of a way (`WalkCues.hill`), by the land and streets that are here; nil: not here yet.
    func hill(of way: WalkParts) -> Task<WalkCues.Hill?, Never>?
    /// Another number whenever `stand` may say something else of a place: other land, rails or bridges are drawn.
    var standVersion: Int { get }
    func up(_ sea: Double) -> Double
    /// How high something that goes along here is drawn this moment, metres above the plane as `height`: on a station's rails, on a bridge, in a tunnel, else on the land.
    /// - Parameters:
    ///   - toward: where it goes, metres east and north, of any length; zero: not known
    ///   - under: it is known to be in a tunnel
    func height(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode, under: Bool) -> Double
    /// The same in two steps, as `land`: metres above the sea, and how much nearer to the eye than it is it counts as being (`WorldContext.before`); nil: not known.
    func stand(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode,
               under: Bool) -> (sea: Double, before: Float)?
    /// All there is to stand on at a place, for the traveller's dot (`Footing`).
    func footings(at c: CLLocationCoordinate2D, toward: SIMD2<Double>) -> [Footing.Place]
    /// How high the line of a ride is drawn there, metres above the sea; nil: it is not drawn, or lies on the land like any line.
    /// - Parameters:
    ///   - metres: how far along its way
    ///   - at: where that is
    func height(along way: [CLLocationCoordinate2D], _ mode: Kante_V1_Mode, metres: Double,
                at c: CLLocationCoordinate2D) -> Double?
    /// How much of the vehicles' bodies the world draws, 0…1: the map draws the rest. Both do while the world comes and goes; of a change it says `MapHost.drivesChanged`.
    var drives: Double { get }
    /// It can draw them, and may come at any moment: it is told of them on a tilted map, so that its first picture has them.
    var takes: Bool { get }
    /// Where the bodies are from now on. - Parameter now: the map stands still: a frame is wanted for them
    func drive(_ t: Traffic, now: Bool)
    /// The heights of a ride's own way, one line from end to end: what a vehicle's parts, its badge and the camera stand by. Asks for them to be made in the background, and gives what there is;
    /// nil: nothing yet (then `height(at:toward:_:under:)`). To be asked in every frame: what is not asked for any more goes.
    /// - Parameter metres: where on it the vehicle is: round there it is made on the land there is, and again when finer land has come
    func heights(of ride: RideWay, near metres: Double) -> RideHeights?
    /// The one that is followed, or that you are in: its heights are made before those of all others.
    func puts(first ride: RideWay?)
    /// Whether the heights there will be known in a moment: one that is not in the picture yet comes into it with them, for some seconds at most.
    func awaits(_ ride: RideWay, near metres: Double) -> Bool
    /// Whether land hides what stands so many metres above the ground at a place.
    func isHidden(_ c: CLLocationCoordinate2D, above: Double) -> Bool
    /// The boxes of the vehicles' badges and signs seen this moment, points of the map's view: the map's names give way to them.
    var labels: [CGRect] { get }
    /// The map has laid out its signs and their names: the ground's names, which the world draws itself, go beside them.
    /// - Parameter reserved: points of the map's view that no name gets
    func laidOut(_ signs: [WorldSign], reserved: [CGRect])
    /// The place of the ground seen at a point of the screen; nil: as the flat map has it.
    func place(under p: CGPoint) -> CLLocationCoordinate2D?
    /// The map stands still: where its middle has to be, and its zoom, for the middle of the screen to lie on the land. The picture
    /// is the same from there, so the map goes there at once. nil: it is right as it is.
    func rest() -> (center: CLLocationCoordinate2D, zoom: Double)?
    /// The camera is on its way there, for so many seconds (0: it is there), evenly where it follows something: then this is where that stands.
    func fly(to c: CLLocationCoordinate2D, takes: Double, evenly: Bool)
    /// The map sleeps behind another page (`MapModel.isAsleep`), or is seen again.
    func asleep(_ now: Bool)
    /// Another page lies over a map that is awake still: what is missing in its picture comes all the same, until `isWhole`.
    func behind(_ now: Bool)
    /// All of the picture is there: the map may sleep, and is there in the first frame again.
    var isWhole: Bool { get }
    /// It lies over the map, and somewhere its ground has nothing yet, neither a picture of its own nor the flat map's.
    var isBare: Bool { get }
    /// The camera goes along with something that stands so high: said in every frame, and `.none` when it does so no more. What it goes along with stays in the middle of the screen, on a climb too.
    func goAlong(with lead: WorldLead)
    /// Nobody sees the map for a while: when what it goes along with has a height again, it is that high at once.
    func leap()
    /// How much further away than this, in steps of zoom, a camera that follows something has to be to be above the land. - Parameter pace: where that goes, metres a second east and north
    func away(from shot: MapShot, pace: SIMD2<Double>) -> Double
    /// A finger has stopped the camera on its way.
    func stop()
    /// The most the map may tilt now: with more, the camera would be inside a mountain.
    var highestPitch: Double { get }
    /// The colours have changed, or pictures from above are on.
    func themeChanged(_ t: MapTheme)
    /// Where the eye is, and how high above the sea; nil: the map lies flat.
    var eye: (place: CLLocationCoordinate2D, height: Double)? { get }
    /// The land's heights as they are known now, to be asked away from the main thread; nil: none yet.
    var heights: WorldHeights? { get }
    /// The station whose levels can be looked at here, and the one that is looked at (of `LevelScene.levels`); nil: the station as it is seen from outside.
    func look(into scene: LevelScene?, floor: Int?)
    /// How far that level of a station is open in its picture, 0…1: nothing until its pit is there, and less and less while it closes or another one takes its place.
    func opened(_ station: String, _ floor: Int) -> Double
    /// The map's shapes have changed (`MapHost.shapes`): the world draws them itself.
    func shapesChanged()
    /// The traveller has gone on along one of them: it asks how far as it draws.
    func linesMoved()
}

extension MapWorld {
    func puts(first _: RideWay?) {}
    func awaits(_: RideWay, near _: Double) -> Bool {
        false
    }
    func behind(_ now: Bool) {}
    func hill(of way: WalkParts) -> Task<WalkCues.Hill?, Never>? {
        nil
    }
    var isWhole: Bool { true }
    var isBare: Bool { false }
    func ground() -> MLNStyleLayer? {
        nil
    }
    func drawn(whole: Bool) {}
    func laidOut(_ signs: [WorldSign], reserved: [CGRect]) {}
    func height(at c: CLLocationCoordinate2D) -> Double {
        land(at: c).map(up) ?? 0
    }
    func height(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode,
                under: Bool) -> Double
    {
        stand(
            at: c,
            toward: toward,
            mode,
            under: under
        ).map { up($0.sea) } ?? 0
    }
    func stand(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode,
               under: Bool) -> (sea: Double, before: Float)?
    {
        land(at: c).map { (
            $0,
            1
        ) }
    }
    var standVersion: Int { landVersion }
    func footings(at c: CLLocationCoordinate2D, toward: SIMD2<Double>) -> [Footing.Place] {
        land(at: c).map { [.init(
            on: .land,
            sea: $0,
            at: c
        )] } ?? []
    }
    func height(along way: [CLLocationCoordinate2D], _ mode: Kante_V1_Mode, metres: Double,
                at c: CLLocationCoordinate2D) -> Double?
    {
        nil
    }
    func linesMoved() {}
    var drives: Double { 0 }
    var takes: Bool { false }
    func goAlong(with lead: WorldLead) {}
    func leap() {}
    func look(into scene: LevelScene?, floor: Int?) {}
    var heights: WorldHeights? { nil }
    var eye: (place: CLLocationCoordinate2D, height: Double)? { nil }
    func away(from shot: MapShot, pace: SIMD2<Double>) -> Double {
        0
    }
    func drive(_ t: Traffic, now: Bool) {}
    func heights(of ride: RideWay, near metres: Double) -> RideHeights? {
        nil
    }
}
