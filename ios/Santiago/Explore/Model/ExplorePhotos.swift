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

    private enum Key: String, CodingKey { case file, commons, source, author, licence, licenceURL, focus, tone, line, season, bundled, size }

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
        let name = commons.dropFirst(5).replacingOccurrences(of: " ", with: "_"), there = Self.widths.filter { $0 < self.width ?? .max }
        // (a very long name is another one there)
        guard name.utf8.count <= 160, ["jpg", "jpeg", "png"].contains((name as NSString).pathExtension.lowercased()), let w = there.first(where: { $0 >= width }) ?? there.last else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~()!,")
        guard let path = name.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        // (its folder there is made of the first letters of its name's MD5)
        let folder = Insecure.MD5.hash(data: Data(name.utf8)).prefix(1).map { String(format: "%02x", $0) }.joined()
        return URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/\(folder.prefix(1))/\(folder)/\(path)/\(w)px-\(path)")
    }

    /// It can be shown at once, or nearly.
    func isHere(_ there: Set<String>?) -> Bool { isBundled || there?.contains(file) ?? true }

    var page: URL? { URL(string: source) }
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
        var photo: ExplorePhoto
        /// It shows that very place. Else it stands for what one does there, and is said to.
        var isOfPlace: Bool
        /// The place's own, while this one stands in: `next` is to be loaded, and not even `own` can be had when that is nil.
        var next: ExplorePhoto?, own: ExplorePhoto?

        /// What one will see there, by language: true of the place whatever photo is there just now.
        var line: [String: String]? { (isOfPlace ? photo : own)?.line }
    }

    init(activities: [String: [ExplorePhoto]] = [:], places: [String: [ExplorePhoto]] = [:]) { (self.activities, self.places) = (activities, places) }

    private enum Key: String, CodingKey { case activities, places }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        activities = try c.decodeIfPresent([String: Some].self, forKey: .activities)?.mapValues(\.photos) ?? [:]
        places = try c.decodeIfPresent([String: Some].self, forKey: .places)?.mapValues(\.photos) ?? [:]
    }

    /// One photo, a list, or one for each season ({"winter": …, "summer": …}).
    private struct Some: Decodable {
        var photos: [ExplorePhoto]
        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let one = try? c.decode(ExplorePhoto.self) { photos = [one] }
            else if let list = try? c.decode([ExplorePhoto].self) { photos = list }
            else {
                photos = try c.decode([String: ExplorePhoto].self).sorted { $0.key < $1.key }.map { key, photo in
                    var photo = photo
                    photo.season = photo.season ?? ExplorePhoto.Season(rawValue: key)
                    return photo
                }
            }
        }
    }

    static func read(_ data: Data?) -> ExplorePhotos { data.flatMap { try? JSONDecoder().decode(ExplorePhotos.self, from: $0) } ?? ExplorePhotos() }

    // MARK: Whose they are

    /// A photo by its name, with its author and licence, and the page that says so.
    struct Credit: Identifiable, Hashable, Sendable {
        var title: String, credit: String, page: URL
        var id: URL { page }
    }

    /// All of them, each once, by name.
    var credits: [Credit] {
        var seen = Set<URL>()
        return (activities.values.flatMap(\.self) + places.values.flatMap(\.self)).compactMap { p in
            guard let page = p.page, seen.insert(page).inserted else { return nil }
            let name = p.commons.map { ($0.dropFirst(5) as Substring).replacingOccurrences(of: "_", with: " ") } ?? p.file
            return Credit(title: (name as NSString).deletingPathExtension, credit: p.credit, page: page)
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
        list.filter { $0.season == season } + list.filter { $0.season == nil } + list.filter { $0.season != nil && $0.season != season }
    }

    /// The photo of the very place; nil: there is none.
    /// - Parameter missing: those that could not be loaded
    func ofPlace(_ keys: [String], _ day: Date, missing: Set<String> = []) -> ExplorePhoto? {
        keys.lazy.compactMap { places[$0] }.first.flatMap { Self.sorted($0, Self.season(day)).first { !missing.contains($0.file) } }
    }

    /// A photo for a kind, by the first of these names that has any; `turn` takes another one of the season's. One that is on the screen
    /// already is not taken again while there are others.
    func ofKind(_ kinds: [String], _ day: Date, turn: Int = 0, without used: Set<String> = [], missing: Set<String> = []) -> ExplorePhoto? {
        let season = Self.season(day)
        for kind in kinds {
            guard let all = activities[kind]?.filter({ !missing.contains($0.file) }), !all.isEmpty else { continue }
            let right = all.filter { $0.season == nil || $0.season == season }, pool = right.isEmpty ? all : right, free = pool.filter { !used.contains($0.file) }
            let from = free.isEmpty ? pool : free
            return from[turn % from.count]
        }
        return nil
    }

    /// For a tile whose title stands in an upper corner: of those that can be had, one whose subject is not under it.
    func ofTile(_ kind: String, _ day: Date, isTitleLeft: Bool, without used: Set<String> = [], missing: Set<String> = []) -> ExplorePhoto? {
        let all = (0..<max(1, activities[kind]?.count ?? 1)).compactMap { ofKind([kind], day, turn: $0, without: used, missing: missing) }
        return all.first { isTitleLeft ? $0.focus.x >= 0.45 : $0.focus.x <= 0.55 } ?? all.first
    }

    /// Of everything on the page in turn, each its own as far as there are enough. One that is still being asked about may go again: it has
    /// a photo of its kind until then.
    /// - Parameters:
    ///   - before: the last ones: a photo of a kind stays with its suggestion when others come and go
    ///   - there: those not in the app that are on this device; until it is, a place's own has one of its kind before it. nil: all
    func picks(for list: [Suggestion], now: Date, before: [String: Pick] = [:], without: Set<String> = [], missing: Set<String> = [], there: Set<String>? = nil) -> [String: Pick] {
        let stay = Dictionary(list.compactMap { s in before[s.id].flatMap { $0.isOfPlace || missing.contains($0.photo.file) ? nil : (s.id, $0) } }, uniquingKeysWith: { a, _ in a })
        // (their own first, so that none of them stands for another place at the same time)
        let own = Dictionary(list.compactMap { s in s.isAsked ? nil : ofPlace(s.photoKeys, s.day ?? now, missing: missing).map { (s.id, $0) } }, uniquingKeysWith: { a, _ in a })
        var used = without.union(stay.values.map(\.photo.file)).union(own.values.map(\.file)), out: [String: Pick] = [:]
        for s in list {
            let day = s.day ?? now, own = own[s.id]
            if let own, own.isHere(there) {
                out[s.id] = Pick(photo: own, isOfPlace: true)
            } else if let any = stay[s.id]?.photo ?? ofKind(s.photoKinds, day, without: used, missing: missing) {
                out[s.id] = Pick(photo: any, isOfPlace: false, next: own, own: s.isAsked ? nil : ofPlace(s.photoKeys, day))
            } else if let own {
                out[s.id] = Pick(photo: own, isOfPlace: true)
            }
            if let file = out[s.id]?.photo.file { used.insert(file) }
        }
        return out
    }

    /// For a row of a list: nil where the place has no photo of its own.
    func pick(for r: ExploreRow, of list: ExploreList, _ day: Date, missing: Set<String> = [], there: Set<String>? = nil) -> Pick? {
        let keys = r.photoKeys(list)
        guard let best = ofPlace(keys, day) else { return nil }
        let own = ofPlace(keys, day, missing: missing)
        if let own, own.isHere(there) { return Pick(photo: own, isOfPlace: true) }
        // (always the same one for the same place)
        guard let any = ofKind(r.photoKinds(list), day, turn: r.id.utf8.reduce(0) { $0 + Int($1) }, missing: missing) else { return own.map { Pick(photo: $0, isOfPlace: true) } }
        return Pick(photo: any, isOfPlace: false, next: own, own: best)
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

    /// The kinds whose photos can stand for it, the closest first.
    var photoKinds: [String] {
        switch why {
        case .event: ["event"]
        case .lifts: ["ski"]
        case .trails: ["mtb"]
        case .hike: ["hike"]
        case .visit(let kind, _, _), .check(let kind), .sight(let kind): Self.photoKinds(ofPlace: kind)
        }
    }

    static func photoKinds(ofPlace kind: String) -> [String] {
        switch kind {
        case "aquarium": ["aquarium", "zoo", "trip"]
        case "tower": ["tower", "viewpoint", "trip"]
        case "theme_park": ["theme_park", "trip"]
        default: [kind, "trip"]
        }
    }
}

nonisolated extension ExploreRow {
    func photoKinds(_ list: ExploreList) -> [String] { place.map { Suggestion.photoKinds(ofPlace: $0.kind) } ?? [list.photoKind] }

    func photoKeys(_ list: ExploreList) -> [String] {
        switch list {
        case .ski: ["ski/\(id)"]
        case .mtb: ["mtb/\(id)"]
        case .hikes: id.hasPrefix("s:") ? ["hikes/\(id.dropFirst(2))"] : [] // (one of your own has none)
        case .trips: ["trips/\(id)", "sights/\(id)"]
        }
    }
}
