import Foundation

/// The station graph, the maps and departure boards use the same Rust parser.
/// Cache small, frequently repeated labels when walking an entire station model.
nonisolated enum Station {
    struct Platform: Decodable, Sendable {
        let key: String
        let num: String
        let sectors: String
    }
    struct Model: Decodable, Sendable {
        let folded: String
        let keys: [String]
    }

    private final class Cache<T: Decodable & Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: T] = [:]
        func read(_ question: String, _ input: String) -> T? {
            if let known = lock.withLock({ values[input] }) { return known }
            guard let answer = Rules.ask(.identity, [question: input], as: T.self) else { return nil }
            lock.withLock {
                if values.count >= 512 { values.removeAll(keepingCapacity: true) }
                values[input] = answer
            }
            return answer
        }
    }
    private static let platforms = Cache<Platform>()
    private static let models = Cache<Model>()

    static func platform(_ label: String?) -> Platform? {
        label.flatMap { platforms.read("platform", $0) }
    }

    static func refs(_ labels: [String]) -> [String] {
        Rules.ask(.identity, ["refs": labels]) ?? []
    }

    static func samePlatform(_ a: String, _ b: String) -> Bool {
        Rules.ask(.identity, ["same": [a, b]]) ?? false
    }

    static func changed(from planned: String, to current: String) -> Bool {
        Rules.ask(.identity, ["changed": [planned, current]]) ?? false
    }

    static func model(_ name: String) -> Model? {
        models.read("model", name)
    }

    static func uic(of stationID: String) -> String? {
        Rules.ask(.identity, ["uic": [stationID]])
    }

    static func uic(of quay: Kante_V1_Quay) -> String? {
        Rules.ask(.identity, ["uic": [quay.stationID, quay.sloid, quay.id]])
    }

    static func ids(uic: String) -> [String] {
        Rules.ask(.identity, ["stationIds": uic]) ?? []
    }

    static func id(uic: String) -> String? {
        ids(uic: uic).first
    }

    static func candidates(_ id: String) -> [String] {
        Rules.ask(.identity, ["candidates": id]) ?? [id]
    }
}

nonisolated extension OutsideStop {
    var stations: [String] { Station.ids(uic: uic) }
}
