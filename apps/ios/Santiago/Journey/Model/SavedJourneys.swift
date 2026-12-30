import Foundation

/// A journey kept for later (apps/web/src/saved-places.ts): what it is, and when it leaves and arrives (Unix seconds).
nonisolated struct SavedJourney: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var j: SharedJourney
    var dep: Int
    var arr: Int
    /// When it was saved, Unix milliseconds.
    var t: Int
    /// Only on this device. The shared journey remains the identity across timetable changes.
    var plan: KeptJourney?
    /// Unix seconds. Renewing a timetable counts for scheduling, but supplies no live times.
    var checked: Double?
    var heard: Double?

    var timeline: JourneyTimeline? { plan?.timeline(to: j.to.title, expected: j.rides) }

    /// "Bern → Olten → Zürich HB".
    var title: String { names.joined(separator: " → ") }
    private var names: [String] {
        ([j.from] + (j.via?.all.map(\.place) ?? []) + [j.to]).withoutRepeats.map { JourneyEnd.shown($0.title) }
    }
    /// "Bern → Zürich HB", for a title on two lines: the arrow stands with the second name.
    /// A short name has a line of its own, and is not broken. (With large text it may be: `TwoEnds`.)
    var ends: String {
        func whole(_ s: String) -> String {
            s.count > 20 ? s : s.replacingOccurrences(
                of: " ",
                with: "\u{A0}"
            )
        }
        return names.count < 2 ? names[0] : "\(whole(names[0])) →\u{A0}\(whole(names[names.count - 1]))"
    }
    /// "Bern", "Zürich HB"; one name where both are the same.
    var endNames: [String] { names.count < 2 ? names : [names[0], names[names.count - 1]] }
    /// "via Olten, Zürich HB", what `ends` leaves out.
    var viaText: String? {
        guard names.count > 2 else { return nil }
        let text = String(localized: "via \(names.dropFirst().dropLast().joined(separator: ", "))")
        // (the word stays with the first name)
        return text.firstIndex(of: " ").map { text.replacingCharacters(in: $0 ... $0, with: "\u{A0}") } ?? text
    }

    /// "Today · Stay 30 min · 14:05 – 15:10 · IC 8".
    func subtitle(now: Date) -> String {
        ([SwissTime.dayLabel(Date(timeIntervalSince1970: Double(dep)), now: now)] + (j.via?.all ?? [])
            .filter { $0.stayS > 0 }.map { JourneyVia.stayText(
                $0.stayS,
                chip: true
            ) }
            + (j.description?.split(separator: "\n").first.map { [String($0)] } ?? [])).joined(separator: " · ")
    }
}

nonisolated extension SavedJourney {
    /// The book has already admitted the trip. A corrupt optional protobuf or timestamp
    /// must not make every other written bookmark disappear.
    init(from decoder: Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try row.decode(String.self, forKey: .id),
            j: try SharedJourney.decodeFields(row.superDecoder(forKey: .j)),
            dep: try row.decode(Int.self, forKey: .dep),
            arr: try row.decode(Int.self, forKey: .arr),
            t: try row.decode(Int.self, forKey: .t),
            plan: try? row.decode(KeptJourney.self, forKey: .plan),
            checked: try? row.decode(Double.self, forKey: .checked),
            heard: try? row.decode(Double.self, forKey: .heard)
        )
    }
}

