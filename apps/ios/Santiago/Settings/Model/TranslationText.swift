import Foundation

/// One of the app's own sentences as the string catalog has it: the key, and for a count its two English forms.
nonisolated struct AppString: Codable, Hashable, Sendable {
    /// "Walk to %@", "%lld stops": the text with the places of what is filled in.
    var key: String
    /// "%lld stop" for one, where the count decides.
    var one: String?
    /// "%lld stops" for the others.
    var other: String?
}

/// What of the app's sentences goes to the translator, and how its answer becomes a string of the app (apps/web/src/translate.ts,
/// apps/web/src/names.ts). Only the sentences themselves are asked, before anything is filled in: a name, an address or what was
/// typed is never in them. The places of what is filled in, and the numbers, go as {1}, {2} … and must come back.
nonisolated enum TranslationText {
    struct Masked: Equatable, Sendable {
        /// What is asked: in clearer words where the text alone is taken for something else.
        var text: String
        /// What {1}, {2} … stand for: "%1$@", "10".
        var held: [String]
        /// The app fills something in, so a % of the text itself is written twice.
        var hasFormat: Bool
    }

    static func mask(_ source: String) -> Masked {
        var held: [String] = [], out = "", argument = 0, rest = source[...]
        let hasFormat = source.firstMatch(of: format) != nil
        while !rest.isEmpty {
            if rest.hasPrefix("%%") {
                out += "%"
                rest = rest.dropFirst(2)
            } else if let m = rest.prefixMatch(of: format) {
                argument += 1
                let index = m.1.flatMap { Int($0.dropLast()) } ?? argument
                held.append("%\(index)$\(m.2)")
                out += "{\(held.count)}"
                rest = rest[m.range.upperBound...]
            } else if out.last.map({ !$0.isLetter && !$0.isNumber && $0 != "{" }) ?? true,
                      let m = rest.prefixMatch(of: number)
            {
                held.append(String(m.0))
                out += "{\(held.count)}"
                rest = rest[m.range.upperBound...]
            } else {
                out.append(rest.removeFirst())
            }
        }
        return Masked(text: ClearerEnglish.of(out), held: held, hasFormat: hasFormat)
    }

    /// The answer with what was held back in its places; nil when it lost one of them, or has one twice, or a link the text has not.
    static func unmask(_ answer: String, _ masked: Masked) -> String? {
        for i in 0 ..< masked.held.count where answer.ranges(of: "{\(i + 1)}").count != 1 { return nil }
        guard answer.ranges(of: "**").count == masked.text.ranges(of: "**").count,
              answer.ranges(of: "](").count == masked.text.ranges(of: "](").count else { return nil }
        guard !addsLink(answer, to: masked.text) else { return nil }
        let text = masked.hasFormat ? answer.replacing("%", with: "%%") : answer
        return text
            .replacing(#/\{(\d+)\}/#) { m in
                Int(m.1).flatMap { masked.held.indices.contains($0 - 1) ? masked.held[$0 - 1] : nil } ?? String(m.0)
            }
    }

    /// Whether the answer, as the app shows it, has a link its text has not: SwiftUI makes one of `[a](b)`, and of an address in a text.
    private static func addsLink(_ answer: String, to source: String) -> Bool {
        let found = links(answer)
        return !found.isEmpty && !found.isSubset(of: links(source))
    }

    /// No link is without one of these, or "www" ("&" begins a sign written as "&#64;").
    private static let linkSigns = Set(":@]&".utf8)

    /// The links SwiftUI makes of a text; what is filled in stands there as a letter, as an address may go on after it.
    private static func links(_ s: String) -> Set<URL> {
        let text = s.replacing(#/\{\d+\}/#, with: "a")
        // (few texts have one, and reading them all takes its time)
        guard text.utf8.contains(where: linkSigns.contains) || text.contains("www") else { return [] }
        let shown = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
        return Set(shown?.runs.compactMap(\.link) ?? [])
    }

    /// A text without words of its own ("{1} min", "CHF {1}", "AR") says the same everywhere.
    static func isWorth(_ masked: String) -> Bool {
        guard masked.count < 4500 else { return false }
        let words = masked.replacing(#/\{\d+\}/#, with: "").replacing(
            #/\b(?:km/h|km|kg|kWh|min|CHF|m|h|s)\b/#,
            with: ""
        )
        return words.contains(where: \.isLetter) && masked.wholeMatch(of: #/[\p{Lu}\d{}\s·\/-]{1,8}/#) == nil
    }

    // "%@", "%1$lld", "%.1f"; and "4", "12:40", "4.7", "1'000", not the 1 of "S1"
    private static let format = #/%(\d+\$)?(@|[-+0 #]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[diouxXeEfgGaAcs])/#
    private static let number = #/\d+(?:[.,:'’]\d+)*(?![\p{L}\d])/#

    // MARK: Asking

    /// Only numbers of the text itself were held back, so when the answer loses one, the text can be asked as it is.
    static func needsRaw(_ m: Masked) -> Bool {
        !m.held.isEmpty && !m.hasFormat
    }

    /// What there is still to ask for `strings`, given the answers so far.
    static func missing(_ strings: [AppString], texts: [String: String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for s in strings.flatMap({ $0.other == nil ? [$0.key] : [$0.one, $0.other].compactMap(\.self) }) {
            let m = mask(s)
            guard isWorth(m.text) else { continue }
            let ask: String
            if let answer = texts[m.text] {
                guard needsRaw(m), unmask(answer, m) == nil, texts[s] == nil else { continue }
                ask = s
            } else { ask = m.text }
            if seen.insert(ask).inserted { out.append(ask) }
        }
        return out
    }

    /// The texts in requests of at most 100 texts and 4500 characters.
    static func batches(_ texts: [String]) -> [[String]] {
        var out: [[String]] = [], size = 0
        for t in texts {
            if out.isEmpty || out[out.count - 1].count == 100 || size + t.count > 4500 { out.append([]); size = 0 }
            out[out.count - 1].append(t)
            size += t.count
        }
        return out
    }

    static func request(_ texts: [String], to language: AppLanguage) -> URLRequest {
        var url = URLComponents(string: "https://translate.googleapis.com/translate_a/t")!
        url.queryItems = [
            .init(name: "client", value: "gtx"),
            .init(name: "sl", value: "en"),
            .init(name: "tl", value: language.code)
        ]
        var r = URLRequest(url: url.url!, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        r
            .httpBody = Data(texts.map { "q=" + ($0.addingPercentEncoding(withAllowedCharacters: plain) ?? "") }
                .joined(separator: "&").utf8)
        return r
    }

    /// The answer's texts, one for each asked: a list of strings, or of lists that begin with one; nil when it is something else.
    static func answers(_ data: Data, count: Int) -> [String]? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [Any],
              list.count == count else { return nil }
        let texts = list.compactMap { ($0 as? String) ?? ($0 as? [Any])?.first as? String }
        return texts.count == count ? texts.map(decoded) : nil
    }

    /// The five entities the answer writes for characters of HTML.
    static func decoded(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")]
            .reduce(s) { $0.replacing(
                $1.0,
                with: $1.1
            ) }
    }

    /// The answers as the app keeps them. An empty one (Google sends some when it is asked much) is none: it is asked again. Hebrew comes with
    /// vowel points where a text is one word (עַכשָׁיו); nobody writes them in an app. In Yiddish they are part of the spelling.
    static func tidy(_ answers: [String: String], _ language: AppLanguage) -> [String: String] {
        let texts = answers.filter { $0.value.contains { !$0.isWhitespace } }
        return language.code == "iw" ? texts.mapValues(withoutPoints) : texts
    }

    /// Without the points and accents of Hebrew; its hyphen (U+05BE) and three signs of its own between them stay.
    static func withoutPoints(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: s.unicodeScalars.filter { !(0x0591 ... 0x05C7).contains($0.value) || [
            0x05BE,
            0x05C0,
            0x05C3,
            0x05C6
        ].contains($0.value) })
        return String(out)
    }

    // MARK: The files

    /// The texts, and those with a count.
    static let fileNames = ["Localizable.strings", "Localizable.stringsdict"]

    /// Writes the translations as the strings files a bundle reads, into the folder `url`.
    /// - Parameter texts: the answers by masked text.
    static func write(_ strings: [AppString], texts: [String: String], to url: URL) throws {
        func translation(_ s: String) -> String? {
            let m = mask(s)
            return texts[m.text]
                .flatMap { unmask($0, m) } ?? (needsRaw(m) ? texts[s].flatMap { addsLink($0, to: s) ? nil : $0 } : nil)
        }
        var plain: [String: String] = [:], counted: [String: Any] = [:]
        for s in strings {
            guard let other = s.other else { plain[s.key] = translation(s.key); continue }
            guard let many = translation(other) else { continue }
            var forms = [
                "NSStringFormatSpecTypeKey": "NSStringPluralRuleType",
                "NSStringFormatValueTypeKey": "lld",
                "other": many
            ]
            if let one = s.one { forms["one"] = translation(one) ?? many }
            // (the first whole number of the text is the one that counts)
            let count = mask(s.key).held.first { $0.contains("$") && $0.hasSuffix("d") }
                .flatMap { $0.dropFirst().prefix(while: \.isNumber).description } ?? "1"
            counted[s.key] = ["NSStringLocalizedFormatKey": "%\(count)$#@n@", "n": forms]
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, table) in zip(fileNames, [plain as [String: Any], counted]) {
            try PropertyListSerialization.data(fromPropertyList: table, format: .binary, options: 0)
                .write(to: url.appendingPathComponent(name))
        }
    }
}
