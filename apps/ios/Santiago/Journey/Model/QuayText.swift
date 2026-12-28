import Foundation

/// A boarding point in words: "Platform 7 (A–D)", "Bay B", "Pier 2" (apps/web/src/app/live-vehicles.ts `platformWord`,
/// `platformOf`, `splitPlatform`, `levelShort`). The engine knows the exact platform or stop edge of a ride; where it
/// only knows the stop, nothing is made up.
nonisolated enum QuayText {
    /// A line's boarding points: trains and cable cars have platforms, boats piers, the rest bays.
    enum Kind: String, Codable, Sendable {
        case platform, bay, pier

        init(_ mode: LineMode) {
            self = mode == .train || mode == .cable ? .platform : mode == .boat ? .pier : .bay
        }
        init(_ line: ShownLine) {
            self.init(line.mode)
        }
        /// The boarding points of a stop, whatever leaves there: bays where nothing but buses and trams stop and piers where nothing but
        /// boats do, as the timetable calls them; platforms at every other stop, and where a mode is not known (nil).
        init(stopOf modes: Set<LineMode?>) {
            self = modes == [.boat] ? .pier : !modes.isEmpty && modes.isSubset(of: [
                .bus,
                .tram
            ]) ? .bay : .platform
        }

        var word: String {
            switch self {
            case .platform: return String(localized: "Platform")
            case .bay: return String(localized: "Bay")
            case .pier: return String(localized: "Pier")
            }
        }
        /// "Pl.", where there is little room.
        var short: String { self == .platform ? String(localized: "Pl.") : word }
        var sameChange: String {
            switch self {
            case .platform: return String(localized: "Change at the same platform")
            case .bay: return String(localized: "Change at the same bay")
            case .pier: return String(localized: "Change at the same pier")
            }
        }
        func nowLeaves(_ line: String, from label: String) -> String {
            switch self {
            case .platform: return String(localized: "\(line) now leaves from platform \(label).")
            case .bay: return String(localized: "\(line) now leaves from bay \(label).")
            case .pier: return String(localized: "\(line) now leaves from pier \(label).")
            }
        }
    }
    static func noun(for line: ShownLine) -> String {
        Kind(line).word
    }

    /// The platform a ride stops at today ("7", "7AB", "H"); nil at a stop without one.
    static func label(_ stop: Kante_V1_StopCall) -> String? {
        guard stop.edgeLabel != nil else { return nil }
        let l = stop.quay.label + (stop.quay.hasSectors ? stop.quay.sectors : "")
        return l.isEmpty ? nil : l
    }

    /// "7A-D" → ("7", "A–D"); "H" → ("H", "").
    static func split(_ p: String) -> (num: String, sectors: String) {
        let scalars = Array(p)
        var i = 0
        while i < scalars.count, scalars[i].isNumber { i += 1 }
        guard i > 0, i < scalars.count else { return (p, "") }
        var rest = String(scalars[i...]).uppercased().replacingOccurrences(of: " ", with: "")
        guard rest.allSatisfy({ $0.isLetter || $0 == "-" }), !rest.isEmpty else { return (p, "") }
        rest = rest.replacingOccurrences(of: "-", with: "–")
        if !rest.contains("–"), rest.count > 1 { rest = "\(rest.first!)–\(rest.last!)" }
        return (String(scalars[..<i]), rest)
    }

    /// "−1", "2": a floor.
    static func level(_ l: Float, isRightToLeft: Bool = AppText.language.isRightToLeft) -> String {
        let n = Int(l.rounded())
        return SignedNumber.kept(n < 0 ? "−\(-n)" : String(n), isRightToLeft: isRightToLeft)
    }

    /// "Platform 7", "Bay B": where a ride is boarded; nil where the engine only knows the stop.
    static func title(_ stop: Kante_V1_StopCall, line: ShownLine) -> String? {
        guard let p = label(stop) else { return nil }
        let (num, sectors) = split(p)
        return "\(noun(for: line)) \(num)\(sectors.isEmpty ? "" : " · \(String(localized: "sectors \(sectors)"))")"
    }

    /// The rest of what is known of the point: its floor (when not street level) and the side of the street.
    static func detail(_ stop: Kante_V1_StopCall) -> String? {
        var parts: [String] = []
        if stop.quay.hasLevel,
           stop.quay.level != 0 { parts.append(String(localized: "floor \(level(stop.quay.level))")) }
        if !stop.quay.side.text.isEmpty, stop.quay.noun != .track { parts.append(stop.quay.side.text) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Set where the platform has changed since the timetable ("7"); another sector of the same platform is no change.
    static func changedFrom(_ stop: Kante_V1_StopCall) -> String? {
        stop.hasPlannedLabel && !stop.plannedLabel.isEmpty && key(stop.plannedLabel) != key(stop.quay.label) ? stop
            .plannedLabel : nil
    }

    /// What makes two platform names the same one: "Gleis 7", "7" and "7A" → "7"; "Kante H" → "H" (`platformKey`).
    static func key(_ label: String) -> String {
        let bare = label.uppercased().replacing(#/^(?:GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/#, with: "")
            .trimmingCharacters(in: .whitespaces)
        let digits = bare.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? bare.filter { $0.isASCII && ($0.isLetter || $0.isNumber) } : String(digits)
    }
}

/// The stops that belong to a station with a 3D model (stations3d/index.js of the web app, as
/// journey-station3d.json): the journey's "3D station" button is shown only for these.
nonisolated enum StationModels {
    /// UIC number → the model's key ("8507000" → "bern").
    static let bundled: [String: String] = {
        guard let url = Bundle.main.url(forResource: "journey-station3d", withExtension: "json")
            ?? Bundle.main.url(forResource: "journey-station3d", withExtension: "json", subdirectory: "Data/Journey"),
            let data = try? Data(contentsOf: url),
            let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return map
    }()

    /// The model of the station a call is at (its UIC number is the key of the 3D station screen), nil without one.
    static func model(for stop: Kante_V1_StopCall, in index: [String: String] = bundled) -> String? {
        index[stop.uic]
    }
}

nonisolated extension JourneyNotes {
    /// The seconds to spare at the change a walk of the journey belongs to (the time between getting off and the next
    /// departure, less the walks between), or nil where it is not between two rides. For a ride's index: the change
    /// just before it.
    static func spare(atPart index: Int, in j: Journey) -> Int? {
        guard j.parts.indices.contains(index) else { return nil }
        // a ride's own index stands for the gap before it: the ride before it, and no walk between
        var before = j.parts[index].ride != nil ? index - 1 : index
        while before >= 0, j.parts[before].ride == nil { before -= 1 }
        var after = index
        while after < j.parts.count, j.parts[after].ride == nil { after += 1 }
        guard before >= 0, after < j.parts.count, let a = j.parts[before].ride?.to.expectedArr,
              let d = j.parts[after].ride?.from.expectedDep else { return nil }
        let walk = j.parts[(before + 1) ..< after].compactMap(\.walk).reduce(0) { $0 + Int($1.durationS) }
        return Int(d) - Int(a) - walk
    }
}

/// Where a ride is boarded or left, as the sheet shows it (`quayOf` of apps/web/src/app/sheet.ts).
nonisolated struct QuayInfo: Hashable, Sendable {
    /// "7", "H"; "" where the engine only knows the stop.
    var label: String
    /// "A–D".
    var sectors: String
    var kind: QuayText.Kind
    /// "Platform", "Bay", "Pier"; short: "Pl.".
    var word: String { kind.word }
    var short: String { kind.short }
    var edge: PlatformPoint.Edge?
    /// The direction the vehicle leaves in, degrees.
    var travel: Double?
    /// The platform of the timetable, where it is another one today.
    var planned: String?
    var station: String

    init(_ ride: JourneyRide, arrival: Bool) {
        let stop = arrival ? ride.to : ride.from, at = ride.platform(at: arrival ? ride.stops.count - 1 : 0)
        let own = stop.quay.hasSectors ? stop.quay.sectors : "", parsed = QuayText.split(stop.quay.label + own)
        let num = !own.isEmpty && parsed.sectors.isEmpty ? stop.quay.label : parsed.num
        label = num.isEmpty ? at.edge?.ref ?? "" : num
        sectors = parsed.sectors.isEmpty ? own : parsed.sectors
        kind = QuayText.Kind(ride.line)
        edge = at.edge
        travel = at.travel
        let plan = stop.hasPlannedLabel ? QuayText.split(stop.plannedLabel).num : ""
        planned = !plan.isEmpty && plan != num ? plan : nil
        station = stop.stopName
    }

    /// "Platform 7"; nil without a label.
    var title: String? { label.isEmpty ? nil : "\(word) \(label)" }
    var spoken: String? { title.map { planned == nil ? $0 : String(localized: "\($0), changed from \(planned!)") } }
    /// "Leaves towards the north-east".
    var leavesTowards: String? {
        guard let travel else { return nil }
        switch Int((LiveGeo.norm(travel) / 45).rounded()) % 8 {
        case 0: return String(localized: "Leaves towards the north")
        case 1: return String(localized: "Leaves towards the north-east")
        case 2: return String(localized: "Leaves towards the east")
        case 3: return String(localized: "Leaves towards the south-east")
        case 4: return String(localized: "Leaves towards the south")
        case 5: return String(localized: "Leaves towards the south-west")
        case 6: return String(localized: "Leaves towards the west")
        default: return String(localized: "Leaves towards the north-west")
        }
    }
}
