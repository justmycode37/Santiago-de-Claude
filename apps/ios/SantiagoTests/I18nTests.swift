// LOGIC_TEST
import Foundation
import XCTest
@testable import Santiago

nonisolated final class I18nTests: XCTestCase {
    private let catalogs: [AppLanguage: [String: String]] = [
        .de: [
            "Departures": "Abfahrten",
            "Platform": "Gleis",
            "{1} to {2}": "{1} nach {2}",
            "in {1} min": "in {1} min",
        ],
        .fr: [
            "Departures": "Départs",
            "Platform": "Voie",
            "{1} to {2}": "{1} vers {2}",
        ],
        .it: [
            "Departures": "Partenze",
            "Platform": "Binario",
            "{1} to {2}": "{1} a {2}",
        ],
    ]

    func testTranslatesSelectedLanguageAndInterpolatesPlaceholders() {
        let de = I18n(language: .de, catalogs: catalogs)
        XCTAssertEqual(de.t("Departures"), "Abfahrten")
        XCTAssertEqual(de.t("{1} to {2}", "Bern", "Zürich HB"), "Bern nach Zürich HB")

        let fr = I18n(language: .fr, catalogs: catalogs)
        XCTAssertEqual(fr.t("Platform"), "Voie")

        let it = I18n(language: .it, catalogs: catalogs)
        XCTAssertEqual(it.t("Departures"), "Partenze")
    }

    func testFallsBackToEnglishForMissingKeysAndEnglishMode() {
        let de = I18n(language: .de, catalogs: catalogs)
        XCTAssertEqual(de.t("Untranslated {1}", "Key"), "Untranslated Key")

        let en = I18n(language: .en, catalogs: catalogs)
        XCTAssertEqual(en.t("Departures"), "Departures")
        XCTAssertEqual(en.t("{1} to {2}", "Bern", "Basel"), "Bern to Basel")
    }

    func testSystemLanguageResolutionMatchesPreferredOrder() {
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["fr-CH", "de-CH"]), .fr)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["it-CH"]), .it)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["de-CH"]), .de)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["ja-JP", "es-ES"]), .en)
        XCTAssertEqual(AppLanguage.de.resolved(preferredLanguages: ["fr-CH"]), .de)
    }
}
