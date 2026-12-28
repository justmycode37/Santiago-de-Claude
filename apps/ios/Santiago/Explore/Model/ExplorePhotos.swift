import CryptoKit
import Foundation

/// A photo of Explore, as `Resources/Data/Explore/photos.json` has it.
nonisolated struct ExplorePhoto: Decodable, Hashable, Sendable {
    enum Season: String, Decodable, Sendable { case winter, summer }

    /// In the app (`isBundled`), else its name on this device once it is loaded.
    var file: String
    /// "File:Stockhorn.jpg" on Wikimedia Commons; nil: from elsewhere, and in the app.
    var commons: String?
    /// The page that says whose it is.
    var source: String
    var author: String
    var licence: String
    var licenceURL: String?
    /// What every crop keeps in sight, 0…1 from the upper left.
    var focus: CGPoint
    /// Its average colour, "#5A7F9C": there until the photo is.
    var tone: String
    /// What one will see there, by language.
    var line: [String: String]
    var season: Season?
    var isBundled: Bool
    /// How wide it is on Commons: a larger one cannot be had there.
    var width: Int?

    private enum Key: String,
        CodingKey { case file, commons, source, author, licence, licenceURL, focus, tone, line, season, bundled, size }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        file = try c.decode(String.self, forKey: .file)
        commons = try c.decodeIfPresent(String.self, forKey: .commons)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        licence = try c.decodeIfPresent(String.self, forKey: .licence) ?? ""
        licenceURL = try c.decodeIfPresent(String.self, forKey: .licenceURL)
        let f = try c.decodeIfPresent([Double].self, forKey: .focus) ?? []
        focus = f.count == 2 ? CGPoint(x: f[0], y: f[1]) : CGPoint(x: 0.5, y: 0.5)
        tone = try c.decodeIfPresent(String.self, forKey: .tone) ?? "#6B7780"
        line = try c.decodeIfPresent([String: String].self, forKey: .line) ?? [:]
        season = try c.decodeIfPresent(Season.self, forKey: .season)
        isBundled = try c.decodeIfPresent(Bool.self, forKey: .bundled) ?? false
        width = try c.decodeIfPresent([Int].self, forKey: .size)?.first
    }

    /// The widths Wikimedia keeps ready.
    static let widths = [500, 960, 1280, 1920]

    /// Where to load it, at least so many pixels wide where there is a width like that: the address of the small picture as the API of Commons
    /// gives it. nil: only in the app, or not a file whose small pictures are named that way.
    func address(width: Int) -> URL? {
        guard let commons, commons.hasPrefix("File:") else { return nil }
        let name = commons.dropFirst(5).replacingOccurrences(of: " ", with: "_"),
            there = Self.widths.filter { $0 < self.width ?? .max }
        // (a very long name is another one there)
        guard name.utf8.count <= 160, ["jpg", "jpeg", "png"].contains((name as NSString).pathExtension.lowercased()),
              let w = there.first(where: { $0 >= width }) ?? there.last else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~()!,")
        guard let path = name.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        // (its folder there is made of the first letters of its name's MD5)
        let folder = Insecure.MD5.hash(data: Data(name.utf8)).prefix(1).map { String(format: "%02x", $0) }.joined()
        return URL(
            string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/\(folder.prefix(1))/\(folder)/\(path)/\(w)px-\(path)"
        )
    }

    /// Where a photo may come from, also when Wikimedia sends us on.
    static func isWikimedia(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return host == "wikimedia.org" || host.hasSuffix(".wikimedia.org")
    }

    /// It can be shown at once, or nearly.
    func isHere(_ there: Set<String>?) -> Bool {
        isBundled || there?.contains(file) ?? true
    }

    var page: URL? { URL(string: source).flatMap { $0.scheme == "https" ? $0 : nil } }
    /// It says whose it is, and where that can be read. (Without that none may be shown.)
    var isNamed: Bool { !author.isEmpty && !licence.isEmpty && page != nil }
    /// "Zach Dischner, CC BY 2.0"
    var credit: String { [author, licence].filter { !$0.isEmpty }.joined(separator: ", ") }
}

