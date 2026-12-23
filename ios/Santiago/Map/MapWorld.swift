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
    /// The place of the ground seen at a point of the screen; nil: as the flat map has it.
    func place(under p: CGPoint) -> CLLocationCoordinate2D?
    /// The map's shapes have changed (`MapHost.shapes`): the world draws them itself.
    func shapesChanged()
}
