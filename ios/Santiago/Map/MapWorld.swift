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
    func up(_ sea: Double) -> Double
    /// How high something that goes along here is drawn this moment, metres above the plane as `height`: on a station's rails, on a bridge, in a tunnel, else on the land.
    /// - Parameters:
    ///   - toward: where it goes, metres east and north, of any length; zero: not known
    ///   - under: it is known to be in a tunnel
    func height(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode, under: Bool) -> Double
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
    /// The camera is on its way there, for so many seconds (0: it is there), evenly where it follows something.
    func fly(to c: CLLocationCoordinate2D, takes: Double, evenly: Bool)
    /// The map sleeps behind another page (`MapModel.isAsleep`), or is seen again.
    func asleep(_ now: Bool)
    /// Another page lies over a map that is awake still: what is missing in its picture comes all the same, until `isWhole`.
    func behind(_ now: Bool)
    /// All of the picture is there: the map may sleep, and is there in the first frame again.
    var isWhole: Bool { get }
    /// A finger has stopped the camera on its way.
    func stop()
    /// The most the map may tilt now: with more, the camera would be inside a mountain.
    var highestPitch: Double { get }
    /// The colours have changed, or pictures from above are on.
    func themeChanged(_ t: MapTheme)
    /// The map's shapes have changed (`MapHost.shapes`): the world draws them itself.
    func shapesChanged()
}

extension MapWorld {
    func behind(_ now: Bool) {}
    var isWhole: Bool { true }
    func ground() -> MLNStyleLayer? { nil }
    func drawn(whole: Bool) {}
    func laidOut(_ signs: [WorldSign], reserved: [CGRect]) {}
    func height(at c: CLLocationCoordinate2D) -> Double { land(at: c).map(up) ?? 0 }
    func height(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode, under: Bool) -> Double { height(at: c) }
}
