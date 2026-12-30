import Foundation

/// What the router says, in the language of the app. In English it is the web's words exactly (station-route.ts); elsewhere a
/// place reads as on a sign ("Unterführung"), as its article and case would depend on the sentence.
nonisolated extension StationRouter {
    /// The web's word for where a stop is: its platform, pier or bay.
    enum Berth: Sendable {
        case platform, pier, bay
        init(_ mode: String?) {
            switch mode {
            case "train", "cable", "cableway", "rack", "funicular": self = .platform
            case "boat", "ship": self = .pier
            default: self = .bay
            }
        }
        func named(_ ref: String) -> String {
            switch self {
            case .platform: String(localized: "Platform \(ref)")
            case .pier: String(localized: "Pier \(ref)")
            case .bay: String(localized: "Bay \(ref)")
            }
        }
        func stay(_ ref: String) -> String {
            switch self {
            case .platform: String(localized: "Stay on platform \(ref)")
            case .pier: String(localized: "Stay at pier \(ref)")
            case .bay: String(localized: "Stay at bay \(ref)")
            }
        }
    }

    // MARK: - Places

    /// A floor's or a place's name from the data, in the app's language where it is a word ("Underpass") and not a name.
    static func placeName(_ s: String) -> String {
        guard AppText.language != .english else { return s }
        let low = s.trimmingCharacters(in: .whitespaces).lowercased()
        if let n = after("level ", low),
           n
               .wholeMatch(of: #/[+\-−]?\d+/#) !=
               nil
        {
            return String(localized: "Level \(SignedNumber.kept(n, isRightToLeft: AppText.language.isRightToLeft))")
        }
        return word(low.hasPrefix("the ") ? String(low.dropFirst(4)) : low) ?? s
    }

    /// A place as `articled` and the steps name it ("the underpass", "platform 7", "level −3"), in the app's language.
    static func said(_ place: String) -> String {
        guard AppText.language != .english else { return place }
        let parts = place.components(separatedBy: " and ").map { p -> String in
            if let n = after("platform ", p),
               n.allSatisfy({ $0.isNumber || $0 == "/" }) { return String(localized: "platform \(n)") }
            if let n = after("level ", p) {
                return String(localized: "level \(SignedNumber.kept(n, isRightToLeft: AppText.language.isRightToLeft))")
            }
            let bare = after("the ", p) ?? p
            return word(bare.lowercased()) ?? bare
        }
        return parts.dropFirst().reduce(parts[0]) { String(localized: "\($0) and \($1)") }
    }
    private static func after(_ start: String,
                              _ s: String) -> String?
    {
        s.hasPrefix(start) ? String(s.dropFirst(start.count)) : nil
    }

    private static func word(_ s: String) -> String? {
        switch s {
        case "underpass", "subway": String(localized: "Underpass")
        case "main underpass": String(localized: "Main underpass")
        case "east underpass": String(localized: "East underpass")
        case "west underpass": String(localized: "West underpass")
        case "north underpass": String(localized: "North underpass")
        case "south underpass": String(localized: "South underpass")
        case "overpass", "footbridge": String(localized: "Footbridge")
        case "bridge": String(localized: "Bridge")
        case "platform": String(localized: "Platform")
        case "platforms": String(localized: "Platforms")
        case "platform level", "track level": String(localized: "Platform level")
        case "street level", "ground level", "ground floor": String(localized: "Ground floor")
        case "first floor": String(localized: "First floor")
        case "upper level", "upper floor": String(localized: "Upper floor")
        case "lower level", "lower floor": String(localized: "Lower floor")
        case "basement": String(localized: "Basement")
        case "upper deck": String(localized: "Upper deck")
        case "lower deck": String(localized: "Lower deck")
        case "deck": String(localized: "Deck")
        case "mezzanine", "mezzanine level": String(localized: "Mezzanine")
        case "gallery", "gallery level": String(localized: "Gallery")
        case "concourse", "hall", "station hall", "main hall", "concourse level": String(localized: "Station hall")
        case "ticket hall": String(localized: "Ticket hall")
        case "passage", "passageway", "passages": String(localized: "Passage")
        case "tunnel": String(localized: "Tunnel")
        case "shops", "mall", "shopping centre", "shopping level": String(localized: "Shops")
        case "car park", "parking": String(localized: "Car park")
        case "bus station": String(localized: "Bus station")
        case "tram stop": String(localized: "Tram stop")
        case "forecourt", "square", "station square": String(localized: "Station square")
        case "terrace", "terrace level": String(localized: "Terrace")
        case "roof": String(localized: "Roof")
        case "east wing": String(localized: "East wing")
        case "west wing": String(localized: "West wing")
        default: nil
        }
    }

    // MARK: - Steps

    enum Prep: String, Decodable, Sendable { case along, across, through }

    static func sectorText(_ names: [String]) -> String {
        names
            .count == 1 ? String(localized: "sector \(names[0])") :
            String(localized: "sectors \(names[0])–\(names[names.count - 1])")
    }

    /// "through the underpass", "along platform 7 to sector B".
    static func whereText(_ place: (text: String, prep: Prep)?, sectors: [String]?) -> String? {
        let to = sectors.map(sectorText)
        guard let place else {
            return sectors
                .map { s in
                    s
                        .count == 1 ? String(localized: "to sector \(s[0])") :
                        String(localized: "to sectors \(s[0])–\(s[s.count - 1])")
                }
        }
        let p = said(place.text)
        switch (place.prep, to) {
        case (.along, nil): return String(localized: "along \(p)")
        case (.across, nil): return String(localized: "across \(p)")
        case (.through, nil): return String(localized: "through \(p)")
        case (.along, let to?): return String(localized: "along \(p) to \(to)")
        case (.across, let to?): return String(localized: "across \(p) to \(to)")
        case (.through, let to?): return String(localized: "through \(p) to \(to)")
        }
    }

    /// "Turn left and walk 40 m through the underpass". `onward`: after another walk, so straight on is said.
    static func walkText(_ turn: Turn?, onward: Bool, _ d: String, _ place: String?) -> String {
        switch (turn, place) {
        case (.straight, let w?) where onward: String(localized: "Keep straight on for \(d) \(w)")
        case (.straight, nil) where onward: String(localized: "Keep straight on for \(d)")
        case (.left, let w?): String(localized: "Turn left and walk \(d) \(w)")
        case (.left, nil): String(localized: "Turn left and walk \(d)")
        case (.right, let w?): String(localized: "Turn right and walk \(d) \(w)")
        case (.right, nil): String(localized: "Turn right and walk \(d)")
        case (.bearLeft, let w?): String(localized: "Bear left and walk \(d) \(w)")
        case (.bearLeft, nil): String(localized: "Bear left and walk \(d)")
        case (.bearRight, let w?): String(localized: "Bear right and walk \(d) \(w)")
        case (.bearRight, nil): String(localized: "Bear right and walk \(d)")
        case (.around, let w?): String(localized: "Turn around and walk \(d) \(w)")
        case (.around, nil): String(localized: "Turn around and walk \(d)")
        case (_, let w?): String(localized: "Walk \(d) \(w)")
        case (_, nil): String(localized: "Walk \(d)")
        }
    }

    /// "Turn right and take the escalator up to platform 7". `few`: some steps on one floor.
    static func changeText(_ turn: Turn?, _ kind: String, few: Bool, dir: String?, to place: String?) -> String {
        let p = place.map(said), up = dir == "up"
        let act: String = switch (kind, dir == nil, p) {
        case ("stairs", false, _)
            where few: up ? String(localized: "take the steps up") : String(localized: "take the steps down")
        case ("stairs", true, _) where few: String(localized: "take the steps")
        case ("stairs", false, let p?): up ? String(localized: "take the stairs up to \(p)") :
            String(localized: "take the stairs down to \(p)")
        case ("stairs", false, nil): up ? String(localized: "take the stairs up") :
            String(localized: "take the stairs down")
        case ("stairs", true, let p?): String(localized: "take the stairs to \(p)")
        case ("stairs", true, nil): String(localized: "take the stairs")
        case ("escalator", false, let p?): up ? String(localized: "take the escalator up to \(p)") :
            String(localized: "take the escalator down to \(p)")
        case ("escalator", false, nil): up ? String(localized: "take the escalator up") :
            String(localized: "take the escalator down")
        case ("escalator", true, let p?): String(localized: "take the escalator to \(p)")
        case ("escalator", true, nil): String(localized: "take the escalator")
        case ("elevator", false, let p?): up ? String(localized: "take the lift up to \(p)") :
            String(localized: "take the lift down to \(p)")
        case ("elevator", false, nil): up ? String(localized: "take the lift up") :
            String(localized: "take the lift down")
        case ("elevator", true, let p?): String(localized: "take the lift to \(p)")
        case ("elevator", true, nil): String(localized: "take the lift")
        case (_, false, let p?): up ? String(localized: "take the ramp up to \(p)") :
            String(localized: "take the ramp down to \(p)")
        case (_, false, nil): up ? String(localized: "take the ramp up") : String(localized: "take the ramp down")
        case (_, true, let p?): String(localized: "take the ramp to \(p)")
        case (_, true, nil): String(localized: "take the ramp")
        }
        return switch turn {
        case .left: String(localized: "Turn left and \(act)")
        case .right: String(localized: "Turn right and \(act)")
        case .around: String(localized: "Turn around and \(act)")
        default: act.prefix(1).uppercased() + act.dropFirst()
        }
    }

    // MARK: - What is closed, and what the way has all the same

    struct Notice: Decodable {
        let kind: String, items: [String]?, closure: ClosureInfo?

        var localized: String {
            if let closure { return closureSentence(closure) }
            let words: [String] = (items ?? []).map {
                switch $0 {
                case "stairs": String(localized: "stairs")
                case "escalator": String(localized: "an escalator")
                case "steep": String(localized: "a steep slope")
                default: String(localized: "a part marked not suitable for wheelchairs")
                }
            }
            let list = words.dropFirst().reduce(words.first ?? "") { String(localized: "\($0) and \($1)") }
            return switch kind {
            case "incomplete": String(localized: "This route goes as close as it can.")
            case "through": String(localized: "The way out goes through the closed part.")
            case "wheelchair": String(localized: "No wheelchair-accessible way here: this route has \(list).")
            case "stepFree": String(localized: "No step-free way here: this route has \(list).")
            default: String(localized: "No way here without escalators: this route has \(list).")
            }
        }
    }

    /// "8 Dec".
    static func fmtDay(_ s: String?) -> String {
        guard let d = Station3D.Closure.validDay(s), let m = Int(d.dropFirst(5).prefix(2)), let day = Int(d.suffix(2)),
              (1 ... 12).contains(m) else { return "" }
        guard AppText.language == .english else {
            let date = Calendar(identifier: .gregorian).date(from: DateComponents(
                year: Int(d.prefix(4)),
                month: m,
                day: day,
                hour: 12
            ))
            return date?.formatted(.dateTime.day().month(.abbreviated).locale(AppText.locale)) ?? ""
        }
        return "\(day) \(["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][m - 1])"
    }

    static func closureSentence(_ o: ClosureInfo) -> String {
        if let note = o.note?.trimmingCharacters(in: .whitespaces), !note.isEmpty {
            return note.range(of: #"[.!?]$"#, options: .regularExpression) != nil ? note : note + "."
        }
        let part = o.what != "stop" && o.what != "entrance" && o.what != "area", name = o.name.map(placeName)
        var what: String
        switch (o.what, o.kind) {
        case ("stop", _): what = o.ref
            .flatMap { $0.isEmpty ? nil : Berth(o.mode).named($0) } ?? String(localized: "This stop")
        case ("entrance", _): what = name
            .map { String(localized: "The entrance \($0)") } ?? String(localized: "This entrance")
        case ("area", _): what = name ?? o.ref
            .map { String(localized: "Platform \($0)") } ?? String(localized: "Part of the station")
        case (_, "stairs"): what = String(localized: "The stairs")
        case (_, "escalator"): what = String(localized: "The escalator")
        case (_, "elevator"): what = String(localized: "The lift")
        case (_, "ramp"): what = String(localized: "The ramp")
        default: what = name ?? String(localized: "A passage on the way")
        }
        if part, ["stairs", "escalator", "elevator", "ramp"].contains(o.kind) {
            if let name { what += " \(name)" }
            if o.what == "edge" { what = String(localized: "\(what) on the way") }
        }
        let are = o.kind == "stairs" && (o.what == "connector" || o.what == "edge")
        guard let until = o.until.map(fmtDay)
        else { return are ? String(localized: "\(what) are closed.") : String(localized: "\(what) is closed.") }
        return are ? String(localized: "\(what) are closed, reopens on \(until).") :
            String(localized: "\(what) is closed, reopens on \(until).")
    }
}
