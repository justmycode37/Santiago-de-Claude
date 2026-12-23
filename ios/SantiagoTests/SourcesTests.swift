// LOGIC_TEST
import Foundation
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
            for (i, line) in s.lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                #expect(line.firstMatch(of: bare) == nil, "\(s.name):\(i + 1) \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
    }

    /// Every website the code names is on the privacy page, or on its list of plain links.
    @Test func thePrivacyPageNamesEveryHost() throws {
        try #require(Self.app.count > 100)
        let address = try Regex(#"(?:https?|wss?)://([A-Za-z0-9.-]+\.[a-z]{2,})"#)
        let told = Set([PrivacyNotice.server] + (PrivacyNotice.others + PrivacyNotice.fallbacks).flatMap(\.domains) + PrivacyNotice.links)
        var named: Set<String> = []
        for s in Self.app {
            for (i, line) in s.lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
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
