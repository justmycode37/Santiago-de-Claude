import Foundation

extension Addons {
    /// Whether to offer the 3D view of a station (a UIC number, an engine station id or a name): the 3D stations
    /// add-on is on and the station has a model. For the entry points on platforms, journeys and changes.
    func offersStation3D(_ stationID: String) -> Bool {
        isEnabled(.station3D) && Station3DCatalog.hasModel(stationID: stationID)
    }
}