/// Which photo a suggestion, a row and an activity has.
nonisolated struct ExplorePhotos: Decodable, Sendable {
    /// By kind: "ski", "hike", "museum" …
    var activities: [String: [ExplorePhoto]] = [:]
    /// By file and id of the data: "ski/murren-schilthorn", "sights/isos/1".
    var places: [String: [ExplorePhoto]] = [:]

    struct Pick: Hashable, Sendable {
        /// nil: the place's own is not here yet, or cannot be had; its card is plain until then.
        var photo: ExplorePhoto?
        /// It shows that very place.
        var isOfPlace: Bool
        /// The place's own, to be loaded.
        var next: ExplorePhoto?
        /// The place's own, whether it can be had or not: a plain card has its tone.
        var own: ExplorePhoto?

        /// It stands for what one does there, somebody on skis for a ski area, and is said to.
        var isExample: Bool { photo != nil && !isOfPlace }
        /// What one will see there, by language: said only over the photo that shows it.
        var line: [String: String]? { isOfPlace ? photo?.line : nil }
        var tone: ExplorePhoto? { photo ?? own }
    }

    init(activities: [String: [ExplorePhoto]] = [:], places: [String: [ExplorePhoto]] = [:]) {
        (
            self.activities,
            self.places
        ) = (activities, places)
    }

    private enum Key: String, CodingKey { case activities, places }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        activities = try c.decodeIfPresent([String: Some].self, forKey: .activities)?.mapValues(\.photos)
            .filter { !$0.value.isEmpty } ?? [:]
        places = try c.decodeIfPresent([String: Some].self, forKey: .places)?.mapValues(\.photos)
            .filter { !$0.value.isEmpty } ?? [:]
    }

    /// One photo, a list, or one for each season ({"winter": …, "summer": …}). One that cannot be read, or does not say whose it is, is left
    /// out, and only that one.
    private struct Some: Decodable {
        private struct One: Decodable {
            var photo: ExplorePhoto?
            init(from decoder: any Decoder) throws {
                photo = (try? ExplorePhoto(from: decoder)).flatMap { $0.isNamed ? $0 : nil }
            }
        }

        var photos: [ExplorePhoto]
        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let one = try? c.decode(ExplorePhoto.self) { photos = one.isNamed ? [one] : [] }
            else if let list = try? c.decode([One].self) { photos = list.compactMap(\.photo) }
            else {
                photos = ((try? c.decode([String: One].self)) ?? [:]).sorted { $0.key < $1.key }
                    .compactMap { key, one in
                        var photo = one.photo
                        if let season = ExplorePhoto.Season(rawValue: key),
                           photo?.season == nil { photo?.season = season }
                        return photo
                    }
            }
        }
    }

    static func read(_ data: Data?) -> ExplorePhotos {
        data.flatMap { try? JSONDecoder().decode(
            ExplorePhotos.self,
            from: $0
        ) } ?? ExplorePhotos()
    }

    // MARK: Whose they are

    /// A photo by its name, with its author and licence, and the page that says so.
    struct Credit: Identifiable, Hashable, Sendable {
        var title: String, author: String, licence: String, page: URL
        /// What the licence says.
        var terms: URL?
        var id: URL { page }
    }

    /// All of them, each once, by name.
    var credits: [Credit] {
        var seen = Set<URL>()
        return (activities.values.flatMap(\.self) + places.values.flatMap(\.self)).compactMap { p in
            guard let page = p.page, seen.insert(page).inserted else { return nil }
            let name = p.commons.map { ($0.dropFirst(5) as Substring).replacingOccurrences(of: "_", with: " ") } ?? p
                .file
            return Credit(
                title: (name as NSString).deletingPathExtension,
                author: p.author,
                licence: p.licence,
                page: page,
                terms: p.licenceURL.flatMap(URL.init)
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    // MARK: The choice

    /// Snow lies in the mountains from December to April; a green meadow then would promise what is not there.
    static func season(_ day: Date) -> ExplorePhoto.Season {
        [12, 1, 2, 3, 4].contains(SwissTime.calendar.component(.month, from: day)) ? .winter : .summer
    }

    /// Those of the season first, then those that say none, the other season's last.
    private static func sorted(_ list: [ExplorePhoto], _ season: ExplorePhoto.Season) -> [ExplorePhoto] {
        list.filter { $0.season == season } + list.filter { $0.season == nil } + list
            .filter { $0.season != nil && $0.season != season }
    }

    /// The photo of the very place; nil: there is none.
    /// - Parameters:
    ///   - isSeasonal: one of the other season is none (a hike, a viewpoint: the meadow would be promised in the snow)
    ///   - missing: those that could not be loaded
    ///   - doubtful: those that could not the last time: only where there is no other
    func ofPlace(
        _ keys: [String],
        _ day: Date,
        isSeasonal: Bool = false,
        missing: Set<String> = [],
        doubtful: Set<String> = []
    ) -> ExplorePhoto? {
        let all = allOfPlace(keys, day, isSeasonal: isSeasonal, missing: missing)
        return all.first { !doubtful.contains($0.file) } ?? all.first
    }

    /// The best first.
    private func allOfPlace(_ keys: [String], _ day: Date, isSeasonal: Bool, missing: Set<String>) -> [ExplorePhoto] {
        let season = Self.season(day)
        return Self.sorted(keys.lazy.compactMap { places[$0] }.first ?? [], season)
            .filter { !missing.contains($0.file) && (!isSeasonal || $0.season == nil || $0.season == season) }
    }

    /// The suggestions of these places that have a photo of their own to be had on that day. (What one does somewhere always has one: an example.)
    /// - Parameter isOnline: photos can be loaded: not in Low Data Mode either
    func pictured(_ trips: [ExploreData.Trip], _ day: Date, shelf: PhotoShelf, isOnline: Bool) -> Set<String> {
        Set(trips.filter { t in
            allOfPlace(
                ["trips/\(t.id)", "sights/\(t.id)"],
                day,
                isSeasonal: t.kind == "viewpoint",
                missing: shelf.missing
            ).contains { shelf.canBeHad($0, isOnline: isOnline) }
        }.map { "trip:\($0.id)" })
    }

    /// Everything that has a photo of its very own to be had on that day, not only an example, by suggestion.
    func own(_ trips: [ExploreData.Trip], _ day: Date, shelf: PhotoShelf, isOnline: Bool) -> Set<String> {
        var own = pictured(trips, day, shelf: shelf, isOnline: isOnline)
        let files: [Substring: Suggestion.Kind] = ["ski": .ski, "mtb": .bike, "hikes": .hike]
        for key in places.keys {
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, let kind = files[parts[0]] else { continue }
            if allOfPlace([key], day, isSeasonal: kind == .hike, missing: shelf.missing)
                .contains(where: { shelf.canBeHad(
                    $0,
                    isOnline: isOnline
                ) }) { own.insert("\(kind.rawValue):\(parts[1])") }
        }
        return own
    }

    /// A photo for a kind, by the first of these names that has any; `turn` takes another one of the season's. One that is on the screen
    /// already is not taken again while there are others.
    func ofKind(_ kinds: [String], _ day: Date, turn: Int = 0, without used: Set<String> = [],
                missing: Set<String> = []) -> ExplorePhoto?
    {
        let season = Self.season(day)
        for kind in kinds {
            guard let all = activities[kind]?.filter({ !missing.contains($0.file) }), !all.isEmpty else { continue }
            let right = all.filter { $0.season == nil || $0.season == season }, pool = right.isEmpty ? all : right,
                free = pool.filter { !used.contains($0.file) }
            let from = free.isEmpty ? pool : free
            return from[turn % from.count]
        }
        return nil
    }

    /// For a tile whose title stands in an upper corner: of those that can be had, one whose subject is not under it.
    func ofTile(
        _ kind: String,
        _ day: Date,
        isTitleLeft: Bool,
        without used: Set<String> = [],
        missing: Set<String> = []
    ) -> ExplorePhoto? {
        let all = (0 ..< max(1, activities[kind]?.count ?? 1)).compactMap { ofKind(
            [kind],
            day,
            turn: $0,
            without: used,
            missing: missing
        ) }
        return all.first { isTitleLeft ? $0.focus.x >= 0.45 : $0.focus.x <= 0.55 } ?? all.first
    }

    /// Of everything on the page in turn, each its own as far as there are enough. A named place never has the photo of another one: without its own it
    /// has none. Only what one does there can be shown by an example (`photoKinds`). One that is still being asked about may go again: it has
    /// no photo of its own until then.
    /// - Parameters:
    ///   - before: the last ones: an example stays with its suggestion when others come and go
    ///   - there: those not in the app that are on this device; until it is, a place's own is only `next`. nil: all
    func picks(
        for list: [Suggestion],
        now: Date,
        before: [String: Pick] = [:],
        without: Set<String> = [],
        missing: Set<String> = [],
        doubtful: Set<String> = [],
        there: Set<String>? = nil
    ) -> [String: Pick] {
        func own(_ s: Suggestion, _ missing: Set<String>) -> ExplorePhoto? {
            s.isAsked ? nil : ofPlace(
                s.photoKeys,
                s.day ?? now,
                isSeasonal: s.isSeasonal,
                missing: missing,
                doubtful: doubtful
            )
        }
        let stay = Dictionary(
            list
                .compactMap { s in before[s.id].flatMap { p in
                    p.isOfPlace ? nil : p.photo.flatMap { missing.contains($0.file) ? nil : (
                        s.id,
                        $0
                    ) }
                } },
            uniquingKeysWith: { a, _ in a }
        )
        // (their own first, so that none of them stands for another place at the same time)
        let owns = Dictionary(
            list.compactMap { s in own(s, missing).map { (s.id, $0) } },
            uniquingKeysWith: { a, _ in a }
        )
        var used = without.union(stay.values.map(\.file)).union(owns.values.map(\.file)), out: [String: Pick] = [:]
        for s in list {
            let mine = owns[s.id]
            if let mine, mine.isHere(there) {
                out[s.id] = Pick(photo: mine, isOfPlace: true)
            } else {
                let any = stay[s.id] ?? ofKind(s.photoKinds, s.day ?? now, without: used, missing: missing), best = own(
                    s,
                    []
                )
                if any != nil || best != nil { out[s.id] = Pick(photo: any, isOfPlace: false, next: mine, own: best) }
            }
            if let file = out[s.id]?.photo?.file { used.insert(file) }
        }
        return out
    }

    /// For a row of a list: nil where the place has no photo of its own.
    func pick(for r: ExploreRow, of list: ExploreList, _ day: Date, missing: Set<String> = [],
              there: Set<String>? = nil) -> Pick?
    {
        let keys = r.photoKeys(list), isSeasonal = r.isSeasonal(list)
        guard let best = ofPlace(keys, day, isSeasonal: isSeasonal) else { return nil }
        let own = ofPlace(keys, day, isSeasonal: isSeasonal, missing: missing)
        if let own, own.isHere(there) { return Pick(photo: own, isOfPlace: true) }
        // (always the same one for the same place)
        return Pick(
            photo: ofKind(r.photoKinds(list), day, turn: r.id.utf8.reduce(0) { $0 + Int($1) }, missing: missing),
            isOfPlace: false,
            next: own,
            own: best
        )
    }
}

nonisolated extension Suggestion {
    /// Where a photo of it would stand in `ExplorePhotos.places`.
    var photoKeys: [String] {
        switch kind {
        case .event: []
        case .ski: ["ski/\(key)"]
        case .bike: ["mtb/\(key)"]
        case .hike: ["hikes/\(key)"]
        case .trip: ["trips/\(key)", "sights/\(key)"]
        }
    }

    /// What one does there: somebody at it can stand for it, said to be an example. Nothing stands for a town, a castle or a museum.
    var photoKinds: [String] {
        switch kind {
        case .event: ["event"]
        case .ski: ["ski"]
        case .bike: ["mtb"]
        case .hike: ["hike"]
        case .trip: []
        }
    }

    /// Its photo has to be of the season.
    var isSeasonal: Bool {
        switch why {
        case .hike: true
        case .visit(let kind, _, _), .check(let kind), .sight(let kind): kind == "viewpoint"
        default: false
        }
    }
}

nonisolated extension ExploreRow {
    func photoKinds(_ list: ExploreList) -> [String] {
        list == .trips ? [] : [list.photoKind]
    }
    func isSeasonal(_ list: ExploreList) -> Bool {
        list == .hikes || place?.kind == "viewpoint"
    }

    func photoKeys(_ list: ExploreList) -> [String] {
        switch list {
        case .ski, .skiDay: ["ski/\(id)"]
        case .mtb: ["mtb/\(id)"]
        case .hikes: id.hasPrefix("s:") ? ["hikes/\(id.dropFirst(2))"] : [] // (one of your own has none)
        case .trips: ["trips/\(id)", "sights/\(id)"]
        }
    }
}
