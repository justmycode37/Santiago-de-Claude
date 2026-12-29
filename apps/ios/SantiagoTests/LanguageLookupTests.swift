import Foundation
import Observation
import os
import SwiftUI
import Testing
@testable import Santiago

/// That a language chosen in Settings reaches every `Text("…")` and `String(localized:)` at once: the app's own from the
/// catalog, the others through the strings files written from Google's answers (here a pretended one, nothing is sent).
@Suite(.serialized) final class LanguageLookupTests {
    private let before = AppText.shared.table
    private let folder = URL.temporaryDirectory.appending(path: "languages-\(UUID().uuidString)")
    deinit {
        AppText.shared.table = before
        try? FileManager.default.removeItem(at: folder)
    }

    private func use(_ code: String) {
        AppText.shared.table = .init(
            language: AppLanguage.of(code)!,
            bundle: LanguageFiles(folder: folder).bundle(AppLanguage.of(code)!)
        )
    }
    private func shown(_ text: Text) -> String {
        var env = EnvironmentValues()
        env.locale = AppText.locale
        return text._resolveText(in: env).replacing(#/[\u2066-\u2069]/#, with: "")
    }

    @Test func theAppsOwnLanguages() {
        use("de")
        #expect(shown(Text("Settings")) == "Einstellungen" && String(localized: "Settings") == "Einstellungen")
        let one = 1, many = 4
        #expect(shown(Text("\(one) months")) == "1 Monat" && String(localized: "\(many) months") == "4 Monate")
        use("fr")
        #expect(String(localized: "Settings") == "Réglages" && AppText.string("Tram") == "Tram")
        use("en")
        #expect(shown(Text("\(one) months")) == "1 month" && shown(Text("\(many) months")) == "4 months" &&
            String(localized: "Settings") == "Settings")
    }

