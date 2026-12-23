import Foundation

/// A journey kept for later (src/saved-places.ts): what it is, and when it leaves and arrives (Unix seconds).
nonisolated struct SavedJourney: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var j: SharedJourney
    var dep: Int
    var arr: Int
    /// When it was saved, Unix milliseconds.
    var t: Int

    var isValid: Bool {
        !j.rides.isEmpty && j.description != nil && !id.isEmpty && id.count <= 40 && dep > 0 && arr >= dep && t > 0
            && arr <= Int(UInt32.max) && t < 8_640_000_000_000_000
    }

    /// "Bern → Olten → Zürich HB".
    var title: String { ([JourneyEnd.shown(j.from.title)] + (j.via.map { [$0.place.title] } ?? []) + [JourneyEnd.shown(j.to.title)]).joined(separator: " → ") }

    /// "Today · Stay 30 min · 14:05 – 15:10 · IC 8".
    func subtitle(now: Date) -> String {
        [SwissTime.dayLabel(Date(timeIntervalSince1970: Double(dep)), now: now), j.via.flatMap { $0.stayS > 0 ? JourneyVia.stayText($0.stayS, chip: true) : nil },
         j.description?.split(separator: "\n").first.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The journeys kept on the device: at most 20, each until two hours after it arrives.
nonisolated struct SavedJourneyLog: Sendable {
    static let key = "santiago.saved-journeys.v1"
    static let max = 20, keepAfterS = 2 * 3600
    /// How many the search shows before "Show all".
    static let shown = 3

    var items: [SavedJourney] = []

    static func isOver(arr: Int, now: Date) -> Bool { Double(arr + keepAfterS) <= now.timeIntervalSince1970 }

    /// The journeys still to come or just over, by departure.
    func list(now: Date) -> [SavedJourney] {
        var out: [SavedJourney] = []
        for e in items where e.isValid && !Self.isOver(arr: e.arr, now: now) && !out.contains(where: { $0.id == e.id || Self.same($0.j, e.j) }) { out.append(e) }
        return Array(out.sorted { ($0.dep, $0.t) < ($1.dep, $1.t) }.prefix(Self.max))
    }

    /// One journey: the same rides from the same start to the same place, by the same via.
    static func same(_ a: SharedJourney, _ b: SharedJourney) -> Bool {
        func sameVia(_ a: JourneyVia?, _ b: JourneyVia?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return a.stayS == b.stayS && a.place.station == b.place.station && (a.place.station != nil || a.place.isNear(b.place))
        }
        return a.rides == b.rides && ((a.from.station != nil && a.from.kanteID == b.from.kanteID) || a.from.isNear(b.from))
            && a.to.isNear(b.to) && sameVia(a.via, b.via)
    }

    func find(_ j: SharedJourney, now: Date) -> SavedJourney? { list(now: now).first { Self.same($0.j, j) } }

    @discardableResult
    mutating func add(_ j: SharedJourney, dep: Int, arr: Int, now: Date) -> Bool {
        let e = SavedJourney(id: UUID().uuidString, j: j, dep: dep, arr: arr, t: Int(now.timeIntervalSince1970 * 1000)), kept = list(now: now)
        guard j.validated() != nil, e.isValid, !Self.isOver(arr: arr, now: now), kept.count < Self.max, !kept.contains(where: { Self.same($0.j, j) }) else { return false }
        items = kept + [e]
        return true
    }

    /// It arrives later than when it was saved: kept as much longer.
    mutating func extend(id: String, arr: Int, now: Date) {
        items = list(now: now).map { e in
            guard e.id == id, arr > e.arr else { return e }
            var e = e
            e.arr = arr
            return e
        }
    }

    /// Brings a removed one back as it was ("Undo"); false when it is over, saved again meanwhile, or there is no room.
    mutating func restore(_ e: SavedJourney, now: Date) -> Bool {
        let kept = list(now: now)
        guard e.isValid, !Self.isOver(arr: e.arr, now: now), kept.count < Self.max, !kept.contains(where: { $0.id == e.id || Self.same($0.j, e.j) }) else { return false }
        items = kept + [e]
        return true
    }

    mutating func remove(id: String, now: Date) { items = list(now: now).filter { $0.id != id } }

    // MARK: Storage

    private struct Box: Codable { var v = 1; var items: [SavedJourney] }
    private struct LossyBox: Decodable {
        struct Item: Decodable { var value: SavedJourney?; init(from d: Decoder) throws { value = try? SavedJourney(from: d) } }
        var items: [Item]
    }

    /// What was kept, without the entries that cannot be read.
    init(data: Data?) {
        items = data.flatMap { try? JSONDecoder().decode(LossyBox.self, from: $0) }?.items.compactMap(\.value).filter(\.isValid) ?? []
    }
    init() {}
    var data: Data? { try? JSONEncoder().encode(Box(items: items)) }

    /// What saving or removing a journey says.
    enum Message {
        static var saved: String { String(localized: "Journey saved. Find it in the search.") }
        static var full: String { String(localized: "You can save up to \(SavedJourneyLog.max) journeys. Remove one first.") }
        static var over: String { String(localized: "This journey is over, so it can’t be saved any more.") }
        static var failed: String { String(localized: "Could not change your saved journeys on this device.") }
    }
}
