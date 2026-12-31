// LOGIC_TEST
import Foundation
@testable import Santiago

/// The real stations, from `data/stations3d`.
nonisolated enum StationFiles {
    static func model(_ key: String) throws -> (Station3D.Model, Station3D.Solid) {
        var model = try StationScriptPayload.decode(
            Station3D.Model.self,
            from: RepoFiles.data("data/stations3d/\(key).js")
        )
        let solid = try StationScriptPayload.decode(
            Station3D.Solid.self,
            from: RepoFiles.data("data/stations3d/\(key).solid.js")
        )
        // (as the loader gives it)
        model.solid = solid
        return (model, solid)
    }
}
