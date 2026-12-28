import Foundation

/// A piece of text's place in a picture, in the picture's pixels.
nonisolated struct PixelBox: Hashable, Sendable {
    var x0: Double, y0: Double, x1: Double, y1: Double

    var width: Double { x1 - x0 }
    var height: Double { y1 - y0 }
    func union(_ b: PixelBox) -> PixelBox {
        PixelBox(
            x0: min(x0, b.x0),
            y0: min(y0, b.y0),
            x1: max(x1, b.x1),
            y1: max(y1, b.y1)
        )
    }
    func contains(_ b: PixelBox) -> Bool {
        b.x0 >= x0 && b.x1 <= x1 && b.y0 >= y0 && b.y1 <= y1
    }
    /// As shares of a picture's size.
    func normalized(_ w: Double, _ h: Double) -> TextBox {
        TextBox(x0 / w, y0 / h, width / w, height / h)
    }
}

/// A word as it stands on a sign.
nonisolated struct SignWord: Hashable, Sendable {
    var text: String
    /// Its comparable letters and digits, and the parts they came in ("Au-Höhe" → "auhohe", ["au", "hohe"]).
    var letters: String
    var tokens: [String]
    var box: PixelBox
    var height: Double
    var line: Int
    /// 0–100.
    var confidence: Double
}

/// What was read on a picture as words with their places (apps/web/src/stopvision.ts `layoutOf`).
nonisolated struct SignLayout: Sendable {
    var words: [SignWord]
    var lines: [[SignWord]]
    /// The typical and the largest text, by the words read with confidence.
    var medianHeight: Double
    var maxHeight: Double
    var confident: Int
    /// The lines as they were read, in reading order.
    var text: String

    /// `found`: lines with boxes as shares of the part read; `region`: that part in the picture's pixels.
    init(_ found: [SeenText], region r: PixelBox) {
        let sorted = stableSorted(found) { a, b in
            abs(a.box.y - b.box.y) < min(a.box.h, b.box.h) / 2 ? a.box.x < b.box.x : a.box.y < b.box.y
        }
        var lines: [[SignWord]] = []
        for (li, l) in sorted.enumerated() {
            let length = Double(l.text.count), x0 = r.x0 + l.box.x * r.width, y0 = r.y0 + l.box.y * r.height
            let lw = l.box.w * r.width, h = l.box.h * r.height
            var row: [SignWord] = [], at = 0
            for part in l.text.split(separator: " ", omittingEmptySubsequences: false) {
                defer { at += part.count + 1 }
                let toks = SignText.norm(String(part)).split(separator: " ").map(String.init), n = toks.joined()
                guard !n.isEmpty else { continue }
                row.append(SignWord(text: String(part), letters: n, tokens: toks,
                                    box: PixelBox(
                                        x0: x0 + lw * Double(at) / length,
                                        y0: y0,
                                        x1: x0 + lw * Double(at + part.count) / length,
                                        y1: y0 + h
                                    ),
                                    height: h, line: li + 1, confidence: l.score * 100))
            }
            if !row.isEmpty { lines.append(row) }
        }
        self.lines = lines
        words = lines.flatMap { $0 }
        let hs = words.filter { $0.letters.count >= 3 && $0.confidence >= 50 }.map(\.height).sorted()
        medianHeight = hs.isEmpty ? 0 : hs[hs.count >> 1]
        maxHeight = hs.last ?? 0
        confident = hs.count
        text = sorted.map(\.text).joined(separator: "\n")
    }
}

