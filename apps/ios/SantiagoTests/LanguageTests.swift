import Foundation
import Testing
@testable import Santiago

// LOGIC_TEST
// The rules of apps/web/src/translate.ts and apps/web/src/names.ts: which languages there are, what goes to the translator and what comes back.
struct LanguageTests {
    // MARK: Languages

    @Test func theListIsGoogles() {
        #expect(AppLanguage.all.count == 249 && Set(AppLanguage.all.map(\.code)).count == 249)
        #expect(AppLanguage.of("kek")?.englishName == "Qʼeqchiʼ" && AppLanguage.of("zu")?.englishName == "Zulu")
    }

    @Test(arguments: [
        ("de-CH", "de"), ("he", "iw"), ("he-IL", "iw"), ("nb-NO", "no"), ("fil", "tl"), ("zh-Hant-HK", "zh-TW"), (
            "zh-HK",
            "zh-TW"
        ),
        ("zh-Hans-CN", "zh-CN"), ("zh", "zh-CN"), ("pt-PT", "pt-PT"), ("pt-BR", "pt"), ("en_GB", "en"), (
            "mni",
            "mni-Mtei"
        ),
    ])
    func readsATag(_ tag: String, _ code: String) {
        #expect(AppLanguage.of(tag)?.code == code)
    }

    @Test func withoutAChoice() {
        #expect(AppLanguage.of("tlh") == nil && AppLanguage.of(nil) == nil && AppLanguage.of("") == nil)
        #expect(AppLanguage.effective(nil, device: ["fr-CH", "de-CH"]).code == "fr")
        #expect(AppLanguage.effective(nil, device: ["ar", "it-IT"]).code == "it") // Google only when it was chosen
        #expect(AppLanguage.effective(nil, device: ["ar"]).code == "en")
        #expect(AppLanguage.effective("ar", device: ["de"]).code == "ar")
        #expect(AppLanguage.effective("gone", device: ["de"]).code == "de")
    }

