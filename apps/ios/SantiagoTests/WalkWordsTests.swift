// LOGIC_TEST, and in the simulator (there it is not quite the same code)
import XCTest
@testable import Santiago

/// The engine's walking directions, taken apart and put together again. (Without the app's strings files each part is its
/// English, so a sentence that is understood comes back as it was.)
final class WalkWordsTests: XCTestCase {
    /// One sentence at least for every form the engine writes (`build` of engine/rust/crates/walk/src/lib.rs).
    private let said = [
        // the start
        "Head north-east", "Start on level −1, heading west", "Start on level −1",
        // along the way, on another level where it jumped there
        "Walk 9 m along the platform", "Walk 120 m along the road", "Walk 40 m through the tunnel",
        "Walk 40 m through the underpass",
        "Walk 40 m through the passage",
        "Walk 40 m across the bridge", "Walk 40 m across the footbridge", "Walk 16 m across the square",
        "Walk 16 m across the hall",
        "Walk 30 m under the arcades",
        "Walk 1200 m along Rue de l'Hôpital", "Walk 25 m through Christoffelunterführung",
        "Walk 25 m across Bahnhofplatz",
        "Walk 30 m under the arcades along Marktgasse",
        "Walk 40 m along Aarstrasse on level 1", "Walk 40 m through the underpass on level −1",
        "Bear left and continue for 300 m",
        "Turn right and walk 110 m along Schanzenstrasse", "Turn sharp left and walk 12 m through the underpass",
        "Take the moving walkway (60 m)",
        // streets
        "Turn left and cross the street", "Cross the street at the zebra crossing",
        "Cross the street at the traffic lights",
        "Cross Laupenstrasse",
        "Bear right and cross Bubenbergplatz at the traffic lights", "Cross Laupenstrasse at the zebra crossing",
        // up and down
        "Take the stairs up to level 1 (24 steps)", "Turn sharp right and take the stairs down to level −2 (40 steps)",
        "Take the stairs (3 steps)", "Take the stairs up to ground level",
        "Take the escalator up to ground level", "Take the escalator down to level −1", "Take the escalator",
        "Take the ramp down to level −0.5 (20 m)",
        "Take the ramp up to ground level",
        "Take the ramp", "Take the ramp beside the stairs up to level 1 (20 m)", "Take the ramp beside the stairs down",
        "Take the ramp beside the stairs",
        "Take the lift", "Take the lift down to level −2", "Take the lift to ground level",
        "Go up to level −1 (stairs or lift not mapped)",
        "Go down to ground level (stairs or lift not mapped)", "Change floor here (stairs or lift not mapped)",
        // doors
        "Enter the building", "Exit the building", "Enter the underpass", "Leave the underpass",
        "Bear left and exit the building",
        "Turn right and go through the entrance into the building",
        "Turn right and go through the entrance into the underpass",
    ]
    /// Said with other words, as "Start" and "Walk 5 min" are texts of the app that mean something else.
    private let saidOtherwise = [
        "Start": "Start here", "Turn left and walk 40 m": "Turn left and go 40 m on foot",
        "Walk 40 m on level 1": "Go 40 m on foot on level 1",
        "Take the lift to Bahnhofplatz": "Take the lift, to Bahnhofplatz",
        "Take the lift up to Bahnhofplatz": "Take the lift up, to Bahnhofplatz",
    ]

    private let oneStep = "Take the stairs (1 step)"

    func testEveryFormIsUnderstood() {
        for s in said { XCTAssertEqual(WalkWords.translated(s), s) }
        for (s, out) in saidOtherwise { XCTAssertEqual(WalkWords.translated(s), out) }
        // (the form for one is the strings file's, which the tests on the Mac do without)
        XCTAssertTrue(["Take the stairs (1 step)", "Take the stairs (1 steps)"].contains(WalkWords.translated(oneStep)))
    }