    @Test func theSameWordsAgainDrawNothingAnew() {
        use("de")
        #expect(AppText.string("Settings") == "Einstellungen")
        let fired = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = AppText.shared.table } onChange: { fired.withLock { $0 += 1 } }
        use("de")
        #expect(fired.withLock { $0 } == 0)
        use("fr")
        #expect(fired.withLock { $0 } == 1 && AppText.string("Settings") == "Réglages")
    }

    @Test func theCatalogIsComplete() throws {
        let keys = LanguageStore.appStrings.map(\.key)
        try #require(keys.count > 300)
        #expect(Bundle.main.url(forResource: "en", withExtension: "lproj") != nil)
        for l in ["de", "fr", "it"] {
            let bundle = try #require(Bundle.main.url(forResource: l, withExtension: "lproj")
                .flatMap(Bundle.init(url:)))
            let gaps = keys.filter { bundle.localizedString(forKey: $0, value: "\u{1}", table: nil) == "\u{1}" }
            #expect(gaps.isEmpty, "\(gaps.count) of \(keys.count) texts have no \(l):\n\(gaps.joined(separator: "\n"))")
        }
    }

    /// The phone's own languages are read past the choice made in the app, which the system keeps in the same place.
    @Test func theDevicesLanguagesStayKnown() throws {
        let own = try #require(LanguageStore.globalLanguages)
        #expect(!own.isEmpty)
        let kept = UserDefaults.standard.object(forKey: "AppleLanguages")
        let mine = UserDefaults.standard
            .persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"]
        defer {
            if mine != nil { UserDefaults.standard.set(kept, forKey: "AppleLanguages") }
            else { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        }
        UserDefaults.standard.set(["ar"], forKey: "AppleLanguages")
        #expect(LanguageStore.globalLanguages == own && LanguageStore.deviceLanguages == own)
    }

    /// The phone in English, the app set to German on its page in the iPhone's Settings: the app is in German, also with nothing chosen in it before.
    @Test func theIPhonesChoiceForTheAppCounts() throws {
        let name = "santiago.tests.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name)),
            settings = SettingsStore(defaults: defaults)
        defer { defaults.removePersistentDomain(forName: name) }
        func iPhone(_ list: [String]?) -> String? {
            defaults.set(list, forKey: "AppleLanguages")
            LanguageStore.syncSystem(settings, defaults: defaults, domain: name)
            return settings.settings.language
        }
        #expect(iPhone(["de-CH", "en-CH"]) == "de" && iPhone(["en-CH"]) == "en" && iPhone(["de-CH"]) == "de" &&
            iPhone(nil) == nil)
        // chosen in the app, then changed there
        settings.settings.language = "fr"
        LanguageStore.syncSystem(settings, defaults: defaults, domain: name)
        #expect((defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String]) == ["fr"])
        #expect(iPhone(["it-CH"]) == "it")
    }

    /// Answers every text with "‹…›" and remembers what was asked.
    private actor Google {
        var asked: [String] = []
        var down = false
        /// These get an empty answer so many times.
        var empty: [String: Int] = [:]
        func setDown(_ d: Bool) {
            down = d
        }
        func setEmpty(_ e: [String: Int]) {
            empty = e
        }
        func answer(_ r: URLRequest) throws -> (Data, URLResponse) {
            if down { throw URLError(.notConnectedToInternet) }
            let body = String(decoding: r.httpBody ?? Data(), as: UTF8.self)
            let texts = body.split(separator: "&").map { String($0.dropFirst(2)).removingPercentEncoding ?? "" }
            asked += texts
            let answers = texts.map { t in
                guard let n = empty[t], n > 0 else { return "‹" + t + "›" }
                empty[t] = n - 1
                return ""
            }
            return (try JSONSerialization.data(withJSONObject: answers),
                    HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0 ..< 200 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    @Test func anyOtherLanguage() async throws {
        let google = Google(), files = LanguageFiles(folder: folder), who = "Zytglogge", n = 3
        let strings = [
            AppString(key: "Settings"),
            AppString(key: "Walk to %@"),
            AppString(key: "%lld months", one: "%lld month", other: "%lld months")
        ]
        let store = LanguageStore(files: files, strings: strings) { try await google.answer($0) }
        store.use("ar")
        try await wait { store.state == .ready && AppText.bundle != before.bundle }
        #expect(AppText.language.isRightToLeft)
        #expect(shown(Text("Settings")) == "‹Settings›" && shown(Text("Walk to \(who)")) == "‹Walk to Zytglogge›")
        #expect(String(localized: "Walk to \(who)").contains("‹Walk to ") && AppText.string("Settings") == "‹Settings›")
        #expect(shown(Text("\(n) months")) == "‹٣ months›" || shown(Text("\(n) months")) == "‹3 months›")
        #expect(shown(Text("Not a text of the list")) == "Not a text of the list")
        // only the app's sentences were asked, never what is filled in; and nothing twice
        #expect(await Set(google.asked) == ["Settings", "Walk to {1}", "{1} month", "{1} months"])
        let again = LanguageStore(files: files, strings: strings) { try await google.answer($0) }
        again.use("ar")
        try await Task.sleep(for: .milliseconds(100))
        #expect(await google.asked.count == 4 && AppText.string("Settings") == "‹Settings›")
    }

    /// Hebrew that a version before this one has kept with its vowel points is put right without asking again.
    @Test func whatIsKeptIsTidied() async throws {
        let google = Google(), files = LanguageFiles(folder: folder), strings = [AppString(key: "Settings")]
        try files.save(["Settings": "הַגדָרוֹת"], strings, #require(AppLanguage.of("he")))
        let store = LanguageStore(files: files, strings: strings) { try await google.answer($0) }
        store.use("he")
        try await wait { AppText.string("Settings") == "הגדרות" }
        #expect(await google.asked.isEmpty)
        store.use("de")
    }

    /// All answers are there, but a version before this one ended before their folder was whole: it is written without asking again.
    @Test func whatIsKeptIsWrittenAgain() async throws {
        let google = Google(), files = LanguageFiles(folder: folder), strings = [AppString(key: "Settings")]
        try files.save(["Settings": "設定"], strings, #require(AppLanguage.of("ja")))
        try FileManager.default.removeItem(at: folder.appending(path: "ja/1.lproj/Localizable.stringsdict"))
        let store = LanguageStore(files: files, strings: strings) { try await google.answer($0) }
        store.use("ja")
        #expect(AppText.string("Settings") == "Settings")
        try await wait { AppText.string("Settings") == "設定" && store.state == .ready }
        #expect(await google.asked.isEmpty)
        store.use("de")
    }

    /// From one language to another and back, at once or a moment later: the clean-up after the one never takes the other's words.
    @Test func thereAndBack() async throws {
        let google = Google(), files = LanguageFiles(folder: folder), strings = [
            AppString(key: "Settings"),
            AppString(key: "Tram")
        ]
        let store = LanguageStore(files: files, strings: strings) { try await google.answer($0) }
        let codes = ["ar", "ja"]
        for round in 0 ..< 12 {
            let code = codes[round % 2], language = try #require(AppLanguage.of(code))
            store.use(code)
            // (every fourth time the next one is chosen before this one is through)
            if round % 4 == 3 { try await Task.sleep(for: .milliseconds(round)); continue }
            try await wait {
                store.state == .ready && files.isWritten(language) && AppText.string("Settings") == "‹Settings›"
            }
            store.use(codes[(round + 1) % 2])
            for _ in 0 ..< round { await Task.yield() }
            store.use(code)
            try await wait {
                store.state == .ready && files.isWritten(language) && AppText.string("Settings") == "‹Settings›"
            }
            try await Task.sleep(for: .milliseconds(30))
            #expect(AppText.language == language && files.isWritten(language), "round \(round)")
            #expect(
                FileManager.default.fileExists(atPath: AppText.bundle.bundlePath) && AppText.string("Tram") == "‹Tram›",
                "round \(round)"
            )
        }
        store.use("de")
    }

    /// Google does not answer: asked again after ever longer pauses, and not at all offline or out of sight, until the app is back.
    @Test func theWordsAreAskedForAgainLessAndLess() async throws {
        #expect((1 ... 4).map(LanguageStore.pause) == [.seconds(20), .seconds(40), .seconds(80), .seconds(160)])
        #expect(LanguageStore.pause(after: 0) == .seconds(20) && LanguageStore.pause(after: 5000) == .seconds(3600))

        let google = Google()
        await google.setDown(true)
        var isReachable = true, pauses: [Duration] = []
        let store = LanguageStore(
            files: LanguageFiles(folder: folder),
            strings: [AppString(key: "Settings")],
            send: { try await google.answer($0) },
            isReachable: { isReachable },
            sleep: { pauses.append($0); if pauses.count == 3 { isReachable = false } }
        )
        store.use("ja")
        try await wait { pauses.count == 3 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(
            pauses == [.seconds(20), .seconds(40), .seconds(80)] && store.state == .failed,
            "nothing more while it is out of reach"
        )
        store.woke()
        try await Task.sleep(for: .milliseconds(100))
        #expect(pauses.count == 3)
        await google.setDown(false)
        isReachable = true
        store.woke()
        try await wait { store.state == .ready }
        #expect(String(localized: "Settings") == "‹Settings›" && pauses.count == 3)
        store.use("de")
    }

    /// An empty answer (Google sends some when it is asked much) is no answer: the text is asked for again after the longer pauses, five times in
    /// all, while the others are there at once. Coming back to the app does not cut a pause short.
    @Test func emptyAnswersAreAskedForAgainAFewTimes() async throws {
        let google = Google(), strings = ["Settings", "Tram", "Bus"].map { AppString(key: $0) }
        await google.setEmpty(["Tram": 100, "Bus": 2])
        var pauses: [Duration] = [], woke = false
        var store: LanguageStore!
        store = LanguageStore(
            files: LanguageFiles(folder: folder),
            strings: strings,
            send: { try await google.answer($0) },
            isReachable: { true },
            sleep: { pauses.append($0); if pauses.count == 1 { store.woke(); woke = true }; await Task.yield() }
        )
        store.use("ja")
        try await wait { AppText.string("Bus") == "‹Bus›" && pauses.count == 4 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(woke && pauses == [.seconds(20), .seconds(40), .seconds(80), .seconds(160)])
        #expect(await google.asked.filter { $0 == "Tram" }.count == LanguageStore.emptyTries)
        #expect(await google.asked.filter { $0 == "Bus" }.count == 3)
        #expect(await google.asked.filter { $0 == "Settings" }.count == 1)
        #expect(store.state == .ready && AppText.string("Settings") == "‹Settings›" && AppText.string("Tram") == "Tram")
        // chosen again, as after a start: counted anew
        store.use("ja")
        try await wait { pauses.count == 8 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await google.asked.filter { $0 == "Tram" }.count == 2 * LanguageStore.emptyTries && pauses.count == 8)
        store.use("de")
    }

    @Test func withoutANetwork() async throws {
        let google = Google()
        await google.setDown(true)
        let store = LanguageStore(files: LanguageFiles(folder: folder), strings: [AppString(key: "Settings")]) {
            try await google.answer($0)
        }
        store.use("ja")
        try await wait { store.state == .failed }
        #expect(AppText.language.code == "ja" && String(localized: "Settings") == "Settings")
        store.use("de")
        #expect(store.state == .ready && String(localized: "Settings") == "Einstellungen")
    }
}
