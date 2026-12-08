import Foundation

/// Reading a stop sign: where a stop's name is written among the words OCR read, the sign plate around it, and the
/// platform or bay it names. Ports of the web app's src/stopvision.ts (`nameVariants`, `locateName`, `signRegion`) and
/// src/signloc.ts (`parse`).
nonisolated enum SignText {
    /// Lower case, no accents, no punctuation (signloc's `norm`).
    static func norm(_ s: String) -> String {
        var out = ""
        var lastSpace = true
        for scalar in DisplayText.fold(s.replacingOccurrences(of: "|", with: "l")).unicodeScalars {
            let keep = (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || "→←↑↓-–/".unicodeScalars.contains(scalar)
            if keep {
                out.unicodeScalars.append(scalar)
                lastSpace = false
            } else if !lastSpace {
                out.append(" ")
                lastSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a == b { return 0 }
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    static func ratio(_ a: String, _ b: String) -> Double {
        1 - Double(levenshtein(Array(a), Array(b))) / Double(max(a.count, b.count, 1))
    }

    static let generic: Set<String> = ["bahnhof", "station", "gare", "stazione", "post", "dorf", "zentrum", "centre", "centro",
                                       "nord", "sud", "ost", "west", "bhf", "sbb", "cff", "ffs"]

    /// What a sign would show: "Bern, Zytglogge" → "bern zytglogge" and "zytglogge"; "Muri bei Bern" → itself.
    static func nameVariants(_ name: String) -> [String] {
        let parts = name.split(separator: ",").map { norm(String($0)) }.filter { !$0.isEmpty }
        var out = [parts.joined(separator: " ")]
        if parts.count > 1, let last = parts.last, !out.contains(last) { out.append(last) }
        return out.filter { $0.replacingOccurrences(of: " ", with: "").count >= 4 }
    }

    /// A name that proves something: a word of four letters or more that is not "Bahnhof", "Post" …
    static func distinctive(_ v: String) -> Bool {
        v.split(separator: " ").contains { $0.count >= 4 && !generic.contains(String($0)) }
    }

    struct Located {
        var score: Double
        var box: TextBox?
        /// The average height of the words that gave it.
        var height: Double
    }

    /// Where a name is written: the best run of words on one line.
    static func locateName(_ lines: [[SeenText]], variant: String) -> Located {
        let want = variant.replacingOccurrences(of: " ", with: "")
        let k = variant.split(separator: " ").count
        var best = Located(score: 0, box: nil, height: 0)
        for ws in lines {
            let normed = ws.map { norm($0.text).replacingOccurrences(of: " ", with: "") }
            for n in max(1, k - 1)...(k + 1) where n <= ws.count {
                for i in 0...(ws.count - n) {
                    let got = normed[i..<(i + n)].joined()
                    if Double(abs(got.count - want.count)) > Double(want.count) * 0.4 { continue }
                    let sc = ratio(got, want)
                    if sc > best.score {
                        let run = ws[i..<(i + n)]
                        best = Located(score: sc, box: run.dropFirst().reduce(run.first!.box) { $0.union($1.box) },
                                       height: run.map(\.box.h).reduce(0, +) / Double(n))
                    }
                }
            }
        }
        return best
    }

    /// The sign plate around a name: the name and the smaller text right under it (lines, destinations, bay letter).
    static func signRegion(_ words: [SeenText], name: TextBox, height h: Double) -> TextBox {
        var box = name
        let wName = name.w
        for w in words where w.box.h <= h * 0.9 && w.box.y > name.maxY - h * 0.2 && w.box.maxY < name.maxY + 3 * h
            && w.box.maxX > name.x - 0.3 * wName && w.box.x < name.maxX + 0.6 * wName {
            box = box.union(w.box)
        }
        let padX = h * 0.35, padY = h * 0.3
        return TextBox(box.x - padX, box.y - padY, box.w + 2 * padX, box.h + 2 * padY)
    }

    /// A stop whose name was found on a sign.
    struct NameHit {
        var index: Int
        var score: Double
        var variant: String
        var box: TextBox?
        var height: Double
        /// A read, distinctive name: "Recognised", not only "Nearby".
        var recognised: Bool { score >= 0.8 && SignText.distinctive(variant) }
    }

    /// How well each name fits what was read (≥ 0.72), best first.
    static func nameHits(_ lines: [[SeenText]], names: [String], located: Bool = true) -> [NameHit] {
        let tokens = lines.flatMap { $0 }.flatMap { norm($0.text).split(separator: " ").map(String.init) }
        var hits: [NameHit] = []
        for (index, name) in names.enumerated() {
            let vs = nameVariants(name)
            var best: NameHit?
            for v in vs {
                let loc = locateName(lines, variant: v)
                var m = loc.score
                if !distinctive(v) { m *= 0.85 }
                // without a position, "Rathaus" fits dozens of towns: the town has to be on the sign too
                if !located, v != vs[0] {
                    let town = String(vs[0].dropLast(v.count)).trimmingCharacters(in: .whitespaces)
                    m = m * 0.8 + 0.2 * matchIn(tokens, town.isEmpty ? v : town)
                }
                if m > (best?.score ?? 0) { best = NameHit(index: index, score: m, variant: v, box: loc.box, height: loc.height) }
            }
            if let best, best.score >= 0.72 { hits.append(best) }
        }
        return stableSorted(hits) { $0.score > $1.score }
    }

    /// Best fuzzy match of a name among words, comparing runs of about the same length.
    static func matchIn(_ tokens: [String], _ variant: String) -> Double {
        let want = variant.replacingOccurrences(of: " ", with: "")
        let k = variant.split(separator: " ").count
        var best = 0.0
        for n in max(1, k - 1)...(k + 1) where n <= tokens.count {
            for i in 0...(tokens.count - n) {
                let got = tokens[i..<(i + n)].joined()
                if Double(abs(got.count - want.count)) > Double(want.count) * 0.4 { continue }
                best = max(best, ratio(got, want))
            }
        }
        return best
    }

    // MARK: Platforms and bays (signloc parse)

    struct Parse: Equatable {
        var text: String
        var platforms: [String] = []
        var ranges: [ClosedRange<Int>] = []
        var sectors: [String] = []
        var exit = false
        var platformWord = false
        /// A sector sign without words: "7 A".
        var bare = false
    }

    static let platformWords: Set<String> = ["gleis", "gleise", "gl", "voie", "voies", "binario", "binari", "bin", "track", "tracks",
                                             "perron", "quai", "kante", "platform"]
    static let sectorWords: Set<String> = ["sektor", "sektoren", "secteur", "secteurs", "settore", "settori", "sector"]
    static let exitWords: Set<String> = ["ausgang", "ausgange", "sortie", "sorties", "uscita", "uscite", "exit", "zugang", "acces"]

    private static func isLetterAH(_ w: String) -> Bool { w.count == 1 && ("a"..."h").contains(w) }

    /// What a sign says: platforms ("Gleis 7", "Kante B"), ranges ("Gleis 3–18"), sectors, exits.
    static func parse(_ text: String) -> Parse {
        let t = norm(text)
        let words = t.split(separator: " ").map(String.init)
        var out = Parse(text: t)
        for (i, w) in words.enumerated() {
            if platformWords.contains(w) {
                out.platformWord = true
                var j = i + 1
                while j < min(words.count, i + 8) {
                    let x = words[j]
                    if let (a, b, slash) = numberOrPair(x) {
                        if let b, slash { out.platforms += [a, b] }
                        else if let b, let lo = Int(a), let hi = Int(b), lo <= hi { out.ranges.append(lo...hi) }
                        else { out.platforms.append(a) }
                    } else if isLetterAH(x) && w == "kante" {
                        out.platforms.append(x.uppercased())
                    } else if !["und", "et", "e", "and", "-", "–"].contains(x) {
                        break
                    }
                    j += 1
                }
            }
            if sectorWords.contains(w) {
                var j = i + 1
                while j < min(words.count, i + 6) {
                    let x = words[j]
                    if isLetterAH(x) { out.sectors.append(x.uppercased()) }
                    else if x.count == 3, isLetterAH(String(x.first!)), isLetterAH(String(x.last!)), "-–".contains(Array(x)[1]) {
                        let a = x.unicodeScalars.first!.value, b = x.unicodeScalars.last!.value
                        if a <= b { for c in a...b { out.sectors.append(String(UnicodeScalar(c)!).uppercased()) } }
                    } else { break }
                    j += 1
                }
            }
            if exitWords.contains(w) { out.exit = true }
        }
        if !out.platformWord && words.count <= 4 {
            let nums = words.filter { $0.count <= 2 && $0.allSatisfy(\.isASCIIDigit) }
            let lets = words.filter(isLetterAH)
            if nums.count == 1 && !lets.isEmpty {
                out.platforms.append(nums[0])
                out.sectors += lets.map { $0.uppercased() }
                out.bare = true
            }
        }
        // ranges written with spaces: "Gleis 3 - 18"
        if out.ranges.isEmpty, let m = VehicleReader.groups(spacedRange, t), let lo = Int(m[0]), let hi = Int(m[1]), lo <= hi {
            out.ranges.append(lo...hi)
            out.platforms.removeAll { $0 == m[0] || $0 == m[1] }
        }
        var uniquePlatforms: [String] = []
        for p in out.platforms where !uniquePlatforms.contains(p) { uniquePlatforms.append(p) }
        out.platforms = uniquePlatforms
        var uniqueSectors: [String] = []
        for s in out.sectors where !uniqueSectors.contains(s) { uniqueSectors.append(s) }
        out.sectors = uniqueSectors
        return out
    }

    static let spacedRange = try! NSRegularExpression(pattern: "(?:gleis|gleise|voies?|binari?o?|tracks?)\\s+([0-9]{1,2})\\s*[-–]\\s*([0-9]{1,2})")

    /// "7" → ("7", nil, false); "3-18" → ("3", "18", false); "31/32" → ("31", "32", true).
    private static func numberOrPair(_ w: String) -> (String, String?, Bool)? {
        func num(_ s: Substring) -> Bool { (1...2).contains(s.count) && s.allSatisfy(\.isASCIIDigit) }
        if num(Substring(w)) { return (w, nil, false) }
        for sep in ["-", "–", "/"] {
            let parts = w.components(separatedBy: sep)
            if parts.count == 2, num(Substring(parts[0])), num(Substring(parts[1])) { return (parts[0], parts[1], sep == "/") }
        }
        return nil
    }

    /// The platform or bay a sign plate names: a platform word's number or letter, else a lone letter A–H standing on
    /// the plate apart from the name (a bus bay's big letter).
    static func boardingPoint(_ words: [SeenText], in region: TextBox, name: TextBox?) -> String? {
        let inside = words.filter { region.contains(x: $0.box.midX, y: $0.box.midY) && !(name?.contains(x: $0.box.midX, y: $0.box.midY) ?? false) }
        let p = parse(inside.map(\.text).joined(separator: " "))
        if p.platformWord, let first = p.platforms.first { return first }
        let letters = inside.filter { w in
            let n = norm(w.text)
            return n.count == 1 && ("a"..."h").contains(n) && w.text.uppercased() == w.text
        }
        return letters.count == 1 ? letters[0].text.uppercased() : nil
    }
}