/// The journeys kept on the device: at most 20, each until two hours after it arrives.
nonisolated struct SavedJourneyLog: Sendable {
    static let key = "santiago.saved-journeys.v1"
    static let max = StartupPolicy.maxTrips, keepAfterS = StartupPolicy.keepAfterS
    /// How many the search shows before "Show all".
    static let shown = 3

    private(set) var items: [SavedJourney]
    /// Keep the original bytes, including any unreadable rows, until Rust has applied the edit.
    private var file: Data?
    private(set) var empty: Bool
    private var unavailable = false

    init(items: [SavedJourney] = []) {
        self.items = items
        empty = items.isEmpty
    }

    /// A link leaves out a station's coordinates. A bookmark needs them, especially at the destination.
    private struct Identity: Encodable {
        var from: LinkTrip.End, to: LinkTrip.End, via: [LinkTrip.End], rides: String

        init(_ j: SharedJourney) {
            func end(_ e: JourneyEnd, stay: Int? = nil) -> LinkTrip.End {
                LinkTrip.End(id: e.kanteID, lat: e.latitude, lon: e.longitude, stay: stay)
            }
            from = end(j.from)
            to = end(j.to)
            via = (j.via?.all ?? []).map { end($0.place, stay: $0.stayS) }
            rides = j.rides
        }
    }

    private struct Book: Encodable {
        let format = "ios"
        var op: String
        var raw: String?, now: Double?, wall: Double?, id: String?
        var trip: SharedJourney?, replacement: SharedJourney?, before: SavedJourney?, item: SavedJourney?
        var dep: Int?, arr: Int?, plan: KeptJourney?
    }

    private struct Decision: Decodable {
        var changed: Bool, empty: Bool, items: [SavedJourney], records: [SavedJourney]
        var raw: String?, selected: SavedJourney?, status: String
    }

    private func decide(_ input: Book) -> Decision? {
        guard !unavailable, let data, let raw = String(data: data, encoding: .utf8) else { return nil }
        var book = input
        book.raw = raw
        return Rules.ask(.savedTrips, ["book": book])
    }

    private mutating func edit(_ input: Book) -> Bool {
        guard let answer = decide(input), answer.changed, let raw = answer.raw else { return false }
        file = Data(raw.utf8)
        items = answer.records
        empty = answer.empty
        return true
    }

    static func isOver(arr: Int, now: Date) -> Bool {
        let over = ["arr": Double(arr), "now": now.timeIntervalSince1970]
        return Rules.ask(.savedTrips, ["over": over]) ?? true
    }

    func cleaned(now: Date, wall: Date) -> SavedJourneyLog? {
        var copy = self
        let request = Book(op: "cleanup", now: now.timeIntervalSince1970, wall: wall.timeIntervalSince1970)
        return copy.edit(request) ? copy : nil
    }

    func list(now: Date) -> [SavedJourney] {
        decide(Book(op: "list", now: now.timeIntervalSince1970))?.items ?? []
    }

    static func same(_ a: SharedJourney, _ b: SharedJourney) -> Bool {
        Rules.ask(.savedTrips, ["same": [Identity(a), Identity(b)]]) ?? false
    }

    func find(_ j: SharedJourney, now: Date) -> SavedJourney? {
        decide(Book(op: "find", now: now.timeIntervalSince1970, trip: j))?.selected
    }

    @discardableResult
    mutating func add(_ j: SharedJourney, dep: Int, arr: Int, now: Date, plan: KeptJourney? = nil) -> Bool {
        let e = SavedJourney(id: UUID().uuidString, j: j, dep: dep, arr: arr,
                             t: Int(now.timeIntervalSince1970 * 1000), plan: plan)
        return edit(Book(op: "insert", now: now.timeIntervalSince1970, item: e))
    }

    @discardableResult
    mutating func extend(id: String, arr: Int, now: Date) -> Bool {
        edit(Book(op: "extend", now: now.timeIntervalSince1970, id: id, arr: arr))
    }

    mutating func renew(_ j: SharedJourney, _ d: SavedJourneyDraft) -> Bool {
        edit(Book(op: "renew", trip: j, replacement: d.journey, dep: d.dep, arr: d.arr, plan: d.plan))
    }

    mutating func restore(_ e: SavedJourney, now: Date) -> Bool {
        edit(Book(op: "restore", now: now.timeIntervalSince1970, item: e))
    }

    @discardableResult
    mutating func remove(id: String, now: Date) -> Bool {
        edit(Book(op: "remove", now: now.timeIntervalSince1970, id: id))
    }

    mutating func update(_ saved: SavedJourney, with new: SavedJourney) -> Bool {
        edit(Book(op: "update", before: saved, item: new))
    }

    private struct Box: Encodable { var v = 1; var items: [SavedJourney] }

    static func read(_ defaults: UserDefaults) -> SavedJourneyLog {
        var log = SavedJourneyLog()
        guard let original = defaults.object(forKey: key) else { return log }
        guard let data = original as? Data else { log.unavailable = true; return log }
        log.file = data
        if let answer = log.decide(Book(op: "read")) {
            log.items = answer.records
            log.empty = answer.empty
            let aside = Stored.damaged(key)
            if answer.status == "damaged", defaults.object(forKey: aside) == nil {
                defaults.set(data, forKey: aside)
            }
        }
        return log
    }

    var data: Data? { file ?? (try? JSONEncoder().encode(Box(items: items))) }

    /// What saving or removing a journey says.
    enum Message {
        static var saved: String { String(localized: "Journey saved. Find it in the search.") }
        static var full: String {
            String(localized: "You can save up to \(SavedJourneyLog.max) journeys. Remove one first.")
        }
        static var over: String { String(localized: "This journey is over, so it can’t be saved any more.") }
        static var failed: String { String(localized: "Could not change your saved journeys on this device.") }
    }
}
