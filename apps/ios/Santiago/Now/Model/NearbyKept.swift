import Foundation
import Observation
import SwiftProtobuf

/// The stops round you and their departures as they were last read, kept on the device: Now has them in the app's first picture, with their time and never as live,
/// and asks anew. Where you were is not kept, but the stops tell about where: they go with the search history and with the permission to know where you are.
nonisolated struct NearbyKept: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var id: String
        var name: String
        var lat: Double
        var lon: Double
        /// A `Kante_V1_DeparturesResponse` with the next departures only (`pack`).
        var board: Data
    }

    var isRough: Bool
    /// When they were read, in Unix seconds.
    var at: Double
    var entries: [Entry]

    static let key = "santiago.nearby.v1"
    /// Older ones are not shown, and go from the device as the app is opened (`current`).
    static let maxS = NowKept.maxS
    /// Of each stop.
    static let maxDepartures = StartupPolicy.boardMaxNearby

    /// Another one after each `forget`: what was asked for before is not written any more.
    @MainActor static func generation(of defaults: UserDefaults = .standard) -> Int {
        deletions(of: defaults)
    }

    static func read(_ defaults: UserDefaults = .standard) -> NearbyKept? {
        guard let data = defaults.data(forKey: key),
              let kept = try? JSONDecoder().decode(NearbyKept.self, from: data),
              kept.at.isFinite, !kept.entries.isEmpty else { return nil }
        return kept
    }

    /// Those to be shown at `now`, in Unix seconds. What is too old, or cannot be read, is deleted.
    @MainActor static func current(_ defaults: UserDefaults = .standard, now: Double) -> NearbyKept? {
        guard defaults.object(forKey: key) != nil else { return nil }
        if let kept = read(defaults), kept.isValid(at: now) { return kept }
        defaults.removeObject(forKey: key)
        return nil
    }

    /// The next departures of an answer, with the platforms they leave from.
    static func pack(_ response: Kante_V1_DeparturesResponse, now: Double) -> Data? {
        struct Kept: Encodable { let times: [UInt32], at: Double, now: Double }
        let query = Kept(times: response.departures.map(\.dep), at: now, now: now)
        let indices = Rules.ask(.board, ["kept": query], as: [Int].self)!
        let list = indices.map { response.departures[$0] }
        guard !list.isEmpty else { return nil }
        var trimmed = Kante_V1_DeparturesResponse()
        trimmed.departures = list
        let usedQuays = Set(list.compactMap { $0.quayID.isEmpty ? nil : $0.quayID })
        if !usedQuays.isEmpty {
            trimmed.quays = response.quays.filter { usedQuays.contains($0.id) }
        }
        return try? trimmed.serializedData()
    }

    /// In place of what there was, which goes also where no stop has any departures now. Not once they were deleted since `generation` was asked for.
    ///
    /// Made ready wherever it is called, and written on the main thread, always: `UserDefaults` tells SwiftUI of each change there and then, which waits for a lock the main
    /// thread may hold. Written elsewhere under a lock of its own, which `forget` waited for, both could stand still for ever (as `KeptTrip` did).
    @concurrent @discardableResult
    func writeIfCurrent(generation: Int, _ defaults: UserDefaults = .standard) async -> Bool {
        let data = entries.isEmpty ? nil : try? JSONEncoder().encode(self)
        guard entries.isEmpty || data != nil else { return false }
        nonisolated(unsafe) let defaults = defaults
        return await MainActor.run {
            guard Self.generation(of: defaults) == generation else { return false }
            if let data { defaults.set(data, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
            return true
        }
    }

    /// - Parameter now: Unix seconds
    func isValid(at now: Double) -> Bool {
        abs(now - at) < Self.maxS && !entries.isEmpty
    }

    /// The same, observed: who has them in memory lets go of them too.
    @MainActor static func deletions(of defaults: UserDefaults = .standard) -> Int {
        NearbyKeptMemory.shared
            .deletions[ObjectIdentifier(defaults)] ?? 0
    }

    @MainActor static func forget(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        NearbyKeptMemory.shared.bump(ObjectIdentifier(defaults))
    }
}

/// (observed: a page that shows them lets go of them at once)
@Observable
private final class NearbyKeptMemory {
    static let shared = NearbyKeptMemory()
    private(set) var deletions: [ObjectIdentifier: Int] = [:]
    func bump(_ id: ObjectIdentifier) {
        deletions[id, default: 0] += 1
    }
}
