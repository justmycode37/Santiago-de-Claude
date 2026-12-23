import Foundation
import Observation

/// A trip you saved: its connection as it is shared (`Kante_V1_SharedJourney`: both ends, its rides, the stop on the way),
/// when it leaves and arrives (epoch seconds), and when it was saved (ms). The port of SAVED_JOURNEYS in src/saved-places.ts.
nonisolated struct SavedJourney: Identifiable, Sendable, Codable {
    var id: String
    var record: Kante_V1_SharedJourney
    var dep: Int
    var arr: Int
    var t: Int

    init(id: String, record: Kante_V1_SharedJourney, dep: Int, arr: Int, t: Int) {
        self.id = id; self.record = record; self.dep = dep; self.arr = arr; self.t = t
    }

    private enum Keys: String, CodingKey { case id, j, dep, arr, t }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        record = try Kante_V1_SharedJourney(serializedBytes: try c.decode(Data.self, forKey: .j))
        dep = try c.decode(Int.self, forKey: .dep)
        arr = try c.decode(Int.self, forKey: .arr)
        t = try c.decode(Int.self, forKey: .t)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(try record.serializedData() as Data, forKey: .j)
        try c.encode(dep, forKey: .dep); try c.encode(arr, forKey: .arr); try c.encode(t, forKey: .t)
    }

    /// The trip if it is as a saved one must be: two ends on the map, its rides and what it is called, times that make sense.
    var sanitized: SavedJourney? {
        func isEnd(_ e: Kante_V1_ShareEnd) -> Bool {
            !e.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && e.hasPos
                && abs(e.pos.lonE7) <= 1_800_000_000 && abs(e.pos.latE7) <= 900_000_000
        }
        let times = 1...8_640_000_000_000 // (what a date can be)
        guard !id.isEmpty, id.count <= 40, record.hasFrom, record.hasTo, isEnd(record.from), isEnd(record.to),
              !record.hasVia || (isEnd(record.via) && record.viaStayS <= 43_200),
              record.mode == .depart || record.mode == .arrive, !record.rides.isEmpty, !record.description_p.isEmpty,
              times.contains(dep), times.contains(arr), t > 0, arr >= dep else { return nil }
        return self
    }

    /// Over since two hours: it is not listed any more.
    static let keepAfter = 2 * 3600
    func isGone(now: Double) -> Bool { Double(arr + Self.keepAfter) <= now / 1000 }

    private static func near(_ a: Kante_V1_Coord, _ b: Kante_V1_Coord) -> Bool {
        abs(Int(a.latE7) - Int(b.latE7)) < 1000 && abs(Int(a.lonE7) - Int(b.lonE7)) < 1000
    }
    private static func station(_ e: Kante_V1_ShareEnd) -> String? { e.kanteID.hasPrefix("st:") ? e.kanteID : nil }

    /// The same trip: the same rides between the same places, with the same stop on the way for as long.
    static func same(_ a: Kante_V1_SharedJourney, _ b: Kante_V1_SharedJourney) -> Bool {
        guard a.rides == b.rides, near(a.to.pos, b.to.pos) else { return false }
        guard (station(a.from) != nil && a.from.kanteID == b.from.kanteID) || near(a.from.pos, b.from.pos) else { return false }
        if !a.hasVia || !b.hasVia { return a.hasVia == b.hasVia }
        return a.viaStayS == b.viaStayS && station(a.via) == station(b.via) && (station(a.via) != nil || near(a.via.pos, b.via.pos))
    }
}

/// The trips you saved, the next to leave first. A value type, so its rules can be tested.
nonisolated struct SavedJourneyLog: Sendable {
    var items: [SavedJourney] = []
    static let maxJourneys = 20

    func list(now: Double) -> [SavedJourney] {
        var out: [SavedJourney] = []
        for e in items where !e.isGone(now: now) && !out.contains(where: { $0.id == e.id || SavedJourney.same($0.record, e.record) }) { out.append(e) }
        return Array(out.sorted { ($0.dep, $0.t) < ($1.dep, $1.t) }.prefix(Self.maxJourneys))
    }

    func find(_ j: Kante_V1_SharedJourney, now: Double) -> SavedJourney? { list(now: now).first { SavedJourney.same($0.record, j) } }

    /// False when it is saved already, over, not as it must be, or when `maxJourneys` are.
    @discardableResult
    mutating func add(_ j: Kante_V1_SharedJourney, dep: Int, arr: Int, now: Double) -> Bool {
        let all = list(now: now)
        guard now.isFinite, now > 0, now < 8.64e15,
              let e = SavedJourney(id: UUID().uuidString.lowercased(), record: j, dep: dep, arr: arr, t: Int(now.rounded())).sanitized,
              !e.isGone(now: now), all.count < Self.maxJourneys, !all.contains(where: { SavedJourney.same($0.record, e.record) }) else { return false }
        items = all + [e]
        return true
    }

    /// A trip that runs late stays listed for as long after its real arrival.
    mutating func extend(_ id: String, arr: Int, now: Double) {
        var all = list(now: now)
        guard let i = all.firstIndex(where: { $0.id == id }), arr > all[i].arr, arr <= 8_640_000_000_000 else { return }
        all[i].arr = arr
        items = all
    }

    mutating func remove(_ id: String, now: Double) { items = list(now: now).filter { $0.id != id } }
}

/// The saved trips as the app observes them, kept on the device. Clearing the search history leaves them.
@Observable
final class SavedJourneys {
    static let key = "santiago.saved-journeys.v1"

    private(set) var log: SavedJourneyLog
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        log = SavedJourneyLog(items: Stored.read(SavedJourney.self, defaults: defaults, key: Self.key).compactMap(\.sanitized))
    }

    func list(now: Double = SearchHistory.now()) -> [SavedJourney] { log.list(now: now) }
    func find(_ j: Kante_V1_SharedJourney, now: Double = SearchHistory.now()) -> SavedJourney? { log.find(j, now: now) }

    @discardableResult
    func add(_ j: Kante_V1_SharedJourney, dep: Int, arr: Int, now: Double = SearchHistory.now()) -> Bool {
        guard log.add(j, dep: dep, arr: arr, now: now) else { return false }
        save()
        return true
    }
    func extend(_ id: String, arr: Int, now: Double = SearchHistory.now()) { log.extend(id, arr: arr, now: now); save() }
    func remove(_ id: String, now: Double = SearchHistory.now()) { log.remove(id, now: now); save() }

    private func save() { Stored.write(log.items, defaults: defaults, key: Self.key) }
}
