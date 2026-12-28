import Foundation

/// Which lifts are open, from LiftRadar (it reads infosnow), and about how long the wait is (apps/web/src/extensions/ski/route.ts).
nonisolated enum LiftRadar {
    static let home = URL(string: "https://liftradar.eu/")!
    /// Older than this, a state is not told; asked again after an hour, or five minutes after a failure (s).
    static let stale = 12 * 3600.0, keep = 3600.0, retry = 300.0

    struct Resort: Sendable, Hashable { var id: String, country: String, at: SportPoint, area: String? }
    struct Lift: Sendable, Hashable {
        var name: String, type: String, status: String
        /// When its report was made.
        var at: Date?
    }
    /// `isRead`: the resort (Davos, Klosters, Engelberg) does not say when it was made: that is when LiftRadar read it.
    struct Report: Sendable { var updated: Date, isRead = false, lifts: [Lift] }

    /// The states of an area's lifts, in its order: open, closed, or not known; when each was told, and the oldest of the reports. `read`: those of
    /// the times that are LiftRadar's.
    struct Status: Sendable, Hashable {
        var open: [Bool?], at: [Date?] = [], updated: Date, read: Set<Date> = []
        func time(_ d: Date) -> Time {
            Time(at: d, isRead: read.contains(d))
        }
        /// When a lift's state was told.
        func time(ofLift i: Int) -> Time {
            time((at.indices.contains(i) ? at[i] : nil) ?? updated)
        }
    }
    /// When a report was made, or only read.
    struct Time: Sendable, Hashable { var at: Date, isRead = false }

    static func isFresh(_ updated: Date, now: Date) -> Bool {
        now.timeIntervalSince(updated) < stale
    }

    /// Until when an answer is kept; nil: the question failed.
    static func keepUntil(_ now: Date, _ updated: [Date]?) -> Date {
        guard let updated else { return now + retry }
        return updated.reduce(now + keep) { min($0, $1 + stale) }
    }

    /// Only LiftRadar's own addresses are asked, whatever its files say.
    static func isOwn(_ url: URL) -> Bool {
        url.scheme == "https" && url.host() == home.host() && url
            .user() == nil && url.port == nil
    }

    /// The page of a resort.
    static func url(_ r: Resort) -> URL {
        home.appending(components: "json", r.country, r.id + ".json")
    }

    // MARK: Its files

    static func resorts(_ data: Data) throws -> [Resort] {
        struct File: Decodable {
            struct R: Decodable {
                struct L: Decodable { var lat: Double, lon: Double }
                var id: String, country: String, location: L, linked_area: String?
            }
            var resorts: [Lossy<R>]
        }
        return try JSONDecoder().decode(File.self, from: data).resorts.compactMap(\.value).map {
            Resort(
                id: $0.id,
                country: $0.country,
                at: SportPoint($0.location.lon, $0.location.lat),
                area: $0.linked_area
            )
        }
    }

    /// The address of a resort's lifts, as its page names it.
    static func details(_ data: Data) throws -> URL? {
        struct File: Decodable { var details: String? }
        return try JSONDecoder().decode(File.self, from: data).details
            .flatMap { URL(string: $0, relativeTo: home)?.absoluteURL }.flatMap { isOwn($0) ? $0 : nil }
    }

    static func report(_ data: Data) throws -> Report? {
        struct File: Decodable {
            struct L: Decodable { var name: String, type: String?, status: String? }
            var updated_at: String?, fetched_at: String?, lifts: [Lossy<L>]?
        }
        let f = try JSONDecoder().decode(File.self, from: data)
        guard let updated = (f.updated_at ?? f.fetched_at).flatMap(date), let lifts = f.lifts else { return nil }
        return Report(
            updated: updated,
            isRead: f.updated_at == nil,
            lifts: lifts.compactMap(\.value).map { Lift(name: $0.name, type: $0.type ?? "", status: $0.status ?? "") }
        )
    }

    /// An entry that is not as expected is left out, not the whole file.
    private struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws {
            value = try? T(from: decoder)
        }
    }

    static func date(_ s: String) -> Date? {
        (try? Date(s, strategy: .iso8601)) ?? (try? Date(
            s,
            strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        ))
    }

    // MARK: Which resort, which lift

    /// The resorts of an area: those LiftRadar links to it, and the Swiss ones within 2 km of it.
    static func resorts(of area: String, _ box: SportBox, in all: [Resort]) -> [Resort] {
        let dLat = 2000 / SportGeo.mPerDeg, dLon = dLat / SportGeo.cosLat((box.south + box.north) / 2)
        let wide = SportBox(box.west - dLon, box.south - dLat, box.east + dLon, box.north + dLat)
        return all.filter { $0.area == area || ($0.country == "ch" && wide.contains($0.at)) }
    }

    /// Words that say what a lift is, not which.
    private static let generic = Set(("bahn lift skilift sessellift sesselbahn gondelbahn gondel seilbahn luftseilbahn pendelbahn standseilbahn kabinenbahn "
            +
            "funicular funi chairlift chair gondola cable car telesiege telecabine teleski telepherique tbar t bar de du la le les des d l und the")
        .split(separator: " ").map(String.init))
    private static let kinds: [String: [String]] = [
        "chairlift": ["chair_lift"], "drag_lift": ["drag_lift", "t-bar", "j-bar", "platter", "rope_tow"],
        "gondola": ["gondola", "mixed_lift"], "cable_car": ["cable_car"], "funicular": ["funicular"],
    ]
    private static let family: [String: String] = [
        "drag_lift": "drag", "t-bar": "drag", "j-bar": "drag", "platter": "drag", "rope_tow": "drag",
        "magic_carpet": "carpet",
        "carpet": "carpet",
        "chair_lift": "air", "chairlift": "air", "gondola": "air", "mixed_lift": "air", "cable_car": "air",
        "funicular": "rail",
    ]
    private static let roman = ["i": "1", "ii": "2", "iii": "3", "iv": "4"]

    /// The words that tell a lift from others: "P1 • Zermatt - Furi (Pendelbahn)" → zermatt, furi.
    static func words(_ name: String) -> Set<String> {
        var s = name.lowercased().decomposedStringWithCompatibilityMapping
        s.unicodeScalars.removeAll { (0x300 ... 0x36f).contains($0.value) }
        if let dot = s.firstIndex(of: "•"),
           (1 ... 5).contains(s.distance(from: s.startIndex, to: dot)) { s = String(s[s.index(after: dot)...]) }
        let words = s.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
            .filter { !generic.contains($0) }
        return Set(words.map { w in
            if isNumber(w) { return String(w.drop { $0 == "0" }).isEmpty ? "0" : String(w.drop { $0 == "0" }) }
            return roman[w] ?? w
        })
    }
    private static func isNumber(_ w: String) -> Bool {
        w.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// How much of two names is the same: 0 … 1.
    private static func alike(_ a: Set<String>,
                              _ b: Set<String>) -> Double
    {
        a.isEmpty && b
            .isEmpty ? 0 : 2 * Double(a.intersection(b).count) / Double(a.count + b.count)
    }

    /// For each of the area's lifts, the one of LiftRadar's with its name; nil: none.
    static func match(_ ours: [SportLift], _ theirs: [Lift]) -> [Int?] {
        struct Pair { var i: Int, j: Int, key: (Double, Double, Double) }
        let their = theirs.map { words($0.name) }
        func numbers(_ w: Set<String>) -> [String] {
            w.filter(isNumber).sorted()
        }
        var pairs: [Pair] = []
        for (i, o) in ours.enumerated() where !o.goesOn {
            guard let name = o.name else { continue }
            let mine = words(name), mn = numbers(mine)
            for (j, w) in their.enumerated() {
                let tn = numbers(w)
                if !mn.isEmpty, !tn.isEmpty, mn != tn { continue }
                let both = Double(mine.intersection(w).count), dice = alike(mine, w)
                let a = family[o.kind], b = family[theirs[j].type]
                guard dice >= 0.6, a == nil || b == nil || a == b else { continue }
                let same = kinds[theirs[j].type]?.contains(o.kind) == true
                pairs.append(Pair(i: i, j: j, key: (both / Double(min(mine.count, w.count)), same ? 1 : 0, dice)))
            }
        }
        var out = [Int?](repeating: nil, count: ours.count), used = Set<Int>()
        for (_, p) in pairs.enumerated()
            .sorted(by: { ($1.element.key.0, $1.element.key.1, $1.element.key.2, $0.offset) < (
                $0.element.key.0,
                $0.element.key.1,
                $0.element.key.2,
                $1.offset
            ) }) where out[p.i] == nil && !used.contains(p.j)
        {
            out[p.i] = p.j
            used.insert(p.j)
        }
        // "Zermatt - Furi (Matterhorn-Express)" is the Matterhorn Express 1, which stands beside the cable car Zermatt - Furi (2 to 4 go on from there).
        for (j, t) in theirs.enumerated() where !used.contains(j) {
            guard let m = t.name.firstMatch(of: #/^(.+?)\s*\(([^)]+)\)/#) else { continue }
            let ends = words(String(m.1)), own = words(String(m.2)), number = numbers(own)
            func isIts(_ o: SportLift) -> Bool {
                guard let name = o.name, !o.goesOn, kinds[t.type]?.contains(o.kind) == true else { return false }
                let mine = words(name)
                return alike(mine, own) >= 0.6 && (number.isEmpty || number == numbers(mine)) && ours.contains { q in
                    q != o && q.name.map { alike(words($0), ends) == 1 } == true && SportGeo
                        .distM(q.bottom, o.bottom) <= SportGeo.reachM && SportGeo.distM(
                            q.top,
                            o.top
                        ) <= SportGeo.reachM
                }
            }
            if let i = ours.indices.first(where: { out[$0] == nil && isIts(ours[$0]) }) {
                out[i] = j
                used.insert(j)
            }
        }
        // A piece that goes on from another is that lift too.
        var again = true
        while again {
            again = false
            for (i, o) in ours.enumerated() where o.goesOn && out[i] == nil {
                if let from = ours.firstIndex(where: { $0.name == o.name && $0.kind == o.kind && $0.top == o.bottom }),
                   let j = out[from]
                {
                    out[i] = j
                    again = true
                }
            }
        }
        return out
    }

    /// The lifts' states from the reports still fresh; nil: none is.
    static func status(_ lifts: [SportLift], _ reports: [Report], now: Date) -> Status? {
        let fresh = reports.filter { isFresh($0.updated, now: now) }
        guard let oldest = fresh.map(\.updated).min() else { return nil }
        let theirs = agreed(fresh.map { report in
            report.lifts.map { lift in
                var lift = lift
                lift.at = report.updated
                return lift
            }
        })
        let match = match(lifts, theirs)
        return Status(
            open: match
                .map { $0.flatMap { theirs[$0].status == "open" ? true : theirs[$0].status == "closed" ? false : nil }
                },
            at: match.map { $0.flatMap { theirs[$0].at } },
            updated: oldest,
            read: Set(fresh.filter(\.isRead).map(\.updated))
        )
    }

    /// The lifts of all reports. Where two resorts tell of the same lift, closed counts: rather a way round than one that ends at a
    /// lift that stands still.
    static func agreed(_ reports: [[Lift]]) -> [Lift] {
        let named = reports.enumerated().flatMap { r, lifts in lifts.map { (
            report: r,
            words: words($0.name),
            family: family[$0.type],
            lift: $0
        ) } }
        let closed = named.filter { $0.lift.status == "closed" && !$0.words.isEmpty }
        return named.map { n in
            guard n.lift.status == "open",
                  let other = closed
                      .first(where: {
                          $0.report != n.report && $0.words == n
                              .words && ($0.family == nil || n.family == nil || $0.family == n.family)
                      }) else { return n.lift }
            var lift = n.lift
            (lift.status, lift.at) = ("closed", other.lift.at)
            return lift
        }
    }

    // MARK: Waits

    private static let peak: [String: Double] = [
        "cable_car": 12, "gondola": 10, "mixed_lift": 10, "funicular": 10, "chair_lift": 7,
        "drag_lift": 4, "t-bar": 4, "j-bar": 4, "platter": 4, "rope_tow": 1, "magic_carpet": 1,
    ]
    private static let day: [(h: Double, share: Double)] = [
        (8.25, 0.3), (9, 0.9), (10, 1), (10.5, 0.8), (11.5, 0.4), (12.5, 0.2), (13.5, 0.5), (14, 0.55), (15, 0.3), (
            16.5,
            0.1
        ),
    ]

    /// About how many minutes you wait at a kind of lift: the usual run of a day, longer at weekends and in the holidays. 0 outside
    /// the opening hours.
    static func wait(_ kind: String, at when: Date) -> Int {
        let c = SwissTime.calendar.dateComponents([.month, .day, .weekday, .hour, .minute], from: when)
        let h = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60, month = c.month ?? 1, dayOfMonth = c.day ?? 1
        guard h >= day[0].h, let k = day.firstIndex(where: { $0.h >= h }) else { return 0 }
        let b = day[k], a = day[max(0, k - 1)]
        let share = b.h == a.h ? b.share : a.share + (b.share - a.share) * (h - a.h) / (b.h - a.h)
        let holidays = month == 2 || (month == 12 && dayOfMonth >= 24) || (month == 1 && dayOfMonth <= 6),
            weekend = c.weekday == 1 || c.weekday == 7
        let m = (peak[kind] ?? 5) * share * (weekend ? 1.6 : 1) * (holidays ? 1.4 : 1)
        return min(25, max(1, Int(m.rounded())))
    }

    /// The waits a way counts (s): the estimate, the usual two minutes at night (none would favour lifts then), and no way up a
    /// lift that is closed.
    static func waits(_ lifts: [SportLift], _ status: Status?, at when: Date) -> [Double] {
        lifts.enumerated().map { i, l in
            if let status, i < status.open.count, status.open[i] == false { return .infinity }
            let m = wait(l.kind, at: when)
            return Double(m == 0 ? 2 : m) * 60
        }
    }

    // MARK: Words

    /// Under a route while the add-on's "Lift busyness" is on.
    static var note: String {
        String(localized: "Lift waits are estimates. Lifts infosnow says are closed are left out.")
    }

    /// "Open · about 6 min wait (estimate)", "Closed", "Outside the usual opening hours"; and where it is from.
    static func line(_ l: SportLift, open: Bool?, updated: Time?, now: Date) -> (text: String, source: String?) {
        let m = wait(l.kind, at: now)
        let detail = l.goesOn ? String(localized: "no second wait: it goes on from the piece below")
            : m > 0 ? String(localized: "about \(m) min wait (estimate)") : open == true ? "" :
            String(localized: "outside the usual opening hours")
        let text = open == false ? String(localized: "Closed") : [open == true ? String(localized: "Open") : "", detail]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let source = open != nil ? updated.map { credit($0, now: now) } : nil
        return (text.prefix(1).uppercased() + text.dropFirst(), source)
    }

    /// "infosnow via LiftRadar · 09:40", or "… · read 09:41".
    static func credit(_ t: Time, now: Date) -> String {
        let at = asOf(t.at, now: now)
        return t.isRead ? String(localized: "infosnow via LiftRadar · read \(at)") : ["infosnow via LiftRadar", at]
            .joined(separator: " · ") // (names only)
    }

    /// "08:12", or "22 Dec, 18:40" when that is not today.
    static func asOf(_ d: Date, now: Date) -> String {
        SwissTime.date(d) == SwissTime.date(now) ? SwissTime.clock(d) : "\(shortDay.string(from: d)), \(SwissTime.clock(d))"
    }
    private static let shortDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_CH")
        f.timeZone = SwissTime.zone
        f.setLocalizedDateFormatFromTemplate("dMMM")
        return f
    }()
}
