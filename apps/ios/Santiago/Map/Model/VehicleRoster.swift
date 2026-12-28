import CoreLocation
import Foundation

/// Which vehicles run on which line, and what they are made of: the operators' own trains, trams and buses (`apps/ios/scripts/vehicles/fleet`, docs/vehicles.md).
/// What is not known gets a neutral vehicle of its kind, never another operator's.
nonisolated struct VehicleRoster: Sendable {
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
        /// Whether there is a cab at the end that runs ahead, or at the other one.
        func hasCab(ahead: Bool, _ isTurned: Bool) -> Bool {
            cabs.count == 2 && cabs[ahead != isTurned ? 1 : 0]
        }
    }

    let cars: [Car]
    /// The numbers of the cars of each file, by their names in there.
    let ofFile: [String: [String: Int]]
    private let table: Table
    private let makes: [String: VehicleMake]
    /// The rules of each operator, and those for everybody, as they are looked through.
    private let rules: [String: [Rule]], operators: [String: String]

    private struct Formation: Decodable, Sendable { let cars: [[Int]], gap: Double, cabs: Int }
    private struct Rule: Decodable, Sendable {
        let op: String?, mode: [String]?, cat: [String]?, line: [String]?, `in`: [String]?
        /// Names of formations, each as often as it is likely.
        let use: [String]
    }
    private struct Table: Decodable, Sendable {
        let formations: [String: Formation], operators: [String: [String]], rules: [Rule]
        /// Circles: latitude, longitude, kilometres.
        let regions: [String: [[Double]]]
    }
    private struct List: Decodable { let cars: [Car] }

    /// The app's own. The first who asks waits a few milliseconds for it, so `LiveVehiclesStore` has it read in the background.
    static let shared: VehicleRoster? = {
        #if DEBUG
            let folder = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
                .map { URL(fileURLWithPath: $0).deletingLastPathComponent().appending(path: "Vehicles") }
        #else
            let folder: URL? = nil
        #endif
        func data(_ name: String) -> Data? {
            let url = folder?.appending(path: name + ".json") ?? Bundle.main.url(
                forResource: name,
                withExtension: "json",
                subdirectory: "Vehicles"
            ) ?? Bundle.main.url(forResource: name, withExtension: "json")
            return url.flatMap { try? Data(contentsOf: $0) }
        }
        guard let v = data("vehicles"), let f = data("fleet") else { return nil }
        return try? VehicleRoster(vehicles: v, fleet: f)
    }()

    init(vehicles: Data, fleet: Data) throws {
        cars = try JSONDecoder().decode(List.self, from: vehicles).cars
        table = try JSONDecoder().decode(Table.self, from: fleet)
        let cars = cars
        ofFile = cars.enumerated().reduce(into: [:]) { all, c in
            let file = c.element.file
            all[file, default: [:]][String(c.element.id.dropFirst(file.count + 1))] = c.offset
        }
        makes = table.formations.compactMapValues { f in
            guard !f.cars.isEmpty,
                  f.cars.allSatisfy({ $0.count == 2 && cars.indices.contains($0[0]) }) else { return nil }
            let all = f.cars.map { (car: cars[$0[0]], number: $0[0], turned: $0[1] != 0) }
            var m = VehicleMake(
                parts: all.map(\.car.length),
                width: all.map(\.car.width).max() ?? 2.5,
                cabs: f.cabs,
                gap: f.gap
            ), at = 0.0
            for c in all {
                m.doors += c.car.doors.map { at + (c.turned ? c.car.length - $0 : $0) }
                at += c.car.length + f.gap
            }
            m.doors.sort()
            m.looks = all.indices.map { i in
                let c = all[i], meetsCab = i + 1 < all.count && all[i + 1].car.hasCab(ahead: false, all[i + 1].turned)
                return VehicleMake.Look(
                    car: c.number,
                    isTurned: c.turned,
                    width: c.car.width,
                    height: c.car.height,
                    colour: c.car.colour,
                    isJoined: !meetsCab && !c.car.hasCab(ahead: true, c.turned)
                )
            }
            return m
        }
        operators = table.operators.reduce(into: [:]) { out, o in for name in o.value { out[Self.fold(name)] = o.key } }
        rules = Dictionary(grouping: table.rules) { $0.op ?? "" }
    }

    private static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The number alone: "IC3" of the category IC is line 3, and so are "IC 3" and "3".
    static func number(_ name: String, category: String) -> String {
        let n = name.uppercased().filter { !$0.isWhitespace }, c = category.uppercased().filter { !$0.isWhitespace }
        return !c.isEmpty && n.hasPrefix(c) && n.count > c.count ? String(n.dropFirst(c.count)) : n
    }

    /// The category of lifts.
    private static let lift = "ASC"

    static func kind(_ mode: Kante_V1_Mode) -> String {
        switch mode {
        case .rail: "rail"
        case .tram: "tram"
        case .metro: "metro"
        case .funicular: "funicular"
        case .rack: "rack"
        case .cableway, .lift: "cable"
        case .boat: "boat"
        default: "bus"
        }
    }

    /// The regions a place is in.
    func regions(_ p: CLLocationCoordinate2D?) -> Set<String> {
        guard let p else { return [] }
        return Set(table.regions.filter { $0.value.contains { c in c.count == 3 && LiveGeo.distKm(
            p,
            CLLocationCoordinate2D(latitude: c[0], longitude: c[1])
        ) <= c[2] } }.keys)
    }

    /// The formations that run on a line, each as often as it is likely: its operator's, or neutral ones of that kind.
    func names(mode: Kante_V1_Mode, category: String, operator owner: String, name: String,
               in here: Set<String>) -> [String]
    {
        // (whatever the timetable calls it: a lift is no cable car's cabin)
        let kind = Self.kind(mode), cat = mode == .lift ? Self.lift : category.uppercased(), line = Self.number(
            name,
            category: category
        )
        func fits(_ r: Rule, _ kind: String) -> Bool {
            (r.mode?.contains(kind) ?? true) && (r.cat?.contains(cat) ?? true) && (r.line?.contains(line) ?? true) &&
                (r.in.map { !here.isDisjoint(with: $0) } ?? true)
        }
        let own = (operators[Self.fold(owner)].flatMap { rules[$0] } ?? [])
            .filter { mode != .lift || $0.cat?.contains(Self.lift) == true }
        // (a railway's rules are for its rack trains, too: the timetable calls the same trains now this, now that)
        let its = own.first { fits($0, kind) } ?? (mode == .rack ? own.first { fits($0, "rail") } : nil)
        return (its ?? rules[""]?.first { fits($0, kind) })?.use ?? []
    }

    func make(_ formation: String) -> VehicleMake? {
        makes[formation]
    }
    var formations: [String] { makes.keys.sorted() }
}
