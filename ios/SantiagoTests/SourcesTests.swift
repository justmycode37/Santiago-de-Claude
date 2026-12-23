// LOGIC_TEST
import Foundation
import SwiftUI
import Testing
@testable import Santiago

/// Rules of the code itself, read from the source files next to this one.
struct SourcesTests {
    struct Source: Sendable { var name: String; var lines: [String] }

    static let app: [Source] = {
        let root = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Santiago")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.filter { $0.pathExtension == "swift" }.compactMap { url in
            (try? String(contentsOf: url, encoding: .utf8)).map { Source(name: url.lastPathComponent, lines: $0.components(separatedBy: "\n")) }
        }
    }()

    /// SwiftUI looks these up in the language the app started in, so the words must go through `Text("…")`
    /// (Design/LocalizedControls.swift).
    @Test func wordsGoThroughTheAppsLanguage() throws {
        try #require(Self.app.count > 100)
        let bare = try Regex(#"\.(navigationTitle|navigationSubtitle|navigationBarTitle|alert|confirmationDialog|help|badge|chart[XY]AxisLabel|accessibilityRotor|accessibilityCustomContent)\("[^"]|\bprompt: "|\b(Annotation|Marker|ShareLink|SecureField|ControlGroup|Tab)\("[^"]|NavigationLink\("[^"]*", value:|NSLocalizedString\(|LocalizedStringResource\("|accessibilityInputLabels\(\[""#)
        for s in Self.app {
            for (i, line) in s.lines.enumerated() where line.contains("\"") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                #expect(line.firstMatch(of: bare) == nil, "\(s.name):\(i + 1) \(line.trimmingCharacters(in: .whitespaces))")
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
            "WalkPace.swift": ["span", "fit", "state"], "DeveloperScreen.swift": ["log", "status"],
        ]
        // still to be done: whoever rewrites one of these takes it off the list
        let open: Set<String> = [
            "GuidanceMath.swift", // AR
            "JourneyDetailScreen.swift", "JoinTrip.swift", "JourneyList.swift", "JourneyLive.swift", "JourneyNotes.swift", "JourneyShare.swift",
            "JourneySheet.swift", "JourneyTime.swift", "JourneyTrip.swift", "QuayText.swift", "WalkParts.swift", // Journey
            "LiveText.swift", "TripStatus.swift", "OnboardCard.swift", "TrackingScreen.swift", // Live
            // Map
            "LineSearch.swift", "OpeningHours.swift", "PlaceList.swift", "PlaceSearch.swift", "SavedPlaces.swift", "SearchSession.swift", // Search
            "Hike.swift", "HikeStore.swift", "SportAreas.swift", "SportStore.swift", "SportText.swift", "SportTripPlanner.swift", "TripAddons.swift", // Outdoors
            "CoachStripView.swift", "Station3DCatalog.swift", "Station3DScreen.swift", "Station3DViewModel.swift", "StationRouterRoute.swift",
            "StationRouterSteps.swift", // Station3D
        ]
        var left = Set<String>()
        for s in Self.app {
            for (name, line, words) in Self.englishStrings(s) where known[s.name]?.contains(name) != true {
                if open.contains(s.name) { left.insert(s.name); break }
                Issue.record("\(s.name):\(line) \(name) gives “\(words)”, which is never looked up: String(localized: \"…\")")
            }
        }
        #expect(open.subtracting(left).isEmpty, "clean by now, take them off the list")
    }

    @Test func englishStringsAreFound() {
        func found(_ code: String) -> [String] { Self.englishStrings(Source(name: "x", lines: code.components(separatedBy: "\n"))).map(\.words) }
        #expect(found(#"var a: String { "Not now" }"#) == ["Not now"])
        #expect(found("func a(_ n: Int) -> String? {\n    guard n > 0 else { return nil }\n    return \"to \\(b(\"x\")) in \\(n) min\"\n}\nlet z = \"Not now\"") == ["to … in … min"])
        #expect(found(#"var a: String { String(localized: "Not now") }"#).isEmpty && found(#"var a: Text { Text("Not now") }"#).isEmpty)
        #expect(found("var a: String {\n    Image(systemName: \"tram\")\n    // \"Not now\"\n    return x == \"Not now\" ? \"tram.fill\" : \"\\(n) km\"\n}").isEmpty)
    }

    /// The functions and properties giving a `String` with English words in it that are not looked up, with their line.
    private static func englishStrings(_ s: Source) -> [(name: String, line: Int, words: String)] {
        var out: [(String, Int, String)] = []
        for (i, line) in s.lines.enumerated() {
            guard line.contains("String"), line.contains("{"), !line.trimmingCharacters(in: .whitespaces).hasPrefix("//"),
                  let m = line.firstMatch(of: #/\b(?:var|func) (\w+)\b.*(?:: |-> )String\??\s*\{/#) else { continue }
            var body = [String(line[m.range.upperBound...])]
            if line.count(where: { $0 == "{" }) > line.count(where: { $0 == "}" }) {
                let indent = line.prefix { $0 == " " }.count
                body += s.lines[(i + 1)...].prefix { $0.allSatisfy { $0 == " " } || $0.prefix { $0 == " " }.count > indent }
            }
            for l in body where l.contains("\"") {
                for (before, words) in strings(l) where isEnglish(words) && !isLookedUp(before) { out.append((String(m.1), i + 1, words)) }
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
                    if c[i] == "\"" { quoted.toggle() } else if !quoted { depth += c[i] == "(" ? 1 : c[i] == ")" ? -1 : 0 }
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
        before.contains(#/(localized: ?|AppText\.string\(|LocalizedStringKey\(|Text\(|Button\(|Label\(|case |[sS]ystemImage: ?|systemName: ?|[=!]= ?|contains\(|has(Pre|Suf)fix\(|forKey: |separator: ?|, |\[)$/#)
    }

    /// A symbol the system does not have leaves an empty tile, and nothing says so.
    @Test func everySymbolIsThere() throws {
        try #require(Self.app.count > 100)
        var used: [String: String] = [:]
        for s in Self.app {
            for (i, line) in s.lines.enumerated() where line.contains("ymbol") || line.contains("system") {
                for m in line.matches(of: #/(?:[sS]ystemImage|systemName|[sS]ymbol)(?::| =) *"([a-z0-9.]+)"/#) { used[String(m.1)] = "\(s.name):\(i + 1)" }
            }
        }
        try #require(used.count > 50)
        for (name, place) in used {
            #if canImport(UIKit)
            let there = UIImage(systemName: name) != nil
            #else
            let there = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
            #endif
            #expect(there, "\(place) \(name)")
        }
    }

    /// Every website the code names is on the privacy page, or on its list of plain links.
    @Test func thePrivacyPageNamesEveryHost() throws {
        try #require(Self.app.count > 100)
        let address = try Regex(#"(?:https?|wss?)://([A-Za-z0-9.-]+\.[a-z]{2,})"#)
        let told = Set([PrivacyNotice.server] + (PrivacyNotice.others + PrivacyNotice.fallbacks).flatMap(\.domains) + PrivacyNotice.links)
        var named: Set<String> = []
        for s in Self.app {
            for (i, line) in s.lines.enumerated() where line.contains("://") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                for m in line.matches(of: address) {
                    let host = String(m.output[1].substring ?? "").lowercased()
                    named.insert(host)
                    #expect(told.contains(host), "\(s.name):\(i + 1) \(host) is not in PrivacyNotice (Settings/Model/PrivacyNotice.swift)")
                }
            }
        }
        #expect(named.contains(PrivacyNotice.server))
    }
}
