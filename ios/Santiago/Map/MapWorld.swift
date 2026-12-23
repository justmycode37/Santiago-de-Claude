import CoreLocation
import MapLibre

/// The world in 3D (docs/map-3d.md) as the map needs it: `MapHost.world`. Its heights are metres above the map's plane, on
/// which the middle of the screen lies.
protocol MapWorld: AnyObject {
    /// The name of its layer: the one that is not hidden with the flat map.
    var identifier: String { get }
    /// What draws it, made anew for each style: the map puts it over everything of its own.
    func layer() -> MLNStyleLayer
    /// How high the ground is drawn at a place this moment; 0 on the flat map.
    func height(at c: CLLocationCoordinate2D) -> Double
    /// Whether land hides what stands so many metres above the ground at a place.
    func isHidden(_ c: CLLocationCoordinate2D, above: Double) -> Bool
    /// The boxes of the vehicles' badges and signs seen this moment, points of the map's view: the map's names give way to them.
    var labels: [CGRect] { get }
    /// The place of the ground seen at a point of the screen; nil: as the flat map has it.
    func place(under p: CGPoint) -> CLLocationCoordinate2D?
    /// The map stands still: where its middle has to be, and its zoom, for the middle of the screen to lie on the land. The picture
    /// is the same from there, so the map goes there at once. nil: it is right as it is.
    func rest() -> (center: CLLocationCoordinate2D, zoom: Double)?
    /// The camera is on its way there, for so many seconds.
    func fly(to c: CLLocationCoordinate2D, takes: Double)
    /// A finger has stopped the camera on its way.
    func stop()
    /// The most the map may tilt now: with more, the camera would be inside a mountain.
    var highestPitch: Double { get }
    /// The colours have changed, or pictures from above are on.
    func themeChanged(_ t: MapTheme)
    /// The map's shapes have changed (`MapHost.shapes`): the world draws them itself.
    func shapesChanged()
    /// The vehicles, for the world to draw, on the flat map too (`VehicleLayer` gives them).
    var vehicles: (any VehicleSource)? { get set }
    /// It draws them now: the layer has only the ring, the taps and what VoiceOver says.
    var drawsVehicles: Bool { get }
    /// Where the world draws one this moment.
    func place(of vehicle: String) -> CLLocationCoordinate2D?
}
