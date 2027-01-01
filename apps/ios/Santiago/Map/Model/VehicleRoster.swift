import CoreLocation
import Foundation

/// Which vehicles run on which line, and what they are made of: the operators' own trains, trams and buses (`apps/ios/scripts/vehicles/fleet`, docs/vehicles.md).
/// What is not known gets a neutral vehicle of its kind, never another operator's.
nonisolated final class VehicleRoster: Sendable {
    /// One car as it is modelled; its place in `cars` is the number the world knows it by.
    struct Car: Decodable, Sendable {
        /// "sbb-rabe511/end": the file, and its name in there.
        let id: String
        let length: Double, width: Double, height: Double
        /// Whether there is a cab at its rear and at its front.
        let cabs: [Bool]
        /// Metres from its rear to its doors.
        let doors: [Double]
        /// Its side's colour, 0xRRGGBB in letters: for the plain shape there is until its own pictures are.
        let tone: String
        var colour: UInt32 { UInt32(tone, radix: 16) ?? 0xC8CACC }
        var file: String { String(id.prefix { $0 != "/" }) }
    }

    let cars: [Car]
    /// The numbers of the cars of each file, by their names in there.
    let ofFile: [String: [String: Int]]
    let id: Int, formations: [String]
    struct Line: Encodable { var mode: Int, category: String, `operator`: String, name: String }
    private struct List: Decodable { let cars: [Car] }
    private struct Open: Decodable { let id: Int, names: [String] }
    private struct Regions: Encodable { var id: Int, at: [Double] }
    private struct Names: Encodable { var roster: Int, line: Line, regions: Set<String> }
    private struct Model: Encodable { var id: Int, name: String }

    /// The app's own. The first who asks waits a few milliseconds for it, so `LiveVehiclesStore` has it read in the background.
    static let shared: VehicleRoster? = {
        #if DEBUG
            let folder = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
                .map { URL(fileURLWithPath: $0).appending(path: "../../../../../data/vehicles3d").standardizedFileURL }
        #else
            let folder: URL? = nil
        #endif
        func data(_ name: String) -> Data? {
            let url = folder?.appending(path: name + ".json") ?? Bundle.main.url(
                forResource: name,
                withExtension: "json",
                subdirectory: "vehicles3d"
            ) ?? Bundle.main.url(forResource: name, withExtension: "json")
            return url.flatMap { try? Data(contentsOf: $0) }
        }
        guard let v = data("vehicles"), let f = data("fleet") else { return nil }
        return try? VehicleRoster(vehicles: v, fleet: f)
    }()

    init(vehicles: Data, fleet: Data) throws {
        cars = try JSONDecoder().decode(List.self, from: vehicles).cars
        let data = [vehicles, fleet].map { String(decoding: $0, as: UTF8.self) }
        guard let result: Open = Rules.ask(.formation, ["fleet": ["open": data]]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        id = result.id
        formations = result.names
        let cars = cars
        ofFile = cars.enumerated().reduce(into: [:]) { all, c in
            let file = c.element.file
            all[file, default: [:]][String(c.element.id.dropFirst(file.count + 1))] = c.offset
        }
    }

    deinit {
        let _: Int? = Rules.ask(.formation, ["fleet": ["close": id]])
    }

    static func number(_ name: String, category: String) -> String {
        Rules.ask(.formation, ["fleet": ["number": [name, category]]]) ?? name
    }

    func regions(_ p: CLLocationCoordinate2D?) -> Set<String> {
        guard let p else { return [] }
        let query = Regions(id: id, at: [p.latitude, p.longitude])
        return Rules.ask(.formation, ["fleet": ["regions": query]]) ?? []
    }

    func names(mode: Kante_V1_Mode, category: String, operator owner: String, name: String,
               in here: Set<String>) -> [String]
    {
        let line = Line(mode: mode.rawValue, category: category, operator: owner, name: name)
        return Rules.ask(.formation, ["fleet": ["names": Names(roster: id, line: line, regions: here)]]) ?? []
    }

    func make(_ formation: String) -> VehicleMake? {
        Rules.ask(.formation, ["fleet": ["formation": Model(id: id, name: formation)]])
    }
}
