import Foundation
import Observation
import os
import SwiftProtobuf

/// The last nearby stops and their departure boards, kept on the device so the Now page shows them on the very first
/// frame (marked with their time, never as live) and refreshes them quietly. They tell where you were: they are deleted
/// with the search history and whenever location permission is revoked.
nonisolated struct NearbyKept: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var id: String
        var name: String
        var lat: Double
        var lon: Double
        var distance: Double
        /// Serialized `Kante_V1_DeparturesResponse`, trimmed to upcoming departures (and their referenced quays) to stay tiny.
        var board: Data
    }

    var lat: Double
    var lon: Double
    var isRough: Bool
    /// Unix seconds when the boards were read.
    var at: Double
    var entries: [Entry]

    static let key = "santiago.nearby.v1"
    /// Not shown when older than this (matches `NowKept.maxS`).
    static let maxS = 12 * 3600.0
    /// Keep at most this many upcoming departures per stop (~1–2 KB each).
    static let maxDepartures = 48

    private static let writeLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    /// Generation bumped by every `forget()` so an in-flight detached write cannot resurrect deleted data.
    static var currentGeneration: Int { writeLock.withLock { $0 } }

    static func read(_ defaults: UserDefaults = .standard) -> NearbyKept? {
        guard let data = defaults.data(forKey: key),
              let kept = try? JSONDecoder().decode(NearbyKept.self, from: data),
              kept.at.isFinite, kept.lat.isFinite, kept.lon.isFinite,
              !kept.entries.isEmpty else { return nil }
        return kept
    }

    /// Trims a raw departures response to the soonest upcoming departures (preserving referenced quays for platforms) and serializes compactly.
    static func pack(_ response: Kante_V1_DeparturesResponse, now: Double) -> Data? {
        let cutoff = now - NearbyBoard.graceS
        let list = response.departures
            .filter { Double($0.dep) >= cutoff }
            .sorted { $0.dep < $1.dep }
            .prefix(maxDepartures)
        guard !list.isEmpty else { return nil }
        var trimmed = Kante_V1_DeparturesResponse()
        trimmed.departures = Array(list)
        let usedQuays = Set(list.compactMap { $0.quayID.isEmpty ? nil : $0.quayID })
        if !usedQuays.isEmpty {
            trimmed.quays = response.quays.filter { usedQuays.contains($0.id) }
        }
        return try? trimmed.serializedData()
    }

    func write(_ defaults: UserDefaults = .standard) {
        guard !entries.isEmpty, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// Writes only if no `forget()` happened since `generation` was captured (serialized against `forget()`).
    @discardableResult
    func writeIfCurrent(generation: Int, _ defaults: UserDefaults = .standard) -> Bool {
        guard !entries.isEmpty, let data = try? JSONEncoder().encode(self) else { return false }
        nonisolated(unsafe) let defaults = defaults
        return Self.writeLock.withLock { current in
            guard current == generation else { return false }
            defaults.set(data, forKey: Self.key)
            return true
        }
    }

    /// Whether this snapshot is fresh enough to display at `now` (Unix seconds).
    func isValid(at now: Double) -> Bool {
        abs(now - at) < Self.maxS && !entries.isEmpty
    }

    /// How many times they were deleted since the app started: who has them in memory lets go of them too.
    @MainActor static var deletions: Int { NearbyKeptMemory.shared.deletions }

    @MainActor static func forget(_ defaults: UserDefaults = .standard) {
        nonisolated(unsafe) let defaults = defaults
        writeLock.withLock { current in
            current += 1
            defaults.removeObject(forKey: key)
        }
        NearbyKeptMemory.shared.bump()
    }
}

/// Observable counter on the main actor so mounted Now views drop kept departures immediately when `forget()` runs.
@Observable
private final class NearbyKeptMemory {
    static let shared = NearbyKeptMemory()
    private(set) var deletions = 0
    func bump() { deletions += 1 }
}
