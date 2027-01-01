// LOGIC_TEST
import Foundation
@testable import Santiago

/// The real stations, from `data/stations3d`.
nonisolated enum StationFiles {
    static func model(_ key: String) throws -> (Station3D.Model, Station3D.Solid) {
        let files = try ["", ".solid"].map { try RepoFiles.data("data/stations3d/\(key)\($0).js") }
        var model = try StationScriptPayload.decode(Station3D.Model.self, from: files[0])
        let solid = try StationScriptPayload.decode(Station3D.Solid.self, from: files[1])
        // (as the loader gives it)
        model.solid = solid
        model.rules = StationRules.open(model: String(decoding: files[0], as: UTF8.self),
                                        solid: String(decoding: files[1], as: UTF8.self))
        return (model, solid)
    }
}
