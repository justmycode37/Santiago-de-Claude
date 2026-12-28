import Foundation

/// Reads a station's signs for where you are (signloc.ts): "Gleis 7 Sektor B" stands on platform 7, "Gleise 1–13 →" near
/// the way there, a passage's or a shop's name at that place.
nonisolated struct SignLocator {
    struct Reading: Hashable {
        var text: String
        var words: [String]
        var platforms: [String] = []
        var ranges: [ClosedRange<Int>] = []
        var sectors: [String] = []
        var exit = false
        var arrows = false
        var platformWord = false
        var bare = false
    }
    struct Observation {
        var kind: String; var label: String; var candidates: [IndoorFilter.Candidate]; var strength: Double
    }
    struct Match {
        var reading: Reading
        var observations: [Observation]
        var explain: String {
            observations.isEmpty ? "Nothing on this sign matches this station" : observations.map(\.label)
                .joined(separator: " · ")
        }
    }

    private struct Place {
        var text: String; var kind: IndoorModel.Landmark
            .Kind; var items: [IndoorModel.Landmark] = []; var groups = Set<String>(); var n = 0
    }
    private struct Sector { var ref: String; var letters: String; var at: IndoorModel.Landmark }
    private let model: IndoorModel
    private var platforms: [String: [IndoorModel.Landmark]] = [:]
    private var sectors: [Sector] = []
    private var places: [Place] = []

    init(_ model: IndoorModel) {
        self.model = model
        var named: [IndoorModel.Landmark] = [], places: [Place] = []
        for l in model.landmarks {
            switch l.kind {
            case .platform: platforms[l.text, default: []].append(l)
            case .sector:
                let p = l.text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                sectors.append(Sector(ref: p[0], letters: p.count > 1 ? p[1] : "", at: l))
            default: if !l.text.isEmpty { named.append(l) }
            }
        }
        var at: [String: Int] = [:]
        for l in named.enumerated().sorted(by: { ($1.element.text.utf16.count, $0.offset) < (
            $0.element.text.utf16.count,
            $1.offset
        ) }).map(\.element) {
            let key = Self.normal(l.text)
            if key.count < 3 || key.allSatisfy(\.isNumber) { continue }
            let i = at[key] ??
                { places.append(Place(text: l.text, kind: l.kind)); at[key] = places.count - 1; return places.count - 1
                }()
            places[i].items.append(l)
            if l.group.map({ places[i].groups.insert($0).inserted }) ?? true { places[i].n += 1 }
        }
        self.places = places
    }

    // MARK: - Reading

    /// Lower case without accents, only letters, digits, arrows and dashes.
    static func normal(_ s: String) -> String {
        var out = ""
        for u in s.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            if (0x300 ... 0x36f).contains(u.value) { continue }
            switch u {
            case "|": out.append("l")
            case "a" ... "z", "0" ... "9", "→", "←", "↑", "↓", "-", "–", "/": out.unicodeScalars.append(u)
            default: if !out.hasSuffix(" ") { out.append(" ") }
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func groups(_ re: String, _ s: String) -> [String?]? {
        guard let m = try? NSRegularExpression(pattern: re).firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
        else { return nil }
        return (0 ..< m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }
    private static func unique<T: Hashable>(_ a: [T]) -> [T] {
        var seen = Set<T>(); return a
            .filter { seen.insert($0).inserted }
    }

    private static let platformWords = "^(?:gleise?|gl|voies?|binario|binari|bin|tracks?|perron|quai|kante|platform)$"
    private static let sectorWords = "^(?:sektor(?:en)?|secteurs?|settor[ei]|sector)$"
    private static let exitWords = "^(?:ausgange?|sorties?|uscit[ae]|exit|zugang|acces)$"

    static func read(_ text: String) -> Reading {
        let t = normal(text), words = t.split(separator: " ").map(String.init)
        var r = Reading(text: t, words: words)
        for (i, w) in words.enumerated() {
            if groups(platformWords, w) != nil {
                r.platformWord = true
                for wj in words[min(i + 1, words.count) ..< min(words.count, i + 8)] {
                    if let m = groups(#"^(\d{1,2})(?:[-–/](\d{1,2}))?$"#, wj), let a = m[1] {
                        if let b = m[2],
                           !wj.contains("/") { if let x = Int(a), let y = Int(b), x <= y { r.ranges.append(x ... y) } }
                        else { r.platforms += m[2].map { [a, $0] } ?? [a] }
                    } else if w == "kante", groups("^[a-h]$", wj) != nil { r.platforms.append(wj.uppercased()) }
                    else if !["und", "et", "e", "and", "-", "–"].contains(wj) { break }
                }
            } else if groups(sectorWords, w) != nil {
                for wj in words[min(i + 1, words.count) ..< min(words.count, i + 6)] {
                    guard let m = groups("^([a-h])(?:[-–]([a-h]))?$", wj),
                          let a = m[1]?.unicodeScalars.first?.value else { break }
                    let b = m[2]?.unicodeScalars.first?.value ?? a
                    if a <=
                        b { r.sectors += (a ... b).compactMap { UnicodeScalar($0).map { String($0).uppercased() } } }
                }
            }
        }
        let nums = words.filter { groups(#"^\d{1,2}$"#, $0) != nil },
            letters = words.filter { groups("^[a-h]$", $0) != nil }
        r.bare = !r.platformWord && words.count <= 4 && nums.count == 1 && !letters.isEmpty
        var spelled: [String] = []
        if r.ranges.isEmpty, let m = groups(
            #"(?:gleis|gleise|voies?|binari?o?|tracks?)\s+(\d{1,2})\s*[-–]\s*(\d{1,2})"#,
            t
        ), let a = m[1].flatMap({ Int($0) }), let b = m[2].flatMap({ Int($0) }) {
            if a <= b { r.ranges.append(a ... b) }
            spelled = [m[1]!, m[2]!]
        }
        r.platforms = unique((r.bare ? r.platforms + [nums[0]] : r.platforms).filter { !spelled.contains($0) })
        r.sectors = unique(r.bare ? r.sectors + letters.map { $0.uppercased() } : r.sectors)
        r.exit = words.contains { groups(exitWords, $0) != nil }
        r.arrows = groups("[→←↑↓]|->|<-", text) != nil
        return r
    }

    private static func distance(_ a: [UInt16], _ b: [UInt16]) -> Int {
        if a == b { return 0 }
        var prev = Array(0 ... b.count)
        for i in a.indices {
            var cur = [i + 1]
            for j in b.indices { cur.append(min(prev[j + 1] + 1, cur[j] + 1, prev[j] + (a[i] == b[j] ? 0 : 1))) }
            prev = cur
        }
        return prev[b.count]
    }

    /// How well a name is on the sign: 1 word for word, from 0.82 with some letters misread, else 0.
    static func score(_ text: String, _ words: [String], _ name: String) -> Double {
        var best = 0.0
        let short = name.replacingOccurrences(of: #"\s*\([^)]*\)\s*"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        for n in unique([name, short].filter { !$0.isEmpty }.map(normal)) {
            if n.count >= 3, " \(text) ".contains(" \(n) ") { return 1 }
            let nw = n.split(separator: " ").count, u = Array(n.utf16)
            if n.count >= 5, nw <= words.count {
                for i in 0 ... (words.count - nw) {
                    let sub = Array(words[i ..< (i + nw)].joined(separator: " ").utf16)
                    best = max(best, 1 - Double(distance(sub, u)) / Double(max(sub.count, u.count, 1)))
                }
            }
        }
        return best >= 0.82 ? best : 0
    }

    // MARK: - Matching

    func match(_ text: String) -> Match {
        let P = Self.read(text)
        var obs: [Observation] = []
        func at(_ l: IndoorModel.Landmark, _ sigma: Double, _ label: String) -> IndoorFilter.Candidate {
            .init(
                x: l.x,
                y: l.y,
                li: l.li,
                sigma: sigma,
                label: label
            )
        }
        let listed = Self.unique(P.platforms + P.ranges.flatMap { $0.map(String.init) }).filter { platforms[$0] != nil }
        if !listed.isEmpty && !(P.arrows || !P.ranges.isEmpty || listed.count > 2) {
            let cands = listed.flatMap { ref -> [IndoorFilter.Candidate] in
                let sec = sectors
                    .filter { s in
                        s.ref == ref && (P.sectors.isEmpty || P.sectors.contains { s.letters.contains($0) })
                    }
                if sec.isEmpty { return platforms[ref]!.map { at($0, 40, "platform \(ref)") } }
                return sec.map { at(
                    $0.at,
                    P.sectors.isEmpty ? 35 : 15,
                    "platform \(ref)" + ($0.letters.isEmpty ? "" : " sector \($0.letters)")
                ) }
            }
            obs.append(.init(
                kind: "platform",
                label: "On platform \(listed.joined(separator: " or "))" +
                    (P.sectors.isEmpty ? "" : ", sector \(P.sectors.joined())"),
                candidates: cands,
                strength: (P.sectors.isEmpty ? 0.75 : 0.9) * (listed.count == 1 ? 1 : 0.7)
            ))
        } else if !listed.isEmpty {
            var cands: [IndoorFilter.Candidate] = []
            for ref in listed {
                for p in platforms[ref]! {
                    for hit in model.near(p.x, p.y, li: p.li, r: 160) {
                        let a = model.ea[hit.e], b = model.eb[hit.e], k = model.ek[hit.e]
                        guard k == .stairs || k == .escalator || k == .elevator, model.li[a] != model.li[b],
                              model.li[a] == p.li || model.li[b] == p.li else { continue }
                        let o = model.li[a] == p.li ? b : a, li = model.li[o]
                        if !cands.contains(where: { $0.li == li && hypot($0.x - model.x[o], $0.y - model.y[o]) < 40 }) {
                            cands.append(.init(
                                x: model.x[o],
                                y: model.y[o],
                                li: li,
                                sigma: 25,
                                label: "way to platform \(ref)"
                            ))
                        }
                    }
                }
            }
            let refs = listed.count > 3 ? "\(listed[0])–\(listed[listed.count - 1])" : listed.joined(separator: ", ")
            if !cands.isEmpty { obs.append(.init(
                kind: "direction",
                label: "Sign to platform\(listed.count > 1 ? "s" : "") \(refs): near the way there",
                candidates: cands,
                strength: 0.35
            )) }
        }
        for p in places {
            let score = Self.score(P.text, P.words, p.text)
            guard score > 0 else { continue }
            let (sigma, base, tag): (Double, Double, String) = switch p.kind {
            case .exit: P.exit ? (60, 0.3, "Sign to exit") : (30, 0.5, "Exit")
            case .passage: (40, 0.55, "Passage")
            default: (25, 0.5, "Shop/service")
            }
            obs.append(.init(
                kind: p.kind.rawValue,
                label: "\(tag) “\(p.text)”" + (p.n > 1 ? " (\(p.n) places)" : ""),
                candidates: p.items.map { at($0, sigma, $0.text) },
                strength: base * score / Double(p.n).squareRoot()
            ))
        }
        obs = obs.enumerated().sorted { ($1.element.strength, $0.offset) < ($0.element.strength, $1.offset) }
            .map(\.element)
        return Match(reading: P, observations: obs)
    }

    static func apply(_ m: Match, to filter: IndoorFilter, t: Double) {
        for o in m.observations { filter.landmark(t: t, o.candidates, strength: o.strength) }
    }
}