    func testASentenceThatIsNotUnderstoodStaysAsItIs() {
        for s in [
            "Jump over the fence",
            "Turn left and jump",
            "Walk 40 m along the river",
            "Cross the railway",
            "Take the stairs (closed)",
            "Head up",
            "Start on level 1 and jump"
        ] {
            XCTAssertNil(WalkWords.translated(s), s)
            XCTAssertEqual(WalkWords.local(s), s)
        }
    }

    // MARK: Against the engine and the translations

    private static let ios = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Every word the engine has for a direction is in the sentences above: a new one there is one to add here.
    func testTheEngineSaysNothingElse() throws {
        let source = try String(
            contentsOf: Self.ios.appending(path: "../../engine/rust/crates/walk/src/lib.rs"),
            encoding: .utf8
        )
        let start = try XCTUnwrap(source.range(of: "let depart = match")), end = try XCTUnwrap(source.range(
            of: "let arrive = if",
            range: start.upperBound ..< source.endIndex
        ))
        let all = (said + saidOtherwise.keys + [oneStep]).joined(separator: "\n").lowercased()
        var checked = 0
        for m in source[start.lowerBound ..< end.lowerBound].matches(of: #/"((?:[^"\\]|\\.)*)"/#) {
            // "Walk {}{tail}" → "walk "; the words between what is filled in
            for words in m.1.lowercased().split(separator: #/\{[^}]*\}/#)
                .map({ $0.trimmingCharacters(in: .whitespaces) }) where words.contains(where: \.isLetter)
            {
                XCTAssertTrue(all.contains(words), "“\(words)” is not in any sentence of this test")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 40)
    }

    #if canImport(UIKit) // (the texts are looked up in the app's language by Design/LocalizedControls.swift, which the tests on the Mac do without)
        private struct Catalog: Decodable {
            struct Entry: Decodable { var localizations: [String: Localization]? }
            struct Localization: Decodable { var stringUnit: Unit?; var variations: Variations? }
            struct Unit: Decodable { var value: String }
            struct Variations: Decodable { var plural: [String: Plural]? }
            struct Plural: Decodable { var stringUnit: Unit }
            var strings: [String: Entry]
        }

        /// In German, French and Italian no part of a sentence is left in English.
        func testNothingStaysEnglish() throws {
            let catalog = try JSONDecoder().decode(
                Catalog.self,
                from: Data(contentsOf: Self.ios.appending(path: "Santiago/Resources/Localizable.xcstrings"))
            )
            let before = AppText.shared.table
            defer { AppText.shared.table = before }
            let english =
                try Regex(
                    #"\b(the|take|walk|turn|bear|head|start|cross|go|enter|leave|exit|change|level|stairs|steps?|lift not|ramp|along|through|across|under|and|to|on foot|heading|north|south|east|west)\b"#
                )
                .ignoresCase()
            for code in ["de", "fr", "it"] {
                let folder = FileManager.default.temporaryDirectory.appending(
                    path: "walk-words-\(UUID().uuidString)/\(code).lproj",
                    directoryHint: .isDirectory
                )
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
                let texts = catalog.strings
                    .compactMapValues { e in
                        e.localizations?[code]
                            .flatMap { $0.stringUnit?.value ?? $0.variations?.plural?["other"]?.stringUnit.value }
                    }
                try PropertyListEncoder().encode(texts).write(to: folder.appending(path: "Localizable.strings"))
                AppText.shared.table = .init(
                    language: try XCTUnwrap(AppLanguage.of(code)),
                    bundle: try XCTUnwrap(Bundle(url: folder))
                )
                for s in said + saidOtherwise.keys + [oneStep] {
                    let out = try XCTUnwrap(WalkWords.translated(s), s)
                    XCTAssertNotEqual(out, s, code)
                    XCTAssertNil(out.firstMatch(of: english), "\(code): “\(s)” is “\(out)”")
                }
            }
        }
    #endif
}