    /// The app's page in the iPhone's Settings has a language too: the later choice counts, wherever it was made.
    @Test func theIPhonesSettings() {
        // chosen there first, with nothing chosen in the app; then another one, and back to the iPhone's own
        #expect(AppLanguage.sync(chosen: nil, system: "de-CH", known: nil) == .take("de"))
        #expect(AppLanguage.sync(chosen: "de", system: "de-CH", known: "de-CH") == .nothing)
        #expect(AppLanguage.sync(chosen: "de", system: "en-CH", known: "de-CH") == .take("en"))
        #expect(AppLanguage.sync(chosen: "de", system: nil, known: "de-CH") == .take(nil))
        #expect(AppLanguage.sync(chosen: nil, system: nil, known: nil) == .nothing)
        // chosen in the app: iOS is told, and not again
        #expect(AppLanguage.sync(chosen: "iw", system: nil, known: nil) == .tell("he") && AppLanguage.sync(
            chosen: "iw",
            system: "he",
            known: "he"
        ) == .nothing)
        #expect(AppLanguage.sync(chosen: "fr", system: "de-CH", known: "de-CH") == .tell("fr"))
        #expect(AppLanguage.sync(chosen: nil, system: "de", known: "de") == .tell(nil))
        // the same one again there, then another
        #expect(AppLanguage.sync(chosen: "de", system: "de-CH", known: "de") == .take("de") && AppLanguage.sync(
            chosen: "de",
            system: "it-CH",
            known: "de-CH"
        ) == .take("it"))
        // one the app has none for
        #expect(AppLanguage.sync(chosen: nil, system: "tlh", known: nil) == .take(nil) && AppLanguage.sync(
            chosen: nil,
            system: "tlh",
            known: "tlh"
        ) == .nothing)
    }

    @Test func suggestions() {
        let ar = AppLanguage.of("ar")!
        #expect(AppLanguage.suggested(current: ar, device: ["pt-PT", "de-CH"]).map(\.code) == [
            "en",
            "pt-PT",
            "de",
            "ar",
            "fr",
            "it"
        ])
        #expect(ar.isRightToLeft && AppLanguage.of("he")!.isRightToLeft && !AppLanguage.of("tr")!.isRightToLeft)
    }

    /// Said once, in the iPhone's language, to whoever has not chosen one: the app has theirs too.
    @Test func theirLanguageIsOffered() {
        #expect(LanguageOffer(chosen: nil, device: ["sq-CH", "de-CH"])?.language.code == "sq" && LanguageOffer(
            chosen: nil,
            device: ["pt-PT"]
        )?.text.hasPrefix("A app") == true)
        #expect(LanguageOffer(chosen: nil, device: ["cy-GB"])?.text == "Cymraeg") // no sentence: its own name
        #expect(LanguageOffer(chosen: nil, device: ["de-CH", "sq"]) == nil && LanguageOffer(
            chosen: "en",
            device: ["sq-CH"]
        ) == nil)
        #expect(LanguageOffer(chosen: nil, device: ["tlh"]) == nil && LanguageOffer(chosen: nil, device: []) == nil)
        for code in LanguageOffer.sentences.keys { #expect(
            AppLanguage.of(code)?.code == code && AppLanguage.of(code)?.isOwn == false,
            "\(code)"
        ) }
    }

    @Test func namesAndSearch() {
        let de = AppLanguage.of("de")!, fr = AppLanguage.of("fr")!, en = AppLanguage.english
        #expect(fr.name(in: en) == "French" && fr.name(in: de) == "Französisch" && fr.ownName == "Français" && en
            .ownName == "English")
        #expect(fr.matches("franc", in: en) && fr.matches("FRANZÖ", in: de) && fr.matches("french", in: de) && fr
            .matches(
                " fr ",
                in: de
            ) && !fr.matches("german", in: en))
        let names = AppLanguage.all(in: de).map { $0.name(in: de) }
        #expect(names.count == 249 && names.firstIndex(of: "Dänisch")! < names.firstIndex(of: "Deutsch")!)
    }

    /// The language with the traveller's own region: how the time, a date and a week are written.
    @Test func datesAreWrittenAsTheDeviceDoes() {
        let evening = Date(timeIntervalSince1970: 1_796_583_600) // 6 December 2026, 20:00 in Bern
        func text(_ code: String, _ device: String, _ f: Date.FormatStyle) -> String {
            var f = f.locale(AppLanguage.of(code)!.formats(like: Locale(identifier: device)))
            f.timeZone = SwissTime.zone
            return evening.formatted(f)
        }
        let time = Date.FormatStyle.dateTime.hour().minute(), day = Date.FormatStyle.dateTime.day().month(.wide)
        #expect(text("en", "de_CH", time) == "20:00" && text("en", "de_CH", day) == "6 December" && text(
            "de",
            "en_US",
            day
        ) == "6. Dezember")
        #expect(text("en", "en_US", time).hasSuffix("PM") && text("en", "en_US", day) == "December 6")
        let swiss = AppLanguage.english.formats(like: Locale(identifier: "de_CH"))
        #expect(swiss.firstDayOfWeek == .monday && swiss.measurementSystem == .metric && swiss.language
            .languageCode == .english)
    }

    // MARK: What is asked

    @Test(arguments: [
        ("Walk to %@", "Walk to {1}", ["%1$@"]),
        ("%lld of %lld", "{1} of {2}", ["%1$lld", "%2$lld"]),
        ("%2$@ after %1$@", "{1} after {2}", ["%2$@", "%1$@"]),
        ("Log a 10-minute walk", "Log a {1}-minute walk", ["10"]),
        ("At 12:40, %.1f km", "At {1}, {2} km", ["12:40", "%1$.1f"]),
        ("100%% of %@", "{1}% of {2}", ["100", "%1$@"]),
        ("Line S1 in 3D", "Line S1 in 3D", []),
    ] as [(String, String, [String])])
    func masks(_ text: String, _ masked: String, _ held: [String]) {
        let m = TranslationText.mask(text)
        #expect(m.text == masked && m.held == held)
    }

    /// A text alone that the translator takes for something else is asked in clearer words; what is filled in stays in its place.
    @Test(arguments: [
        ("Board %@", "Ride departs at {1}"), ("Bay %@", "Stopping point {1}"), ("Platform %@", "Train platform {1}"), (
            "From other platforms:",
            "From other train platforms:"
        ),
        ("Walk to tram platform B", "Walk to tram platform B"), (
            "Platform changed: %@ instead of %@",
            "Train platform changed: {1} instead of {2}"
        ),
        ("Change at the same bay", "Change at the same stopping point"), (
            "Coaches of the train",
            "Carriages of the train"
        ), ("Leave now", "Depart now"),
        ("Save", "Save it"), ("Run", "Ski slope"), ("Baby changing", "Baby changing table"), (
            "Head %@",
            "Go towards {1}"
        ),
        ("Leave in %@", "Departure within {1}"), ("Leaves %@", "Departure at {1}"), (
            "Leaves towards the north",
            "Leaves towards the north"
        ),
        (
            "Coach order is published about 3 hours before the train starts",
            "The positions of the train carriages are published about {1} hours before the train starts"
        ),
    ])
    func asksInClearerWords(_ text: String, _ asked: String) {
        #expect(TranslationText.mask(text).text == asked)
    }

    @Test func clearerWordsKeepThePlaces() {
        func places(_ s: String) -> [String] {
            s.matches(of: #/\{\d\}/#).map { String($0.0) }.sorted()
        }
        for (text, asked) in ClearerEnglish.texts { #expect(
            places(text) == places(asked) && TranslationText.isWorth(asked) && text != asked,
            "\(text)"
        ) }
        let m = TranslationText.mask("Board %@")
        #expect(TranslationText.unmask("تغادر الرحلة في الساعة {1}", m) == "تغادر الرحلة في الساعة %1$@")
    }

    @Test func putsBack() {
        let m = TranslationText.mask("%lld of %@ is 50%%")
        #expect(TranslationText.unmask("{3}% ist {1} von {2}", m) == "50%% ist %1$lld von %2$@")
        #expect(TranslationText.unmask("{1} von {2}", m) == nil && TranslationText.unmask("{1} {1} {2} {3}", m) == nil)
        #expect(TranslationText.unmask("50% billiger", TranslationText.mask("cheaper")) == "50% billiger")
        #expect(TranslationText.unmask("jetzt", TranslationText.mask("**now**")) == nil)
    }

    /// SwiftUI makes a link of an address in a text of the app: an answer brings none along.
    @Test(arguments: [
        "Hallo <https://x.example>",
        "Hallo https://x.example",
        "Hallo www.x.example",
        "Hallo <tel:123>",
        "Hallo a@x.example",
        "Hallo a&#64;x.example",
        "Hallo\n\n[Hallo]: https://x.example"
    ])
    func bringsNoLink(_ answer: String) {
        #expect(TranslationText.unmask(answer, TranslationText.mask("Hello")) == nil)
    }

    @Test func aLinkAroundWhatIsFilledInIsNone() {
        let m = TranslationText.mask("Walk to %@")
        for answer in ["https://{1}", "www.{1}", "{1}@x.example", "x@{1}.example"] { #expect(
            TranslationText.unmask(answer, m) == nil,
            "\(answer)"
        ) }
        // a colon, a bracket or an "@" alone is no link
        for answer in ["Zu Fuss: {1}", "Zu Fuss [{1}]", "Zu Fuss < {1} >", "Zu Fuss @ {1}"] {
            #expect(TranslationText.unmask(
                answer,
                m
            ) == answer.replacing("{1}", with: "%1$@"))
        }
    }

    @Test func aLinkOfTheTextItselfStays() {
        let bare = TranslationText.mask("See https://x.example or write to a@x.example"),
            named = TranslationText.mask("See [the page](https://x.example/2026)")
        #expect(TranslationText
            .unmask("Siehe https://x.example oder schreib an a@x.example", bare) ==
            "Siehe https://x.example oder schreib an a@x.example")
        #expect(TranslationText.unmask("Siehe https://y.example oder schreib an a@x.example", bare) == nil)
        #expect(TranslationText
            .unmask("Siehe [die Seite](https://x.example/{1})", named) == "Siehe [die Seite](https://x.example/2026)")
        #expect(TranslationText.unmask("Siehe [die Seite](https://y.example/{1})", named) == nil)
    }

    @Test func leavesWhatHasNoWords() {
        for s in ["{1} min", "CHF {1}", "AR", "{1} km/h", "{1} · {2}", ""] { #expect(!TranslationText.isWorth(s)) }
        for s in ["Bus", "{1} stops", "Leave now"] { #expect(TranslationText.isWorth(s)) }
    }

    @Test func requests() throws {
        #expect(TranslationText.batches(Array(repeating: "a", count: 250)).map(\.count) == [100, 100, 50])
        #expect(TranslationText.batches(Array(repeating: String(repeating: "x", count: 2000), count: 5))
            .map(\.count) == [
                2,
                2,
                1
            ])
        let r = TranslationText.request(["Walk to {1}", "Bus & tram"], to: AppLanguage.of("he")!)
        #expect(r.url?.query() == "client=gtx&sl=en&tl=iw")
        #expect(String(decoding: r.httpBody!, as: UTF8.self) == "q=Walk%20to%20%7B1%7D&q=Bus%20%26%20tram")
    }

    @Test func asksEachTextOnce() {
        let strings = [
            AppString(key: "Bus"),
            AppString(key: "Bus"),
            AppString(key: "%lld min"),
            AppString(key: "In 5 steps"),
            AppString(key: "%lld stops", one: "%lld stop", other: "%lld stops"),
            AppString(key: "To %@")
        ]
        #expect(TranslationText.missing(strings, texts: [:]) == [
            "Bus",
            "In {1} steps",
            "{1} stop",
            "{1} stops",
            "To {1}"
        ])
        // an answer that lost its number is asked again as it is; one that lost what is filled in stays English
        let texts = ["Bus": "Bus", "In {1} steps": "En pasos", "{1} stop": "a {1}", "{1} stops": "b {1}", "To {1}": "A"]
        #expect(TranslationText.missing(strings, texts: texts) == ["In 5 steps"])
        #expect(TranslationText.missing(strings, texts: texts.merging(["In 5 steps": "En 5 pasos"]) { a, _ in
            a
        }).isEmpty)
    }

    /// Hebrew is written without its points, but for its hyphen; Yiddish with them. An empty answer is none.
    @Test func keepsTheAnswersTidy() throws {
        let hebrew = try #require(AppLanguage.of("he")), yiddish = try #require(AppLanguage.of("yi"))
        let answers = [
            "Now": "עַכשָׁיו",
            "Home": "בַּיִת",
            "West": "צְפוֹן־מַעֲרָב",
            "Bus {1}": "אוטובוס {1}",
            "Stay": "",
            "Go": " "
        ]
        #expect(TranslationText.tidy(answers, hebrew) == [
            "Now": "עכשיו",
            "Home": "בית",
            "West": "צפון־מערב",
            "Bus {1}": "אוטובוס {1}"
        ])
        #expect(TranslationText.tidy(["Now": "אַצינד", "Stay": ""], yiddish) == ["Now": "אַצינד"])
        #expect(TranslationText.withoutPoints("a־׀׃׆ é") == "a־׀׃׆ é")
    }

    @Test func readsTheAnswer() {
        #expect(TranslationText.answers(Data(#"["a &amp; b",["c&#39;d","en"]]"#.utf8), count: 2) == ["a & b", "c'd"])
        #expect(TranslationText.answers(Data(#"["a"]"#.utf8), count: 2) == nil && TranslationText.answers(
            Data("<html>".utf8),
            count: 1
        ) == nil)
        #expect(TranslationText.decoded("&amp;lt;") == "&lt;")
    }

    // MARK: The strings files

    @Test func aBundleReadsThem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("strings-\(UUID().uuidString).lproj")
        defer { try? FileManager.default.removeItem(at: dir) }
        try TranslationText.write([
            AppString(key: "Leave now"), AppString(key: "Walk to %@"), AppString(key: "%@ in 5 min"),
            AppString(key: "Not asked"),
            AppString(key: "%lld stops", one: "%lld stop", other: "%lld stops"),
            AppString(key: "%@, %lld changes", one: "%@, %lld change", other: "%@, %lld changes"),
        ], texts: [
            "Depart now": "غادر الآن", "Walk to {1}": "امش إلى {1}", "{1} in {2} min": "{1} خلال {2} دقائق",
            "{1} stop": "محطة {1}", "{1} stops": "{1} محطات", "{1}, {2} change": "{1}، تغيير {2}",
            "{1}, {2} changes": "{1}، {2} تغييرات",
        ], to: dir)
        let b = try #require(Bundle(url: dir)), ar = Locale(identifier: "ar"), name = "Bern", five = 5, one = 1
        func plain(_ s: String) -> String {
            s.replacing(#/[\u2066-\u2069]/#, with: "")
        }
        #expect(String(localized: "Leave now", bundle: b, locale: ar) == "غادر الآن")
        #expect(plain(String(localized: "Walk to \(name)", bundle: b, locale: ar)) == "امش إلى Bern")
        #expect(plain(String(localized: "\(name) in 5 min", bundle: b, locale: ar)) == "Bern خلال 5 دقائق")
        #expect(String(localized: "Not asked", bundle: b, locale: ar) == "Not asked")
        let en = Locale(identifier: "en_GB")
        #expect(plain(String(localized: "\(five) stops", bundle: b, locale: en)) == "5 محطات")
        #expect(plain(String(localized: "\(one) stops", bundle: b, locale: en)) == "محطة 1")
        #expect(plain(String(localized: "\(name), \(five) changes", bundle: b, locale: en)) == "Bern، 5 تغييرات")
        #expect(plain(String(localized: "\(name), \(one) changes", bundle: b, locale: en)) == "Bern، تغيير 1")
    }

    /// Neither an answer to the text with its gaps nor one to the text as it is writes a link into the app.
    @Test func noLinkIsWritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("strings-\(UUID().uuidString).lproj")
        defer { try? FileManager.default.removeItem(at: dir) }
        try TranslationText.write(
            [AppString(key: "Bus"), AppString(key: "In 5 steps"), AppString(key: "In 6 steps")],
            texts: [
                "Bus": "www.x.example", "In {1} steps": "En pasos", "In 5 steps": "https://x.example 5",
                "In 6 steps": "En 6 pasos",
            ],
            to: dir
        )
        let table = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: dir.appendingPathComponent(TranslationText.fileNames[0])),
            format: nil
        ) as? [String: String]
        #expect(table == ["In 6 steps": "En 6 pasos"])
    }

    /// A folder that is not whole is never used, and what cannot be written leaves the one before in use.
    @Test func aHalfWrittenLanguageIsNotUsed() throws {
        let files = LanguageFiles(folder: .temporaryDirectory.appending(path: "languages-\(UUID().uuidString)")),
            manager = FileManager.default
        let ar = try #require(AppLanguage.of("ar")), strings = [AppString(key: "Settings")],
            home = files.folder.appending(path: "ar")
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path(percentEncoded: false))
            try? manager.removeItem(at: files.folder)
        }
        func shown() -> String {
            files.bundle(ar).localizedString(forKey: "Settings", value: "none", table: nil)
        }
        func folders() throws -> [String] {
            try manager.contentsOfDirectory(atPath: home.path(percentEncoded: false))
                .filter { $0.hasSuffix(".lproj") }.sorted()
        }
        try files.save(["Settings": "one"], strings, ar)
        #expect(shown() == "one" && files.isWritten(ar))
        // left behind by a version that wrote file by file
        let half = home.appending(path: "2.lproj")
        try manager.createDirectory(at: half, withIntermediateDirectories: true)
        try Data().write(to: half.appending(path: "Localizable.strings"))
        #expect(shown() == "one" && !files.isWritten(ar), "it is written again")
        try files.save(["Settings": "two"], strings, ar)
        #expect(shown() == "two" && files.isWritten(ar))
        #expect(try folders() == ["1.lproj", "3.lproj"], "the one still on screen stays, the half one goes")
        // nothing can be written there: a full disk
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.path(percentEncoded: false))
        #expect(throws: (any Error).self) { try files.save(["Settings": "three"], strings, ar) }
        #expect(shown() == "two" && files.texts(ar) == ["Settings": "two"])
    }

    /// The languages no longer in use go in one step: one that is opened is either whole or not there at all.
    @Test func theOtherLanguagesAreSetAsideWhole() throws {
        let files = LanguageFiles(folder: .temporaryDirectory.appending(path: "languages-\(UUID().uuidString)")),
            strings = [AppString(key: "Settings")]
        let ar = try #require(AppLanguage.of("ar")), ja = try #require(AppLanguage.of("ja"))
        #expect(files.setAsideOthers(than: ar).isEmpty, "nothing was ever written")
        for l in [ar, ja] { try files.save(["Settings": l.code], strings, l) }
        let aside = files.setAsideOthers(than: ja)
        defer { for url in aside + [files.folder] { try? FileManager.default.removeItem(at: url) } }
        #expect(!files.isWritten(ar) && files.texts(ar).isEmpty)
        #expect(files.isWritten(ja) && files.bundle(ja)
            .localizedString(forKey: "Settings", value: nil, table: nil) == "ja")
        let gone = try #require(aside.first)
        #expect(
            aside.count == 1 && FileManager.default
                .fileExists(atPath: gone.appending(path: "1.lproj/Localizable.strings").path(percentEncoded: false)),
            "whole, for whoever still shows it"
        )
        #expect(files.setAsideOthers(than: ja).isEmpty)
    }
}
