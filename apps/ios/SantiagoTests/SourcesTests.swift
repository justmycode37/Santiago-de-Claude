// LOGIC_TEST
import Foundation
import SwiftUI
import Testing
@testable import Santiago

/// Rules of the code itself, read from the source files next to this one.
struct SourcesTests {
    struct Source: Sendable { var name: String; var lines: [String] }

    static let app = read { $0.pathExtension == "swift" }
    /// What the widgets and the share sheet are made of.
    static let outside = ["SantiagoShared", "SantiagoWidgets", "SantiagoShare"]
        .flatMap { read($0) { $0.pathExtension == "swift" } }
    /// The map's styles, which name the hosts of its tiles, fonts and signs.
    static let mapStyles = read { $0.pathExtension == "json" && $0.path.contains("/Resources/Data/Map/") }

    private static let root = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Santiago")

    private static func read(_ folder: String = "Santiago", _ wanted: (URL) -> Bool) -> [Source] {
        let root = root.deletingLastPathComponent().appending(path: folder)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        return files.filter(wanted).compactMap { url in
            (try? String(contentsOf: url, encoding: .utf8)).map { Source(
                name: url.lastPathComponent,
                lines: $0.components(separatedBy: "\n")
            ) }
        }
    }

    /// iOS asks for the camera, the position and the motion sensors with these texts, in the iPhone's language.
    @Test func thePermissionQuestionsAreTranslated() throws {
        struct Catalog: Decodable {
            struct Entry: Decodable { var localizations: [String: Words] }
            struct Words: Decodable { var stringUnit: Unit }
            struct Unit: Decodable { var value: String }
            var strings: [String: Entry]
        }
        let plist = try #require(PropertyListSerialization.propertyList(
            from: Data(contentsOf: Self.root.appending(path: "Info.plist")),
            format: nil
        ) as? [String: Any])
        let catalog = try JSONDecoder().decode(
            Catalog.self,
            from: Data(contentsOf: Self.root.appending(path: "InfoPlist.xcstrings"))
        )
        var asked = plist.filter { $0.key.hasSuffix("UsageDescription") }.compactMapValues { $0 as? String }
        asked.merge(plist["NSLocationTemporaryUsageDescriptionDictionary"] as? [String: String] ?? [:]) { a, _ in a }
        #expect(asked.count >= 5)
        for (key, english) in asked {
            let words = catalog.strings[key]?.localizations.mapValues(\.stringUnit.value) ?? [:]
            #expect(words["en"] == english, "\(key)")
            for l in ["de", "fr", "it"] { #expect(words[l]?.isEmpty == false && words[l] != english, "\(key) in \(l)") }
        }
    }

    /// Xcode builds no app from two files of one name, whatever folders they are in; the logic tests on the Mac would not notice.
    @Test func everyFileHasANameOfItsOwn() {
        let twice = Dictionary(grouping: Self.app, by: \.name).filter { $0.value.count > 1 }.keys.sorted()
        #expect(twice == [])
    }

    /// SwiftUI looks these up in the language the app started in, so the words must go through `Text("…")`
    /// (Design/LocalizedControls.swift).
    @Test func wordsGoThroughTheAppsLanguage() throws {
        try #require(Self.app.count > 100)
        let bare =
            try Regex(
                #"\.(navigationTitle|navigationSubtitle|navigationBarTitle|alert|confirmationDialog|help|badge|chart[XY]AxisLabel|accessibilityRotor|accessibilityCustomContent)\("[^"]|\bprompt: "|\b(Annotation|Marker|ShareLink|SecureField|ControlGroup|Tab)\("[^"]|NavigationLink\("[^"]*", value:|NSLocalizedString\(|LocalizedStringResource\("|accessibilityInputLabels\(\[""#
            )
        for s in Self.app {
            for (i, line) in s.lines.enumerated()
                where line.contains("\"") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            {
                #expect(
                    line.firstMatch(of: bare) == nil,
                    "\(s.name):\(i + 1) \(line.trimmingCharacters(in: .whitespaces))"
                )
            }
        }
    }

    /// The words a `String` is made of are looked up where it is made (`String(localized: "…")`, `AppText.string`): `Text(aString)`
    /// shows it as it is, so an English one stays English in every language. docs/architecture.md, "The app's language".
    @Test func stringsAreMadeInTheAppsLanguage() throws {
        try #require(Self.app.count > 100)
        // looked up where they are shown (`LocalizedStringKey(x.name)`), or read by developers only
        let known: [String: Set<String>] = [
            "SettingsStore.swift": ["label"], "MapGroup.swift": ["label", "note"], "Addon.swift": ["name", "engineUse"],
            "CommunityEvent.swift": ["label"], "AppLanguage.swift": ["ownName"],
            "StationRouterSteps.swift": ["articledOne"], "SignLocator.swift": ["explain"],
            "OpeningHours.swift": ["line"], "PlaceSearch.swift": ["subtitle"],
            "SavedPlaces.swift": ["name"], // (SearchWords)
            "WalkPace.swift": ["span", "needs", "fit", "state"], "DeveloperScreen.swift": ["log", "status"],
            "MapMeter.swift": [
                "report",
                "text"
            ], "MenuMeter.swift": ["leg"], "ExploreMeter.swift": ["leg", "memory"],
            "WorldDiary.swift": ["line"], "WorldScenes.swift": ["text", "tried", "run", "end"],
            "StationShader.swift": ["source"], "LevelShader.swift": ["source"], // (Metal)
            "ShaderTimes.swift": ["report"], "EngineScenes.swift": ["memory"],
            "ExploreText.swift": ["englishKind"], // (a place's category: SearchWords)
            "OwnName.swift": ["english"], // (kept and compared, never shown)
            "OwnDetect.swift": ["said"], "OwnTracker.swift": ["debugSaid"], // (a trace, only in builds for testing)
        ]
        // still to be done: whoever rewrites one of these takes it off the list
        let open: Set<String> = []
        var left = Set<String>()
        for s in Self.app {
            for (name, line, words) in Self.englishStrings(s) where known[s.name]?.contains(name) != true {
                if open.contains(s.name) { left.insert(s.name); break }
                Issue
                    .record(
                        "\(s.name):\(line) \(name) gives “\(words)”, which is never looked up: String(localized: \"…\")"
                    )
            }
        }
        #expect(open.subtracting(left).isEmpty, "clean by now, take them off the list")
    }

    /// A phone that lies still sends no fixes: a page that plans from `goodFix` (or its `HereFinder`) asks for them while it is on show (Core/GoodFix.swift).
    @Test func pagesThatPlanFromHereKeepTheFixGood() {
        let pages = Self.app
            .filter { s in
                s.name.hasSuffix("Page.swift") && s.lines
                    .contains { $0.contains(".goodFix") || $0.contains("HereFinder()") }
            }
        #expect(Set(pages.map(\.name)).isSuperset(of: ["NowPage.swift", "ExplorePage.swift"]))
        for s in pages { #expect(s.lines.contains { $0.contains("await app.location.keepFixGood(for:") }, "\(s.name)") }
    }

    /// What was looked up already is shown as it is: as a key it would be looked up once more, and a "%" or "*" in it read as a sign.
    @Test func aTextIsLookedUpOnce() throws {
        try #require(Self.app.count > 100)
        for s in Self.app {
            // (looked at with `contains` first: the expression is slow over the whole app)
            for (i, line) in s.lines.enumerated() where line.contains("LocalizedStringKey(") {
                #expect(
                    line
                        .firstMatch(
                            of: #/(?:SheetNote\(LocalizedStringKey\(|LocalizedStringKey\((?:why|message|text|\w+\.(?:text|partialNote|Message)\b))/#
                        ) ==
                        nil,
                    "\(s.name):\(i + 1) shows a finished text: Text(verbatim:)"
                )
            }
        }
    }

    /// What is felt is said by its meaning: `.haptic(_:trigger:)` and `Haptics.play(_:)`. docs/design.md, "Haptics".
    @Test func hapticsAreSaidByTheirMeaning() throws {
        try #require(Self.app.count > 100)
        for s in Self.app where s.name != "Haptics.swift" {
            for (i, line) in s.lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                #expect(
                    !line.contains("sensoryFeedback") && !line.contains("FeedbackGenerator") && !line
                        .contains("CHHapticEngine"),
                    "\(s.name):\(i + 1)"
                )
            }
        }
    }

    /// The App Store takes no app that reaches into what is not public in UIKit, such as the filters and the views inside its blur.
    @Test func onlyPublicPartsOfTheSystemAreUsed() throws {
        try #require(Self.app.count > 100 && Self.outside.count > 5)
        for s in Self.app + Self.outside {
            for (line, code) in Self.shipped(s.lines) {
                for part in Self.notPublic
                    where code
                    .contains(part) { Issue.record("\(s.name):\(line) \(part) is not public, or reaches what is not") }
            }
        }
    }

    private static let notPublic = [
        "compositingFilter",
        "forKeyPath: \"filters.",
        "NSSelectorFromString",
        "NSClassFromString",
        "class_getInstanceMethod",
        "subviews.first?.layer"
    ]

    @Test func whatIsForDebuggingIsNotShipped() {
        func left(_ code: String) -> [Int] {
            Self.shipped(code.components(separatedBy: "\n")).map(\.line)
        }
        #expect(left("a\n// b\nc") == [1, 3])
        #expect(left("#if DEBUG\na\n#if canImport(UIKit)\nb\n#endif\nc\n#else\nd\n#endif\ne") == [8, 10])
        #expect(left("#if DEBUG && canImport(UIKit) // why\na\n#endif\nb") == [4])
        #expect(left("#if !DEBUG\na\n#endif\n#if targetEnvironment(simulator)\nb\n#else\nc\n#endif") == [2, 5, 7])
    }

    /// The lines of code that are in the app people get: not what stands in `#if DEBUG`, and no comments.
    private static func shipped(_ lines: [String]) -> [(line: Int, code: String)] {
        // (for each `#if` around a line: whether this part of it is only for debugging)
        var inside: [Bool] = [], out: [(Int, String)] = []
        for (i, line) in lines.enumerated() {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("#if ") { inside.append(code.contains(#/^#if DEBUG( &&| *$| *\/\/)/#)) }
            else if code.hasPrefix("#else") {
                if !inside.isEmpty { inside[inside.count - 1] = false }
            } else if code.hasPrefix("#endif") { _ = inside.popLast() } else if !inside.contains(true),
                                                                                !code.hasPrefix("//")
            { out.append((
                i + 1,
                line
            )) }
        }
        return out
    }

    @Test func englishStringsAreFound() {
        func found(_ code: String) -> [String] {
            Self.englishStrings(Source(
                name: "x",
                lines: code.components(separatedBy: "\n")
            )).map(\.words)
        }
        #expect(found(#"var a: String { "Not now" }"#) == ["Not now"])
        #expect(found(
            "func a(_ n: Int) -> String? {\n    guard n > 0 else { return nil }\n    return \"to \\(b(\"x\")) in \\(n) min\"\n}\nlet z = \"Not now\""
        ) ==
            ["to … in … min"])
        #expect(found(#"var a: String { String(localized: "Not now") }"#)
            .isEmpty && found(#"var a: Text { Text("Not now") }"#).isEmpty)
        #expect(found(
            "var a: String {\n    Image(systemName: \"tram\")\n    // \"Not now\"\n    return x == \"Not now\" ? \"tram.fill\" : \"\\(n) km\"\n}"
        )
        .isEmpty)
    }

    /// The functions and properties giving a `String` with English words in it that are not looked up, with their line.
    private static func englishStrings(_ s: Source) -> [(name: String, line: Int, words: String)] {
        var out: [(String, Int, String)] = []
        for (i, line) in s.lines.enumerated() {
            guard line.contains("String"), line.contains("{"),
                  !line.trimmingCharacters(in: .whitespaces).hasPrefix("//"),
                  let m = line.firstMatch(of: #/(?:\b(?:var|func) (\w+)\b.*(?:: |-> )|^ *\).* -> )String\??\s*\{/#)
            else { continue }
            // (a function whose parameters have lines of their own: its name is where the bracket was opened)
            let opened = m.1 == nil ? s.lines[..<i].last { $0.prefix { $0 == " " } == line.prefix { $0 == " " } } : nil
            guard let name = m.1 ?? opened?.firstMatch(of: #/\bfunc (\w+)/#)?.1 else { continue }
            var body = [String(line[m.range.upperBound...])]
            if line.count(where: { $0 == "{" }) > line.count(where: { $0 == "}" }) {
                let indent = line.prefix { $0 == " " }.count
                body += s.lines[(i + 1)...]
                    .prefix { $0.allSatisfy { $0 == " " } || $0.prefix { $0 == " " }.count > indent }
            }
            for l in body where l.contains("\"") {
                for (before, words) in strings(l) where isEnglish(words) && !isLookedUp(before) { out.append((
                    String(name),
                    i + 1,
                    words
                )) }
            }
        }
        return out
    }

    /// The strings in a line of code, each with the code before it; "…" where a value is filled in.
    private static func strings(_ line: String) -> [(before: String, words: String)] {
        let c = Array(line)
        var out: [(String, String)] = [], i = 0
        while i < c.count {
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" { break }
            guard c[i] == "\"" else { i += 1; continue }
            let start = i
            var words = ""
            i += 1
            while i < c.count, c[i] != "\"" {
                guard c[i] == "\\", i + 1 < c.count else { words.append(c[i]); i += 1; continue }
                i += 2
                guard c[i - 1] == "(" else { words.append(" "); continue }
                words.append("…")
                var depth = 1, quoted = false
                while i < c.count, depth > 0 {
                    if c[i] == "\"" { quoted.toggle() }
                    else if !quoted { depth += c[i] == "(" ? 1 : c[i] == ")" ? -1 : 0 }
                    i += 1
                }
            }
            i += 1
            out.append((String(c[..<start]), words))
        }
        return out
    }

    private static func isEnglish(_ s: String) -> Bool {
        s.contains(#/[a-z]{2,} [a-z]{2,}|^[A-Z][a-z]{2,}( [a-z]+)*…?$|(^| )[a-z]{2,} …|… (?!km\b|min\b|kg\b)[a-z]{2,}/#)
    }

    /// Whether the string is a key that is looked up, or no text at all (a symbol, a key, something compared with).
    private static func isLookedUp(_ before: String) -> Bool {
        before
            .contains(
                #/(localized: ?|AppText\.string\(|LocalizedStringKey\(|Text\(|Button\(|Label\(|case |[sS]ystemImage: ?|systemName: ?|[=!]= ?|contains\(|has(Pre|Suf)fix\(|forKey: |separator: ?|, |\[)$/#
            )
    }

    /// A symbol neither the system nor the app has leaves an empty place, and nothing says so.
    @Test func everySymbolIsThere() throws {
        try #require(Self.app.count > 100)
        var used: [String: String] = [:], dotted: [String: String] = [:]
        for s in Self.app + Self.outside where !s.name.hasSuffix(".pb.swift") {
            for (name, line) in Self.symbols(in: s.lines) { used[name] = "\(s.name):\(line)" }
            for (i, line) in s.lines.enumerated() where line.contains("\"") && line.contains(".") {
                for name in Self.names(in: line[...]) where name.contains(".") { dotted[name] = "\(s.name):\(i + 1)" }
            }
        }
        // elsewhere, such as in a table: what begins as a symbol does ("figure.…") and is not an address or a file
        func root(_ s: String) -> Substring {
            s.prefix { $0 != "." }
        }
        // ("santiago.…" is also how what is kept on the device is called: the app's own symbols are those AppSymbol names)
        let roots = Set(used.keys.filter { $0.contains(".") }.map(root)).subtracting(["santiago"])
        for (name, place) in dotted
            where AppSymbol.isOwn(name) && place
            .hasPrefix("AppSymbol.swift") && name != "santiago." { used[name] = place }
        for (name, place) in dotted where used[name] == nil && roots.contains(root(name)) {
            if name.wholeMatch(of: #/.*\.(com|org|net|io|app|ch|eu|fr|swiss|json|js)/#) == nil { used[name] = place }
        }
        try #require(used.count > 150)
        for (name, place) in used {
            if AppSymbol.isOwn(name) {
                #expect(
                    FileManager.default
                        .fileExists(atPath: Self.root
                            .appending(path: "Resources/Assets.xcassets/\(name).symbolset/\(name).svg").path),
                    "\(place) \(name)"
                )
                continue
            }
            #if canImport(UIKit)
                let there = UIImage(systemName: name) != nil
            #else
                let there = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
            #endif
            #expect(there, "\(place) \(name)")
        }
    }

    @Test func symbolsAreFound() {
        let code = """
        Image(systemName: on ? "star.fill" : "star") // "comment"
        need("I avoid escalators", nil, "escalator", \\.noEscalators)
        let glyph = switch way { case .stairs: "figure.stairs"; case .lift: "lift" }
        var symbol: String {
            switch kind {
            case "ramp": return "arrow.up.right"
            }
        }
        let other = "word"
        """
        #expect(Set(Self.symbols(in: code.components(separatedBy: "\n")).map(\.name)) == [
            "star.fill",
            "star",
            "escalator",
            "figure.stairs",
            "lift",
            "arrow.up.right"
        ])
    }

    /// The strings in a line that can be a symbol's name: small letters, digits and dots.
    private static func names(in text: Substring) -> [String] {
        text.components(separatedBy: "\"").enumerated().compactMap { i, s in
            i % 2 == 1 && !s.isEmpty && s.utf8
                .allSatisfy { (97 ... 122).contains($0) || (48 ... 57).contains($0) || $0 == 46 } && !s
                .hasPrefix(".") && !s.hasSuffix(".") ? s : nil
        }
    }

    /// The texts that are surely names of symbols: an argument `systemImage:`, `systemName:` or `symbol:`, one of the functions that take a
    /// symbol, and what a `symbol` or an `icon` is worked out as.
    private static func symbols(in lines: [String]) -> [(name: String, line: Int)] {
        var found: [(name: String, line: Int)] = [], depth: Int?
        func add(_ text: Substring, _ line: Int) {
            found += names(in: text).map { ($0, line) }
        }
        let callers = ["static let house", "need(", "fact(", "RoundGlassButton(", "RoundGlassLabel("]
        for (i, whole) in lines.enumerated() {
            // (looked at with `contains` first: the expressions are slow over the whole app)
            let begins = depth == nil && whole
                .contains("{") &&
                (whole.contains("ymbol") || whole.contains("icon") || whole.contains("Icon") || whole.contains("glyph"))
            guard depth != nil || begins || whole.contains("\"") else { continue }
            let line = whole.contains("//") ? whole.replacing(#/(^|\s)\/\/.*/#, with: "") : whole
            if line.contains("system") || line.contains("symbol:") {
                for m in line
                    .matches(
                        of: #/(?:systemImage|systemName|symbol):\s*((?:[^",()]*\?\s*)?"[a-z0-9.]+"(?:\s*:\s*"[a-z0-9.]+")?)/#
                    )
                {
                    add(
                        m.1,
                        i + 1
                    )
                }
            }
            for name in callers { if let r = line.range(of: name) { add(line[r.upperBound...], i + 1) } }
            if begins,
               line
                   .contains(
                       #/\b(?:(?:var|let) \w*(?:[sS]ymbol|[iI]con)\w*\b|func \w*(?:[sS]ymbol|[iI]con)\w*\b.*->|let glyph\b).*(?:String|switch)/#
                   )
            {
                depth = 0
            }
            if let d = depth {
                if line.contains("\"") { add(
                    line.replacing(#/\bcase [^:]*:/#, with: "").replacing(#/[=!]= *"[^"]*"/#, with: "")[...],
                    i + 1
                ) }
                let now = d + line.count { $0 == "{" } - line.count { $0 == "}" }
                depth = now > 0 ? now : nil
            }
        }
        return found
    }

    /// Searching and opening a place cannot trigger a second lookup with another provider.
    @Test func searchAndTrainServicesOnlyUseTheirDedicatedEndpoints() throws {
        try #require(Self.app.count > 100)
        for file in Self.app + Self.outside {
            for line in file.lines
                where line.contains("://") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            {
                #expect(!line.contains("api.openstreetmap.org") && !line.contains("www.wikidata.org/w/api.php"))
                if line.contains("transport.opendata.ch/v1/") {
                    #expect(file.name == "FareQuote.swift")
                }
            }
        }
    }

    /// Every website the code or a style of the map names is on the privacy page, or on its list of plain links.
    @Test func thePrivacyPageNamesEveryHost() throws {
        try #require(Self.app.count > 100 && Self.outside.count > 5)
        let address = try Regex(#"(?:https?|wss?)://([A-Za-z0-9.-]+\.[a-z]{2,})"#)
        let told = Set([PrivacyNotice.server] + PrivacyNotice.others
            .flatMap(\.domains) + PrivacyNotice.links)
        var named: Set<String> = []
        for s in Self.app + Self.outside + Self.mapStyles {
            for (i, line) in s.lines.enumerated()
                where line.contains("://") && !line.contains("xmlns=") && !line.trimmingCharacters(in: .whitespaces)
                .hasPrefix("//")
            {
                for m in line.matches(of: address) {
                    let host = String(m.output[1].substring ?? "").lowercased()
                    named.insert(host)
                    #expect(
                        told.contains(host),
                        "\(s.name):\(i + 1) \(host) is not in PrivacyNotice (Settings/Model/PrivacyNotice.swift)"
                    )
                }
            }
        }
        #expect(named.contains(PrivacyNotice.server) && named.contains("vectortiles.geo.admin.ch"))
    }
}