/// Reading a stop sign: where a stop's name is written among the words read, the sign plate around it (apps/web/src/stopvision.ts), and the
/// platform or bay it names (apps/web/src/signloc.ts `parse`).
nonisolated enum SignText {
    /// Lower case, no accents, only letters and digits: "Zürich, Schützengasse" → "zurich schutzengasse".
    static func norm(_ s: String?) -> String {
        fold(s) { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
    }

    private static func fold(_ s: String?, keep: (Unicode.Scalar) -> Bool) -> String {
        guard let s else { return "" }
        var out = String.UnicodeScalarView(), gap = false
        for scalar in s.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
            where !(0x300 ... 0x36F).contains(scalar.value)
        {
            if keep(scalar) {
                if gap, !out.isEmpty { out.append(" ") }
                gap = false
                out.append(scalar)
            } else { gap = true }
        }
        return String(out)
    }

    /// 1 − edit distance / the longer length.
    static func ratio(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let x = Array(a.utf8), y = Array(b.utf8)
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0 ... y.count), cur = prev
        for i in 1 ... x.count {
            cur[0] = i
            for j in 1 ... y.count { cur[j] = min(
                prev[j] + 1,
                cur[j - 1] + 1,
                prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)
            ) }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    static let generic: Set<String> = [
        "bahnhof",
        "station",
        "gare",
        "stazione",
        "post",
        "dorf",
        "zentrum",
        "centre",
        "centro",
        "nord",
        "sud",
        "ost",
        "west",
        "bhf",
        "sbb",
        "cff",
        "ffs"
    ]

    /// What a sign would show: "Bern, Zytglogge" → "bern zytglogge" and "zytglogge"; "Muri bei Bern" → itself.
    static func nameVariants(_ name: String) -> [String] {
        let parts = name.split(separator: ",").map { norm(String($0)) }.filter { !$0.isEmpty }
        guard let last = parts.last else { return [] }
        let whole = parts.joined(separator: " ")
        return (whole == last ? [whole] : [whole, last]).filter { $0.replacing(" ", with: "").count >= 4 }
    }

    /// The stop's own name: "Bern, Zytglogge" → "Zytglogge".
    static func shortName(_ name: String?) -> String {
        (name ?? "").components(separatedBy: ",").last!.trimmingCharacters(in: .whitespaces)
    }

    /// A name that proves something: a word of four letters or more that is not "Bahnhof", "Post" …
    static func distinctive(_ v: String) -> Bool {
        v.split(separator: " ")
            .contains { $0.count >= 4 && !generic.contains(String($0)) }
    }

    /// The run of words that reads most like a name.
    static func bestRun(_ items: [String], _ variant: String) -> (score: Double, run: Range<Int>) {
        let want = variant.replacing(" ", with: ""), k = variant.split(separator: " ").count
        let limit = Double(want.utf8.count) * 0.4
        var best = (score: 0.0, run: 0 ..< 0)
        for n in max(1, k - 1) ... (k + 1) where n <= items.count {
            for i in 0 ... (items.count - n) {
                let length = items[i ..< i + n].reduce(0) { $0 + $1.utf8.count }
                guard Double(abs(length - want.utf8.count)) <= limit else { continue }
                let s = ratio(items[i ..< i + n].joined(), want)
                if s > best.score { best = (s, i ..< i + n) }
                if best.score == 1 { return best }
            }
        }
        return best
    }

    static func matchIn(_ tokens: [String], _ variant: String) -> Double {
        bestRun(tokens, variant).score
    }

    struct Located: Sendable {
        var score = 0.0
        var box: PixelBox?
        /// The average height of the words that gave it.
        var height = 0.0
    }

    /// Where a name is written: the best run of words on one line.
    static func locateName(_ layout: SignLayout, _ variant: String) -> Located {
        var best = Located()
        for ws in layout.lines {
            let m = bestRun(ws.map(\.letters), variant)
            if m.score > best.score {
                let run = ws[m.run]
                best = Located(score: m.score, box: run.dropFirst().reduce(run.first!.box) { $0.union($1.box) },
                               height: run.reduce(0) { $0 + $1.height } / Double(run.count))
            }
            if best.score == 1 { break }
        }
        return best
    }

    /// The sign plate around a name: the name and the smaller text right under it (lines, destinations, bay letter).
    static func signRegion(_ layout: SignLayout, name: PixelBox, height: Double) -> PixelBox {
        let h = height > 0 ? height : 20, w = name.width
        let box = layout.words.filter { x in
            x.height <= h * 0.9 && x.box.y0 > name.y1 - h * 0.2 && x.box.y1 < name.y1 + 3 * h && x.box.x1 > name
                .x0 - 0.3 * w && x.box.x0 < name.x1 + 0.6 * w
        }.reduce(name) { $0.union($1.box) }
        return PixelBox(x0: box.x0 - h * 0.35, y0: box.y0 - h * 0.3, x1: box.x1 + h * 0.35, y1: box.y1 + h * 0.3)
    }

    // MARK: Platforms and bays (apps/web/src/signloc.ts)

    struct Parse: Equatable, Sendable {
        var text: String
        var platforms: [String] = []
        var ranges: [ClosedRange<Int>] = []
        var sectors: [String] = []
        var exit = false
        var platformWord = false
        /// A sector sign without words: "7 A".
        var bare = false
    }

    static let platformWords: Set<String> = [
        "gleis",
        "gleise",
        "gl",
        "voie",
        "voies",
        "binario",
        "binari",
        "bin",
        "track",
        "tracks",
        "perron",
        "quai",
        "kante",
        "platform"
    ]
    static let sectorWords: Set<String> = ["sektor", "sektoren", "secteur", "secteurs", "settore", "settori", "sector"]
    static let exitWords: Set<String> = [
        "ausgang",
        "ausgange",
        "sortie",
        "sorties",
        "uscita",
        "uscite",
        "exit",
        "zugang",
        "acces"
    ]

    private static func isLetterAH(_ w: String) -> Bool {
        w.utf8.count == 1 && ("a" ... "h").contains(w)
    }

    /// What a sign says: platforms ("Gleis 7", "Kante B"), ranges ("Gleis 3–18"), sectors, exits.
    static func parse(_ text: String) -> Parse {
        let t = fold(text.replacing("|", with: "l")) {
            ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || "→←↑↓-–/".unicodeScalars.contains($0)
        }
        let words = t.split(separator: " ").map(String.init)
        var out = Parse(text: t)
        for (i, w) in words.enumerated() {
            if platformWords.contains(w) {
                out.platformWord = true
                for x in words[(i + 1)...].prefix(7) {
                    if let (a, b, slash) = numberOrPair(x) {
                        if let b, slash { out.platforms += [a, b] }
                        else if let b { if let lo = Int(a), let hi = Int(b), lo <= hi { out.ranges.append(lo ... hi) } }
                        else { out.platforms.append(a) }
                    } else if isLetterAH(x) && w == "kante" {
                        out.platforms.append(x.uppercased())
                    } else if !["und", "et", "e", "and", "-", "–"].contains(x) { break }
                }
            } else if sectorWords.contains(w) {
                for x in words[(i + 1)...].prefix(5) {
                    let c = Array(x)
                    if isLetterAH(x) { out.sectors.append(x.uppercased()) }
                    else if c.count == 3, isLetterAH(String(c[0])), isLetterAH(String(c[2])), "-–".contains(c[1]) {
                        let a = c[0].asciiValue!, b = c[2].asciiValue!
                        if a <= b { for v in a ... b { out.sectors.append(String(UnicodeScalar(v)).uppercased()) } }
                    } else { break }
                }
            }
            if exitWords.contains(w) { out.exit = true }
        }
        let nums = words.filter { $0.count <= 2 && $0.allSatisfy(\.isASCIIDigit) }, lets = words.filter(isLetterAH)
        if !out.platformWord && words.count <= 4 && nums.count == 1 && !lets.isEmpty {
            out.platforms.append(nums[0])
            out.sectors += lets.map { $0.uppercased() }
            out.bare = true
        }
        // ranges written with spaces: "Gleis 3 - 18"
        if out.ranges.isEmpty,
           let m = t.firstMatch(of: #/(?:gleise?|voies?|binari?o?|tracks?)\s+([0-9]{1,2})\s*[-–]\s*([0-9]{1,2})/#),
           let lo = Int(m.output.1), let hi = Int(m.output.2), lo <= hi
        {
            out.ranges.append(lo ... hi)
            out.platforms.removeAll { $0 == m.output.1 || $0 == m.output.2 }
        }
        out.platforms = unique(out.platforms)
        out.sectors = unique(out.sectors)
        return out
    }

    private static func unique(_ a: [String]) -> [String] {
        var seen = Set<String>()
        return a.filter { seen.insert($0).inserted }
    }

    /// "7" → ("7", nil, false); "3-18" → ("3", "18", false); "31/32" → ("31", "32", true).
    private static func numberOrPair(_ w: String) -> (String, String?, Bool)? {
        guard let m = w.wholeMatch(of: #/([0-9]{1,2})(?:([-–/])([0-9]{1,2}))?/#) else { return nil }
        return (String(m.output.1), m.output.3.map(String.init), m.output.2 == "/")
    }
}
