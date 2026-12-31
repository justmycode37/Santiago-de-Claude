import Foundation

/// The station graph, the maps and departure boards use the same Rust parser.
/// Cache small, frequently repeated labels when walking an entire station model.
nonisolated enum Station {
    private final class Cache<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: T] = [:]
        func read(_ input: String, _ query: (String) -> T?) -> T? {
            if let known = lock.withLock({ values[input] }) { return known }
            guard let answer = query(input) else { return nil }
            lock.withLock {
                if values.count >= 512 { values.removeAll(keepingCapacity: true) }
                values[input] = answer
            }
            return answer
        }
    }
    private static let platforms = Cache<IdentityWire.Platform>()
    private static let models = Cache<IdentityWire.Model>()

    static func platform(_ label: String?) -> IdentityWire.Platform? {
        label.flatMap { platforms.read($0, IdentityWire.platform) }
    }

    static func refs(_ labels: [String]) -> [String] {
        IdentityWire.refs(labels) ?? []
    }

    static func samePlatform(_ a: String, _ b: String) -> Bool {
        IdentityWire.same((a, b)) ?? false
    }

    static func changed(from planned: String, to current: String) -> Bool {
        IdentityWire.changed((planned, current)) ?? false
    }

    static func model(_ name: String) -> IdentityWire.Model? {
        models.read(name, IdentityWire.model)
    }

    /// What the signs call these levels of a station (`floors`: its levels with their numbers) or places between two.
    static func floorNumbers(_ floors: [IdentityWire.Floor], at: [Double]) -> [Double] {
        IdentityWire.floorNumbers(.init(at: at, floors: floors)) ?? at
    }

    static func uic(of stationID: String) -> String? {
        IdentityWire.uic([stationID])
    }

    static func uic(of quay: Kante_V1_Quay) -> String? {
        IdentityWire.uic([quay.stationID, quay.sloid, quay.id])
    }

    static func ids(uic: String) -> [String] {
        IdentityWire.stationIds(uic) ?? []
    }

    static func id(uic: String) -> String? {
        ids(uic: uic).first
    }

    static func candidates(_ id: String) -> [String] {
        IdentityWire.candidates(id) ?? [id]
    }
}

nonisolated extension OutsideStop {
    var stations: [String] { Station.ids(uic: uic) }
}
